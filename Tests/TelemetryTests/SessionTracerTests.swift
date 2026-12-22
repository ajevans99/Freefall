import Backends
import Clocks
import CommandLanguage
import Dependencies
import Diagnostics
import Engine
import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk
import Synchronization
import Telemetry
import Testing

/// Keeps every span it is given, including after shutdown (the SDK's in-memory exporter clears).
final class CollectingExporter: SpanExporter, @unchecked Sendable {
  private let spans = Mutex<[SpanData]>([])

  var finished: [SpanData] { spans.withLock { $0 } }

  func export(spans: [SpanData], explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
    self.spans.withLock { $0.append(contentsOf: spans) }
    return .success
  }

  func flush(explicitTimeout: TimeInterval?) -> SpanExporterResultCode { .success }
  func shutdown(explicitTimeout: TimeInterval?) {}
}

/// Adds token usage to each scripted reply, as OpenAI does.
struct ReportingUsage: ModelBackend {
  let inner: ScriptedBackend

  var descriptor: BackendDescriptor { BackendDescriptor(name: "Stub", isRemote: true, host: "api.stub.example") }

  func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    let upstream = inner.respond(to: request)
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await chunk in upstream { continuation.yield(chunk) }
          continuation.yield(.usage(ModelUsage(inputTokens: 900, outputTokens: 12, cachedInputTokens: 512)))
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

/// Runs one task through a real engine and feeds a `SessionTracer` what the app would.
struct TracedRun {
  var request = "Open Notes"
  /// Events the app would record before the task starts (voice, notices…).
  var before: [SessionEvent] = []
  var outcome: @Sendable (CommandEnvelope) -> CommandResult.Outcome = { _ in .completed }

  func run(_ turns: [ScriptedTurn]) async -> [SpanData] {
    let exporter = CollectingExporter()
    await run(turns, into: TracePipeline(exporter: exporter, batched: false))
    return exporter.finished
  }

  func run(_ turns: [ScriptedTurn], into pipeline: TracePipeline) async {
    let tracer = SessionTracer(
      info: SessionInfo(
        startedAt: Date(), backend: "Stub", host: "api.stub.example", isRemote: true, model: "vision-1",
        reasoningEffort: "none"),
      pipeline: pipeline)
    let engine = withDependencies {
      $0.modelBackend = ReportingUsage(inner: ScriptedBackend(turns: turns))
      $0.continuousClock = ImmediateClock()
      $0.date = DateGenerator { Date() }
      $0.uuid = .incrementing
    } operation: {
      Engine()
    }

    for event in before { tracer.record(event, at: Date()) }
    tracer.record(.request(text: request, source: .typed), at: Date())
    var frames = (1...20).map {
      Frame.solid(id: FrameID($0), capturedAt: Date(), red: UInt8($0 * 10))
    }.makeIterator()
    engine.send(.frame(frames.next()!))
    engine.send(.utterance(request))
    loop: for await event in engine.events {
      tracer.record(.engine(event: event), at: Date())
      switch event {
      case .command(let envelope):
        if let frame = frames.next() { engine.send(.frame(frame)) }
        let now = Date()
        let result = CommandResult(id: envelope.id, outcome: outcome(envelope), startedAt: now, executedAt: now)
        tracer.record(.commandResult(result: result), at: now)
        engine.send(.commandFinished(result))
      case .status(.finished), .status(.failed), .status(.stopped), .status(.paused):
        break loop
      default:
        break
      }
    }
    engine.shutdown()
    await tracer.finish()
  }
}

extension SpanData {
  func string(_ key: String) -> String? {
    if case .string(let value)? = attributes[key] { return value }
    return nil
  }

  func int(_ key: String) -> Int? {
    if case .int(let value)? = attributes[key] { return value }
    return nil
  }
}

@Suite(.timeLimit(.minutes(1))) struct SessionTracerTests {
  @Test func aSessionBecomesATreeOfTurnsCallsAndCommands() async throws {
    let spans = await TracedRun(outcome: { envelope in
      envelope.command.kind == "click" ? .failed("Accessibility is not allowed") : .completed
    }).run([
      ScriptedTurn("move 10 20\nclick\n", pieceLength: 4),
      ScriptedTurn("done \"Opened\"\n"),
    ])

    let session = try #require(spans.first { $0.name == "freefall.session" })
    #expect(session.parentSpanId == nil)
    #expect(session.string("freefall.backend") == "Stub")
    #expect(session.string("server.address") == "api.stub.example")
    #expect(session.string("gen_ai.request.model") == "vision-1")
    #expect(session.string("freefall.outcome") == "finished")
    #expect(session.int("freefall.requests") == 1)

    let turns = spans.filter { $0.name == "freefall.turn" }.sorted { $0.startTime < $1.startTime }
    #expect(turns.count == 2)
    #expect(turns.allSatisfy { $0.parentSpanId == session.spanId })
    #expect(turns.map { $0.string("freefall.turn.outcome") } == ["finished", "finished"])
    #expect(turns[0].int("freefall.commands") == 2)

    let chats = spans.filter { $0.name == "chat vision-1" }
    #expect(chats.count == 2)
    #expect(chats.allSatisfy { $0.kind == .client })
    #expect(Set(chats.compactMap(\.parentSpanId)) == Set(turns.map(\.spanId)))
    #expect(chats.allSatisfy { $0.int("gen_ai.usage.input_tokens") == 900 })
    #expect(chats.allSatisfy { $0.int("gen_ai.usage.output_tokens") == 12 })
    #expect(chats.allSatisfy { $0.int("gen_ai.usage.cache_read.input_tokens") == 512 })
    #expect(chats.allSatisfy { $0.events.map(\.name) == ["first_token"] })

    let move = try #require(spans.first { $0.name == "command move" })
    #expect(move.parentSpanId == turns[0].spanId)
    #expect(move.string("freefall.command.outcome") == "completed")
    #expect(move.status == .unset)
    let click = try #require(spans.first { $0.name == "command click" })
    #expect(click.string("freefall.command.kind") == "click")
    #expect(click.status == .error(description: "command failed"))

    let settle = spans.filter { $0.name == "freefall.settle" }
    #expect(settle.count == 1)
    #expect(settle.first?.parentSpanId == turns[0].spanId)
    #expect(settle.first?.string("freefall.settle.reason") != nil)

    for span in spans where span.parentSpanId != nil {
      let parent = try #require(spans.first { $0.spanId == span.parentSpanId })
      #expect(span.startTime >= parent.startTime, "\(span.name) starts before \(parent.name)")
      #expect(span.endTime <= parent.endTime, "\(span.name) ends after \(parent.name)")
    }
  }

  @Test func aFailedModelCallMarksTheTurnAndSession() async throws {
    let spans = await TracedRun().run([.failing("HTTP 429: slow down", after: "move 1 1\n")])

    let turn = try #require(spans.first { $0.name == "freefall.turn" })
    #expect(turn.string("freefall.turn.outcome") == "failed")
    #expect(turn.int("http.response.status_code") == 429)
    #expect(turn.status == .error(description: "model call failed"))
    let session = try #require(spans.first { $0.name == "freefall.session" })
    #expect(session.string("freefall.outcome") == "failed")
    #expect(session.status.isError)
  }

  @Test func spansCarryNoContent() async throws {
    let marker = "MARKER\(UUID().uuidString.prefix(8))"
    let delegation = VoiceLatency(
      delegation: "delegation-1", speechEndToDelegationMilliseconds: 420, delegatedAt: Date(),
      handedOffAt: Date(), resultSentAt: Date(), outcome: .finished)
    let spans = await TracedRun(
      request: "Email \(marker)-request to Sam",
      before: [
        .voice(record: .phrase(id: 1, speaker: .user, text: "\(marker)-heard")),
        .voice(record: .delegated(request: "\(marker)-delegated")),
        .voice(record: .latency(delegation)),
        .notice(text: "\(marker)-notice"),
        .confirmArmed(label: "\(marker)-label", milliseconds: 1500),
      ],
      outcome: { _ in .failed("No key code for “\(marker)-key”.") }
    ).run([
      ScriptedTurn("type \"\(marker)-typed\"\nkey \(marker)\n"),
      ScriptedTurn("done \"\(marker)-done\"\n"),
    ])

    #expect(spans.contains { $0.name == "freefall.voice.delegation" })
    #expect(spans.contains { $0.name == "command type" })
    let everything = String(describing: spans)
    #expect(everything.contains("api.stub.example"))
    #expect(!everything.contains(marker))
  }
}

/// Sends real traces to a collector: `FREEFALL_LIVE_OTLP=http://localhost:4318 swift test --filter
/// LiveCollectorTests`. Then look for the service "Freefall" in its UI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_LIVE_OTLP"] != nil), .timeLimit(.minutes(1)))
struct LiveCollectorTests {
  @Test func aCollectorAcceptsFreefallsTraces() async throws {
    let settings = try #require(ProcessInfo.processInfo.environment["FREEFALL_LIVE_OTLP"])
    let endpoint = try #require(URL(string: settings)).appending(path: "v1/traces")
    #expect(await TracePipeline.sendTestTrace(to: endpoint, appVersion: "live-test"))

    let pipeline = TracePipeline.otlp(endpoint: endpoint, appVersion: "live-test")
    await TracedRun(request: "Live collector check").run([
      ScriptedTurn("move 10 20\nclick\n"),
      ScriptedTurn("done \"Sent\"\n"),
    ], into: pipeline)
    #expect(pipeline.lastExportSucceeded == true)
  }
}
