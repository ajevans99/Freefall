import Backends
import Dependencies
import DependenciesTestSupport
import Engine
import Foundation
import FreefallUI
import Synchronization
import Testing
import Voice

@MainActor
final class CaptionTimes {
  private var times: [Int: Date] = [:]
  subscript(id: Int) -> Date? {
    get { times[id] }
    set { times[id] = newValue }
  }
}

final class OpenedTransports: Sendable {
  private let storage = Mutex<[WebSocketLiveTransport]>([])
  var first: WebSocketLiveTransport? { storage.withLock { $0.first } }
  func add(_ transport: WebSocketLiveTransport) { storage.withLock { $0.append(transport) } }
}

/// The whole voice path against OpenAI's real GPT-Live: synthetic speech goes in over a WebSocket,
/// GPT-Live delegates, Freefall's engine runs the request (scripted model, synthetic screen) and
/// GPT-Live speaks about the result. Billable (about $0.03), so it is skipped unless
/// `FREEFALL_LIVE_VOICE=1` and `FREEFALL_LIVE_API_KEY` are set:
///
///     FREEFALL_LIVE_VOICE=1 FREEFALL_LIVE_API_KEY="$(security find-generic-password -s <item> -w)" \
///       swift test --filter LiveAppVoiceTests
@MainActor
@Suite(
  .serialized,
  .timeLimit(.minutes(2)),
  .enabled(
    if: ProcessInfo.processInfo.environment["FREEFALL_LIVE_VOICE"] == "1"
      && ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] != nil,
    "Set FREEFALL_LIVE_VOICE=1 and FREEFALL_LIVE_API_KEY to talk to GPT-Live"),
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.date = DateGenerator { Date() }
    $0.uuid = .incrementing
  }
)
struct LiveAppVoiceTests {
  static let sampleRate = 24_000
  static let request = "Please open the Calculator app."

  @Test func aSpokenRequestIsCarriedOutAndTalkedAbout() async throws {
    let apiKey = ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] ?? ""
    let speech = try Self.synthesize(Self.request)
    let transports = OpenedTransports()
    let logs = LogRecorder()
    let model = withDependencies {
      $0.settingsClient = SettingsStore(AppSettings(backend: .demo, voice: VoiceSettings(consent: .audio))).client
      $0.keychain = .inMemory(["openAI": apiKey])
      $0.permissions = PermissionRequests().client(microphone: true)
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [ScriptedTurn("done \"Calculator is open. It shows 0.\"\n")]))
      $0.latencyLog = logs.client
      $0.voiceClient = VoiceClient(
        makeTransport: { key, _ in
          let transport = WebSocketLiveTransport(apiKey: key)
          transports.add(transport)
          return transport
        },
        check: { _ in 0 })
    } operation: {
      AppModel()
    }
    await model.settings.task()

    let pressedTalk = Date()
    let talk = Task { await model.talkButtonTapped() }
    // Whatever happens, end the conversation: an open one keeps being billed.
    do {
      try await converse(
        model: model, talk: talk, pressedTalk: pressedTalk, transports: transports, speech: speech, logs: logs)
    } catch {
      await model.endVoiceButtonTapped()
      await talk.value
      throw error
    }
  }

  private func converse(
    model: AppModel, talk: Task<Void, Never>, pressedTalk: Date, transports: OpenedTransports,
    speech: Data, logs: LogRecorder
  ) async throws {
    try await wait("voice to be on", seconds: 20) { model.voice == .on(muted: false) || model.startError != nil }
    try #require(model.startError == nil, "\(model.startError ?? "")")
    let connected = Date()
    let transport = try #require(transports.first)
    // When each caption first appeared, to put the conversation on one timeline.
    let firstSeen = CaptionTimes()
    let watcher = Task { @MainActor in
      while !Task.isCancelled {
        for entry in model.log where firstSeen[entry.id] == nil { firstSeen[entry.id] = Date() }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
    defer { watcher.cancel() }

    // A microphone never stops: speech in real time, then silence until the test is done.
    let chunk = Self.sampleRate / 10 * 2
    let silence = Data(count: chunk)
    try await Self.stream([silence, silence, silence], to: transport)
    try await Self.stream(stride(from: 0, to: speech.count, by: chunk).map {
      speech.subdata(in: $0..<min($0 + chunk, speech.count))
    }, to: transport)
    let speechEnded = Date()
    let quiet = Task {
      while !Task.isCancelled {
        try? await transport.send(.inputAudioAppend(silence), eventID: nil)
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    defer { quiet.cancel() }

    try await wait("Freefall to start the task", seconds: 30) {
      model.status != .idle || !model.isVoiceOn
    }
    let taskStarted = Date()
    try await wait("the task to finish", seconds: 30) {
      if case .finished = model.status { return true }
      return !model.isVoiceOn
    }
    let finished = Date()
    // GPT-Live may still be voicing its acknowledgment; wait for the reply that mentions the result.
    try await wait("GPT-Live to talk about the result", seconds: 20) {
      model.log.contains { $0.kind == .spoken && $0.text.localizedCaseInsensitiveContains("open") && firstSeen[$0.id].map { $0 > finished } == true }
        || !model.isVoiceOn
    }
    let replyStarted = Date()
    // Let the reply finish: stop once the captions have not changed for two seconds.
    var last = model.log.map(\.text)
    var stableSince = Date()
    while Date().timeIntervalSince(stableSince) < 2, Date().timeIntervalSince(replyStarted) < 15 {
      try await Task.sleep(for: .milliseconds(200))
      let now = model.log.map(\.text)
      if now != last {
        last = now
        stableSince = Date()
      }
    }

    quiet.cancel()
    await model.endVoiceButtonTapped()
    await talk.value

    func seconds(_ from: Date, _ to: Date) -> String { String(format: "%.2f s", to.timeIntervalSince(from)) }
    print("live app voice: connected after \(seconds(pressedTalk, connected))")
    print("live app voice: speech sent \(seconds(connected, speechEnded)) after connecting")
    print("live app voice: end of speech → task started \(seconds(speechEnded, taskStarted))")
    print("live app voice: task started → finished \(seconds(taskStarted, finished))")
    print("live app voice: finished → a new spoken caption about it \(seconds(finished, replyStarted))")
    for entry in model.log where entry.kind != .timing {
      let at = firstSeen[entry.id].map { "+" + seconds(connected, $0) } ?? "?"
      print("live app voice log \(at) [\(entry.kind)]: \(entry.text)")
    }
    for line in logs.writes.first?.contents.split(separator: "\n") ?? []
    where line.contains(#""type":"delegation""#) || line.contains(#""type":"voice_session""#) {
      print("live app voice latency: \(line)")
    }

    #expect(model.log.contains { $0.kind == .heard && $0.text.localizedCaseInsensitiveContains("calculator") })
    #expect(model.status == .finished(message: "Calculator is open. It shows 0."))
    #expect(model.log.contains { $0.kind == .spoken && firstSeen[$0.id].map { $0 > finished } == true })
    #expect(model.voice == .off)
  }

  private func wait(_ what: String, seconds: Double, until condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
      guard Date() < deadline else {
        Issue.record("Timed out waiting for \(what)")
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private static func stream(_ chunks: [Data], to transport: WebSocketLiveTransport) async throws {
    let clock = ContinuousClock()
    var next = clock.now
    for chunk in chunks {
      try await transport.send(.inputAudioAppend(chunk), eventID: nil)
      next += .milliseconds(100)
      try await clock.sleep(until: next)
    }
  }

  /// Mono PCM16 at 24 kHz, spoken by macOS's `say`.
  private static func synthesize(_ text: String) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: "freefall-live-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let say = Process()
    say.executableURL = URL(filePath: "/usr/bin/say")
    say.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@\(sampleRate)", text]
    try say.run()
    say.waitUntilExit()
    let wave = try Data(contentsOf: url)
    // Walk the RIFF chunks to the samples.
    var offset = 12
    while offset + 8 <= wave.count {
      let id = String(decoding: wave[offset..<offset + 4], as: UTF8.self)
      let size = wave[offset + 4..<offset + 8].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
      if id == "data" { return wave.subdata(in: offset + 8..<min(offset + 8 + size, wave.count)) }
      offset += 8 + size + (size & 1)
    }
    throw CocoaError(.fileReadCorruptFile)
  }
}
