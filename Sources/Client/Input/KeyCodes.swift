import CommandLanguage

/// Virtual key codes for a US ANSI layout. Text typed with `type "…"` does not go through this
/// table (it is sent as Unicode), so only `key` chords are layout-dependent.
enum KeyCodes {
  struct Resolved: Hashable {
    var code: UInt16
    /// Modifiers the key itself implies, such as shift for `plus`.
    var implicitModifiers: KeyModifiers = []
  }

  static func resolve(_ key: Key) -> Resolved? {
    if key.name == "plus" { return Resolved(code: 24, implicitModifiers: .shift) }
    guard let code = table[key.name] else { return nil }
    return Resolved(code: code)
  }

  /// Key code of the physical modifier key, left-hand variant.
  static func code(for modifier: KeyModifiers) -> UInt16? {
    switch modifier {
    case .command: return 55
    case .shift: return 56
    case .option: return 58
    case .control: return 59
    case .function: return 63
    default: return nil
    }
  }

  /// Modifiers in the order they are pressed.
  static let modifierOrder: [KeyModifiers] = [.control, .option, .shift, .command, .function]

  static let returnKey: UInt16 = 36
  static let tabKey: UInt16 = 48
  static let escapeKey: UInt16 = 53

  private static let table: [String: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
    "6": 22, "5": 23, "equal": 24, "9": 25, "7": 26, "minus": 27, "8": 28, "0": 29,
    "rightbracket": 30, "o": 31, "u": 32, "leftbracket": 33, "i": 34, "p": 35, "enter": 36,
    "l": 37, "j": 38, "quote": 39, "k": 40, "semicolon": 41, "backslash": 42, "comma": 43,
    "slash": 44, "n": 45, "m": 46, "period": 47, "tab": 48, "space": 49, "grave": 50,
    "backspace": 51, "escape": 53, "forwarddelete": 117,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
    "f9": 101, "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113,
    "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
    "home": 115, "pageup": 116, "end": 119, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126,
  ]
}
