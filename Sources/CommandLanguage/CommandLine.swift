extension Command {
  /// The canonical one-line text for this command. `Command(parsing: command.line)` round-trips.
  public var line: String {
    switch self {
    case .move(.absolute(let point)):
      return "move \(point.text)"
    case .move(.relative(let dx, let dy)):
      return "move \(Command.signed(dx)) \(Command.signed(dy))"
    case .click(let click):
      var parts = ["click"]
      switch (click.button, click.count) {
      case (.left, 1): break
      case (.left, 2): parts.append("double")
      case (.left, 3): parts.append("triple")
      case (let button, _): parts.append(button.rawValue)
      }
      if let at = click.at { parts.append(at.text) }
      return parts.joined(separator: " ")
    case .drag(let drag):
      return ["drag", drag.from?.text, drag.to.text].compactMap { $0 }.joined(separator: " ")
    case .scroll(let scroll):
      var text = "scroll \(Command.number(scroll.dx)) \(Command.number(scroll.dy))"
      if let at = scroll.at { text += " at \(at.text)" }
      return text
    case .type(let text):
      return "type \(Command.quoted(text))"
    case .key(let chord):
      return "key \(chord.text)"
    case .hold(let target):
      return "hold \(target.text)"
    case .release(let target):
      return "release \(target.text)"
    case .wait(let milliseconds):
      return "wait \(milliseconds)"
    case .confirm(let confirm):
      return "confirm \(Command.quoted(confirm.label)) \(confirm.milliseconds) : \(confirm.action.line)"
    case .cancelConfirm:
      return "confirm cancel"
    case .label(let label):
      return "label \(label.at.text) \(Command.quoted(label.text))\(label.color.suffix)"
    case .pen(let pen):
      return "pen \(pen.points.map(\.text).joined(separator: " "))\(pen.color.suffix)"
    case .mark(let mark):
      let r = mark.rect
      let rect = [r.x, r.y, r.width, r.height].map(Command.number).joined(separator: " ")
      return "mark \(rect)\(mark.color.suffix)"
    case .clear:
      return "clear"
    case .zoom(let r):
      return "zoom " + [r.x, r.y, r.width, r.height].map(Command.number).joined(separator: " ")
    case .done(let message):
      return message.map { "done \(Command.quoted($0))" } ?? "done"
    }
  }

  static func number(_ value: Double) -> String {
    if value == value.rounded(), abs(value) < 1e9 {
      return String(Int(value))
    }
    return String(value)
  }

  static func signed(_ value: Double) -> String {
    (value < 0 ? "-" : "+") + number(abs(value))
  }

  static func quoted(_ text: String) -> String {
    var result = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": result += "\\\""
      case "\\": result += "\\\\"
      case "\n": result += "\\n"
      case "\t": result += "\\t"
      case "\r": result += "\\r"
      default: result.unicodeScalars.append(scalar)
      }
    }
    return result + "\""
  }
}

extension PicturePoint {
  fileprivate var text: String {
    "\(Command.number(x)) \(Command.number(y))"
  }
}

extension Command.HoldTarget {
  fileprivate var text: String {
    switch self {
    case .key(let chord): return chord.text
    case .mouse(.left): return "mouse"
    case .mouse(let button): return "mouse \(button.rawValue)"
    }
  }
}

extension OverlayColor {
  fileprivate var suffix: String {
    self == .accent ? "" : " \(rawValue)"
  }
}
