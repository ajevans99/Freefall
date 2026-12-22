import Client
import Clocks
import CommandLanguage
import CoreGraphics
import CustomDump
import Dependencies
import Engine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1))) struct CommandRunnerTests {
  struct Rig {
    let runner: CommandRunner
    let executor: RecordingExecutor
    let overlay: RecordingOverlay
    let log: ResultLog
    let clock: TestClock<Duration>

    init(handoff: Duration = .zero) {
      let executor = RecordingExecutor()
      let overlay = RecordingOverlay()
      let log = ResultLog()
      let clock = TestClock<Duration>()
      self.executor = executor
      self.overlay = overlay
      self.log = log
      self.clock = clock
      runner = withDependencies {
        $0.continuousClock = clock
        $0.date.now = Date(timeIntervalSince1970: 5_000)
      } operation: {
        CommandRunner(
          executor: executor,
          overlay: overlay,
          geometry: {
            ScreenGeometry(
              picture: PictureSize(width: 100, height: 100),
              display: CGRect(x: 0, y: 0, width: 100, height: 100))
          },
          report: { log.record($0) },
          onConfirmChange: { log.recordArmed($0 != nil) },
          handoff: handoff,
          onPointerBusy: { log.recordPointerBusy($0) },
          onPointerWait: { log.recordPointerWait($0) })
      }
    }
  }

  @Test func runsCommandsInOrderAndReportsEachOnce() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, "move 10 10"))
    await rig.runner.enqueue(try envelope(2, "click"))
    await rig.runner.enqueue(try envelope(3, #"type "hi""#))
    await rig.log.waitForResults(3)

    expectNoDifference(
      rig.executor.performed,
      [
        .move(.absolute(PicturePoint(x: 10, y: 10))), .click(.init()), .type("hi"),
      ])
    expectNoDifference(rig.log.results.map(\.id.rawValue), [1, 2, 3])
    expectNoDifference(rig.log.outcomes, [1: .completed, 2: .completed, 3: .completed])
    #expect(rig.log.results.allSatisfy { $0.executedAt == Date(timeIntervalSince1970: 5_000) })
    #expect(rig.log.results.allSatisfy { $0.startedAt == Date(timeIntervalSince1970: 5_000) })
  }

  @Test func overlayCommandsGoToTheOverlayNotTheExecutor() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"label 5 5 "hi""#))
    await rig.runner.enqueue(try envelope(2, "clear"))
    await rig.log.waitForResults(2)
    expectNoDifference(rig.overlay.events, [.apply(try parse(#"label 5 5 "hi""#)), .apply(.clear)])
    #expect(rig.executor.performed.isEmpty)
  }

  @Test func waitHoldsBackLaterCommandsUntilTheClockAdvances() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, "wait 500"))
    await rig.runner.enqueue(try envelope(2, "click"))
    await pause()
    #expect(rig.executor.started.isEmpty)
    #expect(rig.log.results.isEmpty)

    await rig.clock.advance(by: .milliseconds(499))
    await pause()
    #expect(rig.log.results.isEmpty)

    await rig.clock.advance(by: .milliseconds(1))
    await rig.log.waitForResults(2)
    expectNoDifference(rig.executor.performed, [.click(.init())])
  }

  @Test func aFailedCommandIsReportedAndTheNextOneStillRuns() async throws {
    let rig = Rig()
    rig.executor.failOn(try parse("click 1 1"))
    await rig.runner.enqueue(try envelope(1, "click 1 1"))
    await rig.runner.enqueue(try envelope(2, "key enter"))
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .failed("boom"), 2: .completed])
  }

  // MARK: - The user's pointer

  @Test func actionsWaitUntilTheMouseHasBeenStillForASecond() async throws {
    let rig = Rig()
    await rig.runner.pointerMoved()
    await rig.runner.enqueue(try envelope(1, #"label 5 5 "here""#))
    await rig.runner.enqueue(try envelope(2, "click 5 5"))
    await rig.log.waitForResults(1)
    await pause()
    // Drawing on the overlay doesn't need the pointer; the click waits.
    expectNoDifference(rig.log.outcomes, [1: .completed])
    #expect(rig.executor.started.isEmpty)
    expectNoDifference(rig.log.pointerWaits, [true])

    // Still moving: the second starts over.
    await rig.clock.advance(by: .milliseconds(900))
    await rig.runner.pointerMoved()
    await pause()
    await rig.clock.advance(by: .milliseconds(900))
    await pause()
    #expect(rig.executor.started.isEmpty)

    await rig.clock.advance(by: .milliseconds(100))
    await rig.log.waitForResults(2)
    expectNoDifference(rig.executor.performed, [.click(.init(at: PicturePoint(x: 5, y: 5)))])
    expectNoDifference(rig.log.outcomes, [1: .completed, 2: .completed])
    expectNoDifference(rig.log.pointerWaits, [true, false])
    // Busy once for the whole stretch of movement.
    expectNoDifference(rig.log.pointerBusy, [true, false])
  }

  @Test func theFrontEndHearsTheMouseIsStillBeforeFreefallActsAgain() async throws {
    let rig = Rig(handoff: .milliseconds(150))
    await rig.runner.pointerMoved()
    await rig.runner.enqueue(try envelope(1, "click"))
    await pause()
    await rig.clock.advance(by: .seconds(1))
    await pause()
    expectNoDifference(rig.log.pointerBusy, [true, false])
    #expect(rig.executor.started.isEmpty)

    // Moving again during the handoff makes it busy again.
    await rig.runner.pointerMoved()
    await pause()
    expectNoDifference(rig.log.pointerBusy, [true, false, true])
    await rig.clock.advance(by: .seconds(1))
    await pause()
    #expect(rig.executor.started.isEmpty)

    await rig.clock.advance(by: .milliseconds(150))
    await rig.log.waitForResults(1)
    expectNoDifference(rig.executor.performed, [.click(.init())])
    expectNoDifference(rig.log.pointerBusy, [true, false, true, false])
  }

  @Test func onceTheMouseIsStillActionsRunWithoutWaiting() async throws {
    let rig = Rig()
    await rig.runner.pointerMoved()
    await pause()
    await rig.clock.advance(by: .seconds(1))
    await pause()
    await rig.runner.enqueue(try envelope(1, "click"))
    await rig.log.waitForResults(1)
    expectNoDifference(rig.executor.performed, [.click(.init())])
    #expect(rig.log.pointerWaits.isEmpty)
  }

  @Test func lettingGoOfHeldKeysDoesNotWaitForTheMouse() async throws {
    let rig = Rig()
    await rig.runner.pointerMoved()
    await rig.runner.enqueue(try envelope(1, "release shift"))
    await rig.log.waitForResults(1)
    expectNoDifference(rig.executor.performed, [try parse("release shift")])
    #expect(rig.log.pointerWaits.isEmpty)
  }

  @Test func aConfirmThatRunsOutWhileTheMouseMovesWaitsForIt() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"confirm "Send" 1000 : key enter"#))
    await pause()
    await rig.clock.advance(by: .milliseconds(500))
    await rig.runner.pointerMoved()
    await pause()
    await rig.clock.advance(by: .milliseconds(500))
    await pause()
    // The countdown ran out, but the key waits for the mouse.
    expectNoDifference(rig.log.armedChanges, [true, false])
    #expect(rig.executor.started.isEmpty)

    await rig.clock.advance(by: .milliseconds(500))
    await rig.log.waitForResults(1)
    expectNoDifference(rig.executor.performed, [.key(try #require(KeyChord(parsing: "enter")))])
  }

  @Test func takingOverWhileAnActionWaitsDropsIt() async throws {
    let rig = Rig()
    await rig.runner.pointerMoved()
    await rig.runner.enqueue(try envelope(1, "click"))
    await rig.runner.enqueue(try envelope(2, "key enter"))
    await pause()
    expectNoDifference(rig.log.pointerWaits, [true])

    await rig.runner.cancelAll()
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .cancelled])
    expectNoDifference(rig.log.pointerWaits, [true, false])

    await rig.clock.advance(by: .seconds(5))
    await pause()
    #expect(rig.executor.started.isEmpty)
  }

  // MARK: - Confirm

  @Test func confirmRunsItsActionOnlyWhenTheCountdownEnds() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"confirm "Send it" 2000 : click 40 50"#))
    await rig.runner.enqueue(try envelope(2, "key enter"))
    await pause()

    expectNoDifference(
      rig.overlay.events,
      [.beginConfirm(label: "Send it", milliseconds: 2_000, target: PicturePoint(x: 40, y: 50))])
    expectNoDifference(rig.log.armedChanges, [true])
    #expect(await rig.runner.isConfirmArmed)
    #expect(rig.executor.started.isEmpty)

    await rig.clock.advance(by: .milliseconds(1_999))
    await pause()
    #expect(rig.executor.started.isEmpty)

    await rig.clock.advance(by: .milliseconds(1))
    await rig.log.waitForResults(2)
    expectNoDifference(
      rig.executor.performed,
      [.click(.init(at: PicturePoint(x: 40, y: 50))), .key(try #require(KeyChord(parsing: "enter")))])
    expectNoDifference(rig.log.outcomes, [1: .completed, 2: .completed])
    expectNoDifference(rig.log.armedChanges, [true, false])
    #expect(rig.overlay.events.last == .endConfirm)
    #expect(!(await rig.runner.isConfirmArmed))
  }

  @Test func proceedingEarlyRunsTheActionRightAway() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"confirm "Delete" 5000 : click 1 1"#))
    await pause()
    #expect(await rig.runner.isConfirmArmed)

    await rig.runner.proceedConfirm()
    await rig.log.waitForResults(1)
    expectNoDifference(rig.executor.performed, [.click(.init(at: PicturePoint(x: 1, y: 1)))])
    expectNoDifference(rig.log.outcomes, [1: .completed])

    // The countdown's timer must not fire a second time later.
    await rig.clock.advance(by: .seconds(10))
    await pause()
    expectNoDifference(rig.log.results.count, 1)
  }

  @Test func proceedingWithoutACountdownDoesNothing() async {
    let rig = Rig()
    await rig.runner.proceedConfirm()
    #expect(rig.log.results.isEmpty)
  }

  @Test func aModelCancelDropsTheActionAndWhatWasPlannedAfterIt() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"confirm "Order" 5000 : click 1 1"#))
    await rig.runner.enqueue(try envelope(2, "key enter"))
    await pause()
    await rig.runner.enqueue(try envelope(3, "confirm cancel"))
    await rig.log.waitForResults(3)

    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .cancelled, 3: .completed])
    #expect(rig.executor.started.isEmpty)
    expectNoDifference(rig.log.armedChanges, [true, false])
    #expect(!(await rig.runner.isBusy))
  }

  @Test func cancelConfirmWithNothingPendingIsANoOp() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, "confirm cancel"))
    await rig.log.waitForResults(1)
    expectNoDifference(rig.log.outcomes, [1: .completed])
  }

  // MARK: - Taking over

  @Test func cancellingDuringACountdownNeverRunsTheAction() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, #"confirm "Send" 3000 : key enter"#))
    await rig.runner.enqueue(try envelope(2, "click"))
    await pause()
    #expect(await rig.runner.isConfirmArmed)

    await rig.runner.cancelAll()
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .cancelled])
    #expect(rig.executor.started.isEmpty)
    #expect(rig.executor.releaseCount == 1)
    expectNoDifference(rig.log.armedChanges, [true, false])

    await rig.clock.advance(by: .seconds(10))
    await pause()
    #expect(rig.executor.started.isEmpty)
    expectNoDifference(rig.log.results.count, 2)
  }

  @Test func cancellingDuringAWaitStopsTheQueue() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, "wait 5000"))
    await rig.runner.enqueue(try envelope(2, "click"))
    await pause()
    await rig.runner.cancelAll()
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .cancelled])
    #expect(rig.executor.started.isEmpty)
    // The wait had started; the click never did.
    expectNoDifference(
      rig.log.results.sorted { $0.id.rawValue < $1.id.rawValue }.map { $0.startedAt != nil }, [true, false])
  }

  @Test func cancellingInterruptsACommandThatIsInFlight() async throws {
    let rig = Rig()
    rig.executor.hangOn(try parse("drag 1 1 50 50"))
    await rig.runner.enqueue(try envelope(1, "drag 1 1 50 50"))
    await rig.runner.enqueue(try envelope(2, "click"))
    await rig.executor.waitUntilStarted(1)

    await rig.runner.cancelAll()
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .cancelled])
    #expect(rig.executor.performed.isEmpty)
    #expect(rig.executor.releaseCount == 1)
  }

  @Test func commandsEnqueuedAfterACancelRunNormally() async throws {
    let rig = Rig()
    await rig.runner.enqueue(try envelope(1, "wait 5000"))
    await pause()
    await rig.runner.cancelAll()
    await rig.log.waitForResults(1)

    await rig.runner.enqueue(try envelope(2, "click"))
    await rig.log.waitForResults(2)
    expectNoDifference(rig.log.outcomes, [1: .cancelled, 2: .completed])
    expectNoDifference(rig.executor.performed, [.click(.init())])
  }

  @Test func cancellingAnIdleRunnerStillReleasesHeldInput() async {
    let rig = Rig()
    await rig.runner.cancelAll()
    #expect(rig.executor.releaseCount == 1)
    #expect(rig.log.results.isEmpty)
  }
}
