import AppKit
import SwiftUI

struct MenuBarLabel: View {
  let model: AppModel
  let commandBar: CommandBarController
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Image(systemName: symbol)
      .onAppear {
        // The command bar is an AppKit panel outside the scenes; give it a way to open windows.
        commandBar.connect(
          WindowActions(
            openDetails: { open("details") },
            openSetup: { open("setup") },
            openSettings: {
              openSettings()
              NSApplication.shared.activate()
            }))
      }
  }

  private func open(_ id: String) {
    openWindow(id: id)
    NSApplication.shared.activate()
  }

  private var symbol: String {
    if model.isVoiceOn { return "waveform" }
    if model.isSendingScreenshots && model.sendsScreenshotsOffDevice { return "icloud.and.arrow.up.fill" }
    return model.isTaskRunning ? "arrow.down.circle.fill" : "arrow.down.circle"
  }
}

struct MenuBarContent: View {
  let model: AppModel
  let commandBar: CommandBarController
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Text(model.statusText)
    Divider()
    if model.isCommandBarShown {
      Button("Hide Command Bar") { model.isCommandBarShown = false }
        .keyboardShortcut(.space, modifiers: [.control, .option])
    } else {
      Button("Show Command Bar") { commandBar.show() }
        .keyboardShortcut(.space, modifiers: [.control, .option])
    }
    if model.isVoiceOn {
      Button("End Voice") { Task { await model.endVoiceButtonTapped() } }
    } else {
      Button("Talk to Freefall") {
        commandBar.show()
        Task { await model.talkButtonTapped() }
      }
    }
    Button("Stop") { Task { await model.stopButtonTapped() } }
      .disabled(!model.isSessionActive)
    Divider()
    Button("Details…") { open("details") }
    Button("Set Up Permissions…") { open("setup") }
    Button("Settings…") {
      openSettings()
      NSApplication.shared.activate()
    }
    .keyboardShortcut(",")
    Divider()
    Button("Quit Freefall") { NSApplication.shared.terminate(nil) }
      .keyboardShortcut("q")
  }

  private func open(_ id: String) {
    openWindow(id: id)
    NSApplication.shared.activate()
  }
}

public struct FreefallScenes: Scene {
  let model: AppModel
  let commandBar: CommandBarController

  public init(model: AppModel, commandBar: CommandBarController) {
    self.model = model
    self.commandBar = commandBar
  }

  public var body: some Scene {
    Window("Set Up Freefall", id: "setup") {
      SetupView(model: model)
    }
    .windowResizability(.contentSize)
    .defaultLaunchBehavior(model.needsSetup ? .presented : .suppressed)
    .restorationBehavior(.disabled)

    Window("Freefall Details", id: "details") {
      DetailsView(model: model)
    }
    .defaultSize(width: 920, height: 620)
    .defaultLaunchBehavior(.suppressed)
    .restorationBehavior(.disabled)

    Settings {
      SettingsView(model: model)
    }

    MenuBarExtra {
      MenuBarContent(model: model, commandBar: commandBar)
    } label: {
      MenuBarLabel(model: model, commandBar: commandBar)
    }
  }
}
