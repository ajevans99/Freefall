import Backends
import Client
import Clocks
import CommandLanguage
import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing

@testable import FreefallUI

struct ActivityStepTests {
  @Test(arguments: [
    ("click 5 5", "Clicked"),
    ("click double 5 5", "Double-clicked"),
    ("click right 5 5", "Right-clicked"),
    ("scroll 5", "Scrolled down"),
    ("scroll 0 -3", "Scrolled up"),
    ("scroll -2 0", "Scrolled left"),
    ("type \"hello\"", "Typed “hello”"),
    ("key cmd+shift+4", "Pressed ⇧⌘4"),
    ("key enter", "Pressed ↩"),
    ("hold shift", "Held ⇧"),
    ("release shift", "Let go of ⇧"),
    ("label 10 10 \"hi\"", "Pointed something out"),
    ("confirm \"Send the message\" 3000 : click 812 604", "Asked before: Send the message"),
  ])
  func commandsReadAsWhatFreefallDid(line: String, text: String) throws {
    let command = try #require(Self.parse(line))
    #expect(ActivityStep(command)?.text == text)
  }

  @Test(arguments: ["move 5 5", "wait 500", "clear", "done \"ok\"", "confirm cancel"])
  func housekeepingIsLeftOut(line: String) throws {
    let command = try #require(Self.parse(line))
    #expect(ActivityStep(command) == nil)
  }

  @Test func longTypingIsShortenedToOneLine() {
    let text = ActivityStep(.type("first line\n" + String(repeating: "x", count: 100)))?.text
    #expect(text?.hasPrefix("Typed “first line ⏎ xxx") == true)
    #expect(text?.hasSuffix("…”") == true)
    #expect((text?.count ?? 0) < 70)
  }

  @Test func aFoldedFeedKeepsTheLatestRequestTheStepCountAndHowItEnded() {
    let click = ActivityStep(symbol: "cursorarrow.click", text: "Clicked")
    let typed = ActivityStep(symbol: "keyboard", text: "Typed “hi”")
    let paused = ActivityItem(id: 5, kind: .note("Paused: you used the mouse"))
    let folded = FoldedActivity([
      ActivityItem(id: 1, kind: .request("first")),
      ActivityItem(id: 2, kind: .step(click, count: 2)),
      ActivityItem(id: 3, kind: .heard("then say hi")),
      ActivityItem(id: 4, kind: .step(typed, count: 1)),
      paused,
    ])
    expectNoDifference(folded.outcome, paused)
    expectNoDifference(folded.summary, "“then say hi” · 3 steps")

    // Still going: nothing to keep apart from the steps.
    let midway = FoldedActivity([ActivityItem(id: 1, kind: .step(click, count: 1))])
    #expect(midway.outcome == nil)
    expectNoDifference(midway.summary, "1 step")
    #expect(FoldedActivity([paused]).summary == nil)
  }

  private static func parse(_ line: String) -> Command? {
    StreamParser.parse(line + "\n").compactMap { event -> Command? in
      if case .command(let command, _) = event { return command }
      return nil
    }.first
  }
}

@MainActor
@Suite(
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = ImmediateClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    $0.uuid = .incrementing
    $0.permissions = permissions()
  }
)
struct ActivityFeedTests {
  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [
          ScriptedTurn("label 10 10 \"hi\"\nclick 5 5\nclick 5 5\ntype \"hello\"\nkey cmd+s\n"),
          ScriptedTurn("done \"All done\"\n"),
        ]))
    })
  func theFeedTellsWhatFreefallDidInWords() async {
    let model = AppModel()
    model.prompt = "say hi"
    await model.runButtonTapped()

    expectNoDifference(
      model.activity.map(\.kind),
      [
        .request("say hi"),
        .step(ActivityStep(symbol: "pencil.and.scribble", text: "Pointed something out"), count: 1),
        .step(ActivityStep(symbol: "cursorarrow.click", text: "Clicked"), count: 2),
        .step(ActivityStep(symbol: "keyboard", text: "Typed “hello”"), count: 1),
        .step(ActivityStep(symbol: "command", text: "Pressed ⌘S"), count: 1),
        .result(.done("All done")),
      ])
  }

  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [
          ScriptedTurn("click 5 5\nclick 5 5\n"),
          ScriptedTurn("done \"All done\"\n"),
        ]))
    })
  func afterATaskTheFeedFoldsAwayAndOpensWhileThePointerIsOverTheBar() async {
    let model = AppModel()
    model.prompt = "say hi"
    await model.runButtonTapped()
    await waitUntil(model.isFeedCollapsed, "the feed to fold")
    expectNoDifference(FoldedActivity(model.activity).summary, "“say hi” · 2 steps")
    expectNoDifference(FoldedActivity(model.activity).outcome?.kind, .result(.done("All done")))

    model.commandBarHoverChanged(true)
    #expect(!model.isFeedCollapsed)
    model.commandBarHoverChanged(false)
    await waitUntil(model.isFeedCollapsed, "the feed to fold again")
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: HangingBackend()) })
  func theFeedStaysOpenWhileATaskRuns() async {
    let model = AppModel()
    model.prompt = "go"
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.isTaskRunning, "the task")
    model.commandBarHoverChanged(true)
    model.commandBarHoverChanged(false)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(!model.isFeedCollapsed)

    await model.stopButtonTapped()
    await run.value
    await waitUntil(model.isFeedCollapsed, "the feed to fold once it stopped")
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: HangingBackend()) })
  func eachSessionStartsAFreshFeedButTheLogKeepsEverything() async {
    let model = AppModel()
    model.prompt = "first"
    let first = Task { await model.runButtonTapped() }
    await waitUntil(model.isTaskRunning, "the first task")
    await model.stopButtonTapped()
    await first.value
    expectNoDifference(model.activity.map(\.kind), [.request("first"), .result(.stopped)])

    model.prompt = "second"
    let second = Task { await model.runButtonTapped() }
    await waitUntil(model.isTaskRunning, "the second task")
    expectNoDifference(model.activity.map(\.kind), [.request("second")])
    #expect(model.log.contains { $0.text == "first" })

    await model.stopButtonTapped()
    await second.value
    model.clearActivityButtonTapped()
    #expect(model.activity.isEmpty)
    #expect(!model.log.isEmpty)
  }
}

@MainActor
@Suite(
  .serialized,
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    $0.uuid = .incrementing
    $0.permissions = permissions()
  }
)
struct ConfirmCardTests {
  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [
          ScriptedTurn("confirm \"Send the message\" 3000 : click 812 604\n"),
          ScriptedTurn("done\n"),
        ]))
    })
  func aConfirmCountdownShowsUntilItIsAnswered() async {
    let model = AppModel()
    model.prompt = "send it"
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.pendingConfirm != nil, "the countdown")
    expectNoDifference(
      model.pendingConfirm,
      PendingConfirm(
        label: "Send the message", milliseconds: 3000, armedAt: Date(timeIntervalSince1970: 1_000)))
    #expect(model.pendingConfirm?.deadline == Date(timeIntervalSince1970: 1_003))

    await model.stopButtonTapped()
    await waitUntil(model.pendingConfirm == nil, "the countdown to go away")
    await model.endSessionButtonTapped()
    await run.value
  }
}
