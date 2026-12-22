import CommandLanguage
import CustomDump
import Foundation
import Testing

@Suite struct CommandParsingTests {
  @Test func move() throws {
    expectNoDifference(
      try Command(parsing: "move 640 360"), .move(.absolute(PicturePoint(x: 640, y: 360))))
    expectNoDifference(
      try Command(parsing: "MOVE 12.5, 7"), .move(.absolute(PicturePoint(x: 12.5, y: 7))))
    expectNoDifference(try Command(parsing: "move +40 -12"), .move(.relative(dx: 40, dy: -12)))
    expectNoDifference(try Command(parsing: "move -0 +0"), .move(.relative(dx: 0, dy: 0)))
  }

  @Test func moveRejectsMixedAndBadNumbers() {
    for line in ["move 10 -5", "move +10 5", "move 10", "move a b", "move 1 2 3", "move nan 1"] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func click() throws {
    expectNoDifference(try Command(parsing: "click"), .click(.init()))
    expectNoDifference(
      try Command(parsing: "click 10 20"), .click(.init(at: PicturePoint(x: 10, y: 20))))
    expectNoDifference(
      try Command(parsing: "click right 10 20"),
      .click(.init(button: .right, at: PicturePoint(x: 10, y: 20))))
    expectNoDifference(try Command(parsing: "click double"), .click(.init(count: 2)))
    expectNoDifference(
      try Command(parsing: "Click Triple 1 2"),
      .click(.init(count: 3, at: PicturePoint(x: 1, y: 2))))
    #expect(throws: ParseError.self) { try Command(parsing: "click +1 +2") }
    #expect(throws: ParseError.self) { try Command(parsing: "click 5") }
  }

  @Test func drag() throws {
    expectNoDifference(try Command(parsing: "drag 5 6"), .drag(.init(to: PicturePoint(x: 5, y: 6))))
    expectNoDifference(
      try Command(parsing: "drag 1 2 3 4"),
      .drag(.init(from: PicturePoint(x: 1, y: 2), to: PicturePoint(x: 3, y: 4))))
  }

  @Test func scroll() throws {
    expectNoDifference(try Command(parsing: "scroll 5"), .scroll(.init(dy: 5)))
    expectNoDifference(try Command(parsing: "scroll 2 -3"), .scroll(.init(dx: 2, dy: -3)))
    expectNoDifference(
      try Command(parsing: "scroll 0 -3 at 640 360"),
      .scroll(.init(dx: 0, dy: -3, at: PicturePoint(x: 640, y: 360))))
  }

  @Test func typeAndEscapes() throws {
    expectNoDifference(try Command(parsing: #"type "hello world""#), .type("hello world"))
    expectNoDifference(try Command(parsing: #"type "a \"b\" \\ \n\t""#), .type("a \"b\" \\ \n\t"))
    expectNoDifference(try Command(parsing: #"type "colon: inside""#), .type("colon: inside"))
    expectNoDifference(try Command(parsing: #"type "héllo 🌍""#), .type("héllo 🌍"))
    for line in [#"type hello"#, #"type "open"#, #"type "a\qb""#, #"type "a"b"#, "type"] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func keys() throws {
    expectNoDifference(
      try Command(parsing: "key cmd+shift+4"),
      .key(KeyChord(modifiers: [.command, .shift], key: Key(name: "4"))))
    expectNoDifference(try Command(parsing: "key Return"), .key(KeyChord(key: Key(name: "enter"))))
    expectNoDifference(
      try Command(parsing: "key opt+delete"),
      .key(KeyChord(modifiers: .option, key: Key(name: "backspace"))))
    expectNoDifference(
      try Command(parsing: "key spotlight"),
      .key(KeyChord(modifiers: .command, key: Key(name: "space"))))
    expectNoDifference(try Command(parsing: "key shift"), .key(KeyChord(modifiers: .shift)))
    for line in ["key", "key cmd+", "key banana", "key cmd+shift+4+5", "key f21"] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func holdAndRelease() throws {
    expectNoDifference(
      try Command(parsing: "hold shift"), .hold(.key(KeyChord(modifiers: .shift))))
    expectNoDifference(try Command(parsing: "hold mouse"), .hold(.mouse(.left)))
    expectNoDifference(try Command(parsing: "release mouse right"), .release(.mouse(.right)))
    #expect(throws: ParseError.self) { try Command(parsing: "hold mouse banana") }
  }

  @Test func wait() throws {
    expectNoDifference(try Command(parsing: "wait 500"), .wait(milliseconds: 500))
    expectNoDifference(try Command(parsing: "wait 250ms"), .wait(milliseconds: 250))
    expectNoDifference(try Command(parsing: "wait 1.5s"), .wait(milliseconds: 1500))
    for line in ["wait", "wait -5", "wait 61s", "wait soon"] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func confirm() throws {
    expectNoDifference(
      try Command(parsing: #"confirm "Send it" 3000 : click 812 604"#),
      .confirm(
        .init(
          label: "Send it", milliseconds: 3000,
          action: .click(.init(at: PicturePoint(x: 812, y: 604))))))
    expectNoDifference(
      try Command(parsing: #"confirm "Send: now" 2s: key cmd+enter"#),
      .confirm(
        .init(
          label: "Send: now", milliseconds: 2000,
          action: .key(KeyChord(modifiers: .command, key: Key(name: "enter"))))))
    expectNoDifference(try Command(parsing: "confirm cancel"), .cancelConfirm)
  }

  @Test func confirmRejectsInvalidForms() {
    for line in [
      #"confirm "x" 3000"#,
      #"confirm "x" 100 : click"#,
      #"confirm "x" 99999 : click"#,
      #"confirm "x" 3000 :"#,
      #"confirm "x" 3000 : wait 100"#,
      #"confirm "x" 3000 : confirm "y" 3000 : click"#,
      #"confirm "x" 3000 : label 1 1 "a""#,
      "confirm 3000 : click",
    ] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func overlay() throws {
    expectNoDifference(
      try Command(parsing: #"label 400 300 "Here""#),
      .label(.init(at: PicturePoint(x: 400, y: 300), text: "Here")))
    expectNoDifference(
      try Command(parsing: #"label 400 300 "Here" Grey"#),
      .label(.init(at: PicturePoint(x: 400, y: 300), text: "Here", color: .gray)))
    expectNoDifference(
      try Command(parsing: "pen 1 2 3 4 5 6 green"),
      .pen(
        .init(
          points: [PicturePoint(x: 1, y: 2), PicturePoint(x: 3, y: 4), PicturePoint(x: 5, y: 6)],
          color: .green)))
    expectNoDifference(
      try Command(parsing: "mark 10 20 30 40"),
      .mark(.init(rect: PictureRect(x: 10, y: 20, width: 30, height: 40))))
    expectNoDifference(try Command(parsing: "clear"), .clear)
    for line in [
      "pen 1 2", "pen 1 2 3", "pen 1 2 +3 +4", "mark 1 2 0 5", "label 1 2 hi",
      #"label 1 2 "hi" chartreuse"#, "clear now",
    ] {
      #expect(throws: ParseError.self, "\(line)") { try Command(parsing: line) }
    }
  }

  @Test func zoomAndDone() throws {
    expectNoDifference(
      try Command(parsing: "zoom 1 2 30 40"), .zoom(PictureRect(x: 1, y: 2, width: 30, height: 40)))
    expectNoDifference(try Command(parsing: "done"), .done(message: nil))
    expectNoDifference(try Command(parsing: #"done "All set""#), .done(message: "All set"))
    #expect(throws: ParseError.self) { try Command(parsing: "zoom 1 2 3") }
  }

  @Test func unknownVerbListsValidCommands() {
    do {
      _ = try Command(parsing: "jump 1 2")
      Issue.record("expected an error")
    } catch {
      #expect(error.message.contains("Unknown command \"jump\""))
      #expect(error.message.contains("click"))
      #expect(error.line == "jump 1 2")
    }
  }

  @Test func everySpecExampleParsesAndRoundTrips() throws {
    var verbs: Set<String> = []
    for spec in CommandReference.specs {
      verbs.insert(spec.verb)
      #expect(!spec.examples.isEmpty, "\(spec.verb) needs an example")
      for example in spec.examples {
        let command = try Command(parsing: example)
        let roundTripped = try Command(parsing: command.line)
        expectNoDifference(roundTripped, command, "\(example) -> \(command.line)")
      }
    }
    expectNoDifference(verbs, Set(Command.verbs))
  }

  @Test func commandsSurviveCodable() throws {
    let command = try Command(parsing: #"confirm "Send" 3000 : click right 10 20"#)
    let data = try JSONEncoder().encode(command)
    expectNoDifference(try JSONDecoder().decode(Command.self, from: data), command)
  }

  @Test func targetPointForConfirmCountdown() throws {
    expectNoDifference(
      try Command(parsing: "click 5 6").targetPoint, PicturePoint(x: 5, y: 6))
    expectNoDifference(
      try Command(parsing: "drag 1 2 8 9").targetPoint, PicturePoint(x: 8, y: 9))
    #expect(try Command(parsing: "key enter").targetPoint == nil)
  }
}

@Suite struct CommandDiagnosticsTests {
  @Test func typedTextNeverAppearsInTheRedactedLine() throws {
    expectNoDifference(try Command(parsing: #"type "hunter2""#).redactedLine, #"type "…" (7 characters)"#)
    expectNoDifference(
      try Command(parsing: #"confirm "Sign in" 2000 : type "hunter2""#).redactedLine,
      #"confirm "Sign in" 2000 : type "…" (7 characters)"#)
    expectNoDifference(try Command(parsing: "click 5 6").redactedLine, "click 5 6")
    expectNoDifference(try Command(parsing: #"confirm "Send" 2000 : key enter"#).kind, "confirm")
  }
}
