import Backends
import Client
import CommandLanguage
import CoreGraphics
import Clocks
import CustomDump
import Dependencies
import Engine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1))) struct ClientRuntimeTests {
  @Test func aScriptedTaskRunsEndToEnd() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("move 10 10\nclick\n"),
      ScriptedTurn("done \"All set\"\n"),
    ])
    try await rig.start()
    rig.runtime.send("open the thing")

    await rig.waitUntil(rig.executor.performed.count == 2, "both commands to run")
    expectNoDifference(
      rig.executor.performed,
      [.move(.absolute(PicturePoint(x: 10, y: 10))), .click(.init())])

    // The engine waits for the screen to be quiet before the next model call.
    await rig.waitUntil(rig.collector.statuses.contains(.settling(TurnID(1))), "settling")
    await rig.advance(.milliseconds(400))
    await rig.waitUntil(
      rig.collector.statuses.contains(.finished(message: "All set")), "the task to finish")

    #expect(rig.backend.requests.count == 2)
    expectNoDifference(rig.collector.outcomes, [1: .completed, 2: .completed])
    // The monitor was only watching while the task was running.
    expectNoDifference(rig.monitor.activeChanges.first, true)
    expectNoDifference(rig.monitor.activeChanges.last, false)
    #expect(rig.overlay.events.first == .show)
  }

  @Test func overlayInkGoesToTheOverlay() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("label 40 30 \"Here\" red\nmark 10 10 20 20\n"),
      ScriptedTurn("done\n"),
    ])
    try await rig.start()
    rig.runtime.send("show me")
    await rig.waitUntil(rig.overlay.events.count >= 3, "ink to be applied")
    expectNoDifference(
      rig.overlay.events.dropFirst().prefix(2).map { $0 },
      [
        .apply(try parse(#"label 40 30 "Here" red"#)),
        .apply(try parse("mark 10 10 20 20")),
      ])
    #expect(rig.executor.performed.isEmpty)
  }

  @Test func theUserTakingOverStopsEverythingAndPausesTheTask() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("wait 5000\nclick\n"),
      ScriptedTurn("done\n"),
    ])
    try await rig.start()
    rig.runtime.send("go")
    await rig.waitUntil(rig.collector.engineEvents.contains { if case .command = $0 { return true } else { return false } }, "commands")
    await pause()

    rig.monitor.simulate(.intervention(.pointer))
    await rig.waitUntil(rig.collector.statuses.contains(.paused(.pointer)), "the task to pause")
    await rig.waitUntil(rig.collector.outcomes.count == 2, "both commands to be dropped")
    expectNoDifference(rig.collector.outcomes, [1: .cancelled, 2: .cancelled])
    #expect(rig.executor.started.isEmpty)
    #expect(rig.executor.releaseCount >= 1)
    #expect(rig.collector.events.contains { if case .intervention(.pointer) = $0 { true } else { false } })

    // Nothing resumes by itself, however long we wait.
    await rig.advance(.seconds(30))
    await pause()
    #expect(rig.backend.requests.count == 1)
    expectNoDifference(rig.monitor.activeChanges.last, false)
  }

  @Test func movingTheMouseHoldsTheNextActionInsteadOfPausing() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("wait 100\nclick 5 5\n"),
      ScriptedTurn("done\n"),
    ])
    try await rig.start()
    rig.runtime.send("go")
    await rig.waitUntil(rig.collector.engineEvents.contains { if case .command = $0 { true } else { false } }, "commands")

    rig.monitor.simulate(.pointerMoved)
    await rig.advance(.milliseconds(100))
    await rig.waitUntil(
      rig.collector.events.contains { if case .waitingForPointer(true) = $0 { true } else { false } },
      "the click to wait for the mouse")
    #expect(rig.executor.started.isEmpty)

    #expect(rig.collector.events.contains { if case .pointerBusy(true) = $0 { true } else { false } })

    await rig.advance(.seconds(1))
    await rig.waitUntil(
      rig.collector.events.contains { if case .pointerBusy(false) = $0 { true } else { false } },
      "the mouse to count as still")
    await rig.advance(.milliseconds(150))
    await rig.waitUntil(rig.executor.performed.count == 1, "the click once the mouse is still")
    #expect(rig.collector.events.contains { if case .waitingForPointer(false) = $0 { true } else { false } })
    #expect(!rig.collector.statuses.contains { if case .paused = $0 { true } else { false } })
    #expect(!rig.collector.events.contains { if case .intervention = $0 { true } else { false } })
  }

  @Test func afterAPauseANewMessageTellsTheModelTheUserTookOver() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("wait 5000\n"),
      ScriptedTurn("done \"ok\"\n"),
    ])
    try await rig.start()
    rig.runtime.send("go")
    await rig.waitUntil(rig.collector.engineEvents.contains { if case .command = $0 { return true } else { return false } }, "a command")
    rig.monitor.simulate(.intervention(.keyboard))
    await rig.waitUntil(rig.collector.statuses.contains(.paused(.keyboard)), "pause")

    rig.runtime.send("carry on")
    await rig.waitUntil(rig.backend.requests.count == 2, "the second request")
    let lastUser = try #require(rig.backend.requests[1].messages.last)
    #expect(lastUser.text.contains("took over the keyboard"))
    #expect(lastUser.text.contains("carry on"))
  }

  // MARK: - Confirm

  @Test func tabLetsAConfirmedActionGoAheadEarly() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("confirm \"Send it\" 3000 : click 5 5\n"),
      ScriptedTurn("done\n"),
    ])
    try await rig.start()
    rig.runtime.send("send the message")
    await rig.waitUntil(rig.monitor.armedChanges == [true], "the countdown to start")
    #expect(rig.executor.started.isEmpty)

    rig.monitor.simulate(.proceedConfirm)
    await rig.waitUntil(rig.executor.performed.count == 1, "the click")
    expectNoDifference(rig.executor.performed, [.click(.init(at: PicturePoint(x: 5, y: 5)))])
    await rig.waitUntil(rig.monitor.armedChanges == [true, false], "the countdown to end")
    expectNoDifference(rig.collector.outcomes, [1: .completed])
  }

  @Test func theCountdownRunsOutAndTheActionGoesAhead() async throws {
    let rig = RuntimeRig(script: [ScriptedTurn("confirm \"Send it\" 3000 : key enter\n")])
    try await rig.start()
    rig.runtime.send("send")
    await rig.waitUntil(rig.monitor.armedChanges == [true], "the countdown to start")
    await rig.advance(.milliseconds(2_999))
    await pause()
    #expect(rig.executor.started.isEmpty)
    await rig.advance(.milliseconds(1))
    await rig.waitUntil(rig.executor.performed.count == 1, "the key press")
  }

  @Test func escapeDeclinesAConfirmAndPausesTheTask() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("confirm \"Delete everything\" 5000 : key enter\n"),
      ScriptedTurn("done\n"),
    ])
    try await rig.start()
    rig.runtime.send("clean up")
    await rig.waitUntil(rig.monitor.armedChanges == [true], "the countdown to start")

    rig.monitor.simulate(.declineConfirm)
    await rig.waitUntil(rig.collector.statuses.contains(.paused(.keyboard)), "the task to pause")
    await rig.waitUntil(rig.monitor.armedChanges == [true, false], "the countdown to end")
    #expect(rig.executor.started.isEmpty)
    await rig.advance(.seconds(10))
    await pause()
    #expect(rig.executor.started.isEmpty)
  }

  @Test func aSpokenNoDeclinesAConfirmAndSaysSoInThePause() async throws {
    let rig = RuntimeRig(script: [ScriptedTurn("confirm \"Post it\" 5000 : key enter\n")])
    try await rig.start()
    rig.runtime.send("post the photo")
    await rig.waitUntil(rig.monitor.armedChanges == [true], "the countdown to start")

    #expect(await rig.runtime.declineConfirm())
    await rig.waitUntil(rig.collector.statuses.contains(.paused(.voice)), "the task to pause")
    await rig.waitUntil(rig.monitor.armedChanges == [true, false], "the countdown to end")
    let confirms = rig.collector.events.compactMap { event -> Command.Confirm?? in
      if case .confirm(let confirm) = event { return confirm } else { return nil }
    }
    expectNoDifference(
      confirms, [Command.Confirm(label: "Post it", milliseconds: 5_000, action: .key(KeyChord(parsing: "enter")!)), nil])
    #expect(rig.executor.started.isEmpty)
    #expect(await rig.runtime.declineConfirm() == false)
  }

  @Test func anyOtherTakeoverDuringACountdownAlsoCancelsIt() async throws {
    let rig = RuntimeRig(script: [ScriptedTurn("confirm \"Order\" 5000 : click 1 1\n")])
    try await rig.start()
    rig.runtime.send("buy it")
    await rig.waitUntil(rig.monitor.armedChanges == [true], "the countdown to start")

    rig.monitor.simulate(.intervention(.pointer))
    await rig.waitUntil(rig.monitor.armedChanges == [true, false], "the countdown to end")
    await rig.advance(.seconds(10))
    await pause()
    #expect(rig.executor.started.isEmpty)
    expectNoDifference(rig.collector.outcomes, [1: .cancelled])
  }

  // MARK: - Stop, zoom, lifecycle

  @Test func stopEndsTheTaskAndDropsEverything() async throws {
    let rig = RuntimeRig(script: [ScriptedTurn("wait 5000\nclick\n")])
    try await rig.start()
    rig.runtime.send("go")
    await rig.waitUntil(rig.collector.engineEvents.contains { if case .command = $0 { return true } else { return false } }, "commands")
    await pause()

    await rig.runtime.stop()
    await rig.waitUntil(rig.collector.statuses.contains(.stopped), "stopped")
    await rig.waitUntil(rig.collector.outcomes.count == 2, "commands to be dropped")
    expectNoDifference(rig.collector.outcomes, [1: .cancelled, 2: .cancelled])
    #expect(rig.executor.releaseCount >= 1)
    #expect(rig.overlay.events.contains(.clear))
  }

  @Test func zoomCapturesACropAndFeedsItBackToTheModel() async throws {
    let rig = RuntimeRig(script: [
      ScriptedTurn("zoom 10 20 50 40\n"),
      ScriptedTurn("done \"read it\"\n"),
    ])
    try await rig.start()
    rig.runtime.send("read the small print")
    await rig.waitUntil(rig.screen.zoomRequests.count == 1, "the zoom capture")
    expectNoDifference(rig.screen.zoomRequests, [PictureRect(x: 10, y: 20, width: 50, height: 40)])

    await rig.waitUntil(rig.collector.statuses.contains(.settling(TurnID(1))), "settling")
    await rig.advance(.milliseconds(400))
    await rig.waitUntil(rig.backend.requests.count == 2, "the follow-up request")
    #expect(
      rig.collector.events.contains {
        if case .frame(let frame) = $0, case .zoom = frame.kind { return true } else { return false }
      })
  }

  @Test func startingFailsCleanlyWithoutPermissionToWatchInput() async {
    let rig = RuntimeRig(script: [], monitorFails: true)
    await #expect(throws: MonitorDenied.self) { try await rig.start() }
    #expect(rig.overlay.events.isEmpty)
  }

  @Test func shuttingDownReleasesEverything() async throws {
    let rig = RuntimeRig(script: [])
    try await rig.start()
    await rig.runtime.shutdown()
    #expect(rig.monitor.isStopped)
    #expect(rig.overlay.events.last == .hide)
    await rig.waitUntil(rig.collector.streamFinished, "the event stream to finish")
  }

  @Test func captureCanPauseBetweenTasksAndTheNextMessageKeepsTheConversation() async throws {
    let rig = RuntimeRig(script: [ScriptedTurn("done \"one\"\n"), ScriptedTurn("done \"two\"\n")])
    try await rig.start()
    rig.runtime.send("first")
    await rig.waitUntil(rig.collector.statuses.contains(.finished(message: "one")), "the first task")

    rig.runtime.pauseCapture()
    await rig.waitUntil(rig.overlay.events.last == .hide, "capture to pause")
    #expect(await !rig.runtime.isCapturing)
    rig.screen.emit(shade: 40)  // nothing is listening

    rig.runtime.send("second")
    await rig.waitUntil(rig.collector.statuses.contains(.finished(message: "two")), "the follow-up")
    #expect(await rig.runtime.isCapturing)
    #expect(rig.overlay.events.filter { $0 == .show }.count == 2)
    #expect(rig.backend.requests.count == 2)
    #expect(rig.backend.requests[1].sessionID == rig.backend.requests[0].sessionID)
    let conversation = rig.backend.requests[1].messages.map(\.text).joined(separator: "\n")
    #expect(conversation.contains("User: first"))
    #expect(conversation.contains("User: second"))
    await rig.runtime.shutdown()
  }

  @Test func theDryRunExecutorShowsWhatItWouldDoInsteadOfDoingIt() async throws {
    let overlay = RecordingOverlay()
    let executor = DryRunExecutor(overlay: overlay)
    let geometry = ScreenGeometry(
      picture: PictureSize(width: 100, height: 100), display: CGRect(x: 0, y: 0, width: 100, height: 100))
    try await withDependencies {
      $0.continuousClock = ImmediateClock()
    } operation: {
      try await executor.perform(try parse("click 30 40"), geometry: geometry)
      try await executor.perform(try parse("key enter"), geometry: geometry)
    }
    expectNoDifference(
      overlay.events,
      [.apply(.label(.init(at: PicturePoint(x: 30, y: 40), text: "click", color: .gray)))])
  }
}
