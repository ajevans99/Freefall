import AppKit
import FreefallUI
import SwiftUI

@main
struct FreefallApp: App {
  @State private var model = AppModel()

  init() {
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate()
  }

  var body: some Scene {
    FreefallScenes(model: model)
  }
}
