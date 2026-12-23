import Backends
import Client
import Clocks
import CustomDump
import Dependencies
import DependenciesTestSupport
import Engine
import Foundation
import FreefallUI
import Synchronization
import Testing
import Voice

/// GPT-Live as the test drives it: server events are pushed in, client events are recorded.
final class FakeVoiceTransport: LiveTransport, Sendable {
  private struct State {
    var sent: [LiveClientEvent] = []
    var continuation: AsyncThrowingStream<LiveServerEvent, any Error>.Continuation?
    var muted: [Bool] = []
    var frames = 0
  }

  private let state = Mutex(State())
  private let startReply: [LiveServerEvent]
  let sharesScreen: Bool

  init(startReply: [LiveServerEvent], sharesScreen: Bool) {
    self.startReply = startReply
    self.sharesScreen = sharesScreen
  }

  var muted: [Bool] { state.withLock { $0.muted } }
  var frames: Int { state.withLock { $0.frames } }

  /// What Freefall told GPT-Live, without the bookkeeping.
  var appends: [String] {
    state.withLock { $0.sent }.compactMap {
      switch $0 {
      case .commentaryAppend(let text, _): return "commentary: \(text)"
      case .thinkingAppend(let text, _): return "thinking: \(text)"
      case .instructionsAppend(let text, _): return "instructions: \(text)"
      default: return nil
      }
    }
  }

  func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<
    LiveServerEvent, any Error
  > {
    let (stream, continuation) = AsyncThrowingStream<LiveServerEvent, any Error>.makeStream()
    state.withLock { $0.continuation = continuation }
    for event in startReply { continuation.yield(event) }
    return stream
  }

  func send(_ event: LiveClientEvent, eventID: String?) async throws {
    state.withLock { $0.sent.append(event) }
    if event == .close { push(.closed(reason: .closeRequested, usageSeconds: 7)) }
  }

  func disconnect() async {
    state.withLock { $0.continuation?.finish() }
  }

  func setMicrophoneMuted(_ muted: Bool) async { state.withLock { $0.muted.append(muted) } }
  func shareFrame(_ frame: Frame) async { state.withLock { $0.frames += 1 } }
  var canShareScreen: Bool { get async { sharesScreen } }

  func push(_ event: LiveServerEvent) {
    _ = state.withLock { $0.continuation?.yield(event) }
  }

  func user(_ text: String, _ start: Int, _ end: Int) {
    push(.inputTranscript(LiveTranscriptDelta(text: text, startMilliseconds: start, endMilliseconds: end)))
  }

  func assistant(_ text: String, _ start: Int, _ end: Int) {
    push(.outputTranscript(LiveTranscriptDelta(text: text, startMilliseconds: start, endMilliseconds: end)))
  }
}

/// Every connection the model opened, and what it was opened with.
final class VoiceConnections: Sendable {
  struct Connection {
    var apiKey: String
    var sharesScreen: Bool
    var transport: FakeVoiceTransport
  }

  private let storage = Mutex<[Connection]>([])
  private let startReply: [LiveServerEvent]

  init(startReply: [LiveServerEvent] = [.started(sessionID: "live_fake", expiresAt: nil)]) {
    self.startReply = startReply
  }

  var all: [Connection] { storage.withLock { $0 } }
  var last: FakeVoiceTransport? { all.last?.transport }

  var client: VoiceClient {
    VoiceClient(
      makeTransport: { apiKey, sharesScreen in
        let transport = FakeVoiceTransport(startReply: self.startReply, sharesScreen: sharesScreen)
        self.storage.withLock { $0.append(Connection(apiKey: apiKey, sharesScreen: sharesScreen, transport: transport)) }
        return transport
      },
      check: { _ in 1 })
  }
}

final class PermissionRequests: Sendable {
  private let storage = Mutex<[PermissionKind]>([])
  var all: [PermissionKind] { storage.withLock { $0 } }

  func client(microphone: Bool) -> PermissionsClient {
    PermissionsClient(
      current: {
        Permissions(screenRecording: true, accessibility: true, inputMonitoring: true, microphone: microphone)
      },
      request: { kind in self.storage.withLock { $0.append(kind) } })
  }
}

// Voice tests use a `TestClock`: on an `ImmediateClock` the quiet-minutes timer would end every
// conversation at once.
@MainActor
@Suite(
  .serialized,
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    $0.uuid = .incrementing
  }
)
struct AppModelVoiceTests {
  static let agreed = AppSettings(backend: .demo, voice: VoiceSettings(consent: .audio))

  /// Waits for the session to go idle, then moves the suite's clock past the time it stays open.
  func passIdleTimeout(_ model: AppModel) async throws {
    @Dependency(\.continuousClock) var continuousClock
    let clock = try #require(continuousClock as? TestClock<Duration>)
    await waitUntil(model.isCapturePaused, "the session to go idle")
    try await Task.sleep(for: .milliseconds(20))
    await clock.advance(by: AppModel.idleSessionTimeout)
  }

  func makeModel(
    settings: AppSettings = agreed,
    keys: [String: String] = ["openAI": "sk-voice"],
    microphone: Bool = true,
    requests: PermissionRequests = PermissionRequests(),
    connections: VoiceConnections = VoiceConnections(),
    setups: SetupRecorder = SetupRecorder(),
    logs: LogRecorder = LogRecorder(),
    store: SettingsStore? = nil,
    backend: any ModelBackend = ScriptedBackend(turns: [ScriptedTurn("done \"Said hi\"\n")])
  ) async -> AppModel {
    let store = store ?? SettingsStore(settings)
    let model = withDependencies {
      $0.settingsClient = store.client
      $0.keychain = .inMemory(keys)
      $0.permissions = requests.client(microphone: microphone)
      $0.runtimeFactory = setups.factory(backend: backend)
      $0.latencyLog = logs.client
      $0.voiceClient = connections.client
    } operation: {
      AppModel()
    }
    await model.settings.task()
    return model
  }

  @Test func talkingHandsWhatWasSaidToFreefallAndTellsGPTLiveHowItWent() async throws {
    let connections = VoiceConnections()
    let setups = SetupRecorder()
    let logs = LogRecorder()
    let model = await makeModel(connections: connections, setups: setups, logs: logs)

    let talk = Task { await model.talkButtonTapped() }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")
    let transport = try #require(connections.last)
    #expect(connections.all.map(\.apiKey) == ["sk-voice"])
    #expect(connections.all.map(\.sharesScreen) == [false])
    #expect(model.isSessionActive)
    #expect(setups.setups.count == 1)
    #expect(!model.voiceSharesScreen)

    transport.user("Say", 0, 300)
    transport.user(" hi", 300, 600)
    await waitUntil(model.log.contains { $0.kind == .heard && $0.text == "Say hi" }, "the caption")
    #expect(model.log.filter { $0.kind == .heard }.count == 1, "one phrase is one line, updated as it grows")

    transport.push(.delegationCreated(id: "del_1", offsetMilliseconds: 700))
    await waitUntil(model.status == .finished(message: "Said hi"), "the task to finish")
    await waitUntil(
      transport.appends.contains { $0.hasPrefix("commentary: ") && $0.contains("Said hi") },
      "GPT-Live to hear how it went")
    #expect(model.isSessionActive, "the runtime stays up for the next spoken request")

    transport.assistant("Done, I said hi.", 900, 1_800)
    await waitUntil(model.log.contains { $0.kind == .spoken && $0.text == "Done, I said hi." }, "the reply")

    await model.endVoiceButtonTapped()
    await talk.value
    #expect(model.voice == .off)
    #expect(model.isSessionActive, "the session stays open for a typed follow-up")
    try await passIdleTimeout(model)
    await waitUntil(!model.isSessionActive, "the idle session to end")
    #expect(model.log.contains { $0.kind == .status && $0.text == "Voice ended · 7 s billed" })
    #expect(model.voiceSeconds == 7)
    let write = try #require(logs.writes.first)
    #expect(write.contents.contains(#""type":"voice_session""#))
    #expect(write.contents.contains(#""type":"delegation""#))
  }

  @Test func theFirstConversationAsksWhatMayGoToOpenAIAndCanRememberTheAnswer() async throws {
    let store = SettingsStore(AppSettings(backend: .demo))
    let connections = VoiceConnections()
    let model = await makeModel(connections: connections, store: store)

    await model.talkButtonTapped()
    expectNoDifference(model.pendingVoiceConsent, AppModel.VoiceConsent(sharesScreen: false, idleMinutes: 2))
    #expect(connections.all.isEmpty)
    #expect(!model.isSessionActive)

    let talk = Task { await model.voiceConsentButtonTapped(remember: true) }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")
    #expect(store.current.voice.consent == .audio)

    await model.endVoiceButtonTapped()
    await talk.value

    let again = Task { await model.talkButtonTapped() }
    await waitUntil(model.voice == .on(muted: false), "voice to be on again, without asking")
    #expect(model.pendingVoiceConsent == nil)
    await model.endVoiceButtonTapped()
    await again.value
  }

  @Test func decliningVoiceStartsNothing() async {
    let connections = VoiceConnections()
    let setups = SetupRecorder()
    let model = await makeModel(
      settings: AppSettings(backend: .demo), connections: connections, setups: setups)

    await model.talkButtonTapped()
    #expect(model.pendingVoiceConsent != nil)
    #expect(model.missingPermissions.isEmpty)
    model.voiceConsentDeclined()
    #expect(model.pendingVoiceConsent == nil)
    #expect(model.voice == .off)
    #expect(connections.all.isEmpty)
    #expect(setups.setups.isEmpty)
  }

  @Test func aCloudProviderAsksAboutScreenshotsAfterVoiceThenTalks() async throws {
    let connections = VoiceConnections()
    let model = await makeModel(
      settings: AppSettings(backend: .openAICompatible, preset: .openAI),
      keys: ["openAI": "sk-shared"], connections: connections)

    await model.talkButtonTapped()
    #expect(model.pendingVoiceConsent != nil)
    await model.voiceConsentButtonTapped(remember: false)
    let consent = try #require(model.pendingConsent)
    #expect(consent.host == "api.openai.com")
    #expect(consent.resume == .talk)
    #expect(connections.all.isEmpty)

    let talk = Task { await model.consentButtonTapped(consent, remember: false) }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")
    #expect(model.pendingVoiceConsent == nil, "agreed once for this conversation")
    #expect(connections.all.map(\.apiKey) == ["sk-shared"])

    await model.endVoiceButtonTapped()
    await talk.value
  }

  @Test func decliningScreenshotsAfterVoiceDropsVoiceToo() async throws {
    let model = await makeModel(
      settings: AppSettings(backend: .openAICompatible, preset: .openAI, voice: VoiceSettings(consent: .audio)),
      keys: ["openAI": "sk-shared"])
    await model.talkButtonTapped()
    #expect(model.pendingConsent?.resume == .talk)
    #expect(model.missingPermissions.isEmpty)
    model.consentDeclined()
    #expect(model.pendingConsent == nil)
    #expect(model.voice == .off)
    #expect(!model.isSessionActive)
  }

  @Test func voiceNeedsAnOpenAIKey() async {
    let connections = VoiceConnections()
    let model = await makeModel(keys: [:], connections: connections)
    await model.talkButtonTapped()
    #expect(model.startError?.contains("OpenAI API key") == true)
    #expect(connections.all.isEmpty)
    #expect(!model.isSessionActive)
  }

  @Test func voiceAsksForTheMicrophoneAndWaitsForIt() async {
    let requests = PermissionRequests()
    let connections = VoiceConnections()
    let model = await makeModel(microphone: false, requests: requests, connections: connections)
    #expect(model.missingPermissions.isEmpty, "no one asked to talk yet")

    await model.talkButtonTapped()
    #expect(requests.all == [.microphone])
    #expect(model.startError?.contains("Microphone") == true)
    expectNoDifference(model.missingPermissions, [.microphone])
    #expect(connections.all.isEmpty)
    #expect(!model.isSessionActive)

    model.prompt = "a typed task still runs"
    #expect(model.canRun)
  }

  @Test func whenGPTLiveRefusesTheErrorShowsAndNothingIsLeftRunning() async {
    let connections = VoiceConnections(startReply: [
      .error(LiveErrorInfo(type: "invalid_request_error", message: "Your key can't use gpt-live-1.2."))
    ])
    let model = await makeModel(connections: connections)
    await model.talkButtonTapped()
    #expect(model.startError?.contains("gpt-live-1.2") == true)
    #expect(model.voice == .off)
    #expect(!model.isSessionActive)
  }

  @Test func aTypedPromptWhileTalkingRunsAndGPTLiveIsToldAboutIt() async throws {
    let connections = VoiceConnections()
    let model = await makeModel(connections: connections)
    let talk = Task { await model.talkButtonTapped() }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")
    let transport = try #require(connections.last)

    model.prompt = "open Notes"
    await model.runButtonTapped()
    await waitUntil(
      transport.appends.contains { $0.contains(#"typed this request to Freefall: "open Notes""#) },
      "GPT-Live to hear about the typed request")
    await waitUntil(model.status == .finished(message: "Said hi"), "the typed task to finish")
    #expect(model.voice == .on(muted: false))

    await model.muteButtonTapped()
    await waitUntil(model.voice == .on(muted: true), "muted")
    #expect(transport.muted == [true])

    await model.endSessionButtonTapped()
    await talk.value
    #expect(model.voice == .off)
    await waitUntil(!model.isSessionActive, "the session to end")
  }

  @Test func voiceEndsAfterTheQuietMinutesAndTheSessionAfterItsOwn() async throws {
    // The suite's clock: values set for the test win over the ones a model was made with.
    @Dependency(\.continuousClock) var continuousClock
    let clock = try #require(continuousClock as? TestClock<Duration>)
    let settings = AppSettings(backend: .demo, voice: VoiceSettings(idleMinutes: 1, consent: .audio))
    let model = await makeModel(settings: settings)
    let talk = Task { await model.talkButtonTapped() }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")

    // The quiet timer counts one-second ticks; keep time moving until it gives up, letting each
    // tick land before the next.
    var seconds = 0
    while model.isVoiceOn, seconds < 300 {
      await clock.advance(by: .seconds(1))
      seconds += 1
      try await Task.sleep(for: .milliseconds(2))
    }
    guard !model.isVoiceOn else {
      Issue.record("Voice was still on after \(seconds) quiet seconds")
      await model.endVoiceButtonTapped()
      await talk.value
      return
    }
    await talk.value
    #expect(seconds >= 60)
    #expect(model.log.contains { $0.text.hasPrefix("Voice ended after 1 quiet minute") })
    try await passIdleTimeout(model)
    await waitUntil(!model.isSessionActive, "the idle session to end")
  }

  @Test func sharingTheScreenAsksAgainAndStreamsTheScreen() async throws {
    let connections = VoiceConnections()
    let store = SettingsStore(
      AppSettings(backend: .demo, voice: VoiceSettings(sharesScreen: true, consent: .audio)))
    let model = await makeModel(connections: connections, store: store)

    await model.talkButtonTapped()
    expectNoDifference(model.pendingVoiceConsent, AppModel.VoiceConsent(sharesScreen: true, idleMinutes: 2))
    let talk = Task { await model.voiceConsentButtonTapped(remember: true) }
    await waitUntil(model.voice == .on(muted: false), "voice to be on")
    #expect(store.current.voice.consent == .audioAndScreen)
    #expect(connections.all.map(\.sharesScreen) == [true])
    #expect(model.voiceSharesScreen)

    let transport = try #require(connections.last)
    model.prompt = "look"
    await model.runButtonTapped()
    await waitUntil(transport.frames > 0, "a screen frame to reach GPT-Live")

    await model.endVoiceButtonTapped()
    await talk.value
  }
}
