import AppKit
import Backends
import Client
import CommandLanguage
import CoreGraphics
import Dependencies
import Diagnostics
import Engine
import Foundation
import Observation
import Telemetry
import Voice

@MainActor
@Observable
public final class AppModel {
  public struct CloudConsent: Hashable, Identifiable, Sendable {
    /// What to carry on with once the user agrees.
    public enum Resume: Hashable, Sendable {
      case run
      case talk
    }

    public var host: String
    public var providerName: String
    public var resume: Resume
    public var id: String { host }

    public init(host: String, providerName: String, resume: Resume = .run) {
      self.host = host
      self.providerName = providerName
      self.resume = resume
    }
  }

  /// Asked before the first voice conversation: what goes to OpenAI while voice is on.
  public struct VoiceConsent: Hashable, Identifiable, Sendable {
    public var sharesScreen: Bool
    public var idleMinutes: Int
    public var id: Bool { sharesScreen }

    public init(sharesScreen: Bool, idleMinutes: Int) {
      self.sharesScreen = sharesScreen
      self.idleMinutes = idleMinutes
    }
  }

  public enum VoiceState: Hashable, Sendable {
    case off
    case connecting
    case on(muted: Bool)
  }

  public var prompt = ""
  public var dryRun = false
  public let settings = SettingsModel()
  public var pendingConsent: CloudConsent?
  public var pendingVoiceConsent: VoiceConsent?
  public private(set) var voice = VoiceState.off
  /// GPT-Live seconds billed so far in the current (or last) conversation.
  public private(set) var voiceSeconds: Int?
  /// The conversation that is on streams the screen to GPT-Live.
  public private(set) var voiceSharesScreen = false
  /// The user asked to talk, so the microphone joins the permission checklist.
  public private(set) var wantsVoice = false
  public private(set) var permissions: Permissions
  public private(set) var status = EngineStatus.idle
  public private(set) var log: [LogEntry] = []
  public private(set) var preview: CGImage?
  public private(set) var activeBackend: BackendDescriptor?
  public private(set) var isSessionActive = false
  public private(set) var stopShortcut: String?
  /// The shortcut that shows the command bar, or `nil` if another app has it.
  public internal(set) var commandBarShortcut: String?
  public private(set) var startError: String?
  public private(set) var latency = LatencyRecorder()
  public private(set) var latencyLogURL: URL?
  public let overlay = OverlayController()
  /// The command bar's feed for the current session, in words. The full log stays in `log`.
  public private(set) var activity: [ActivityItem] = []
  /// The feed folds its steps away a few seconds after a task stops, and opens again when the
  /// pointer is over the command bar or something new happens.
  public private(set) var isFeedCollapsed = false
  /// The user is moving the mouse during a task, so Freefall holds its actions and the command bar
  /// can take clicks.
  public private(set) var isPointerBusy = false
  /// Freefall is holding its next action until the user stops moving the mouse.
  public private(set) var isWaitingForPointer = false
  /// The confirm countdown that is showing, if any.
  public private(set) var pendingConfirm: PendingConfirm?
  /// Whether the floating command bar is on screen.
  public var isCommandBarShown = false
  public let setup: SetupModel
  public let recordings = RecordingsModel()

  @ObservationIgnored @Dependency(\.permissions) private var permissionsClient
  @ObservationIgnored @Dependency(\.runtimeFactory) private var runtimeFactory
  @ObservationIgnored @Dependency(\.stopHotkey) private var stopHotkey
  @ObservationIgnored @Dependency(\.latencyLog) private var latencyLog
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.date.now) private var now
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.voiceClient) private var voiceClient
  @ObservationIgnored @Dependency(\.permissionGuide) private var permissionGuide
  @ObservationIgnored @Dependency(\.recordingStore) private var recordingStore
  @ObservationIgnored @Dependency(\.telemetry) private var telemetry

  @ObservationIgnored private var runtime: ClientRuntime?
  @ObservationIgnored private var isCommandBarHovered = false
  @ObservationIgnored private var feedCollapseTask: Task<Void, Never>?
  static let feedCollapseDelay: Duration = .seconds(5)
  @ObservationIgnored private var lingerTask: Task<Void, Never>?
  @ObservationIgnored private var nextLogID = 1
  @ObservationIgnored private var lastPreviewAt = Date.distantPast
  @ObservationIgnored private var consentedOnce: Set<String> = []
  @ObservationIgnored private var voiceConsentedOnce = false
  @ObservationIgnored private var conversation: VoiceConversation?
  @ObservationIgnored private var voiceInbox: AsyncStream<VoiceTaskEvent>.Continuation?
  @ObservationIgnored private var voiceLoop: Task<Void, Never>?
  @ObservationIgnored private var voiceStartedAt: Date?
  /// Transcript phrase → the log entry showing it, so a growing phrase updates in place.
  @ObservationIgnored private var captions: [Int: Int] = [:]
  /// Transcript phrase → the feed item showing it.
  @ObservationIgnored private var captionItems: [Int: Int] = [:]
  @ObservationIgnored private var nextActivityID = 1
  /// The session recorder and tracer, while a runtime is up.
  @ObservationIgnored private var observers: [any SessionObserver] = []

  public init() {
    @Dependency(\.permissions) var client
    let current = client.current()
    permissions = current
    setup = SetupModel(permissions: current)
  }

  public var requiredPermissions: [PermissionKind] {
    taskPermissions + (wantsVoice ? [.microphone] : [])
  }

  public var missingPermissions: [PermissionKind] {
    requiredPermissions.filter { !isGranted($0) }
  }

  public var canRun: Bool {
    taskPermissions.allSatisfy(isGranted) && !trimmedPrompt.isEmpty
  }

  public var isVoiceOn: Bool { voice != .off }

  private var taskPermissions: [PermissionKind] {
    dryRun ? [.screenRecording] : PermissionKind.forTasks
  }

  public var isTaskRunning: Bool {
    switch status {
    case .waitingForScreen, .thinking, .acting, .settling: return true
    case .idle, .paused, .finished, .stopped, .failed: return false
    }
  }

  public var sendsScreenshotsOffDevice: Bool {
    activeBackend?.isRemote ?? settings.sendsScreenshotsOffDevice
  }

  public var backendName: String {
    activeBackend?.name
      ?? (settings.backend == .demo ? settings.backend.title : settings.providerTitle)
  }

  public var latencySummary: LatencySummary {
    latency.summary
  }

  public var statusText: String {
    if isTaskRunning && isWaitingForPointer { return "Waiting while you use the mouse…" }
    switch status {
    case .idle: return "Ready"
    case .waitingForScreen: return "Waiting for the screen…"
    case .thinking: return "Thinking…"
    case .acting: return "Acting…"
    case .settling: return "Watching the screen…"
    case .paused(let scope):
      switch scope {
      case .pointer: return "Paused: you used the mouse"
      case .keyboard: return "Paused: you used the keyboard"
      case .all: return "Paused: you used the mouse and keyboard"
      case .voice: return "Paused: you said no"
      }
    case .finished(let message): return message ?? "Done"
    case .stopped: return "Stopped"
    case .failed(let message): return "Failed: \(message)"
    }
  }

  public func task() async {
    await settings.task()
    stopShortcut = stopHotkey.register { [weak self] in
      Task { await self?.stopHotkeyPressed() }
    }
    refreshPermissions()
    // Coming back from System Settings activates Freefall; views that show permissions also watch them.
    for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
      .map({ _ in () })
    {
      refreshPermissions()
    }
  }

  public func refreshPermissions() {
    let new = permissionsClient.current()
    if new != permissions {
      uiLog.info(
        "permissions: screen \(new.screenRecording, privacy: .public), accessibility \(new.accessibility, privacy: .public), input \(new.inputMonitoring, privacy: .public), microphone \(new.microphone, privacy: .public)"
      )
    }
    permissions = new
    setup.permissionsChanged(permissions)
  }

  /// Re-checks permissions every second for as long as the calling view is on screen. Each check
  /// asks macOS's privacy database, so nothing polls while no view shows permissions.
  public func watchPermissions() async {
    while !Task.isCancelled {
      refreshPermissions()
      do { try await clock.sleep(for: .seconds(1)) } catch { return }
    }
  }

  /// Asks macOS for a permission, then shows where to turn it on: its System Settings pane, with
  /// Freefall's icon beside it to drag into the list. The first time, the microphone only needs
  /// macOS's own prompt.
  public func grantButtonTapped(_ kind: PermissionKind) {
    let prompts = kind == .microphone && permissions.canPromptForMicrophone
    permissionsClient.request(kind)
    refreshPermissions()
    guard !prompts, !isGranted(kind) else { return }
    permissionGuide.open(kind)
  }

  public func relaunchButtonTapped() {
    permissionGuide.relaunch()
  }

  // MARK: - Setup

  /// First-run setup hasn't been finished, or a permission every task needs is missing.
  public var needsSetup: Bool {
    !settings.setupCompleted || !PermissionKind.forTasks.allSatisfy(isGranted)
  }

  public func setupWindowAppeared() {
    refreshPermissions()
    setup.start(firstRun: !settings.setupCompleted)
  }

  public func setupFinishedButtonTapped() {
    settings.setupCompleted = true
    settings.persist()
    isCommandBarShown = true
  }

  public func runButtonTapped() async {
    let text = trimmedPrompt
    guard !text.isEmpty else { return }
    if let runtime {
      send(text, to: runtime)
      return
    }
    guard let runtime = await startRuntime(then: .run) else { return }
    send(text, to: runtime)
    await consume(runtime)
  }

  /// Checks permissions and screenshot consent, then starts a runtime. `nil` if something is in the
  /// way: an error (in `startError`) or a consent dialog that is now showing.
  private func startRuntime(then resume: CloudConsent.Resume) async -> ClientRuntime? {
    refreshPermissions()
    let missing = taskPermissions.filter { !isGranted($0) }
    guard missing.isEmpty else {
      startError = "Grant \(missing.map(\.title).joined(separator: ", ")) first."
      return nil
    }

    var provider: OpenAICompatibleConfiguration?
    if settings.backend == .openAICompatible {
      settings.persist()
      guard let configuration = settings.configuration else {
        startError = settings.validationMessage
        return nil
      }
      if configuration.isRemote {
        guard let host = configuration.host else {
          startError = "The server address has no host name."
          return nil
        }
        if !settings.hasConsent(for: host), !consentedOnce.contains(host) {
          pendingConsent = CloudConsent(host: host, providerName: configuration.name, resume: resume)
          return nil
        }
      }
      provider = configuration
    }

    startError = nil
    let recorder = startObservers(provider: provider, voice: resume == .talk)
    let runtime: ClientRuntime
    do {
      runtime = try runtimeFactory.make(
        RuntimeSetup(
          backend: settings.backend, provider: provider, dryRun: dryRun, overlay: overlay, recorder: recorder))
      try await runtime.start()
    } catch {
      startError = error.localizedDescription
      await finishObservers()
      if let recorder { try? FileManager.default.removeItem(at: recorder.folder) }
      recordings.sessionEnded()
      return nil
    }
    self.runtime = runtime
    isSessionActive = true
    status = .idle
    activity = []
    captionItems = [:]
    isPointerBusy = false
    isWaitingForPointer = false
    expandFeed()
    pendingConfirm = nil
    latency.removeAll()
    latencyLogURL = nil
    return runtime
  }

  public func consentButtonTapped(_ consent: CloudConsent, remember: Bool) async {
    pendingConsent = nil
    if remember {
      settings.recordConsent(for: consent.host)
    } else {
      consentedOnce.insert(consent.host)
    }
    switch consent.resume {
    case .run: await runButtonTapped()
    case .talk: await talkButtonTapped()
    }
    consentedOnce.remove(consent.host)
  }

  public func consentDeclined() {
    if pendingConsent?.resume == .talk { voiceDropped() }
    pendingConsent = nil
  }

  // MARK: - Voice

  /// Starts a voice conversation with GPT-Live and returns when it ends. Freefall's runtime does the
  /// work: the one already running, or a new one kept alive for as long as voice is on.
  public func talkButtonTapped() async {
    guard voice == .off else { return }
    wantsVoice = true
    startError = nil
    settings.persist()
    guard let apiKey = settings.trimmedVoiceAPIKey else {
      startError = "Add your OpenAI API key in Settings to talk to Freefall."
      return
    }
    if !permissions.microphone {
      permissionsClient.request(.microphone)
      refreshPermissions()
    }
    guard missingPermissions.isEmpty else {
      startError = "Grant \(missingPermissions.map(\.title).joined(separator: ", ")) first."
      return
    }
    if !settings.voice.hasConsent, !voiceConsentedOnce {
      pendingVoiceConsent = VoiceConsent(
        sharesScreen: settings.voice.sharesScreen, idleMinutes: settings.voice.idleMinutes)
      return
    }

    let runtime: ClientRuntime
    var runtimeTask: Task<Void, Never>?
    if let existing = self.runtime {
      runtime = existing
    } else {
      guard let started = await startRuntime(then: .talk) else { return }
      runtime = started
      runtimeTask = Task { await self.consume(started) }
    }

    voice = .connecting
    voiceSeconds = nil
    let sharesScreen = settings.voice.sharesScreen
    let session = LiveSession(
      transport: voiceClient.makeTransport(apiKey, sharesScreen),
      configuration: LiveSessionConfiguration(
        instructions: VoiceInstructions.text(sharesScreen: sharesScreen), voice: settings.voice.voice,
        speechEagerness: settings.voice.speechEagerness),
      clock: clock)
    let date = self.date
    let conversation = VoiceConversation(
      session: session, control: voiceControl(for: runtime),
      configuration: VoiceConfiguration(
        idleTimeout: .seconds(60 * settings.voice.idleMinutes), sharesScreen: sharesScreen),
      clock: clock, now: { date.now })
    let (inbox, inboxContinuation) = AsyncStream<VoiceTaskEvent>.makeStream()
    self.conversation = conversation
    voiceInbox = inboxContinuation
    voiceSharesScreen = sharesScreen
    // One task feeds the conversation so it sees the runtime's events in order.
    let forwarder = Task {
      for await event in inbox { await conversation.handle(event) }
    }

    do {
      try await conversation.start()
    } catch {
      forwarder.cancel()
      voiceDropped()
      startError = error.localizedDescription
      if let runtime = self.runtime, !isTaskRunning { await runtime.shutdown() }
      await runtimeTask?.value
      return
    }

    voice = .on(muted: false)
    voiceStartedAt = now
    append(.status, "Voice is on. Talk to Freefall.")
    addActivity(.note("Voice is on. Talk to Freefall."))
    let loop = Task {
      for await event in conversation.events { handle(event) }
      forwarder.cancel()
      voiceEnded()
    }
    voiceLoop = loop
    await loop.value
    await runtimeTask?.value
  }

  public func voiceConsentButtonTapped(remember: Bool) async {
    pendingVoiceConsent = nil
    if remember {
      settings.recordVoiceConsent()
    } else {
      voiceConsentedOnce = true
    }
    await talkButtonTapped()
  }

  public func voiceConsentDeclined() {
    pendingVoiceConsent = nil
    voiceDropped()
  }

  public func endVoiceButtonTapped() async {
    await conversation?.end()
  }

  public func muteButtonTapped() async {
    guard case .on(let muted) = voice else { return }
    await conversation?.setMuted(!muted)
  }

  private func voiceControl(for runtime: ClientRuntime) -> VoiceTaskControl {
    VoiceTaskControl(
      send: { text in runtime.send(text) },
      proceedConfirm: { await runtime.proceedConfirm() },
      declineConfirm: { await runtime.declineConfirm() },
      stop: { await runtime.stop() })
  }

  private func handle(_ event: VoiceEvent) {
    if let record = Self.record(of: event) { observe(.voice(record: record)) }
    switch event {
    case .listening, .delegated:
      break
    case .phrase(let phrase):
      caption(phrase)
    case .heard(let intent):
      let text =
        switch intent {
        case .stop: "Heard “stop”: stopping"
        case .affirm: "Heard “yes”: going ahead now"
        case .decline: "Heard “no”: cancelled"
        }
      append(.status, text)
      addActivity(.note(text))
    case .muted(let muted):
      voice = .on(muted: muted)
    case .usage(let seconds):
      voiceSeconds = seconds
    case .latency(let record):
      latency.record(record)
    case .problem(let message):
      append(.warning, "GPT-Live: \(message)")
      addActivity(.warning("GPT-Live: \(message)"))
    case .ended(let ending):
      voiceSeconds = ending.summary.usageSeconds ?? voiceSeconds
      latency.record(
        VoiceSessionRecord(
          startedAt: voiceStartedAt ?? now, endedAt: now, usageSeconds: ending.summary.usageSeconds,
          confirmed: ending.summary.confirmed, reason: Self.reason(ending.reason)))
      let text = Self.describe(ending, idleMinutes: settings.voice.idleMinutes)
      append(.status, text)
      addActivity(.note(text))
    }
  }

  private func caption(_ phrase: ConversationLedger.Phrase) {
    let text = phrase.trimmedText
    guard !text.isEmpty else { return }
    let kind: LogEntry.Kind = phrase.speaker == .user ? .heard : .spoken
    if let id = captions[phrase.id], let index = log.firstIndex(where: { $0.id == id }) {
      log[index].text = text
    } else {
      captions[phrase.id] = append(kind, text)
    }
    let item: ActivityItem.Kind = phrase.speaker == .user ? .heard(text) : .spoken(text)
    if let id = captionItems[phrase.id], let index = activity.firstIndex(where: { $0.id == id }) {
      activity[index].kind = item
      activityChanged()
    } else {
      captionItems[phrase.id] = addActivity(item)
    }
  }

  /// Voice is over: let the runtime go unless a task is still running, which then ends as usual.
  private func voiceEnded() {
    voiceDropped()
    if let runtime, !isTaskRunning {
      scheduleShutdown(of: runtime, after: .zero)
    }
  }

  private func voiceDropped() {
    voiceInbox?.finish()
    voiceInbox = nil
    conversation = nil
    voiceLoop = nil
    voiceStartedAt = nil
    captions = [:]
    captionItems = [:]
    voice = .off
    voiceSharesScreen = false
    wantsVoice = false
    voiceConsentedOnce = false
  }

  private static func record(of event: VoiceEvent) -> VoiceRecord? {
    switch event {
    case .listening(let sessionID): .listening(sessionID: sessionID)
    case .phrase(let phrase):
      .phrase(id: phrase.id, speaker: phrase.speaker == .user ? .user : .assistant, text: phrase.trimmedText)
    case .delegated(let request): .delegated(request: request)
    case .heard(let intent): .heard(intent: intent.rawValue)
    case .latency(let latency): .latency(latency)
    case .problem(let message): .problem(message: message)
    case .ended(let ending):
      .ended(
        reason: reason(ending.reason), usageSeconds: ending.summary.usageSeconds, confirmed: ending.summary.confirmed)
    case .muted, .usage: nil
    }
  }

  private static func reason(_ reason: VoiceEnding.Reason) -> String {
    switch reason {
    case .userEnded: return "ended"
    case .idle: return "idle"
    case .closed(let closeReason): return closeReason.rawValue
    }
  }

  private static func describe(_ ending: VoiceEnding, idleMinutes: Int) -> String {
    var text =
      switch ending.reason {
      case .userEnded: "Voice ended"
      case .idle: "Voice ended after \(idleMinutes) quiet minute\(idleMinutes == 1 ? "" : "s")"
      case .closed(.expired): "GPT-Live ended the conversation: it reached its time limit"
      case .closed(.content): "GPT-Live ended the conversation for safety reasons"
      case .closed(.connectionLost): "The connection to GPT-Live was lost"
      case .closed(let reason): "GPT-Live ended the conversation (\(reason.rawValue))"
      }
    if let seconds = ending.summary.usageSeconds {
      text += " · \(seconds) s billed" + (ending.summary.confirmed ? "" : " (not final)")
    }
    return text
  }

  public func showLatencyLogsButtonTapped() {
    latencyLog.reveal()
  }

  public func stopButtonTapped() async {
    await runtime?.stop()
  }

  public func endSessionButtonTapped() async {
    await conversation?.end()
    await runtime?.shutdown()
  }

  public func clearLogButtonTapped() {
    log = []
  }

  public func clearActivityButtonTapped() {
    activity = []
    captionItems = [:]
    expandFeed()
  }

  /// The pointer entered (`true`) or left the command bar.
  public func commandBarHoverChanged(_ hovering: Bool) {
    isCommandBarHovered = hovering
    if hovering { expandFeed() } else { scheduleFeedCollapse() }
  }

  func stopHotkeyPressed() async {
    await stopButtonTapped()
  }

  private var trimmedPrompt: String {
    prompt.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func isGranted(_ kind: PermissionKind) -> Bool {
    permissions.isGranted(kind)
  }

  private func send(_ text: String, to runtime: ClientRuntime) {
    observe(.request(text: text, source: .typed))
    append(.user, text)
    addActivity(.request(text))
    runtime.send(text)
    voiceInbox?.yield(.typed(text))
    prompt = ""
  }

  private func consume(_ runtime: ClientRuntime) async {
    for await event in runtime.events {
      handle(event, runtime: runtime)
    }
    lingerTask?.cancel()
    lingerTask = nil
    self.runtime = nil
    // Voice can't outlive the runtime that does its work. Wait for its last events so they are saved.
    if let conversation {
      await conversation.end()
      await voiceLoop?.value
    }
    saveLatencyLog()
    await finishObservers()
    recordings.sessionEnded()
    isSessionActive = false
    activeBackend = nil
    pendingConfirm = nil
    isPointerBusy = false
    isWaitingForPointer = false
  }

  /// Starts recording and tracing the session the settings ask for, and returns the recorder.
  private func startObservers(provider: OpenAICompatibleConfiguration?, voice: Bool) -> SessionRecorder? {
    let diagnostics = settings.diagnostics
    let info = SessionInfo(
      startedAt: now, backend: backendName, host: provider?.host, isRemote: provider?.isRemote ?? false,
      model: provider?.model, reasoningEffort: provider?.reasoningEffort,
      imageDetail: provider?.imageDetail?.rawValue, dryRun: dryRun, voice: voice,
      appVersion: Bundle.main.shortVersion, keepsScreenshots: diagnostics.keepsScreenshots)
    var recorder: SessionRecorder?
    if diagnostics.recordsSessions {
      do {
        recorder = try SessionRecorder.start(in: recordingStore, info: info)
      } catch {
        uiLog.error("could not start a recording: \(error.localizedDescription, privacy: .public)")
        append(.warning, "Could not record this session: \(error.localizedDescription)")
      }
    }
    observers = recorder.map { [$0] } ?? []
    if diagnostics.tracingEnabled {
      switch diagnostics.tracesURL {
      case .success(let url):
        observers.append(SessionTracer(info: info, pipeline: telemetry.makePipeline(url)))
      case .failure(let problem):
        append(.warning, "Not sending traces: \(problem)")
      }
    }
    recordings.sessionStarted(recorder?.folder)
    return recorder
  }

  private func observe(_ event: SessionEvent) {
    guard !observers.isEmpty else { return }
    let at = now
    for observer in observers { observer.record(event, at: at) }
  }

  private func finishObservers() async {
    let finishing = observers
    observers = []
    for observer in finishing { await observer.finish() }
  }

  private func handle(_ event: ClientRuntime.Event, runtime: ClientRuntime) {
    forwardToVoice(event)
    record(event)
    switch event {
    case .engine(let event):
      handle(event, runtime: runtime)
    case .frame(let frame):
      updatePreview(with: frame)
    case .commandResult(let result):
      if case .failed(let reason) = result.outcome {
        append(.error, "\(result.id) failed: \(reason)")
      }
    case .notice(let text):
      append(.warning, text)
      addActivity(.warning(text))
    case .confirm(let confirm):
      pendingConfirm = confirm.map {
        PendingConfirm(label: $0.label, milliseconds: $0.milliseconds, armedAt: now)
      }
    case .intervention:
      break
    case .pointerBusy(let busy):
      isPointerBusy = busy
    case .waitingForPointer(let waiting):
      isWaitingForPointer = waiting
    }
  }

  private func handle(_ event: EngineEvent, runtime: ClientRuntime) {
    latency.record(event)
    switch event {
    case .command(let envelope):
      append(.command, envelope.command.line)
      if let step = ActivityStep(envelope.command) { addStep(step) }
    case .cancelPending:
      append(.status, "Dropped the queued commands")
    case .captureZoom(let rect):
      append(.command, Command.zoom(rect).line)
      if let step = ActivityStep(.zoom(rect)) { addStep(step) }
    case .status(let new):
      statusChanged(to: new, runtime: runtime)
    case .parseError(let error):
      append(.warning, "Could not run “\(error.line)”: \(error.message)")
    case .backendActive(let descriptor):
      activeBackend = descriptor
    case .turnLatency(let turn):
      let total = turn.finishedAt.timeIntervalSince(turn.requestSentAt)
      let first = turn.firstChunkAt.map { $0.timeIntervalSince(turn.requestSentAt) }
      var text =
        "\(turn.turn): first words \(first.map(Self.milliseconds) ?? "–"), reply \(Self.milliseconds(total))"
      switch turn.outcome {
      case .finished: break
      case .failed: text += " (failed)"
      case .cancelled: text += " (cancelled)"
      }
      if let input = turn.usage?.inputTokens, let cached = turn.usage?.cachedInputTokens {
        text += ", \(cached)/\(input) prompt tokens cached"
      }
      append(.timing, text)
    case .commandLatency, .finished, .trace:
      break
    }
  }

  private func record(_ event: ClientRuntime.Event) {
    switch event {
    case .engine(let event): observe(.engine(event: event))
    case .commandResult(let result): observe(.commandResult(result: result))
    case .notice(let text): observe(.notice(text: text))
    case .intervention(let scope): observe(.intervention(scope: scope))
    case .pointerBusy, .waitingForPointer:
      break
    case .confirm(let confirm):
      observe(confirm.map { .confirmArmed(label: $0.label, milliseconds: $0.milliseconds) } ?? .confirmEnded)
    case .frame:
      // The recorder keeps the screenshots the model was sent, not every frame.
      break
    }
  }

  private func forwardToVoice(_ event: ClientRuntime.Event) {
    guard let voiceInbox else { return }
    switch event {
    case .engine(let event):
      voiceInbox.yield(.engine(event))
    case .confirm(let confirm):
      voiceInbox.yield(confirm.map { .confirmArmed(label: $0.label, milliseconds: $0.milliseconds) } ?? .confirmEnded)
    case .frame(let frame):
      if voiceSharesScreen { voiceInbox.yield(.frame(frame)) }
    case .commandResult, .notice, .intervention, .pointerBusy, .waitingForPointer:
      break
    }
  }

  private func saveLatencyLog() {
    guard !latency.isEmpty else { return }
    let stamp = now.formatted(
      .iso8601.year().month().day().time(includingFractionalSeconds: false)
        .timeSeparator(.omitted).dateSeparator(.omitted))
    do {
      let url = try latencyLog.write(try latency.jsonLines(), "latency-\(stamp).jsonl")
      latencyLogURL = url
      append(.timing, "Latency log saved to \(url.path)")
    } catch {
      append(.warning, "Could not save the latency log: \(error.localizedDescription)")
    }
  }

  private func statusChanged(to new: EngineStatus, runtime: ClientRuntime) {
    status = new
    lingerTask?.cancel()
    lingerTask = nil
    // While voice is on the runtime stays up for the next spoken request.
    let keepsRuntime = voice != .off
    switch new {
    case .finished(let message):
      append(.status, message.map { "Done: \($0)" } ?? "Done")
      addActivity(.result(.done(message)))
      if !keepsRuntime { scheduleShutdown(of: runtime, after: overlay.model.isEmpty ? .zero : .seconds(4)) }
    case .stopped:
      append(.status, "Stopped")
      addActivity(.result(.stopped))
      if !keepsRuntime { scheduleShutdown(of: runtime, after: .zero) }
    case .failed(let message):
      append(.error, message)
      addActivity(.result(.failed(message)))
      if !keepsRuntime { scheduleShutdown(of: runtime, after: .zero) }
    case .paused:
      append(.status, statusText)
      addActivity(.note(statusText))
    case .idle, .waitingForScreen, .thinking, .acting, .settling:
      break
    }
    if isTaskRunning {
      expandFeed()
    } else {
      isPointerBusy = false
      isWaitingForPointer = false
      scheduleFeedCollapse()
    }
  }

  // MARK: - Feed

  private func activityChanged() {
    expandFeed()
    scheduleFeedCollapse()
  }

  private func expandFeed() {
    feedCollapseTask?.cancel()
    feedCollapseTask = nil
    if isFeedCollapsed { isFeedCollapsed = false }
  }

  private func scheduleFeedCollapse() {
    feedCollapseTask?.cancel()
    feedCollapseTask = nil
    guard !isTaskRunning, !isCommandBarHovered, !activity.isEmpty, !isFeedCollapsed else { return }
    let clock = self.clock
    feedCollapseTask = Task { [weak self] in
      do { try await clock.sleep(for: Self.feedCollapseDelay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.feedCollapseTask = nil
      self.isFeedCollapsed = true
    }
  }

  private func scheduleShutdown(of runtime: ClientRuntime, after delay: Duration) {
    let clock = self.clock
    lingerTask = Task {
      if delay > .zero { try? await clock.sleep(for: delay) }
      guard !Task.isCancelled else { return }
      await runtime.shutdown()
    }
  }

  private func updatePreview(with frame: Frame) {
    guard case .screen = frame.kind, now.timeIntervalSince(lastPreviewAt) >= 1.0 / 3 else { return }
    lastPreviewAt = now
    preview = frame.cgImage
  }

  @discardableResult
  private func append(_ kind: LogEntry.Kind, _ text: String) -> Int {
    let id = nextLogID
    log.append(LogEntry(id: id, kind: kind, text: text))
    nextLogID += 1
    if log.count > 400 { log.removeFirst(log.count - 400) }
    return id
  }

  @discardableResult
  private func addActivity(_ kind: ActivityItem.Kind) -> Int {
    let id = nextActivityID
    activity.append(ActivityItem(id: id, kind: kind))
    nextActivityID += 1
    if activity.count > 200 { activity.removeFirst(activity.count - 200) }
    activityChanged()
    return id
  }

  /// The same step again right after itself becomes one line with a count.
  private func addStep(_ step: ActivityStep) {
    if let last = activity.indices.last, case .step(let previous, let count) = activity[last].kind,
      previous == step
    {
      activity[last].kind = .step(step, count: count + 1)
      activityChanged()
    } else {
      addActivity(.step(step, count: 1))
    }
  }

  private static func milliseconds(_ seconds: TimeInterval) -> String {
    "\(Int((seconds * 1000).rounded())) ms"
  }
}
