extension Command {
  /// Parses a single command line. Blank lines and comments are not commands; use `StreamParser`
  /// to process model output, which skips them.
  public init(parsing line: String) throws(ParseError) {
    let trimmed = line.trimmingWhitespace()
    do {
      let tokens = try tokenize(trimmed)
      self = try Command.parse(tokens: tokens, isNested: false)
    } catch let failure as SyntaxFailure {
      throw ParseError(line: trimmed, message: failure.message)
    } catch {
      throw ParseError(line: trimmed, message: "\(error)")
    }
  }

  public static let verbs: [String] = [
    "move", "click", "drag", "scroll", "type", "key", "hold", "release", "wait", "confirm",
    "label", "pen", "mark", "clear", "zoom", "done",
  ]

  /// Actions that a `confirm` may wrap.
  private static let confirmable: Set<String> = ["move", "click", "drag", "scroll", "type", "key"]

  private static let maxCoordinate = 100_000.0
  private static let maxPenPoints = 512
  private static let waitRange = 0...60_000
  private static let confirmRange = 500...30_000

  private static func parse(tokens: [Token], isNested: Bool) throws -> Command {
    var arguments = Arguments(tokens: tokens)
    guard let first = arguments.next() else {
      throw SyntaxFailure(message: "Empty command")
    }
    guard case .word(let rawVerb) = first else {
      throw SyntaxFailure(message: "Expected a command name")
    }
    let verb = rawVerb.lowercased()
    guard verbs.contains(verb) else {
      throw SyntaxFailure(
        message: "Unknown command \"\(rawVerb)\". Valid commands: \(verbs.joined(separator: ", "))"
      )
    }
    if isNested, !confirmable.contains(verb) {
      throw SyntaxFailure(message: "confirm can only wrap move, click, drag, scroll, type or key")
    }

    let command: Command
    switch verb {
    case "move":
      let x = try arguments.number("x")
      let y = try arguments.number("y")
      switch (x.isSigned, y.isSigned) {
      case (false, false):
        command = .move(.absolute(PicturePoint(x: x.value, y: y.value)))
      case (true, true):
        command = .move(.relative(dx: x.value, dy: y.value))
      default:
        throw SyntaxFailure(
          message: "move needs two absolute coordinates or two signed offsets like +10 -5"
        )
      }

    case "click":
      var click = Click()
      if let word = arguments.peekWord()?.lowercased() {
        switch word {
        case "left", "right", "middle":
          click.button = MouseButton(rawValue: word)!
          arguments.advance()
        case "double":
          click.count = 2
          arguments.advance()
        case "triple":
          click.count = 3
          arguments.advance()
        default:
          break
        }
      }
      if !arguments.isAtEnd {
        click.at = try arguments.point()
      }
      command = .click(click)

    case "drag":
      let first = try arguments.point()
      if arguments.isAtEnd {
        command = .drag(Drag(to: first))
      } else {
        command = .drag(Drag(from: first, to: try arguments.point()))
      }

    case "scroll":
      let first = try arguments.signedNumber("dy")
      var scroll = Scroll(dy: first)
      if let second = try arguments.optionalSignedNumber() {
        scroll = Scroll(dx: first, dy: second)
      }
      if arguments.peekWord()?.lowercased() == "at" {
        arguments.advance()
        scroll.at = try arguments.point()
      }
      command = .scroll(scroll)

    case "type":
      command = .type(try arguments.string("text"))

    case "key":
      command = .key(try arguments.chord())

    case "hold":
      command = .hold(try arguments.holdTarget())

    case "release":
      command = .release(try arguments.holdTarget())

    case "wait":
      let milliseconds = try arguments.duration("duration")
      guard waitRange.contains(milliseconds) else {
        throw SyntaxFailure(message: "wait must be between 0 and 60000 ms")
      }
      command = .wait(milliseconds: milliseconds)

    case "confirm":
      if arguments.peekWord()?.lowercased() == "cancel" {
        arguments.advance()
        command = .cancelConfirm
        break
      }
      let label = try arguments.string("label")
      let milliseconds = try arguments.duration("countdown")
      guard confirmRange.contains(milliseconds) else {
        throw SyntaxFailure(message: "confirm countdown must be between 500 and 30000 ms")
      }
      guard arguments.consumeColon() else {
        throw SyntaxFailure(message: "confirm needs ': <action>' after the countdown")
      }
      let action = try parse(tokens: arguments.remaining(), isNested: true)
      return .confirm(Confirm(label: label, milliseconds: milliseconds, action: action))

    case "label":
      let point = try arguments.point()
      let text = try arguments.string("text")
      command = .label(Label(at: point, text: text, color: try arguments.optionalColor()))

    case "pen":
      var values: [Double] = []
      while let number = try arguments.optionalUnsignedNumber() {
        values.append(number)
      }
      guard values.count >= 4, values.count.isMultiple(of: 2) else {
        throw SyntaxFailure(message: "pen needs at least two x y points")
      }
      guard values.count / 2 <= maxPenPoints else {
        throw SyntaxFailure(message: "pen accepts at most \(maxPenPoints) points")
      }
      let points = stride(from: 0, to: values.count, by: 2).map {
        PicturePoint(x: values[$0], y: values[$0 + 1])
      }
      command = .pen(Pen(points: points, color: try arguments.optionalColor()))

    case "mark":
      let rect = try arguments.rect()
      command = .mark(Mark(rect: rect, color: try arguments.optionalColor()))

    case "clear":
      command = .clear

    case "zoom":
      command = .zoom(try arguments.rect())

    case "done":
      if arguments.isAtEnd {
        command = .done(message: nil)
      } else {
        command = .done(message: try arguments.string("message"))
      }

    default:
      throw SyntaxFailure(message: "Unknown command \"\(rawVerb)\"")
    }

    guard arguments.isAtEnd else {
      throw SyntaxFailure(message: "Unexpected extra arguments after \(verb)")
    }
    return command
  }

  fileprivate static func validated(coordinate: Double) throws -> Double {
    guard coordinate.isFinite, abs(coordinate) <= maxCoordinate else {
      throw SyntaxFailure(message: "Coordinate out of range")
    }
    return coordinate
  }
}

private struct Arguments {
  var tokens: [Token]
  var index = 0

  init(tokens: [Token]) {
    self.tokens = tokens
  }

  var isAtEnd: Bool { index >= tokens.count }

  mutating func next() -> Token? {
    guard index < tokens.count else { return nil }
    defer { index += 1 }
    return tokens[index]
  }

  mutating func advance() {
    index += 1
  }

  func peekWord() -> String? {
    guard index < tokens.count, case .word(let word) = tokens[index] else { return nil }
    return word
  }

  mutating func consumeColon() -> Bool {
    guard index < tokens.count, tokens[index] == .colon else { return false }
    index += 1
    return true
  }

  mutating func remaining() -> [Token] {
    defer { index = tokens.count }
    return Array(tokens[index...])
  }

  mutating func word(_ name: String) throws -> String {
    guard let token = next() else {
      throw SyntaxFailure(message: "Missing \(name)")
    }
    guard case .word(let word) = token else {
      throw SyntaxFailure(message: "Expected \(name)")
    }
    return word
  }

  mutating func string(_ name: String) throws -> String {
    guard let token = next() else {
      throw SyntaxFailure(message: "Missing \(name) (a double-quoted string)")
    }
    guard case .string(let string) = token else {
      throw SyntaxFailure(message: "Expected \(name) as a double-quoted string")
    }
    return string
  }

  /// A number plus whether it was written with an explicit `+` or `-`.
  mutating func number(_ name: String) throws -> (value: Double, isSigned: Bool) {
    let text = try word(name)
    guard let parsed = Arguments.parseNumber(text) else {
      throw SyntaxFailure(message: "Expected \(name) to be a number, got \"\(text)\"")
    }
    return (try Command.validated(coordinate: parsed.value), parsed.isSigned)
  }

  mutating func signedNumber(_ name: String) throws -> Double {
    try number(name).value
  }

  mutating func optionalSignedNumber() throws -> Double? {
    guard let text = peekWord(), let parsed = Arguments.parseNumber(text) else { return nil }
    advance()
    return try Command.validated(coordinate: parsed.value)
  }

  /// Reads a number only if it is written without a sign.
  mutating func optionalUnsignedNumber() throws -> Double? {
    guard let text = peekWord(), let parsed = Arguments.parseNumber(text) else { return nil }
    guard !parsed.isSigned else {
      throw SyntaxFailure(message: "Coordinates must be absolute, without a + or - sign")
    }
    advance()
    return try Command.validated(coordinate: parsed.value)
  }

  mutating func unsignedNumber(_ name: String) throws -> Double {
    let parsed = try number(name)
    guard !parsed.isSigned else {
      throw SyntaxFailure(message: "\(name) must be absolute, without a + or - sign")
    }
    return parsed.value
  }

  mutating func point() throws -> PicturePoint {
    let x = try unsignedNumber("x")
    let y = try unsignedNumber("y")
    return PicturePoint(x: x, y: y)
  }

  mutating func rect() throws -> PictureRect {
    let x = try unsignedNumber("x")
    let y = try unsignedNumber("y")
    let width = try unsignedNumber("width")
    let height = try unsignedNumber("height")
    guard width > 0, height > 0 else {
      throw SyntaxFailure(message: "width and height must be greater than 0")
    }
    return PictureRect(x: x, y: y, width: width, height: height)
  }

  mutating func duration(_ name: String) throws -> Int {
    let text = try word(name).lowercased()
    var digits = text
    var multiplier = 1.0
    if digits.hasSuffix("ms") {
      digits.removeLast(2)
    } else if digits.hasSuffix("s") {
      digits.removeLast()
      multiplier = 1000
    }
    guard let value = Double(digits), value.isFinite, value >= 0, value <= 1_000_000 else {
      throw SyntaxFailure(message: "Expected \(name) in milliseconds, like 500, 500ms or 1.5s")
    }
    return Int((value * multiplier).rounded())
  }

  mutating func chord() throws -> KeyChord {
    let text = try word("key")
    guard let chord = KeyChord(parsing: text) else {
      throw SyntaxFailure(
        message:
          "Unknown key \"\(text)\". Use names like enter, tab, escape, f5, a, 4, combined as cmd+shift+4, or one of: \(KeyChord.shortcutNames.joined(separator: ", "))"
      )
    }
    return chord
  }

  mutating func holdTarget() throws -> Command.HoldTarget {
    if peekWord()?.lowercased() == "mouse" {
      advance()
      guard let word = peekWord()?.lowercased() else { return .mouse(.left) }
      guard let button = MouseButton(rawValue: word) else {
        throw SyntaxFailure(message: "Expected left, right or middle after mouse")
      }
      advance()
      return .mouse(button)
    }
    return .key(try chord())
  }

  mutating func optionalColor() throws -> OverlayColor {
    guard let word = peekWord()?.lowercased() else { return .accent }
    let name = word == "grey" ? "gray" : word
    guard let color = OverlayColor(rawValue: name) else {
      throw SyntaxFailure(
        message:
          "Unknown color \"\(word)\". Colors: \(OverlayColor.allCases.map(\.rawValue).joined(separator: ", "))"
      )
    }
    advance()
    return color
  }

  static func parseNumber(_ text: String) -> (value: Double, isSigned: Bool)? {
    var text = text
    if text.hasSuffix(",") { text.removeLast() }
    guard let first = text.first, first == "+" || first == "-" || first == "." || first.isNumber
    else { return nil }
    guard let value = Double(text), value.isFinite else { return nil }
    return (value, first == "+" || first == "-")
  }
}

extension String {
  func trimmingWhitespace() -> String {
    var scalars = Substring(self).unicodeScalars
    while let first = scalars.first, first.properties.isWhitespace { scalars.removeFirst() }
    while let last = scalars.last, last.properties.isWhitespace { scalars.removeLast() }
    return String(scalars)
  }
}
