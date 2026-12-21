import Client
import CommandLanguage
import CustomDump
import Foundation
import Testing

@Suite struct OverlayModelTests {
  let start = Date(timeIntervalSince1970: 1_000)

  @Test func inkCommandsAccumulateAndClearRemovesThem() throws {
    var model = OverlayModel()
    #expect(model.apply(try parse(#"label 10 20 "here" red"#), now: start))
    #expect(model.apply(try parse("pen 0 0 10 10 20 0 blue"), now: start))
    #expect(model.apply(try parse("mark 5 5 100 40 yellow"), now: start))
    expectNoDifference(model.labels.map(\.text), ["here"])
    expectNoDifference(model.strokes.map(\.points.count), [3])
    expectNoDifference(model.marks.map(\.rect), [PictureRect(x: 5, y: 5, width: 100, height: 40)])

    #expect(model.apply(try parse("clear"), now: start))
    #expect(model.isEmpty)
  }

  @Test func otherCommandsAreNotOverlayCommands() throws {
    var model = OverlayModel()
    #expect(!model.apply(try parse("click 1 1"), now: start))
    #expect(!model.apply(try parse("wait 100"), now: start))
    #expect(model.isEmpty)
  }

  @Test func inkFadesAfterItsLifetime() throws {
    var model = OverlayModel(lifetime: 10)
    model.apply(try parse(#"label 1 1 "old""#), now: start)
    model.apply(try parse(#"label 2 2 "new""#), now: start.addingTimeInterval(8))
    model.prune(now: start.addingTimeInterval(12))
    expectNoDifference(model.labels.map(\.text), ["new"])
  }

  @Test func theOldestInkIsDroppedPastTheLimit() throws {
    var model = OverlayModel(limit: 2)
    for index in 1...3 {
      model.apply(try parse(#"label \#(index) 1 "l\#(index)""#), now: start)
    }
    expectNoDifference(model.labels.map(\.text), ["l2", "l3"])
  }

  @Test func confirmProgressRunsFromZeroToOne() throws {
    var model = OverlayModel()
    model.beginConfirm(label: "Send", milliseconds: 2_000, target: nil, now: start)
    let confirm = try #require(model.confirm)
    #expect(confirm.progress(at: start) == 0)
    #expect(confirm.progress(at: start.addingTimeInterval(0.5)) == 0.25)
    #expect(confirm.progress(at: start.addingTimeInterval(9)) == 1)
    model.endConfirm()
    #expect(model.confirm == nil)
  }

  @Test func clearAlsoEndsAConfirmButClearInkDoesNot() throws {
    var model = OverlayModel()
    model.beginConfirm(label: "Send", milliseconds: 1_000, target: nil, now: start)
    model.apply(try parse("clear"), now: start)
    #expect(model.confirm != nil)
    model.clear()
    #expect(model.confirm == nil)
  }
}
