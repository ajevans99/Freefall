import Engine
import SwiftUI

extension EngineStatus {
  var symbol: String {
    switch self {
    case .idle: return "arrow.down"
    case .waitingForScreen, .thinking: return "sparkles"
    case .acting: return "cursorarrow.motionlines"
    case .settling: return "eye"
    case .paused: return "pause.fill"
    case .finished: return "checkmark"
    case .stopped: return "stop.fill"
    case .failed: return "exclamationmark"
    }
  }

  var tint: Color {
    switch self {
    case .idle: return .indigo
    case .waitingForScreen, .thinking, .acting, .settling: return .accentColor
    case .paused: return .orange
    case .finished: return .green
    case .stopped: return .gray
    case .failed: return .red
    }
  }
}

/// A round status light: what Freefall is doing, or that voice is on.
struct StatusOrb: View {
  let status: EngineStatus
  let isRunning: Bool
  let voice: AppModel.VoiceState
  var size: CGFloat = 30

  var body: some View {
    ZStack {
      Circle()
        .fill(tint.gradient)
      Image(systemName: symbol)
        .font(.system(size: size * 0.45, weight: .semibold))
        .foregroundStyle(.white)
        .contentTransition(.symbolEffect(.replace))
        .symbolEffect(.variableColor.iterative, isActive: voice == .on(muted: false) && !isRunning)
    }
    .frame(width: size, height: size)
    .overlay {
      if isRunning {
        Circle()
          .strokeBorder(tint.opacity(0.6), lineWidth: 2)
          .scaleEffect(1.25)
          .phaseAnimator([false, true]) { ring, expanded in
            ring.scaleEffect(expanded ? 1.15 : 0.95).opacity(expanded ? 0 : 1)
          } animation: { _ in .easeOut(duration: 1.1) }
      }
    }
    .accessibilityHidden(true)
  }

  private var symbol: String {
    if !isRunning, case .on(let muted) = voice { return muted ? "mic.slash.fill" : "waveform" }
    return status.symbol
  }

  private var tint: Color {
    if !isRunning, voice != .off { return .blue }
    return status.tint
  }
}

extension LogEntry.Kind {
  var color: Color {
    switch self {
    case .user: return .accentColor
    case .status: return .primary
    case .command: return .secondary
    case .warning: return .orange
    case .error: return .red
    case .timing: return .purple
    case .heard: return .accentColor
    case .spoken: return .teal
    }
  }

  var symbol: String? {
    switch self {
    case .heard: return "mic"
    case .spoken: return "waveform"
    case .user, .status, .command, .warning, .error, .timing: return nil
    }
  }

  var isSpeech: Bool {
    self == .heard || self == .spoken
  }
}

enum ConsentText {
  static func screenshots(_ consent: AppModel.CloudConsent) -> String {
    "While a task runs, Freefall sends screenshots of your display, and what you ask it to do, to \(consent.host) using your \(consent.providerName) API key. Screenshots can show anything visible on screen, including private windows. Nothing is sent when no task is running."
  }

  static func voice(_ consent: AppModel.VoiceConsent) -> String {
    var text =
      "While voice is on, Freefall streams your microphone audio to OpenAI's GPT-Live using your OpenAI API key, along with what you type and short summaries of what Freefall is doing."
    if consent.sharesScreen {
      text +=
        " It also streams a live video of your screen, which can show anything visible, including private windows."
    }
    text +=
      " Freefall's own model still gets the screenshots it needs, as before. Voice ends when you press End voice, or after \(consent.idleMinutes) quiet minute\(consent.idleMinutes == 1 ? "" : "s")."
    return text
  }
}
