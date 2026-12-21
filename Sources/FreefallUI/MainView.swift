import Engine
import SwiftUI

public struct MainView: View {
  @Bindable var model: AppModel

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      header
      if model.sendsScreenshotsOffDevice {
        cloudBanner
      }
      if !model.missingPermissions.isEmpty {
        PermissionsView(model: model)
      }
      setup
      promptRow
      if let error = model.startError {
        Label(error, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.red)
          .font(.callout)
      }
      HSplitView {
        previewPane
        logPane
      }
      .frame(minHeight: 220)
      if !model.latency.isEmpty {
        LatencyView(
          summary: model.latencySummary, logURL: model.latencyLogURL,
          showLogs: { model.showLatencyLogsButtonTapped() })
      }
      footer
    }
    .padding(20)
    .frame(minWidth: 720, minHeight: 600)
    .task { await model.task() }
    .confirmationDialog(
      "Send screenshots to \(model.pendingConsent?.host ?? "this server")?",
      isPresented: $model.pendingConsent.isPresented,
      presenting: model.pendingConsent
    ) { consent in
      Button("Send screenshots to \(consent.host)") {
        Task { await model.consentButtonTapped(consent, remember: true) }
      }
      Button("Only for this session") {
        Task { await model.consentButtonTapped(consent, remember: false) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { consent in
      Text(
        "While a task runs, Freefall sends screenshots of your display, and what you ask it to do, to \(consent.host) using your \(consent.providerName) API key. Screenshots can show anything visible on screen, including private windows. Nothing is sent when no task is running."
      )
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: statusSymbol)
        .font(.title2)
        .foregroundStyle(statusColor)
        .symbolEffect(.pulse, isActive: model.isTaskRunning)
      VStack(alignment: .leading, spacing: 2) {
        Text("Freefall").font(.title2.bold())
        Text(model.statusText)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
      Spacer()
    }
  }

  private var cloudBanner: some View {
    Label(
      "Screenshots are sent to \(model.backendName) while a task runs.",
      systemImage: "icloud.and.arrow.up"
    )
    .font(.callout)
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.orange.opacity(0.18), in: .rect(cornerRadius: 10))
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 8) {
      BackendPickerView(settings: model.settings)
      Toggle("Dry run: show what Freefall would do without moving or typing", isOn: $model.dryRun)
    }
    .disabled(model.isSessionActive)
  }

  private var promptRow: some View {
    HStack(alignment: .firstTextBaseline) {
      TextField("What should Freefall do?", text: $model.prompt, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...3)
        .onSubmit { Task { await model.runButtonTapped() } }
      Button(model.isSessionActive ? "Send" : "Run") {
        Task { await model.runButtonTapped() }
      }
      .keyboardShortcut(.defaultAction)
      .disabled(!model.canRun)
      if model.isSessionActive {
        Button("Stop", role: .destructive) { Task { await model.stopButtonTapped() } }
        Button("End session") { Task { await model.endSessionButtonTapped() } }
      }
    }
  }

  private var previewPane: some View {
    Group {
      if let image = model.preview {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .clipShape(.rect(cornerRadius: 8))
      } else {
        ContentUnavailableView(
          "No screen yet", systemImage: "display",
          description: Text("What Freefall sees will appear here while a task runs."))
      }
    }
    .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
    .padding(.trailing, 8)
  }

  private var logPane: some View {
    ScrollViewReader { proxy in
      List(model.log) { entry in
        Text(entry.text)
          .font(.system(.callout, design: .monospaced))
          .foregroundStyle(color(for: entry.kind))
          .textSelection(.enabled)
          .id(entry.id)
      }
      .onChange(of: model.log.last?.id) { _, id in
        if let id { proxy.scrollTo(id, anchor: .bottom) }
      }
      .overlay {
        if model.log.isEmpty {
          ContentUnavailableView("Nothing yet", systemImage: "text.alignleft")
        }
      }
    }
    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
  }

  private var footer: some View {
    HStack {
      if let shortcut = model.stopShortcut {
        Label("Press \(shortcut) anywhere to stop", systemImage: "hand.raised")
      } else {
        Label("The stop shortcut is taken by another app. Use the Stop button.", systemImage: "exclamationmark.triangle")
      }
      Spacer()
      Button("Clear log") { model.clearLogButtonTapped() }
        .disabled(model.log.isEmpty)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  private var statusSymbol: String {
    switch model.status {
    case .idle: return "arrow.down.circle"
    case .waitingForScreen, .thinking: return "brain"
    case .acting: return "cursorarrow.click.2"
    case .settling: return "eye"
    case .paused: return "pause.circle.fill"
    case .finished: return "checkmark.circle.fill"
    case .stopped: return "stop.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    }
  }

  private var statusColor: Color {
    switch model.status {
    case .idle: return .secondary
    case .waitingForScreen, .thinking, .acting, .settling: return .accentColor
    case .paused: return .orange
    case .finished: return .green
    case .stopped: return .secondary
    case .failed: return .red
    }
  }

  private func color(for kind: LogEntry.Kind) -> Color {
    switch kind {
    case .user: return .accentColor
    case .status: return .primary
    case .command: return .secondary
    case .warning: return .orange
    case .error: return .red
    case .timing: return .purple
    }
  }
}
