import Backends
import Client
import CommandLanguage
import CoreGraphics
import Dependencies
import Engine
import Foundation
import Observation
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
  /// The confirm countdown that is showing, if any.
  public private(set) var pendingConfirm: PendingConfirm?
  /// Whether the floating command bar is on screen.
  public var isCommandBarShown = false
  public let setup: SetupModel

  @ObservationIgnored @Dependency(\.permissions) private var permissionsClient
  @ObservationIgnored @Dependency(\.runtimeFactory) private var runtimeFactory
  @ObservationIgnored @Dependency(\.stopHotkey) private var stopHotkey
  @ObservationIgnored @Dependency(\.latencyLog) private var latencyLog
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.date.now) private var now
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.voiceClient) private var voiceClient
  @ObservationIgnored @Dependency(\.permissionGuide) private var permissionGuide

  @ObservationIgnored private var runtime: ClientRuntime?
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
    while !Task.isCancelled {
      refreshPermissions()
      try? await clock.sleep(for: .seconds(1))
    }
  }

  public func refreshPermissions() {
    permissions = permissionsClient.current()
    setup.permissionsChanged(permissions)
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
    let runtime: ClientRuntime
    do {
      runtime = try runtimeFactory.make(
        RuntimeSetup(
          backend: settings.backend, provider: provider, dryRun: dryRun, overlay: overlay))
      try await runtime.start()
    } catch {
      startError = error.localizedDescription
      return nil
    }
    self.runtime = runtime
    isSessionActive = true
    status = .idle
    activity = []
    captionItems = [:]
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
    isSessionActive = false
    activeBackend = nil
    pendingConfirm = nil
  }

  private func handle(_ event: ClientRuntime.Event, runtime: ClientRuntime) {
    forwardToVoice(event)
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
      if let input = turn.usage?.inputTokens, let cached = turn.usage?.cachedInputTokens {
        text += ", \(cached)/\(input) prompt tokens cached"
      }
      append(.timing, text)
    case .commandLatency, .finished:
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
    case .commandResult, .notice:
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
    return id
  }

  /// The same step again right after itself becomes one line with a count.
  private func addStep(_ step: ActivityStep) {
    if let last = activity.indices.last, case .step(let previous, let count) = activity[last].kind,
      previous == step
    {
      activity[last].kind = .step(step, count: count + 1)
    } else {
      addActivity(.step(step, count: 1))
    }
  }

  private static func milliseconds(_ seconds: TimeInterval) -> String {
    "\(Int((seconds * 1000).rounded())) ms"
  }
}
