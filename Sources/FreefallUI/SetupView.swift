import Client
import SwiftUI

/// First-run setup: one permission per step, each with live status and Freefall's icon to drag into
/// System Settings, then a model.
struct SetupView: View {
  @Bindable var model: AppModel
  @Environment(\.dismissWindow) private var dismissWindow

  private var setup: SetupModel { model.setup }

  var body: some View {
    VStack(spacing: 0) {
      progress
        .padding(.top, 20)
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 40)
        .id(setup.step)
        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
      Divider()
      navigation
        .padding(16)
    }
    .frame(width: 560, height: 540)
    .animation(.smooth(duration: 0.3), value: setup.step)
    .onAppear { model.setupWindowAppeared() }
    .task { await model.watchPermissions() }
  }

  private var progress: some View {
    HStack(spacing: 8) {
      ForEach(SetupStep.allCases, id: \.self) { step in
        Capsule()
          .fill(step == setup.step ? Color.accentColor : dotColor(step))
          .frame(width: step == setup.step ? 22 : 8, height: 8)
      }
    }
    .accessibilityElement()
    .accessibilityLabel("Step \(setup.step.rawValue + 1) of \(SetupStep.allCases.count)")
  }

  private func dotColor(_ step: SetupStep) -> Color {
    if let permission = step.permission, model.permissions.isGranted(permission) { return .green }
    return .secondary.opacity(0.3)
  }

  @ViewBuilder
  private var content: some View {
    switch setup.step {
    case .welcome:
      VStack(spacing: 14) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .frame(width: 96, height: 96)
        Text("Welcome to Freefall")
          .font(.largeTitle.bold())
        Text(
          "Freefall looks at your screen and uses your Mac for you, clicking, typing and scrolling while you watch. Move the mouse at any time to take over."
        )
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        Text("First it needs a few permissions from macOS.")
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
      }
    case .screenRecording, .accessibility, .inputMonitoring, .microphone:
      if let kind = setup.step.permission {
        PermissionStepView(model: model, kind: kind)
      }
    case .model:
      VStack(alignment: .leading, spacing: 14) {
        header(symbol: "cpu", title: "Pick a model")
        Text(
          "The model looks at your screen and decides what to do. Start with the scripted demo, which never leaves this Mac, or use your own OpenAI-compatible provider."
        )
        .foregroundStyle(.secondary)
        BackendPickerView(settings: model.settings)
          .padding(14)
          .background(.background.secondary, in: .rect(cornerRadius: 12))
        Text("API keys stay in your Keychain. You can change this any time from the command bar.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .ready:
      let missing = PermissionKind.forTasks.filter { !model.permissions.isGranted($0) }
      VStack(spacing: 14) {
        Image(systemName: missing.isEmpty ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
          .font(.system(size: 56))
          .foregroundStyle(missing.isEmpty ? .green : .orange)
        Text(missing.isEmpty ? "You're set" : "Almost set")
          .font(.largeTitle.bold())
        VStack(alignment: .leading, spacing: 10) {
          shortcut(model.commandBarShortcut ?? "Menu bar icon", "Show or hide the command bar")
          shortcut(model.stopShortcut ?? "Stop button", "Stop everything, from any app")
          shortcut("Move the mouse", "Take over; Freefall pauses")
        }
        .padding(14)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        if !missing.isEmpty {
          Label(
            "Still off: \(missing.map(\.title).formatted(.list(type: .and))). Freefall can't run tasks until they're on.",
            systemImage: "exclamationmark.triangle"
          )
          .font(.callout)
          .foregroundStyle(.orange)
        }
      }
    }
  }

  private func shortcut(_ keys: String, _ meaning: String) -> some View {
    HStack {
      Text(keys)
        .font(.body.monospaced().bold())
        .frame(width: 170, alignment: .leading)
      Text(meaning)
        .foregroundStyle(.secondary)
    }
  }

  private var navigation: some View {
    HStack {
      if setup.step != .welcome {
        Button("Back") { setup.backButtonTapped() }
      }
      Spacer()
      switch setup.step {
      case .welcome:
        Button("Get Started") { setup.continueButtonTapped() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      case .ready:
        Button("Start Using Freefall") {
          model.setupFinishedButtonTapped()
          dismissWindow(id: "setup")
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      case .model:
        Button("Continue") { setup.continueButtonTapped() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      case .screenRecording, .accessibility, .inputMonitoring, .microphone:
        if setup.isStepGranted {
          Button("Continue") { setup.continueButtonTapped() }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        } else {
          Button(setup.step.isOptional ? "Skip, I'll Type" : "Skip for Now") { setup.continueButtonTapped() }
        }
      }
    }
  }
}

private func header(symbol: String, title: String) -> some View {
  HStack(spacing: 12) {
    Image(systemName: symbol)
      .font(.title)
      .foregroundStyle(.tint)
      .frame(width: 48, height: 48)
      .background(.tint.opacity(0.12), in: .circle)
    Text(title)
      .font(.title.bold())
  }
}

/// One permission: why, where to turn it on, and its live status.
struct PermissionStepView: View {
  @Bindable var model: AppModel
  let kind: PermissionKind

  private var granted: Bool { model.permissions.isGranted(kind) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        header(symbol: kind.symbol, title: kind.title)
        Spacer()
        status
      }
      Text(kind.reason + (kind == .microphone ? " Skip this if you'd rather type." : ""))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if !granted {
        actions
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var status: some View {
    Group {
      if granted {
        Label("Allowed", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
      } else {
        Label("Waiting…", systemImage: "circle.dotted")
          .foregroundStyle(.secondary)
      }
    }
    .font(.callout.bold())
    .contentTransition(.symbolEffect(.replace))
  }

  @ViewBuilder
  private var actions: some View {
    if kind == .microphone {
      Button(model.permissions.canPromptForMicrophone ? "Allow Microphone…" : "Open System Settings") {
        model.grantButtonTapped(kind)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      if !model.permissions.canPromptForMicrophone {
        Text(kind.settingsSteps)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    } else {
      VStack(alignment: .leading, spacing: 12) {
        Button("Open System Settings") { model.grantButtonTapped(kind) }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
        Text("Then drag Freefall into the \(kind.title) list and turn it on. A copy of this tile follows System Settings around.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        AppBundleTile()
          .frame(maxWidth: 320)
        if kind == .screenRecording {
          HStack {
            Text("Turned on but still waiting? macOS applies it after Freefall restarts.")
              .font(.caption)
              .foregroundStyle(.secondary)
            Button("Relaunch Freefall") { model.relaunchButtonTapped() }
              .controlSize(.small)
              .disabled(!AppRelauncher.canRelaunch)
          }
        }
      }
    }
  }
}
