import CommandLanguage
import Diagnostics
import Engine
import Foundation
import OpenTelemetryApi
import OpenTelemetryProtocolExporterCommon
import OpenTelemetryProtocolExporterHttp
import OpenTelemetrySdk
import os

private let log = FreefallLog.logger(.telemetry)

/// Where spans go: an OTLP/HTTP collector, or (in tests) any exporter. One per session; it is shut
/// down, which flushes it, when the session ends.
///
/// `@unchecked`: the SDK's provider and tracers lock internally but aren't marked `Sendable`.
public final class TracePipeline: @unchecked Sendable {
  private let provider: TracerProviderSdk
  private let results: ResultRecordingExporter
  let tracer: any Tracer

  /// Sends spans in batches, so a slow or missing collector never holds Freefall up.
  public static func otlp(endpoint: URL, appVersion: String?) -> TracePipeline {
    TracePipeline(
      exporter: OtlpHttpTraceExporter(
        endpoint: endpoint, config: OtlpConfiguration(timeout: 5), envVarHeaders: nil, requeueOnFailure: false),
      batched: true, appVersion: appVersion)
  }

  /// - Parameter batched: `false` exports each span as it ends, for tests and the test trace.
  public init(exporter: any SpanExporter, batched: Bool, appVersion: String? = nil) {
    results = ResultRecordingExporter(exporter)
    let processor: any SpanProcessor =
      batched
      ? BatchSpanProcessor(spanExporter: results, scheduleDelay: 2, exportTimeout: 5)
      : SimpleSpanProcessor(spanExporter: results)
    var attributes: [String: AttributeValue] = ["service.name": .string("Freefall")]
    if let appVersion { attributes["service.version"] = .string(appVersion) }
    provider = TracerProviderBuilder()
      .with(resource: Resource().merging(other: Resource(attributes: attributes)))
      .add(spanProcessor: processor)
      .build()
    tracer = provider.get(instrumentationName: "io.github.ajevans99.Freefall", instrumentationVersion: appVersion)
  }

  /// Exports what is left and stops. Blocks while it sends, so it runs off the caller's thread.
  public func shutdown() async {
    let provider = self.provider
    await Task.detached(priority: .utility) {
      provider.forceFlush(timeout: 5)
      provider.shutdown()
    }.value
  }

  /// Spans go nowhere.
  public static func discarding() -> TracePipeline {
    TracePipeline(exporter: DiscardingExporter(), batched: false)
  }

  /// Whether the last export reached the collector.
  public var lastExportSucceeded: Bool? { results.lastResult.map { $0 == .success } }

  /// Sends one span and reports whether the collector took it.
  public static func sendTestTrace(to endpoint: URL, appVersion: String?) async -> Bool {
    let pipeline = TracePipeline(
      exporter: OtlpHttpTraceExporter(
        endpoint: endpoint, config: OtlpConfiguration(timeout: 5), envVarHeaders: nil, requeueOnFailure: false),
      batched: false, appVersion: appVersion)
    let span = pipeline.tracer.spanBuilder(spanName: "freefall.test").startSpan()
    span.setAttribute(key: "freefall.test", value: true)
    span.end()
    // The span is exported on the processor's queue; shutting down waits for that.
    await pipeline.shutdown()
    return pipeline.lastExportSucceeded == true
  }
}

private final class DiscardingExporter: SpanExporter, Sendable {
  func export(spans: [SpanData], explicitTimeout: TimeInterval?) -> SpanExporterResultCode { .success }
  func flush(explicitTimeout: TimeInterval?) -> SpanExporterResultCode { .success }
  func shutdown(explicitTimeout: TimeInterval?) {}
}

/// Remembers how the last export went, which the SDK's processors otherwise swallow.
private final class ResultRecordingExporter: SpanExporter, @unchecked Sendable {
  private let inner: any SpanExporter
  private let lock = NSLock()
  private var result: SpanExporterResultCode?

  init(_ inner: any SpanExporter) {
    self.inner = inner
  }

  var lastResult: SpanExporterResultCode? { lock.withLock { result } }

  func export(spans: [SpanData], explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
    let code = inner.export(spans: spans, explicitTimeout: explicitTimeout)
    lock.withLock { result = code }
    if code != .success { log.error("could not send \(spans.count, privacy: .public) spans to the collector") }
    return code
  }

  func flush(explicitTimeout: TimeInterval?) -> SpanExporterResultCode {
    inner.flush(explicitTimeout: explicitTimeout)
  }

  func shutdown(explicitTimeout: TimeInterval?) {
    inner.shutdown(explicitTimeout: explicitTimeout)
  }
}

/// Turns a session's events into OpenTelemetry spans:
///
///     freefall.session
///     ├─ freefall.turn                 screen captured → last command run (one per model call)
///     │  ├─ freefall.capture_to_request
///     │  ├─ chat <model>               request → reply finished, first_token event, token usage
///     │  ├─ command <kind>             parsed → executed, one per command
///     │  └─ freefall.settle            waiting for the screen after the commands
///     └─ freefall.voice.delegation     GPT-Live handed a request over → result sent back
///
/// Spans carry timings, counts, kinds and outcomes only. Screenshots, prompts, model text, typed
/// text, transcripts, labels and keys are never attached.
public final class SessionTracer: SessionObserver {
  private enum Input: Sendable {
    case event(SessionEvent, Date)
    case finish(Date, CheckedContinuation<Void, Never>)
  }

  private let inputs: AsyncStream<Input>.Continuation
  private let worker: Task<Void, Never>
  private let pipeline: TracePipeline

  public init(info: SessionInfo, pipeline: TracePipeline) {
    self.pipeline = pipeline
    let (stream, continuation) = AsyncStream<Input>.makeStream(bufferingPolicy: .unbounded)
    inputs = continuation
    worker = Task.detached(priority: .utility) {
      var builder = SpanAssembler(info: info, tracer: pipeline.tracer)
      for await input in stream {
        switch input {
        case .event(let event, let at): builder.handle(event, at: at)
        case .finish(let at, let done):
          builder.finish(at: at)
          done.resume()
          return
        }
      }
    }
  }

  public func record(_ event: SessionEvent, at date: Date) {
    inputs.yield(.event(event, date))
  }

  public func finish() async {
    await finish(at: Date())
  }

  public func finish(at date: Date) async {
    await withCheckedContinuation { done in
      if case .terminated = inputs.yield(.finish(date, done)) { done.resume() }
      inputs.finish()
    }
    await worker.value
    await pipeline.shutdown()
  }
}

/// Collects what a turn needs and emits its spans once the next turn starts or the session ends,
/// when everything about it is known.
private struct SpanAssembler {
  struct PendingTurn {
    var id: TurnID
    var screen: (capturedAt: Date, sent: Bool, changedCells: Int?)?
    var latency: TurnLatency?
    var commands: [CommandID: (envelope: CommandEnvelope, result: CommandResult?)] = [:]
    var order: [CommandID] = []
    var zooms = 0
    var parseErrors = 0
    var settle: (start: Date, zooms: Int, end: Date?, reason: SettleEnd?, changes: Int?)?
    var firstSeen: Date
  }

  let info: SessionInfo
  let tracer: any Tracer
  let session: any Span
  var turns: [TurnID: PendingTurn] = [:]
  var commandTurn: [CommandID: TurnID] = [:]
  var lastTurn: TurnID?
  var lastStatus: EngineStatus?
  var usedVoice: Bool
  var requests = 0

  init(info: SessionInfo, tracer: any Tracer) {
    self.info = info
    self.tracer = tracer
    usedVoice = info.voice
    let builder = tracer.spanBuilder(spanName: "freefall.session").setStartTime(time: info.startedAt)
      .setSpanKind(spanKind: .internal)
      .setAttribute(key: "freefall.backend", value: info.backend)
      .setAttribute(key: "freefall.dry_run", value: info.dryRun)
      .setAttribute(key: "freefall.backend.remote", value: info.isRemote)
    if let host = info.host { builder.setAttribute(key: "server.address", value: host) }
    if let model = info.model { builder.setAttribute(key: "gen_ai.request.model", value: model) }
    if let effort = info.reasoningEffort { builder.setAttribute(key: "freefall.reasoning_effort", value: effort) }
    if let detail = info.imageDetail { builder.setAttribute(key: "freefall.image_detail", value: detail) }
    session = builder.startSpan()
  }

  mutating func handle(_ event: SessionEvent, at: Date) {
    switch event {
    case .request(_, let source):
      requests += 1
      session.addEvent(name: "request", attributes: ["freefall.request.source": .string(source.rawValue)], timestamp: at)
    case .intervention(let scope):
      session.addEvent(name: "intervention", attributes: ["freefall.input.scope": .string(scope.rawValue)], timestamp: at)
    case .confirmArmed(_, let milliseconds):
      session.addEvent(name: "confirm", attributes: ["freefall.confirm.milliseconds": .int(milliseconds)], timestamp: at)
    case .confirmEnded, .notice, .model:
      break
    case .commandResult(let result):
      guard let turn = commandTurn[result.id] else { return }
      turns[turn]?.commands[result.id]?.result = result
    case .voice(let record):
      usedVoice = true
      if case .latency(let latency) = record { voiceSpan(latency) }
    case .engine(let event):
      handle(event, at: at)
    }
  }

  private mutating func handle(_ event: EngineEvent, at: Date) {
    switch event {
    case .command(let envelope):
      touch(envelope.turn, at: at)
      turns[envelope.turn]!.commands[envelope.id] = (envelope, nil)
      turns[envelope.turn]!.order.append(envelope.id)
      commandTurn[envelope.id] = envelope.turn
    case .turnLatency(let latency):
      touch(latency.turn, at: at)
      turns[latency.turn]!.latency = latency
    case .captureZoom:
      if let lastTurn { turns[lastTurn]?.zooms += 1 }
    case .parseError:
      if let lastTurn { turns[lastTurn]?.parseErrors += 1 }
    case .status(let status):
      switch status {
      case .finished, .stopped, .failed, .paused:
        lastStatus = status
        session.addEvent(name: "task.\(Self.name(status))", timestamp: at)
      case .idle, .waitingForScreen, .thinking, .acting, .settling:
        lastStatus = status
      }
    case .trace(let trace):
      switch trace {
      case .conversationStarted:
        session.addEvent(name: "conversation.started", timestamp: at)
      case .screenChosen(let turn, _, let capturedAt, let sent, let cells):
        touch(turn, at: at)
        turns[turn]!.screen = (capturedAt, sent, cells)
      case .settleStarted(let turn, let zooms, let start):
        touch(turn, at: at)
        turns[turn]!.settle = (start, zooms, nil, nil, nil)
      case .settleEnded(let turn, let reason, let changes, let end):
        touch(turn, at: at)
        let start = turns[turn]!.settle?.start ?? end
        let zooms = turns[turn]!.settle?.zooms ?? 0
        turns[turn]!.settle = (start, zooms, end, reason, changes)
      }
    case .cancelPending, .backendActive, .commandLatency, .finished, .screenWanted:
      break
    }
  }

  /// A later turn starting means every earlier one is complete.
  private mutating func touch(_ id: TurnID, at: Date) {
    if turns[id] == nil {
      for earlier in turns.keys.sorted() where earlier < id {
        emit(turns.removeValue(forKey: earlier)!)
      }
      turns[id] = PendingTurn(id: id, firstSeen: at)
    }
    lastTurn = max(lastTurn ?? id, id)
  }

  mutating func finish(at: Date) {
    for id in turns.keys.sorted() { emit(turns.removeValue(forKey: id)!) }
    session.setAttribute(key: "freefall.voice", value: .bool(usedVoice))
    session.setAttribute(key: "freefall.requests", value: .int(requests))
    let outcome = lastStatus.map(Self.name) ?? "empty"
    session.setAttribute(key: "freefall.outcome", value: .string(outcome))
    if case .failed = lastStatus { session.status = .error(description: "task failed") }
    session.end(time: at)
  }

  private func emit(_ turn: PendingTurn) {
    let latency = turn.latency
    let commands = turn.order.compactMap { turn.commands[$0] }
    let start = [turn.screen?.capturedAt, latency?.frameCapturedAt, latency?.requestSentAt, turn.firstSeen]
      .compactMap { $0 }.min()!
    let end = ([latency?.finishedAt, turn.settle?.end, turn.firstSeen] + commands.map { $0.result?.executedAt })
      .compactMap { $0 }.max()!

    let span = tracer.spanBuilder(spanName: "freefall.turn").setParent(session).setStartTime(time: start)
      .setAttribute(key: "freefall.turn", value: turn.id.rawValue)
      .setAttribute(key: "freefall.commands", value: commands.count)
      .setAttribute(key: "freefall.zooms", value: turn.zooms)
      .setAttribute(key: "freefall.parse_errors", value: turn.parseErrors)
      .startSpan()
    if let screen = turn.screen {
      span.setAttribute(key: "freefall.screen.sent", value: .bool(screen.sent))
      if let cells = screen.changedCells { span.setAttribute(key: "freefall.screen.changed_cells", value: .int(cells)) }
    }

    if let latency {
      span.setAttribute(key: "freefall.turn.outcome", value: .string(Self.name(latency.outcome)))
      switch latency.outcome {
      case .finished:
        break
      case .failed(let message):
        span.status = .error(description: "model call failed")
        if let code = Self.httpStatus(in: message) {
          span.setAttribute(key: "http.response.status_code", value: .int(code))
        }
      case .cancelled(let reason):
        span.setAttribute(key: "freefall.turn.cancel_reason", value: .string(Self.name(reason)))
      }
      if let captured = latency.frameCapturedAt {
        tracer.spanBuilder(spanName: "freefall.capture_to_request").setParent(span).setStartTime(time: captured)
          .startSpan().end(time: latency.requestSentAt)
      }
      chatSpan(latency, parent: span)
    }

    for (envelope, result) in commands {
      let command = tracer.spanBuilder(spanName: "command \(envelope.command.kind)").setParent(span)
        .setStartTime(time: envelope.readyAt)
        .setAttribute(key: "freefall.command.kind", value: envelope.command.kind)
        .setAttribute(key: "freefall.command.id", value: envelope.id.rawValue)
        .startSpan()
      if let captured = envelope.basisCapturedAt {
        command.setAttribute(
          key: "freefall.command.capture_to_ready_ms",
          value: .int(Self.milliseconds(envelope.readyAt.timeIntervalSince(captured))))
      }
      guard let result else {
        command.setAttribute(key: "freefall.command.outcome", value: .string("unreported"))
        command.end(time: end)
        continue
      }
      if let started = result.startedAt {
        command.setAttribute(
          key: "freefall.command.queue_ms", value: .int(Self.milliseconds(started.timeIntervalSince(envelope.readyAt))))
      }
      switch result.outcome {
      case .completed:
        command.setAttribute(key: "freefall.command.outcome", value: .string("completed"))
      case .cancelled:
        command.setAttribute(key: "freefall.command.outcome", value: .string("cancelled"))
      case .failed:
        command.setAttribute(key: "freefall.command.outcome", value: .string("failed"))
        // The reason can quote the command (a key name, say), so it stays in the local recording.
        command.status = .error(description: "command failed")
      }
      command.end(time: result.executedAt)
    }

    if let settle = turn.settle {
      let settleSpan = tracer.spanBuilder(spanName: "freefall.settle").setParent(span)
        .setStartTime(time: settle.start)
        .setAttribute(key: "freefall.settle.zooms", value: settle.zooms)
        .startSpan()
      if let reason = settle.reason { settleSpan.setAttribute(key: "freefall.settle.reason", value: .string(reason.rawValue)) }
      if let changes = settle.changes {
        settleSpan.setAttribute(key: "freefall.settle.screen_changes", value: .int(changes))
      }
      settleSpan.end(time: settle.end ?? end)
    }
    span.end(time: end)
  }

  private func chatSpan(_ latency: TurnLatency, parent: any Span) {
    let model = info.model ?? info.backend
    let chat = tracer.spanBuilder(spanName: "chat \(model)").setParent(parent).setSpanKind(spanKind: .client)
      .setStartTime(time: latency.requestSentAt)
      .setAttribute(key: "gen_ai.operation.name", value: "chat")
      .setAttribute(key: "gen_ai.request.model", value: model)
      .startSpan()
    if let host = info.host { chat.setAttribute(key: "server.address", value: .string(host)) }
    if let first = latency.firstChunkAt {
      chat.addEvent(name: "first_token", timestamp: first)
      chat.setAttribute(
        key: "freefall.time_to_first_token_ms",
        value: .int(Self.milliseconds(first.timeIntervalSince(latency.requestSentAt))))
    }
    if let usage = latency.usage {
      if let tokens = usage.inputTokens { chat.setAttribute(key: "gen_ai.usage.input_tokens", value: .int(tokens)) }
      if let tokens = usage.outputTokens { chat.setAttribute(key: "gen_ai.usage.output_tokens", value: .int(tokens)) }
      if let tokens = usage.cachedInputTokens {
        chat.setAttribute(key: "gen_ai.usage.cache_read.input_tokens", value: .int(tokens))
      }
    }
    if case .failed = latency.outcome { chat.status = .error(description: "model call failed") }
    chat.end(time: latency.finishedAt)
  }

  private func voiceSpan(_ latency: VoiceLatency) {
    let end = latency.resultAcknowledgedAt ?? latency.resultSentAt ?? latency.handedOffAt ?? latency.delegatedAt
    let span = tracer.spanBuilder(spanName: "freefall.voice.delegation").setParent(session)
      .setStartTime(time: latency.delegatedAt)
      .setAttribute(key: "freefall.voice.outcome", value: latency.outcome?.rawValue ?? "unfinished")
      .startSpan()
    if let ms = latency.speechEndToDelegationMilliseconds {
      span.setAttribute(key: "freefall.voice.speech_end_to_delegation_ms", value: .int(ms))
    }
    if let first = latency.firstCommandAt { span.addEvent(name: "first_command", timestamp: first) }
    if let sent = latency.resultSentAt { span.addEvent(name: "result_sent", timestamp: sent) }
    span.end(time: end)
  }

  private static func milliseconds(_ seconds: TimeInterval) -> Int {
    Int((seconds * 1000).rounded())
  }

  private static func httpStatus(in message: String) -> Int? {
    message.firstMatch(of: /HTTP (\d{3})/).flatMap { Int($0.1) }
  }

  private static func name(_ status: EngineStatus) -> String {
    switch status {
    case .idle: "idle"
    case .waitingForScreen, .thinking, .acting, .settling: "interrupted"
    case .paused: "paused"
    case .finished: "finished"
    case .stopped: "stopped"
    case .failed: "failed"
    }
  }

  private static func name(_ outcome: TurnOutcome) -> String {
    switch outcome {
    case .finished: "finished"
    case .failed: "failed"
    case .cancelled: "cancelled"
    }
  }

  private static func name(_ reason: TurnCancellation) -> String {
    switch reason {
    case .userIntervened: "user_intervened"
    case .newMessage: "new_message"
    case .stopped: "stopped"
    case .shutdown: "shutdown"
    }
  }
}
