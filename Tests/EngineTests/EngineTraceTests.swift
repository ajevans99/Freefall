import Backends
import Clocks
import CommandLanguage
import CustomDump
import Engine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1))) struct EngineTraceTests {
  @Test func finishedTurnsReportTheirScreenAndHowTheScreenSettled() async throws {
    let clock = TestClock<Duration>()
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend, clock: clock)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await harness.run { $0 == .status(.settling(TurnID(1))) }
    await pause()
    await clock.advance(by: .milliseconds(400))
    _ = await harness.runUntilTerminal()

    let at = Date(timeIntervalSince1970: 1_000)
    expectNoDifference(
      harness.traces,
      [
        .conversationStarted(sessionID: UUID(0), pictureSize: PictureSize(width: 192, height: 108)),
        .screenChosen(turn: TurnID(1), frame: FrameID(1), capturedAt: at, sent: true, changedCells: nil),
        .settleStarted(turn: TurnID(1), zooms: 0, at: at),
        .settleEnded(turn: TurnID(1), reason: .quiet, screenChanges: 0, at: at),
        .screenChosen(turn: TurnID(2), frame: FrameID(1), capturedAt: at, sent: false, changedCells: 0),
      ])
    #expect(harness.turnOutcomes == [.finished, .finished])
  }

  @Test func aScreenThatKeepsChangingIsTracedAsMaxWait() async throws {
    let clock = TestClock<Duration>()
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(
      backend: backend, clock: clock,
      configuration: EngineConfiguration(settleQuiet: .milliseconds(350), settleMax: .seconds(2)))
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await harness.run { $0 == .status(.settling(TurnID(1))) }
    await pause()
    for step in 0..<10 {
      harness.sendScreen(10 + step, shade: step.isMultiple(of: 2) ? 200 : 20)
      await pause()
      await clock.advance(by: .milliseconds(300))
    }
    _ = await harness.runUntilTerminal()

    let ended = harness.traces.compactMap { trace -> (SettleEnd, Int)? in
      if case .settleEnded(_, let reason, let changes, _) = trace { return (reason, changes) }
      return nil
    }
    #expect(ended.count == 1)
    #expect(ended.first?.0 == .maxWait)
    #expect((ended.first?.1 ?? 0) >= 5)
    let chosen = harness.traces.compactMap { trace -> (Bool, Int?)? in
      if case .screenChosen(TurnID(2), _, _, let sent, let cells) = trace { return (sent, cells) }
      return nil
    }
    #expect(chosen.first?.0 == true)
    #expect((chosen.first?.1 ?? 0) > 0)
  }

  @Test func takingOverCancelsTheTurnAndSaysWhy() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await backend.waitForRequest(1)
    backend.push("move 5 5\n", request: 0)
    await harness.run(until: EngineLoopTests.isCommand)

    harness.send(.userIntervened(.pointer, at: harness.now.value))
    await harness.run { $0 == .status(.paused(.pointer)) }
    #expect(harness.turnOutcomes == [.cancelled(.userIntervened(.pointer))])
  }

  @Test func aNewMessageCancelsTheTurnAndSaysWhy() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("first"))
    await backend.waitForRequest(1)
    harness.send(.utterance("second"))
    await backend.waitForRequest(2)
    await harness.run { $0 == .status(.thinking(TurnID(2))) }
    #expect(harness.turnOutcomes == [.cancelled(.newMessage)])
  }

  @Test func stoppingWhileSettlingEndsTheSettleAsCancelled() async throws {
    let clock = TestClock<Duration>()
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend, clock: clock)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await harness.run { $0 == .status(.settling(TurnID(1))) }

    harness.send(.stop)
    await harness.run { $0 == .status(.stopped) }
    // The reply had finished, so stopping doesn't report the turn a second time.
    #expect(harness.turnOutcomes == [.finished])
    #expect(
      harness.traces.contains {
        if case .settleEnded(TurnID(1), .cancelled, 0, _) = $0 { true } else { false }
      })
  }

  @Test func stoppingWhileTheModelWritesCancelsTheTurn() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await backend.waitForRequest(1)
    harness.send(.stop)
    await harness.run { $0 == .status(.stopped) }
    #expect(harness.turnOutcomes == [.cancelled(.stopped)])
  }

  @Test func aFailedCallIsReportedOnce() async throws {
    let backend = ScriptedBackend(turns: [.failing("boom", after: "click\n")])
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    _ = await harness.runUntilTerminal()
    #expect(harness.turnOutcomes == [.failed("boom")])
  }

  @Test func tracesAndOutcomesSurviveJSON() throws {
    let at = Date(timeIntervalSince1970: 12)
    let events: [EngineEvent] = [
      .trace(.conversationStarted(sessionID: UUID(1), pictureSize: PictureSize(width: 1280, height: 720))),
      .trace(.screenChosen(turn: TurnID(1), frame: FrameID(2), capturedAt: at, sent: false, changedCells: 1)),
      .trace(.settleStarted(turn: TurnID(1), zooms: 2, at: at)),
      .trace(.settleEnded(turn: TurnID(1), reason: .maxWait, screenChanges: 9, at: at)),
    ]
    for outcome: TurnOutcome in [
      .finished, .failed("HTTP 500"), .cancelled(.userIntervened(.keyboard)), .cancelled(.newMessage),
      .cancelled(.stopped), .cancelled(.shutdown),
    ] {
      let event = EngineEvent.turnLatency(
        TurnLatency(
          turn: TurnID(3), frame: nil, frameCapturedAt: nil, requestSentAt: at, firstChunkAt: nil,
          finishedAt: at, outcome: outcome))
      let data = try JSONEncoder().encode(event)
      expectNoDifference(try JSONDecoder().decode(EngineEvent.self, from: data), event)
    }
    for event in events {
      let data = try JSONEncoder().encode(event)
      expectNoDifference(try JSONDecoder().decode(EngineEvent.self, from: data), event)
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let flat = String(
      decoding: try encoder.encode(TurnOutcome.cancelled(.userIntervened(.pointer))), as: UTF8.self)
    #expect(flat == #"{"kind":"cancelled","reason":"userIntervened","scope":"pointer"}"#)
  }
}

extension Harness {
  var traces: [EngineTrace] {
    events.compactMap { if case .trace(let trace) = $0 { trace } else { nil } }
  }

  var turnOutcomes: [TurnOutcome] {
    events.compactMap { if case .turnLatency(let latency) = $0 { latency.outcome } else { nil } }
  }
}
