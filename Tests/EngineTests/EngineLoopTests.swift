import Backends
import Clocks
import CommandLanguage
import CustomDump
import Engine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1))) struct EngineLoopTests {
  static func isCommand(_ event: EngineEvent) -> Bool {
    if case .command = event { return true }
    return false
  }

  static func isThinking(_ turn: Int) -> (EngineEvent) -> Bool {
    { $0 == .status(.thinking(TurnID(turn))) }
  }

  @Test func plainRunStreamsCommandsThenFinishes() async throws {
    let backend = ScriptedBackend(turns: [
      ScriptedTurn("move 10 20\nclick\n"),
      ScriptedTurn("done \"All set\"\n"),
    ])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("open settings"))
    let read = await harness.runUntilTerminal()

    expectNoDifference(
      harness.commands,
      [.move(.absolute(PicturePoint(x: 10, y: 20))), .click(.init())])
    #expect(read.contains(.finished(message: "All set")))
    // `.acting` only appears if the model's stream finishes before the last command is reported.
    expectNoDifference(
      harness.statuses.filter { if case .acting = $0 { return false } else { return true } },
      [
        .thinking(TurnID(1)), .settling(TurnID(1)), .thinking(TurnID(2)),
        .finished(message: "All set"),
      ])

    let requests = backend.requests
    #expect(requests.count == 2)
    #expect(requests[0].messages.map(\.role) == [.system, .user])
    #expect(requests[0].messages[1].text.contains("User: open settings"))
    #expect(requests[0].messages[1].hasFrame)
    #expect(requests[1].messages.map(\.role) == [.system, .user, .assistant, .user])
    expectNoDifference(requests[1].messages[2].text, "move 10 20\nclick\n")
    #expect(requests[0].sessionID == requests[1].sessionID)
    #expect(requests[0].turn == TurnID(1) && requests[1].turn == TurnID(2))
  }

  @Test func unchangedScreenIsNotSentAgainButChangedScreenIs() async throws {
    let backend = ScriptedBackend(turns: [
      ScriptedTurn("click\n"),
      ScriptedTurn("click\n"),
      ScriptedTurn("done\n"),
    ])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    var completed = 0
    harness.beforeCompletion = { [unowned harness] _ in
      completed += 1
      // The screen changes after the second command only.
      if completed == 2 { _ = harness.sendScreen(2, shade: 200) }
    }
    _ = await harness.runUntilTerminal()

    let requests = backend.requests
    #expect(requests.count == 3)
    #expect(!requests[1].messages.last!.hasFrame)
    #expect(requests[1].messages.last!.text.contains("has not changed"))
    #expect(requests[2].messages.last!.hasFrame)
  }

  @Test func commandsAreEmittedWhileTheReplyIsStillStreaming() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await backend.waitForRequest(1)

    backend.push("move 1 2\ncl", request: 0)
    await harness.run(until: Self.isCommand)
    expectNoDifference(harness.commands, [.move(.absolute(PicturePoint(x: 1, y: 2)))])
    #expect(harness.statuses.last == .thinking(TurnID(1)))

    backend.push("ick\n", request: 0)
    await harness.run(until: Self.isCommand)
    expectNoDifference(harness.commands.last, .click(.init()))

    backend.finish(request: 0)
    await harness.run(until: Self.isThinking(2))
    await backend.waitForRequest(2)
    backend.push("done\n", request: 1)
    backend.finish(request: 1)
    _ = await harness.runUntilTerminal()
  }

  @Test func commandsCarryTheirBasisFrameAndTimings() async throws {
    let captured = Date(timeIntervalSince1970: 1_000)
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend, now: captured.addingTimeInterval(0.5))
    harness.sendScreen(7, capturedAt: captured)
    harness.send(.utterance("go"))
    harness.beforeCompletion = { [unowned harness] _ in
      harness.now.value = captured.addingTimeInterval(0.53)
    }
    let read = await harness.runUntilTerminal()

    let envelope = try #require(
      read.compactMap { event -> CommandEnvelope? in
        if case .command(let envelope) = event { return envelope }
        return nil
      }.first)
    #expect(envelope.basisFrame == FrameID(7))
    #expect(envelope.basisCapturedAt == captured)
    #expect(envelope.id == CommandID(1) && envelope.turn == TurnID(1))

    let latency = try #require(
      read.compactMap { event -> CommandLatency? in
        if case .commandLatency(let latency) = event { return latency }
        return nil
      }.first)
    #expect(abs(latency.captureToReady! - 0.5) < 0.001)
    #expect(abs(latency.readyToExecuted - 0.03) < 0.001)

    let turn = try #require(
      read.compactMap { event -> TurnLatency? in
        if case .turnLatency(let latency) = event { return latency }
        return nil
      }.first)
    #expect(turn.frame == FrameID(7) && turn.frameCapturedAt == captured)
    #expect(turn.firstChunkAt != nil)
  }

  @Test func doneEndsTheTaskAndLaterLinesAreIgnored() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\ndone \"hi\"\nmove 1 2\n")])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    let read = await harness.runUntilTerminal()

    expectNoDifference(harness.commands, [.click(.init())])
    #expect(read.contains(.finished(message: "hi")))
    #expect(backend.requests.count == 1)
  }

  @Test func doneWaitsForRunningCommandsToFinish() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\ndone \"hi\"\n")])
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    let read = await harness.run(until: Self.isCommand)
    #expect(!read.contains(.finished(message: "hi")))

    harness.send(
      .commandFinished(
        CommandResult(id: CommandID(1), outcome: .completed, executedAt: harness.now.value)))
    let rest = await harness.runUntilTerminal()
    #expect(rest.contains(.finished(message: "hi")))
  }

  @Test func aReplyWithNoCommandsIsTheFinalAnswer() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("# nothing to do here\n")])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    let read = await harness.runUntilTerminal()
    #expect(read.contains(.finished(message: "# nothing to do here")))
    #expect(backend.requests.count == 1)
  }

  @Test func syntaxErrorsAreReportedAndFedBackToTheModel() async throws {
    let backend = ScriptedBackend(turns: [
      ScriptedTurn("bogus 1 2\nclick\n"),
      ScriptedTurn("done\n"),
    ])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    let read = await harness.runUntilTerminal()

    let errors = read.compactMap { event -> ParseError? in
      if case .parseError(let error) = event { return error }
      return nil
    }
    #expect(errors.map(\.line) == ["bogus 1 2"])
    expectNoDifference(harness.commands, [.click(.init())])
    #expect(backend.requests[1].messages.last!.text.contains("Could not run `bogus 1 2`"))
  }

  @Test func aReplyOfOnlySyntaxErrorsGivesTheModelAnotherTurn() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("oops\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    _ = await harness.runUntilTerminal()
    #expect(backend.requests.count == 2)
  }

  @Test func failedCommandsAreReportedToTheModel() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend)
    harness.outcome = { _ in .failed("Accessibility is not allowed") }
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    _ = await harness.runUntilTerminal()

    let note = backend.requests[1].messages.last!.text
    #expect(note.contains("The command `click` failed: Accessibility is not allowed"))
  }

  @Test func backendFailureStopsTheTaskAndCancelsRunningCommands() async throws {
    let backend = ScriptedBackend(turns: [.failing("boom", after: "click\n")])
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    let read = await harness.runUntilTerminal()

    #expect(read.contains(.cancelPending))
    #expect(harness.statuses.last == .failed("boom"))
  }

  @Test func theEngineWaitsForTheFirstScreenshot() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("done\n")])
    let harness = Harness(backend: backend)
    harness.send(.utterance("hello"))
    await harness.run { $0 == .status(.waitingForScreen) }
    #expect(backend.requests.isEmpty)

    harness.sendScreen(1)
    _ = await harness.runUntilTerminal()
    #expect(backend.requests.count == 1)
    #expect(backend.requests[0].messages[1].text.contains("User: hello"))
  }

  @Test func afterTheScreenPausesAFollowUpWaitsForAFreshScreenAndKeepsTheConversation() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("done \"one\"\n"), ScriptedTurn("done \"two\"\n")])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("first"))
    _ = await harness.runUntilTerminal()

    harness.send(.pauseScreen)
    await harness.run { $0 == .screenWanted(false) }
    harness.sendScreen(2, shade: 5)  // still in flight when capture stopped: too old to use
    harness.send(.utterance("second"))
    await harness.run { $0 == .screenWanted(true) }
    #expect(harness.events.suffix(2) == [.status(.waitingForScreen), .screenWanted(true)])
    #expect(backend.requests.count == 1)

    harness.sendScreen(3, shade: 9)
    _ = await harness.runUntilTerminal()
    #expect(backend.requests.count == 2)
    #expect(backend.requests[1].sessionID == backend.requests[0].sessionID)
    let conversation = backend.requests[1].messages.map(\.text).joined(separator: "\n")
    #expect(conversation.contains("User: first"))
    #expect(conversation.contains("User: second"))
  }

  @Test func theScreenIsNotPausedWhileATaskRuns() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("first"))
    await backend.waitForRequest(1)
    harness.send(.pauseScreen)
    backend.push("done \"one\"\n", request: 0)
    backend.finish(request: 0)
    _ = await harness.runUntilTerminal()
    #expect(!harness.events.contains(.screenWanted(false)))
  }

  @Test func whenCaptureFailsTheTaskFailsAndTheNextMessageAsksForTheScreenAgain() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("first"))
    await backend.waitForRequest(1)

    harness.send(.captureFailed("Screen capture stopped"))
    await harness.run { $0 == .status(.failed("Screen capture stopped")) }
    #expect(harness.events.contains(.screenWanted(false)))
    await backend.waitUntilCancelled(request: 0)

    harness.send(.utterance("again"))
    await harness.run { $0 == .screenWanted(true) }
    #expect(harness.statuses.last == .waitingForScreen)
  }

  @Test func stepLimitStopsRunawayLoops() async throws {
    let backend = ScriptedBackend { _, _ in ScriptedTurn("move 1 1\n") }
    let harness = Harness(
      backend: backend, configuration: EngineConfiguration(maxStepsPerTask: 3))
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    _ = await harness.runUntilTerminal()

    #expect(backend.requests.count == 3)
    guard case .failed(let message) = harness.statuses.last else {
      Issue.record("expected a failure status")
      return
    }
    #expect(message.contains("3 steps"))
  }

  @Test func zoomRequestsCaptureACropAndAttachItToTheNextTurn() async throws {
    let clock = TestClock<Duration>()
    let backend = ScriptedBackend(turns: [ScriptedTurn("zoom 10 20 30 40\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend, clock: clock)
    harness.sendScreen(1)
    harness.send(.utterance("read the small print"))
    let read = await harness.run { event in
      if case .captureZoom = event { return true }
      return false
    }
    #expect(read.last == .captureZoom(PictureRect(x: 10, y: 20, width: 30, height: 40)))

    let rect = PictureRect(x: 10, y: 20, width: 30, height: 40)
    harness.send(.frame(.solid(id: FrameID(99), kind: .zoom(rect), width: 30, height: 40)))
    await pause()
    await clock.advance(by: .seconds(1))
    _ = await harness.runUntilTerminal()

    let last = backend.requests[1].messages.last!
    #expect(last.frames.count == 1)
    #expect(last.frames[0].id == FrameID(99))
    #expect(last.text.contains("Zoom of x=10 y=20 w=30 h=40"))
  }

  @Test func theNextTurnWaitsForTheScreenToSettle() async throws {
    let clock = TestClock<Duration>()
    let backend = ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")])
    let harness = Harness(backend: backend, clock: clock)
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await harness.run { $0 == .status(.settling(TurnID(1))) }
    await pause()

    await clock.advance(by: .milliseconds(200))
    harness.sendScreen(2, shade: 200)
    await pause()
    await clock.advance(by: .milliseconds(200))
    await pause()
    #expect(backend.requests.count == 1, "a changing screen restarts the quiet timer")

    await clock.advance(by: .milliseconds(200))
    await harness.run(until: Self.isThinking(2))
    await waitForRequests(backend, 2)
    #expect(backend.requests[1].messages.last!.hasFrame)
    _ = await harness.runUntilTerminal()
  }

  @Test func aScreenThatNeverSettlesDoesNotBlockForever() async throws {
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
    await harness.run(until: Self.isThinking(2))
    _ = await harness.runUntilTerminal()
  }
}

@Suite(.timeLimit(.minutes(1))) struct EngineInterruptionTests {
  @Test func userInterventionCancelsTheReplyAndIsReportedOnTheNextTurn() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await backend.waitForRequest(1)
    backend.push("move 5 5\n", request: 0)
    await harness.run(until: EngineLoopTests.isCommand)

    harness.send(.userIntervened(.pointer, at: harness.now.value))
    let read = await harness.run { $0 == .status(.paused(.pointer)) }
    #expect(read.contains(.cancelPending))
    await backend.waitUntilCancelled(request: 0)

    harness.send(.utterance("carry on"))
    await backend.waitForRequest(2)
    let messages = backend.requests[1].messages
    #expect(messages.map(\.role) == [.system, .user, .assistant, .user])
    expectNoDifference(messages[2].text, "move 5 5\n")
    #expect(messages[3].text.contains("took over the mouse"))
    #expect(messages[3].text.contains("User: carry on"))
  }

  @Test func aNewMessageRedirectsARunningTask() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("first"))
    await backend.waitForRequest(1)
    backend.push("move 5 5\n", request: 0)
    await harness.run(until: EngineLoopTests.isCommand)

    harness.send(.utterance("second"))
    await backend.waitForRequest(2)
    await backend.waitUntilCancelled(request: 0)
    let last = backend.requests[1].messages.last!
    #expect(last.text.contains("User: second"))
    #expect(last.text.contains("sent a new message"))
    await harness.run { $0 == .cancelPending }
    #expect(harness.events.contains(.cancelPending))
  }

  @Test func interventionWhileIdleIsIgnored() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("done\n")])
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.userIntervened(.keyboard, at: harness.now.value))
    harness.send(.utterance("go"))
    _ = await harness.runUntilTerminal()
    #expect(!harness.statuses.contains(.paused(.keyboard)))
    #expect(!harness.events.contains(.cancelPending))
  }

  @Test func stopCancelsEverythingImmediately() async throws {
    let backend = GatedBackend()
    let harness = Harness(backend: backend)
    harness.autoComplete = false
    harness.sendScreen(1)
    harness.send(.utterance("go"))
    await backend.waitForRequest(1)
    backend.push("click\n", request: 0)
    await harness.run(until: EngineLoopTests.isCommand)

    harness.send(.stop)
    let read = await harness.run { $0 == .status(.stopped) }
    #expect(read.contains(.cancelPending))
    await backend.waitUntilCancelled(request: 0)
  }
}

@Suite struct EventCodingTests {
  @Test func eventsSurviveJSON() throws {
    let frame = Frame.solid(id: FrameID(3), width: 4, height: 2, blue: 1, green: 2, red: 3)
    let client: [ClientEvent] = [
      .frame(frame), .utterance("hi"),
      .commandFinished(
        CommandResult(id: CommandID(1), outcome: .failed("x"), executedAt: Date(timeIntervalSince1970: 5))),
      .userIntervened(.keyboard, at: Date(timeIntervalSince1970: 7)), .stop,
    ]
    for event in client {
      let data = try JSONEncoder().encode(event)
      expectNoDifference(try JSONDecoder().decode(ClientEvent.self, from: data), event)
    }

    let envelope = CommandEnvelope(
      id: CommandID(2), turn: TurnID(1), command: try Command(parsing: #"confirm "Go" 2000 : click 5 6"#),
      basisFrame: FrameID(3), basisCapturedAt: Date(timeIntervalSince1970: 1),
      readyAt: Date(timeIntervalSince1970: 2))
    let engine: [EngineEvent] = [
      .command(envelope), .cancelPending, .captureZoom(PictureRect(x: 1, y: 2, width: 3, height: 4)),
      .status(.paused(.pointer)), .status(.failed("x")), .parseError(ParseError(line: "a", message: "b")),
      .backendActive(BackendDescriptor(name: "OpenAI", isRemote: true, host: "api.openai.com")),
      .finished(message: nil),
    ]
    for event in engine {
      let data = try JSONEncoder().encode(event)
      expectNoDifference(try JSONDecoder().decode(EngineEvent.self, from: data), event)
    }
  }
}
