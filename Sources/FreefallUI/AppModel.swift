import Backends
import Client
import CommandLanguage
import CoreGraphics
import Dependencies
import Engine
import Foundation
import Observation

@MainActor
@Observable
public final class AppModel {
  public struct CloudConsent: Hashable, Identifiable, Sendable {
    public var host: String
    public var providerName: String
    public var id: String { host }

    public init(host: String, providerName: String) {
      self.host = host
      self.providerName = providerName
    }
  }

  public var prompt = ""
  public var dryRun = false
  public let settings = SettingsModel()
  public var pendingConsent: CloudConsent?
  public private(set) var permissions: Permissions
  public private(set) var status = EngineStatus.idle
  public private(set) var log: [LogEntry] = []
  public private(set) var preview: CGImage?
  public private(set) var activeBackend: BackendDescriptor?
  public private(set) var isSessionActive = false
  public private(set) var stopShortcut: String?
  public private(set) var startError: String?
  public private(set) var latency = LatencyRecorder()
  public private(set) var latencyLogURL: URL?
  public let overlay = OverlayController()

  @ObservationIgnored @Dependency(\.permissions) private var permissionsClient
  @ObservationIgnored @Dependency(\.runtimeFactory) private var runtimeFactory
  @ObservationIgnored @Dependency(\.stopHotkey) private var stopHotkey
  @ObservationIgnored @Dependency(\.latencyLog) private var latencyLog
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.date.now) private var now

  @ObservationIgnored private var runtime: ClientRuntime?
  @ObservationIgnored private var lingerTask: Task<Void, Never>?
  @ObservationIgnored private var nextLogID = 1
  @ObservationIgnored private var lastPreviewAt = Date.distantPast
  @ObservationIgnored private var consentedOnce: Set<String> = []

  public init() {
    @Dependency(\.permissions) var client
    permissions = client.current()
  }

  public var requiredPermissions: [PermissionKind] {
    dryRun ? [.screenRecording] : PermissionKind.allCases
  }

  public var missingPermissions: [PermissionKind] {
    requiredPermissions.filter { !isGranted($0) }
  }

  public var canRun: Bool {
    missingPermissions.isEmpty && !trimmedPrompt.isEmpty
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
      let device =
        switch scope {
        case .pointer: "mouse"
        case .keyboard: "keyboard"
        case .all: "mouse and keyboard"
        }
      return "Paused: you used the \(device)"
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
  }

  public func grantButtonTapped(_ kind: PermissionKind) {
    permissionsClient.request(kind)
  }

  public func runButtonTapped() async {
    let text = trimmedPrompt
    guard !text.isEmpty else { return }
    if let runtime {
      send(text, to: runtime)
      return
    }
    guard missingPermissions.isEmpty else {
      startError = "Grant \(missingPermissions.map(\.title).joined(separator: ", ")) first."
      return
    }

    var provider: OpenAICompatibleConfiguration?
    if settings.backend == .openAICompatible {
      settings.persist()
      guard let configuration = settings.configuration else {
        startError = settings.validationMessage
        return
      }
      if configuration.isRemote {
        guard let host = configuration.host else {
          startError = "The server address has no host name."
          return
        }
        if !settings.hasConsent(for: host), !consentedOnce.contains(host) {
          pendingConsent = CloudConsent(host: host, providerName: configuration.name)
          return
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
      return
    }
    self.runtime = runtime
    isSessionActive = true
    status = .idle
    latency.removeAll()
    latencyLogURL = nil
    send(text, to: runtime)
    await consume(runtime)
  }

  public func consentButtonTapped(_ consent: CloudConsent, remember: Bool) async {
    pendingConsent = nil
    if remember {
      settings.recordConsent(for: consent.host)
    } else {
      consentedOnce.insert(consent.host)
    }
    await runButtonTapped()
    consentedOnce.remove(consent.host)
  }

  public func consentDeclined() {
    pendingConsent = nil
  }

  public func showLatencyLogsButtonTapped() {
    latencyLog.reveal()
  }

  public func stopButtonTapped() async {
    await runtime?.stop()
  }

  public func endSessionButtonTapped() async {
    await runtime?.shutdown()
  }

  public func clearLogButtonTapped() {
    log = []
  }

  func stopHotkeyPressed() async {
    await stopButtonTapped()
  }

  private var trimmedPrompt: String {
    prompt.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func isGranted(_ kind: PermissionKind) -> Bool {
    switch kind {
    case .screenRecording: return permissions.screenRecording
    case .accessibility: return permissions.accessibility
    case .inputMonitoring: return permissions.inputMonitoring
    }
  }

  private func send(_ text: String, to runtime: ClientRuntime) {
    append(.user, text)
    runtime.send(text)
    prompt = ""
  }

  private func consume(_ runtime: ClientRuntime) async {
    for await event in runtime.events {
      handle(event, runtime: runtime)
    }
    saveLatencyLog()
    lingerTask?.cancel()
    lingerTask = nil
    self.runtime = nil
    isSessionActive = false
    activeBackend = nil
  }

  private func handle(_ event: ClientRuntime.Event, runtime: ClientRuntime) {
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
    }
  }

  private func handle(_ event: EngineEvent, runtime: ClientRuntime) {
    latency.record(event)
    switch event {
    case .command(let envelope):
      append(.command, envelope.command.line)
    case .cancelPending:
      append(.status, "Dropped the queued commands")
    case .captureZoom(let rect):
      append(.command, Command.zoom(rect).line)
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
    switch new {
    case .finished(let message):
      append(.status, message.map { "Done: \($0)" } ?? "Done")
      scheduleShutdown(of: runtime, after: overlay.model.isEmpty ? .zero : .seconds(4))
    case .stopped:
      append(.status, "Stopped")
      scheduleShutdown(of: runtime, after: .zero)
    case .failed(let message):
      append(.error, message)
      scheduleShutdown(of: runtime, after: .zero)
    case .paused:
      append(.status, statusText)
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

  private func append(_ kind: LogEntry.Kind, _ text: String) {
    log.append(LogEntry(id: nextLogID, kind: kind, text: text))
    nextLogID += 1
    if log.count > 400 { log.removeFirst(log.count - 400) }
  }

  private static func milliseconds(_ seconds: TimeInterval) -> String {
    "\(Int((seconds * 1000).rounded())) ms"
  }
}
