import Client
import Engine
import SwiftUI

/// Actions that open Freefall's other windows. The command bar lives in an AppKit panel, outside
/// SwiftUI's scenes, so the scenes hand these over.
@MainActor
struct WindowActions {
  var openDetails: () -> Void = {}
  var openSetup: () -> Void = {}
  var openSettings: () -> Void = {}
}

/// The floating command bar: a glass capsule to type or talk to Freefall, with a feed above it
/// that shows what Freefall is doing.
struct CommandBarView: View {
  @Bindable var model: AppModel
  let actions: WindowActions
  let focusRequests: Int
  let onSizeChange: (CGSize) -> Void

  @FocusState private var promptFocused: Bool
  @State private var isHovering = false

  var body: some View {
    VStack(spacing: 10) {
      if showsFeed {
        ActivityFeedView(model: model, actions: actions)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
      capsule
        .overlay(alignment: .topLeading) {
          if showsHideButton {
            hideButton
              .offset(x: -8, y: -8)
              .transition(.opacity)
          }
        }
    }
    .frame(width: 640)
    .padding(14)
    .fixedSize()
    .animation(.smooth(duration: 0.25), value: showsFeed)
    .animation(.easeOut(duration: 0.15), value: showsHideButton)
    .onHover { hovering in
      isHovering = hovering
      model.commandBarHoverChanged(hovering)
    }
    .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange($0) }
    .onChange(of: focusRequests, initial: true) { promptFocused = true }
    .onExitCommand { hide() }
  }

  /// While a task runs the panel lets clicks through, so there is nothing to show.
  private var showsHideButton: Bool {
    isHovering && !model.isTaskRunning
  }

  private func hide() {
    if !model.isTaskRunning { model.isCommandBarShown = false }
  }

  private var hideButton: some View {
    Button(action: hide) {
      Image(systemName: "xmark")
        .font(.system(size: 9, weight: .bold))
        .frame(width: 14, height: 14)
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .controlSize(.small)
    .accessibilityLabel("Hide Command Bar")
    .help("Hide (Esc). \(model.commandBarShortcut ?? "The menu bar icon") shows it again.")
  }

  private var showsFeed: Bool {
    !model.activity.isEmpty || model.pendingConsent != nil || model.pendingVoiceConsent != nil
      || model.startError != nil || model.pendingConfirm != nil || model.isTaskRunning
      || !model.missingPermissions.isEmpty || model.isVoiceOn
  }

  private var capsule: some View {
    HStack(spacing: 10) {
      StatusOrb(status: model.status, isRunning: model.isTaskRunning, voice: model.voice)
      TextField(placeholder, text: $model.prompt, axis: .vertical)
        .textFieldStyle(.plain)
        .font(.title3)
        .lineLimit(1...4)
        .focused($promptFocused)
        .onSubmit { Task { await model.runButtonTapped() } }
      modelChip
      voiceButton
      primaryButton
    }
    .padding(.leading, 10)
    .padding(.trailing, 8)
    .padding(.vertical, 8)
    .glassEffect(.regular, in: .rect(cornerRadius: 26))
  }

  private var placeholder: String {
    if model.isTaskRunning { return "Working on it…" }
    if model.isVoiceOn { return "Talk, or type to Freefall…" }
    if model.isSessionActive { return "Tell Freefall something else…" }
    return "Ask Freefall to do something…"
  }

  private var modelChip: some View {
    Menu {
      Picker("Model", selection: Bindable(model.settings).backend) {
        ForEach(BackendKind.allCases) { kind in
          Text(kind == .openAICompatible ? model.settings.providerSummary : kind.title).tag(kind)
        }
      }
      .pickerStyle(.inline)
      Toggle("Dry run: show what Freefall would do", isOn: $model.dryRun)
      Divider()
      Button("Model Settings…", action: actions.openSettings)
    } label: {
      HStack(spacing: 4) {
        if model.sendsScreenshotsOffDevice {
          Image(systemName: "icloud.fill")
            .foregroundStyle(.orange)
            .help("Screenshots are sent to \(model.backendName) while a task runs")
        }
        Text(chipTitle)
          .lineLimit(1)
        if model.dryRun {
          Text("Dry run")
            .font(.caption2.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.yellow.opacity(0.35), in: .capsule)
        }
      }
      .font(.callout)
    }
    .menuStyle(.button)
    .buttonStyle(.glass)
    .fixedSize()
    // Between tasks a change applies to the next message, which starts a new session.
    .disabled(model.isTaskRunning || model.isVoiceOn)
    .onChange(of: model.settings.backend) { model.settings.persist() }
    .help("Choose the model that does the work")
  }

  private var chipTitle: String {
    switch model.settings.backend {
    case .demo: return "Demo"
    case .openAICompatible:
      let name = model.settings.model.trimmingCharacters(in: .whitespaces)
      return name.isEmpty ? model.settings.providerTitle : name
    }
  }

  @ViewBuilder
  private var voiceButton: some View {
    switch model.voice {
    case .off:
      Button {
        Task { await model.talkButtonTapped() }
      } label: {
        Image(systemName: "mic")
          .frame(width: 22, height: 22)
      }
      .buttonStyle(.glass)
      .buttonBorderShape(.circle)
      .help("Talk to Freefall. GPT-Live listens and answers; Freefall does the work.")
    case .connecting:
      ProgressView()
        .controlSize(.small)
        .frame(width: 34, height: 34)
    case .on(let muted):
      HStack(spacing: 4) {
        Button {
          Task { await model.muteButtonTapped() }
        } label: {
          Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(muted ? "Unmute" : "Mute")
        Button {
          Task { await model.endVoiceButtonTapped() }
        } label: {
          Label("End", systemImage: "waveform")
            .symbolEffect(.variableColor.iterative, isActive: !muted)
        }
        .buttonStyle(.glassProminent)
        .tint(.blue)
        .help("End the voice conversation")
      }
    }
  }

  @ViewBuilder
  private var primaryButton: some View {
    if model.isTaskRunning {
      Button {
        Task { await model.stopButtonTapped() }
      } label: {
        Image(systemName: "stop.fill")
          .frame(width: 22, height: 22)
      }
      .buttonStyle(.glassProminent)
      .buttonBorderShape(.circle)
      .tint(.red)
      .help("Stop (\(model.stopShortcut ?? "no shortcut"))")
    } else {
      Button {
        Task { await model.runButtonTapped() }
      } label: {
        Image(systemName: "arrow.up")
          .fontWeight(.semibold)
          .frame(width: 22, height: 22)
      }
      .buttonStyle(.glassProminent)
      .buttonBorderShape(.circle)
      .keyboardShortcut(.defaultAction)
      .disabled(!model.canRun)
      .help(model.isSessionActive ? "Send" : "Run")
    }
  }
}
