import AppKit
import Dependencies
import FreefallUI
import SwiftUI
import Voice
import VoiceWebRTC

@main
struct FreefallApp: App {
  @State private var model: AppModel

  init() {
    // Voice conversations run over WebRTC, which owns the microphone and speakers. Set before the
    // model exists so it sees this transport.
    prepareDependencies {
      $0.voiceClient.makeTransport = { apiKey, sharesScreen in
        WebRTCLiveTransport(
          signaling: LiveWebRTCSignaling(apiKey: apiKey), options: .init(sharesScreen: sharesScreen))
      }
    }
    _model = State(initialValue: AppModel())
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate()
  }

  var body: some Scene {
    FreefallScenes(model: model)
  }
}
