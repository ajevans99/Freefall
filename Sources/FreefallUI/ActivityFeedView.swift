import Client
import Engine
import SwiftUI

/// The card above the command bar: privacy indicators, what Freefall did in words, what was said,
/// questions that need an answer, and how the task ended.
struct ActivityFeedView: View {
  @Bindable var model: AppModel
  let actions: WindowActions

  @State private var contentHeight: CGFloat = 0
  private let maxFeedHeight: CGFloat = 300

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      indicators
      if model.isFeedCollapsed {
        foldedFeed
      } else if !model.activity.isEmpty || model.isTaskRunning {
        feed
      }
      cards
      footer
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .animation(.smooth(duration: 0.25), value: model.isFeedCollapsed)
  }

  // MARK: - Privacy indicators

  @ViewBuilder
  private var indicators: some View {
    let showsCloud = model.isSendingScreenshots && model.sendsScreenshotsOffDevice
    if showsCloud || model.isVoiceOn {
      VStack(alignment: .leading, spacing: 4) {
        if showsCloud {
          Label("Screenshots go to \(model.backendName) while a task runs", systemImage: "icloud.and.arrow.up")
            .foregroundStyle(.orange)
        }
        if model.isVoiceOn {
          Label(voiceIndicator, systemImage: model.voice == .on(muted: true) ? "mic.slash" : "waveform")
            .foregroundStyle(.blue)
        }
      }
      .font(.caption)
      .labelStyle(.titleAndIcon)
    }
  }

  private var voiceIndicator: String {
    var text = "Voice on: your microphone goes to OpenAI"
    if model.voiceSharesScreen { text += ", and your screen" }
    if let seconds = model.voiceSeconds { text += " · \(seconds) s" }
    return text
  }

  // MARK: - Feed

  private var feed: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(model.activity) { item in
            ActivityRow(item: item)
              .id(item.id)
          }
          if model.isTaskRunning {
            HStack(spacing: 8) {
              ProgressView()
                .controlSize(.small)
              Text(model.statusText)
                .foregroundStyle(.secondary)
            }
            .font(.callout)
            .id(Int.max)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      .scrollIndicators(.automatic)
      .frame(height: min(max(contentHeight, 20), maxFeedHeight))
      .onChange(of: model.activity.last) {
        withAnimation { proxy.scrollTo(model.isTaskRunning ? Int.max : model.activity.last?.id, anchor: .bottom) }
      }
      .onChange(of: model.isTaskRunning) {
        proxy.scrollTo(model.isTaskRunning ? Int.max : model.activity.last?.id, anchor: .bottom)
      }
    }
  }

  /// A few seconds after a task stops: one line for the steps, and how it ended.
  private var foldedFeed: some View {
    let folded = FoldedActivity(model.activity)
    return VStack(alignment: .leading, spacing: 8) {
      if let summary = folded.summary {
        Label {
          Text(summary)
            .lineLimit(1)
        } icon: {
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .help("Point at the bar to see every step")
      }
      if let outcome = folded.outcome {
        ActivityRow(item: outcome)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .transition(.opacity)
  }

  // MARK: - Cards that need an answer

  @ViewBuilder
  private var cards: some View {
    if let confirm = model.pendingConfirm {
      ConfirmCard(confirm: confirm, voiceOn: model.isVoiceOn)
    }
    if let consent = model.pendingConsent {
      QuestionCard(
        symbol: "icloud.and.arrow.up", tint: .orange,
        title: "Send screenshots to \(consent.host)?", message: ConsentText.screenshots(consent)
      ) {
        Button("Cancel", role: .cancel) { model.consentDeclined() }
        Button("Only this session") { Task { await model.consentButtonTapped(consent, remember: false) } }
        Button("Send screenshots") { Task { await model.consentButtonTapped(consent, remember: true) } }
          .buttonStyle(.borderedProminent)
      }
    }
    if let consent = model.pendingVoiceConsent {
      QuestionCard(
        symbol: "waveform", tint: .blue, title: "Talk to Freefall through OpenAI?",
        message: ConsentText.voice(consent)
      ) {
        Button("Cancel", role: .cancel) { model.voiceConsentDeclined() }
        Button("Only this time") { Task { await model.voiceConsentButtonTapped(remember: false) } }
        Button("Start voice") { Task { await model.voiceConsentButtonTapped(remember: true) } }
          .buttonStyle(.borderedProminent)
      }
    }
    if !model.missingPermissions.isEmpty {
      HStack(alignment: .firstTextBaseline) {
        Label(
          "Freefall needs \(model.missingPermissions.map(\.title).formatted(.list(type: .and))).",
          systemImage: "lock.shield")
        Spacer()
        Button("Set Up…", action: actions.openSetup)
          .controlSize(.small)
      }
      .font(.callout)
      .foregroundStyle(.orange)
      .task { await model.watchPermissions() }
    } else if let error = model.startError {
      HStack(alignment: .firstTextBaseline) {
        Label(error, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.red)
        Spacer()
        if error.contains("Settings") || error.contains("key") {
          Button("Settings…", action: actions.openSettings)
            .controlSize(.small)
        }
      }
      .font(.callout)
    }
  }

  // MARK: - Footer

  private var footer: some View {
    HStack(spacing: 12) {
      Text(hint)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer()
      if model.isSessionActive && !model.isTaskRunning {
        Button("End session") { Task { await model.endSessionButtonTapped() } }
      }
      if !model.isTaskRunning && !model.activity.isEmpty {
        Button("Clear") { model.clearActivityButtonTapped() }
      }
      Button("Details", action: actions.openDetails)
    }
    .buttonStyle(.borderless)
    .font(.caption)
  }

  private var hint: String {
    let stop = model.stopShortcut.map { "\($0) stops" } ?? "Stop button stops"
    return model.isTaskRunning ? "\(stop) · clicking or typing takes over" : "\(stop) · Esc hides"
  }
}

struct ActivityRow: View {
  let item: ActivityItem

  var body: some View {
    switch item.kind {
    case .request(let text):
      bubble(text, symbol: nil, alignment: .trailing, fill: Color.accentColor, foreground: .white)
    case .heard(let text):
      bubble(text, symbol: "mic", alignment: .trailing, fill: Color.accentColor.opacity(0.85), foreground: .white)
    case .spoken(let text):
      bubble(text, symbol: "waveform", alignment: .leading, fill: Color.secondary.opacity(0.18), foreground: .primary)
    case .step(let step, let count):
      HStack(spacing: 8) {
        Image(systemName: step.symbol)
          .foregroundStyle(.secondary)
          .frame(width: 18)
        Text(step.text)
          .lineLimit(2)
        if count > 1 {
          Text("×\(count)")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
      .font(.callout)
    case .note(let text):
      Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    case .warning(let text):
      Label(text, systemImage: "exclamationmark.triangle")
        .font(.callout)
        .foregroundStyle(.orange)
    case .result(let result):
      ResultCard(result: result)
    }
  }

  private func bubble(
    _ text: String, symbol: String?, alignment: Alignment, fill: Color, foreground: Color
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if let symbol {
        Image(systemName: symbol)
          .font(.caption)
      }
      Text(text)
        .textSelection(.enabled)
    }
    .font(.callout)
    .foregroundStyle(foreground)
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(fill, in: .rect(cornerRadius: 14))
    .frame(maxWidth: 480, alignment: alignment)
    .frame(maxWidth: .infinity, alignment: alignment)
  }
}

struct ResultCard: View {
  let result: ActivityResult

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol)
        .foregroundStyle(tint)
        .font(.title3)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.headline)
        if let detail {
          Text(detail)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(10)
    .background(tint.opacity(0.12), in: .rect(cornerRadius: 12))
  }

  private var symbol: String {
    switch result {
    case .done: return "checkmark.circle.fill"
    case .stopped: return "stop.circle.fill"
    case .failed: return "xmark.octagon.fill"
    }
  }

  private var tint: Color {
    switch result {
    case .done: return .green
    case .stopped: return .gray
    case .failed: return .red
    }
  }

  private var title: String {
    switch result {
    case .done: return "Done"
    case .stopped: return "Stopped"
    case .failed: return "Something went wrong"
    }
  }

  private var detail: String? {
    switch result {
    case .done(let message): return message
    case .stopped: return nil
    case .failed(let message): return message
    }
  }
}

/// The countdown before a consequential action. While a task runs the bar lets clicks through, and a
/// click counts as taking over, so the answers are keys (and words, while voice is on) rather than
/// buttons.
struct ConfirmCard: View {
  let confirm: PendingConfirm
  let voiceOn: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(confirm.label, systemImage: "hand.raised.fill")
        .font(.headline)
        .foregroundStyle(.orange)
      ProgressView(timerInterval: confirm.armedAt...confirm.deadline, countsDown: true) {
        EmptyView()
      } currentValueLabel: {
        EmptyView()
      }
      .tint(.orange)
      Text(
        "Goes ahead when the bar runs out. Tab: now · Esc: cancel"
          + (voiceOn ? " · or say “yes” or “no”" : ""))
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
  }
}

struct QuestionCard<Buttons: View>: View {
  let symbol: String
  let tint: Color
  let title: String
  let message: String
  @ViewBuilder let buttons: Buttons

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: symbol)
        .font(.headline)
        .foregroundStyle(tint)
      Text(message)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        buttons
      }
      .controlSize(.regular)
    }
    .padding(12)
    .background(tint.opacity(0.1), in: .rect(cornerRadius: 12))
  }
}
