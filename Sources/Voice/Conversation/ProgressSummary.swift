import CommandLanguage
import Foundation

/// A short, private-by-default account of what Freefall has been doing, so GPT-Live can answer
/// "what are you doing?" without being sent screenshots. Typed text is never included, only that
/// something was typed.
public struct ProgressSummary: Sendable {
  private var actions: [(text: String, count: Int)] = []

  public init() {}

  public var isEmpty: Bool { actions.isEmpty }

  public mutating func record(_ command: Command) {
    guard let text = Self.describe(command) else { return }
    if let last = actions.indices.last, actions[last].text == text {
      actions[last].count += 1
    } else {
      actions.append((text, 1))
    }
  }

  /// The actions since the last call, as one sentence, or `nil` if there were none.
  public mutating func take() -> String? {
    guard !actions.isEmpty else { return nil }
    let parts = actions.suffix(12).map { action in
      action.count > 1 ? "\(action.text) (\(action.count) times)" : action.text
    }
    actions = []
    return "Freefall's progress: " + parts.joined(separator: ", ") + "."
  }

  static func describe(_ command: Command) -> String? {
    switch command {
    case .click(let click):
      switch (click.button, click.count) {
      case (.right, _): return "right-clicked"
      case (_, 2): return "double-clicked"
      case (_, 3...): return "triple-clicked"
      default: return "clicked"
      }
    case .drag: return "dragged"
    case .scroll: return "scrolled"
    case .type: return "typed some text"
    case .key(let chord): return "pressed \(spoken(chord))"
    case .label(let label): return "labelled \"\(label.text.prefix(60))\" on screen"
    case .pen, .mark: return "marked something on screen"
    case .zoom: return "zoomed in to read the screen"
    // A confirm countdown is reported to GPT-Live on its own, as soon as it starts.
    case .move, .hold, .release, .wait, .confirm, .cancelConfirm, .clear, .done:
      return nil
    }
  }

  static func spoken(_ chord: KeyChord) -> String {
    let modifiers: [(KeyModifiers, String)] = [
      (.command, "command"), (.control, "control"), (.option, "option"), (.shift, "shift"), (.function, "fn"),
    ]
    var parts = modifiers.filter { chord.modifiers.contains($0.0) }.map(\.1)
    if let key = chord.key {
      parts.append(key.name.count == 1 ? key.name.uppercased() : key.name)
    }
    return parts.joined(separator: "-")
  }
}
