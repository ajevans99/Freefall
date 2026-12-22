import AppKit
import Dependencies
import FreefallUI
import SwiftUI
import Voice
import VoiceWebRTC

@main
struct FreefallApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    FreefallScenes(model: appDelegate.model, commandBar: appDelegate.commandBar)
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let model: AppModel
  let commandBar: CommandBarController

  override init() {
    // Voice conversations run over WebRTC, which owns the microphone and speakers. Set before the
    // model exists so it sees this transport.
    prepareDependencies {
      $0.voiceClient.makeTransport = { apiKey, sharesScreen in
        WebRTCLiveTransport(
          signaling: LiveWebRTCSignaling(apiKey: apiKey), options: .init(sharesScreen: sharesScreen))
      }
    }
    let model = AppModel()
    self.model = model
    commandBar = CommandBarController(model: model)
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApplication.shared.setActivationPolicy(.regular)
    // Setup opens a window that wants focus; the command bar floats without taking it.
    if model.needsSetup { NSApplication.shared.activate() }
    commandBar.start()
  }

  /// Clicking Freefall in the Dock brings up the command bar.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    commandBar.show()
    return false
  }
}
