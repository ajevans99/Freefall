/// A point in "picture space": pixel coordinates of the downscaled screen image the model sees.
/// The origin is the top-left corner; x grows right and y grows down.
public struct PicturePoint: Hashable, Sendable, Codable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

public struct PictureSize: Hashable, Sendable, Codable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

public struct PictureRect: Hashable, Sendable, Codable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var center: PicturePoint {
    PicturePoint(x: x + width / 2, y: y + height / 2)
  }
}

public enum MouseButton: String, Hashable, Sendable, Codable, CaseIterable {
  case left
  case right
  case middle
}

/// Colors available to overlay commands. `accent` follows the user's system accent color.
public enum OverlayColor: String, Hashable, Sendable, Codable, CaseIterable {
  case accent
  case red
  case orange
  case yellow
  case green
  case cyan
  case blue
  case purple
  case pink
  case white
  case black
  case gray
}

public struct KeyModifiers: OptionSet, Hashable, Sendable, Codable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let command = KeyModifiers(rawValue: 1 << 0)
  public static let control = KeyModifiers(rawValue: 1 << 1)
  public static let option = KeyModifiers(rawValue: 1 << 2)
  public static let shift = KeyModifiers(rawValue: 1 << 3)
  public static let function = KeyModifiers(rawValue: 1 << 4)

  /// Canonical names in the order they are written in a chord.
  static let named: [(name: String, modifier: KeyModifiers)] = [
    ("cmd", .command),
    ("ctrl", .control),
    ("option", .option),
    ("shift", .shift),
    ("fn", .function),
  ]

  static let aliases: [String: KeyModifiers] = [
    "cmd": .command, "command": .command, "meta": .command,
    "ctrl": .control, "control": .control,
    "opt": .option, "option": .option, "alt": .option,
    "shift": .shift,
    "fn": .function, "function": .function,
  ]
}

/// A non-modifier key, identified by a lowercase name such as `a`, `4`, `enter`, `f5` or `leftbracket`.
public struct Key: Hashable, Sendable, Codable {
  public let name: String

  public init?(name: String) {
    let name = name.lowercased()
    guard let canonical = Key.aliases[name] ?? (Key.known.contains(name) ? name : nil) else {
      return nil
    }
    self.name = canonical
  }

  static let letters = Set("abcdefghijklmnopqrstuvwxyz".map(String.init))
  static let digits = Set("0123456789".map(String.init))
  static let functionKeys = Set((1...20).map { "f\($0)" })
  static let named: Set<String> = [
    "space", "tab", "enter", "escape", "backspace", "forwarddelete",
    "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
    "minus", "equal", "comma", "period", "slash", "backslash", "semicolon",
    "quote", "grave", "leftbracket", "rightbracket", "plus",
  ]
  public static let known = letters.union(digits).union(functionKeys).union(named)
  static let aliases: [String: String] = [
    "return": "enter", "esc": "escape", "delete": "backspace", "del": "backspace",
    "pgup": "pageup", "pgdn": "pagedown",
  ]
}

/// A key press: any number of modifiers plus an optional key. A chord with no key is
/// modifier-only, which is valid for `hold`/`release`/`key shift`.
public struct KeyChord: Hashable, Sendable, Codable {
  public var modifiers: KeyModifiers
  public var key: Key?

  public init(modifiers: KeyModifiers = [], key: Key? = nil) {
    self.modifiers = modifiers
    self.key = key
  }

  /// Named system shortcuts that expand to chords at parse time.
  static let shortcuts: [String: KeyChord] = [
    "spotlight": KeyChord(modifiers: .command, key: Key(name: "space")),
    "space_left": KeyChord(modifiers: .control, key: Key(name: "left")),
    "space_right": KeyChord(modifiers: .control, key: Key(name: "right")),
    "mission_control": KeyChord(modifiers: .control, key: Key(name: "up")),
  ]

  public static let shortcutNames = shortcuts.keys.sorted()

  /// Parses `cmd+shift+4`, `enter`, `shift`, or a named shortcut such as `spotlight`.
  public init?(parsing text: String) {
    let text = text.lowercased()
    if let shortcut = KeyChord.shortcuts[text] {
      self = shortcut
      return
    }
    // A trailing "+" would otherwise be lost by the split below, so it is not supported; use "plus".
    let parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    guard !parts.isEmpty, !parts.contains("") else { return nil }
    var modifiers: KeyModifiers = []
    var key: Key?
    for (index, part) in parts.enumerated() {
      if let modifier = KeyModifiers.aliases[part] {
        modifiers.insert(modifier)
      } else if index == parts.count - 1, let parsed = Key(name: part) {
        key = parsed
      } else {
        return nil
      }
    }
    self.init(modifiers: modifiers, key: key)
  }

  /// Canonical text, e.g. `cmd+shift+4`.
  public var text: String {
    var parts = KeyModifiers.named.filter { modifiers.contains($0.modifier) }.map(\.name)
    if let key { parts.append(key.name) }
    return parts.joined(separator: "+")
  }
}
