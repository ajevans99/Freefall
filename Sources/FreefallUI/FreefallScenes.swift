import AppKit
import SwiftUI

struct MenuBarLabel: View {
  let model: AppModel

  var body: some View {
    Image(systemName: symbol)
  }

  private var symbol: String {
    if model.isVoiceOn { return "waveform" }
    if model.isSessionActive && model.sendsScreenshotsOffDevice { return "icloud.and.arrow.up.fill" }
    return model.isTaskRunning ? "arrow.down.circle.fill" : "arrow.down.circle"
  }
}

struct MenuBarContent: View {
  let model: AppModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Text(model.statusText)
    Divider()
    Button("Stop") { Task { await model.stopButtonTapped() } }
      .disabled(!model.isSessionActive)
    if model.isVoiceOn {
      Button("End voice") { Task { await model.endVoiceButtonTapped() } }
    }
    Button("Show Freefall") {
      openWindow(id: "main")
      NSApplication.shared.activate()
    }
    Divider()
    Button("Quit Freefall") { NSApplication.shared.terminate(nil) }
      .keyboardShortcut("q")
  }
}

public struct FreefallScenes: Scene {
  let model: AppModel

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some Scene {
    Window("Freefall", id: "main") {
      MainView(model: model)
    }
    .defaultSize(width: 860, height: 660)

    Settings {
      SettingsView(settings: model.settings)
    }

    MenuBarExtra {
      MenuBarContent(model: model)
    } label: {
      MenuBarLabel(model: model)
    }
  }
}
