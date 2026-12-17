import Client
import CommandLanguage
import CoreGraphics
import CustomDump
import Testing

@Suite struct InputPlannerTests {
  // Picture space equals screen space, so expected points read naturally.
  let geometry = ScreenGeometry(
    picture: PictureSize(width: 1000, height: 600),
    display: CGRect(x: 0, y: 0, width: 1000, height: 600))
  let pointer = CGPoint(x: 10, y: 10)

  func plan(_ planner: inout InputPlanner, _ line: String) throws -> [InputStep] {
    try planner.plan(try parse(line), pointer: pointer, geometry: geometry)
  }

  func plan(_ line: String) throws -> [InputStep] {
    var planner = InputPlanner()
    return try plan(&planner, line)
  }

  @Test func moveGoesStraightToThePoint() throws {
    expectNoDifference(
      try plan("move 300 200"), [.mouseMove(CGPoint(x: 300, y: 200), dragging: nil)])
  }

  @Test func relativeMoveStartsFromTheCursor() throws {
    expectNoDifference(
      try plan("move +40 -5"), [.mouseMove(CGPoint(x: 50, y: 5), dragging: nil)])
  }

  @Test func clickAtMovesFirstThenPressesAndReleases() throws {
    expectNoDifference(
      try plan("click 100 50"),
      [
        .mouseMove(CGPoint(x: 100, y: 50), dragging: nil),
        .delay(milliseconds: 40),
        .mouseButton(.left, down: true, at: CGPoint(x: 100, y: 50), clickState: 1),
        .delay(milliseconds: 10),
        .mouseButton(.left, down: false, at: CGPoint(x: 100, y: 50), clickState: 1),
      ])
  }

  @Test func clickWithoutAPointUsesTheCursor() throws {
    expectNoDifference(
      try plan("click right"),
      [
        .mouseButton(.right, down: true, at: pointer, clickState: 1),
        .delay(milliseconds: 10),
        .mouseButton(.right, down: false, at: pointer, clickState: 1),
      ])
  }

  @Test func doubleClickCountsUpTheClickState() throws {
    let steps = try plan("click double")
    let states = steps.compactMap { step -> Int? in
      if case .mouseButton(_, true, _, let state) = step { return state }
      return nil
    }
    expectNoDifference(states, [1, 2])
    expectNoDifference(
      try plan("click triple").compactMap { step -> Int? in
        if case .mouseButton(_, false, _, let state) = step { return state }
        return nil
      },
      [1, 2, 3])
  }

  @Test func dragPressesMovesInStepsAndReleasesAtTheEnd() throws {
    let steps = try plan("drag 100 100 500 100")
    guard case .mouseMove(let first, nil) = steps[0] else {
      Issue.record("A drag from another point starts by moving there")
      return
    }
    expectNoDifference(first, CGPoint(x: 100, y: 100))
    expectNoDifference(steps[2], .mouseButton(.left, down: true, at: CGPoint(x: 100, y: 100), clickState: 1))
    expectNoDifference(
      steps.last, .mouseButton(.left, down: false, at: CGPoint(x: 500, y: 100), clickState: 1))
    let drags = steps.compactMap { step -> CGPoint? in
      if case .mouseMove(let point, .left?) = step { return point }
      return nil
    }
    #expect(drags.count >= 4)
    expectNoDifference(drags.last, CGPoint(x: 500, y: 100))
    #expect(drags == drags.sorted { $0.x < $1.x })
  }

  @Test func dragWithoutAStartBeginsAtTheCursor() throws {
    let steps = try plan("drag 400 300")
    expectNoDifference(
      steps.first, .mouseButton(.left, down: true, at: pointer, clickState: 1))
  }

  @Test func scrollingDownIsANegativeWheel() throws {
    expectNoDifference(
      try plan("scroll 3"), [.scroll(dx: 0, dy: -3, at: pointer)])
    expectNoDifference(
      try plan("scroll -2"), [.scroll(dx: 0, dy: 2, at: pointer)])
    expectNoDifference(
      try plan("scroll 4 0"), [.scroll(dx: -4, dy: 0, at: pointer)])
  }

  @Test func scrollAtMovesTheCursorFirst() throws {
    let steps = try plan("scroll 5 at 200 300")
    expectNoDifference(
      steps,
      [
        .mouseMove(CGPoint(x: 200, y: 300), dragging: nil),
        .delay(milliseconds: 40),
        .scroll(dx: 0, dy: -5, at: CGPoint(x: 200, y: 300)),
      ])
  }

  @Test func longScrollsAreSplitIntoChunks() throws {
    let wheels = try plan("scroll 25").compactMap { step -> Int? in
      if case .scroll(_, let dy, _) = step { return dy }
      return nil
    }
    expectNoDifference(wheels, [-10, -10, -5])
  }

  @Test func aTinyScrollStillMoves() throws {
    expectNoDifference(try plan("scroll 0.2"), [.scroll(dx: 0, dy: -1, at: pointer)])
  }

  @Test func textBecomesUnicodeRunsWithReturnAndTabAsKeys() throws {
    expectNoDifference(
      try plan(#"type "hi\nthere\tyou""#),
      [
        .text("hi", flags: []),
        .key(code: 36, down: true, flags: []),
        .key(code: 36, down: false, flags: []),
        .text("there", flags: []),
        .key(code: 48, down: true, flags: []),
        .key(code: 48, down: false, flags: []),
        .text("you", flags: []),
      ])
  }

  @Test func chordsPressModifiersAroundTheKeyAndReleaseInReverse() throws {
    expectNoDifference(
      try plan("key cmd+shift+4"),
      [
        .key(code: 56, down: true, flags: [.shift]),
        .key(code: 55, down: true, flags: [.shift, .command]),
        .key(code: 21, down: true, flags: [.shift, .command]),
        .delay(milliseconds: 10),
        .key(code: 21, down: false, flags: [.shift, .command]),
        .key(code: 55, down: false, flags: [.shift]),
        .key(code: 56, down: false, flags: []),
      ])
  }

  @Test func plainKeysAndNamedShortcuts() throws {
    expectNoDifference(
      try plan("key enter"),
      [
        .key(code: 36, down: true, flags: []),
        .delay(milliseconds: 10),
        .key(code: 36, down: false, flags: []),
      ])
    expectNoDifference(
      try plan("key spotlight").compactMap { step -> UInt16? in
        if case .key(let code, true, _) = step { return code }
        return nil
      },
      [55, 49])
  }

  @Test func plusImpliesShift() throws {
    let down = try plan("key cmd+plus").compactMap { step -> KeyModifiers? in
      if case .key(24, true, let flags) = step { return flags }
      return nil
    }
    expectNoDifference(down, [[.command, .shift]])
  }

  @Test func everyKeyTheLanguageAcceptsHasAKeyCode() throws {
    for name in Key.known.sorted() {
      #expect(throws: Never.self, "\(name)") { try plan("key \(name)") }
    }
  }

  @Test func heldModifiersApplyToLaterKeysUntilReleased() throws {
    var planner = InputPlanner()
    expectNoDifference(
      try plan(&planner, "hold shift"), [.key(code: 56, down: true, flags: [.shift])])
    expectNoDifference(planner.held.modifiers, [.shift])
    expectNoDifference(
      try plan(&planner, "key a"),
      [
        .key(code: 0, down: true, flags: [.shift]),
        .delay(milliseconds: 10),
        .key(code: 0, down: false, flags: [.shift]),
      ])
    expectNoDifference(
      try plan(&planner, "release shift"), [.key(code: 56, down: false, flags: [])])
    #expect(planner.held.isEmpty)
  }

  @Test func holdingTheMouseTurnsMovesIntoDrags() throws {
    var planner = InputPlanner()
    expectNoDifference(
      try plan(&planner, "hold mouse left"),
      [.mouseButton(.left, down: true, at: pointer, clickState: 1)])
    expectNoDifference(
      try plan(&planner, "move 50 50"), [.mouseMove(CGPoint(x: 50, y: 50), dragging: .left)])
    expectNoDifference(
      try plan(&planner, "release mouse left"),
      [.mouseButton(.left, down: false, at: pointer, clickState: 1)])
    expectNoDifference(
      try plan(&planner, "move 60 60"), [.mouseMove(CGPoint(x: 60, y: 60), dragging: nil)])
  }

  @Test func holdingTwiceOrReleasingWhatIsNotHeldDoesNothing() throws {
    var planner = InputPlanner()
    _ = try plan(&planner, "hold cmd+a")
    expectNoDifference(try plan(&planner, "hold cmd+a"), [])
    expectNoDifference(try plan(&planner, "release mouse right"), [])
    expectNoDifference(try plan(&planner, "release shift"), [])
  }

  @Test func releaseAllLetsGoOfEverythingAndForgetsIt() throws {
    var planner = InputPlanner()
    _ = try plan(&planner, "hold cmd+shift+a")
    _ = try plan(&planner, "hold mouse left")
    let steps = planner.releaseAll(pointer: pointer)
    expectNoDifference(
      steps,
      [
        .mouseButton(.left, down: false, at: pointer, clickState: 1),
        .key(code: 0, down: false, flags: [.shift, .command]),
        .key(code: 55, down: false, flags: [.shift]),
        .key(code: 56, down: false, flags: []),
      ])
    #expect(planner.held.isEmpty)
    expectNoDifference(planner.releaseAll(pointer: pointer), [])
  }

  @Test func nonInputCommandsAreRejected() throws {
    for line in ["wait 100", "label 1 1 \"x\"", "clear", "zoom 0 0 10 10", "done"] {
      #expect(throws: InputPlanError.notAnInputCommand) { try plan(line) }
    }
  }
}
