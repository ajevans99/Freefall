/// Machine-readable description of the command language. The model-facing reference, the
/// documentation and the tests are all generated from this table, so they cannot drift apart.
public struct CommandSpec: Hashable, Sendable {
  public var verb: String
  public var usage: [String]
  public var summary: String
  public var examples: [String]
}

public enum CommandReference {
  public static let specs: [CommandSpec] = [
    CommandSpec(
      verb: "move",
      usage: ["move X Y", "move +DX -DY"],
      summary:
        "Move the pointer. Plain numbers are an absolute position in picture pixels. Numbers that both carry an explicit sign are an offset from the current position.",
      examples: ["move 640 360", "move +40 -12"]
    ),
    CommandSpec(
      verb: "click",
      usage: ["click [left|right|middle|double|triple] [X Y]"],
      summary: "Click at the current pointer position, or at X Y when given.",
      examples: ["click", "click 640 360", "click right 200 90", "click double 410 300"]
    ),
    CommandSpec(
      verb: "drag",
      usage: ["drag [X1 Y1] X2 Y2"],
      summary:
        "Press the left button at X1 Y1 (default: the current position), move to X2 Y2 and release.",
      examples: ["drag 300 200 520 200", "drag 900 400"]
    ),
    CommandSpec(
      verb: "scroll",
      usage: ["scroll [DX] DY [at X Y]"],
      summary:
        "Scroll the wheel by a number of lines. Positive DY scrolls down and positive DX scrolls right. With `at`, the pointer moves there first.",
      examples: ["scroll 5", "scroll 0 -3 at 640 360", "scroll 2 0"]
    ),
    CommandSpec(
      verb: "type",
      usage: ["type \"text\""],
      summary:
        "Type literal text into the focused field. Quote the text and escape quotes and backslashes with a backslash. Use `key enter` to press Return.",
      examples: ["type \"hello world\"", "type \"she said \\\"hi\\\"\""]
    ),
    CommandSpec(
      verb: "key",
      usage: ["key CHORD"],
      summary:
        "Press and release a key or a chord. Modifiers are cmd, ctrl, option, shift and fn, joined with +. Keys are letters, digits, enter, tab, space, escape, backspace, forwarddelete, up, down, left, right, home, end, pageup, pagedown, f1 to f20, and minus, equal, comma, period, slash, backslash, semicolon, quote, grave, leftbracket, rightbracket, plus. Shortcuts: \(KeyChord.shortcutNames.joined(separator: ", ")).",
      examples: ["key enter", "key cmd+c", "key cmd+shift+4", "key spotlight"]
    ),
    CommandSpec(
      verb: "hold",
      usage: ["hold KEY", "hold mouse [left|right|middle]"],
      summary:
        "Press a key or mouse button and keep it down until `release`. Held input is released automatically when the task ends or the user takes over.",
      examples: ["hold shift", "hold mouse"]
    ),
    CommandSpec(
      verb: "release",
      usage: ["release KEY", "release mouse [left|right|middle]"],
      summary: "Release a key or mouse button that was held.",
      examples: ["release shift", "release mouse"]
    ),
    CommandSpec(
      verb: "wait",
      usage: ["wait MS"],
      summary:
        "Pause before the next command. Accepts 500, 500ms or 1.5s, up to 60 seconds. Use it to let a page or animation settle.",
      examples: ["wait 500", "wait 1.5s"]
    ),
    CommandSpec(
      verb: "confirm",
      usage: ["confirm \"label\" MS : ACTION", "confirm cancel"],
      summary:
        "Show a visible countdown of MS milliseconds (500 to 30000) and run ACTION when it ends. The user can press Tab to proceed immediately, or press Escape or move the mouse to cancel. Always use this before anything consequential: sending, buying, posting, deleting, or closing without saving. ACTION is one of move, click, drag, scroll, type or key. `confirm cancel` dismisses a pending confirmation.",
      examples: ["confirm \"Send the message\" 3000 : click 812 604", "confirm cancel"]
    ),
    CommandSpec(
      verb: "label",
      usage: ["label X Y \"text\" [color]"],
      summary: "Draw a short text label on the screen overlay at X Y.",
      examples: ["label 400 300 \"Here\"", "label 400 300 \"Here\" red"]
    ),
    CommandSpec(
      verb: "pen",
      usage: ["pen X1 Y1 X2 Y2 … [color]"],
      summary: "Draw a freehand stroke through the points on the screen overlay.",
      examples: ["pen 100 100 200 120 300 100", "pen 100 100 300 100 green"]
    ),
    CommandSpec(
      verb: "mark",
      usage: ["mark X Y W H [color]"],
      summary: "Highlight a rectangle on the screen overlay, like a marker.",
      examples: ["mark 100 80 240 40", "mark 100 80 240 40 yellow"]
    ),
    CommandSpec(
      verb: "clear",
      usage: ["clear"],
      summary: "Remove every label, stroke and mark from the overlay.",
      examples: ["clear"]
    ),
    CommandSpec(
      verb: "zoom",
      usage: ["zoom X Y W H"],
      summary:
        "Ask to see a rectangle of the screen at full resolution. The crop arrives with the next screenshot. Use it to read small text.",
      examples: ["zoom 100 80 320 180"]
    ),
    CommandSpec(
      verb: "done",
      usage: ["done [\"message\"]"],
      summary:
        "End the task. The optional message is shown to the user. Without `done`, Freefall shows you the next screenshot and you continue.",
      examples: ["done", "done \"Opened the settings page\""]
    ),
  ]

  /// Colors accepted by overlay commands, for the reference text.
  public static var colorNames: [String] {
    OverlayColor.allCases.map(\.rawValue)
  }

  /// A compact reference suitable for a model prompt.
  public static var promptText: String {
    var lines: [String] = []
    for spec in specs {
      for usage in spec.usage {
        lines.append(usage)
      }
      lines.append("    \(spec.summary)")
    }
    lines.append("Colors: \(colorNames.joined(separator: ", ")).")
    return lines.joined(separator: "\n")
  }

  /// Markdown for `docs/COMMAND_LANGUAGE.md`.
  public static var markdown: String {
    var lines: [String] = []
    for spec in specs {
      lines.append("### `\(spec.verb)`")
      lines.append("")
      lines.append("```")
      lines.append(contentsOf: spec.usage)
      lines.append("```")
      lines.append("")
      lines.append(spec.summary)
      lines.append("")
      lines.append("Examples:")
      lines.append("")
      lines.append("```")
      lines.append(contentsOf: spec.examples)
      lines.append("```")
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }
}
