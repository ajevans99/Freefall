import CommandLanguage
import Foundation

/// One line in the command bar's feed: what the user asked, what Freefall did, what was said, and
/// how it ended. The Details window keeps the full log.
public struct ActivityItem: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// What the user typed.
    case request(String)
    /// Something Freefall did on screen. `count` > 1 when it did the same thing several times in a row.
    case step(ActivityStep, count: Int)
    /// What the user said in a voice conversation.
    case heard(String)
    /// What GPT-Live said.
    case spoken(String)
    /// Something worth knowing that isn't a step, such as a pause or voice starting.
    case note(String)
    case warning(String)
    case result(ActivityResult)
  }

  public var id: Int
  public var kind: Kind

  public init(id: Int, kind: Kind) {
    self.id = id
    self.kind = kind
  }

  /// How a task ended or why it stopped, or what GPT-Live said last: what a folded feed keeps showing.
  var isOutcome: Bool {
    switch kind {
    case .result, .note, .warning, .spoken: true
    case .request, .heard, .step: false
    }
  }
}

/// The feed with its steps folded away: the latest request, how many steps there were, and how it
/// ended.
public struct FoldedActivity: Hashable, Sendable {
  public var request: String?
  public var steps: Int
  public var outcome: ActivityItem?

  public init(_ activity: [ActivityItem]) {
    var folded = activity[...]
    if let last = folded.last, last.isOutcome {
      outcome = last
      folded = folded.dropLast()
    } else {
      outcome = nil
    }
    request = folded.reversed().lazy.compactMap { item -> String? in
      switch item.kind {
      case .request(let text), .heard(let text): text
      default: nil
      }
    }.first
    steps = folded.reduce(0) { total, item in
      if case .step(_, let count) = item.kind { total + count } else { total }
    }
  }

  /// One line standing in for everything folded, or `nil` if nothing was.
  public var summary: String? {
    let count = steps == 1 ? "1 step" : "\(steps) steps"
    switch (request, steps) {
    case (let request?, 0): return "“\(request)”"
    case (let request?, _): return "“\(request)” · \(count)"
    case (nil, 0): return nil
    case (nil, _): return count
    }
  }
}

public enum ActivityResult: Hashable, Sendable {
  case done(String?)
  case stopped
  case failed(String)
}

/// A command in words, for people rather than models.
public struct ActivityStep: Hashable, Sendable {
  public var symbol: String
  public var text: String

  public init(symbol: String, text: String) {
    self.symbol = symbol
    self.text = text
  }

  /// `nil` for commands that aren't worth a line of their own: moves, waits and housekeeping.
  public init?(_ command: Command) {
    switch command {
    case .move, .wait, .cancelConfirm, .clear, .done:
      return nil
    case .click(let click):
      let what: String =
        switch (click.button, click.count) {
        case (.right, _): "Right-clicked"
        case (.middle, _): "Middle-clicked"
        case (.left, 2): "Double-clicked"
        case (.left, 3...): "Triple-clicked"
        case (.left, _): "Clicked"
        }
      self.init(symbol: click.count > 1 ? "cursorarrow.click.2" : "cursorarrow.click", text: what)
    case .drag:
      self.init(symbol: "hand.draw", text: "Dragged")
    case .scroll(let scroll):
      let direction =
        abs(scroll.dy) >= abs(scroll.dx)
        ? (scroll.dy >= 0 ? "down" : "up") : (scroll.dx >= 0 ? "right" : "left")
      self.init(symbol: "scroll", text: "Scrolled \(direction)")
    case .type(let text):
      self.init(symbol: "keyboard", text: "Typed “\(Self.shortened(text))”")
    case .key(let chord):
      self.init(symbol: "command", text: "Pressed \(Self.display(chord))")
    case .hold(let target):
      self.init(symbol: "hand.point.down", text: "Held \(Self.display(target))")
    case .release(let target):
      self.init(symbol: "hand.point.up", text: "Let go of \(Self.display(target))")
    case .confirm(let confirm):
      self.init(symbol: "hand.raised", text: "Asked before: \(confirm.label)")
    case .label, .pen, .mark:
      self.init(symbol: "pencil.and.scribble", text: "Pointed something out")
    case .zoom:
      self.init(symbol: "plus.magnifyingglass", text: "Looked closer")
    }
  }

  static func shortened(_ text: String, limit: Int = 60) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ⏎ ")
    return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
  }

  /// A chord the way macOS menus write it, e.g. ⇧⌘4.
  static func display(_ chord: KeyChord) -> String {
    var text = ""
    if chord.modifiers.contains(.function) { text += "fn " }
    if chord.modifiers.contains(.control) { text += "⌃" }
    if chord.modifiers.contains(.option) { text += "⌥" }
    if chord.modifiers.contains(.shift) { text += "⇧" }
    if chord.modifiers.contains(.command) { text += "⌘" }
    if let key = chord.key { text += display(key) }
    return text
  }

  private static func display(_ target: Command.HoldTarget) -> String {
    switch target {
    case .key(let chord): return display(chord)
    case .mouse(let button): return button == .left ? "the mouse button" : "the \(button.rawValue) mouse button"
    }
  }

  private static func display(_ key: Key) -> String {
    let symbols: [String: String] = [
      "space": "Space", "tab": "⇥", "enter": "↩", "escape": "⎋", "backspace": "⌫",
      "forwarddelete": "⌦", "up": "↑", "down": "↓", "left": "←", "right": "→", "home": "↖",
      "end": "↘", "pageup": "⇞", "pagedown": "⇟", "minus": "-", "equal": "=", "comma": ",",
      "period": ".", "slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'", "grave": "`",
      "leftbracket": "[", "rightbracket": "]", "plus": "+",
    ]
    return symbols[key.name] ?? key.name.uppercased()
  }
}

/// The confirm countdown that is running, for the Go ahead / Cancel card.
public struct PendingConfirm: Hashable, Sendable {
  public var label: String
  public var milliseconds: Int
  public var armedAt: Date

  public init(label: String, milliseconds: Int, armedAt: Date) {
    self.label = label
    self.milliseconds = milliseconds
    self.armedAt = armedAt
  }

  public var deadline: Date {
    armedAt.addingTimeInterval(Double(milliseconds) / 1000)
  }
}
