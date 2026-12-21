import CommandLanguage
import CustomDump
import Testing

@Suite struct StreamParserTests {
  static let script = """
    # plan: open the menu
    move 640 360
    click
    ```
    type "hello: world"
    ```
    confirm "Send" 3000 : click 812 604
    bogus line here
    wait 250ms

    done "ok"
    """

  static var expected: [StreamParser.Event] {
    StreamParser.parse(script)
  }

  @Test func wholeScript() {
    let events = StreamParserTests.expected
    expectNoDifference(
      events.map { event -> String in
        switch event {
        case .command(let command, _): return command.line
        case .error(let error): return "error: \(error.message)"
        }
      },
      [
        "move 640 360",
        "click",
        #"type "hello: world""#,
        #"confirm "Send" 3000 : click 812 604"#,
        "error: Unknown command \"bogus\". Valid commands: \(Command.verbs.joined(separator: ", "))",
        "wait 250",
        #"done "ok""#,
      ])
  }

  @Test func everyTwoWaySplitProducesTheSameEvents() {
    let text = StreamParserTests.script
    let expected = StreamParserTests.expected
    for offset in 0...text.unicodeScalars.count {
      let index = text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: offset)
      var parser = StreamParser()
      var events = parser.feed(String(text.unicodeScalars[..<index]))
      events += parser.feed(String(text.unicodeScalars[index...]))
      events += parser.finish()
      #expect(events == expected, "split at \(offset)")
    }
  }

  @Test func characterAtATimeProducesTheSameEvents() {
    var parser = StreamParser()
    var events: [StreamParser.Event] = []
    for character in StreamParserTests.script {
      events += parser.feed(String(character))
    }
    events += parser.finish()
    #expect(events == StreamParserTests.expected)
  }

  @Test func commandIsEmittedAsSoonAsItsLineCompletes() {
    var parser = StreamParser()
    #expect(parser.feed("move 10 2").isEmpty)
    #expect(parser.feed("0").isEmpty)
    expectNoDifference(
      parser.feed("\nclick"),
      [.command(.move(.absolute(PicturePoint(x: 10, y: 20))), source: "move 10 20")])
    expectNoDifference(parser.finish(), [.command(.click(.init()), source: "click")])
    #expect(parser.finish().isEmpty)
  }

  @Test func windowsLineEndings() {
    let events = StreamParser.parse("move 1 2\r\nclick\r\n")
    expectNoDifference(
      events,
      [
        .command(.move(.absolute(PicturePoint(x: 1, y: 2))), source: "move 1 2"),
        .command(.click(.init()), source: "click"),
      ])
  }

  @Test func commentsAndFencesAreSkipped() {
    #expect(StreamParser.parse("# hi\n// there\n```swift\n```\n\n   \n").isEmpty)
  }

  @Test func errorsDoNotStopTheStream() {
    let events = StreamParser.parse("click 1\nclick 2 3\n")
    #expect(events.count == 2)
    guard case .error(let error) = events[0] else {
      Issue.record("expected an error first")
      return
    }
    #expect(error.line == "click 1")
    expectNoDifference(
      events[1], .command(.click(.init(at: PicturePoint(x: 2, y: 3))), source: "click 2 3"))
  }

  @Test func runawayLineIsRejectedOnceAndParsingRecovers() {
    var parser = StreamParser()
    var events: [StreamParser.Event] = []
    for _ in 0..<3 {
      events += parser.feed(String(repeating: "a", count: StreamParser.maxLineLength))
    }
    events += parser.feed("tail\nclick\n")
    #expect(events.count == 2)
    guard case .error(let error) = events[0] else {
      Issue.record("expected a too-long error")
      return
    }
    #expect(error.message.contains("too long"))
    expectNoDifference(events[1], .command(.click(.init()), source: "click"))
  }
}
