import CommandLanguage
import Dependencies
import Foundation
import os

private let log = FreefallLog.logger(.engine)

/// The brain of a Freefall session: turns user requests and screenshots into model calls, parses the
/// streamed reply into commands, and hands each command to the client the moment its line is complete.
///
/// The engine only talks to the outside world through `ClientEvent` (in) and `EngineEvent` (out).
/// Both are `Codable` and carry plain data, so the engine can run in-process today and in a helper
/// process later without changing its callers.
///
/// All state is mutated from a single consumer loop that handles one input at a time and never
/// suspends mid-input, so there is no reentrancy to reason about. Anything slow (the model stream,
/// timers) runs in child tasks that only post inputs back to that loop.
public actor Engine {
  public nonisolated let events: AsyncStream<EngineEvent>

  private enum BackendOutput: Sendable {
    case chunk(ModelChunk)
    case finished
    case failed(String)
  }

  private enum Input: Sendable {
    case client(ClientEvent)
    case backend(TurnID, BackendOutput)
    case settleQuiet(settle: Int, sequence: Int)
    case settleMax(settle: Int)
  }

  private struct ActiveTurn {
    var id: TurnID
    var basisFrame: FrameID?
    var basisCapturedAt: Date?
    var parser = StreamParser()
    var assistantText = ""
    var assistantAppended = false
    var requestSentAt: Date
    var firstChunkAt: Date?
    var usage: ModelUsage?
    var inFlight: [CommandID: CommandEnvelope] = [:]
    var forwardedCommands = 0
    var sawParseError = false
    var replyFinished = false
    var isDone = false
    var doneMessage: String?
    var pendingZooms: [PictureRect] = []
    var backendTask: Task<Void, Never>?
  }

  private struct Settle {
    var id: Int
    var turn: TurnID
    var startedAt: Date
    /// Frames that differed from the one before while waiting.
    var changes = 0
    var quietElapsed = false
    var quietSequence = 0
    var zoomsWaiting: Int
    var zoomFrames: [Frame] = []
    var quietTask: Task<Void, Never>?
    var maxTask: Task<Void, Never>?
  }

  @Dependency(\.modelBackend) private var backend
  @Dependency(\.continuousClock) private var clock
  @Dependency(\.date.now) private var now
  @Dependency(\.uuid) private var uuid

  private nonisolated let inputs: AsyncStream<Input>.Continuation
  private let sink: AsyncStream<EngineEvent>.Continuation
  private let configuration: EngineConfiguration

  private var status: EngineStatus = .idle
  private var transcript: Transcript?
  private var sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
  private var selector: FrameSelector
  private var latestScreen: Frame?
  private var nextTurn = 1
  private var nextCommand = 1
  private var nextSettle = 1
  private var stepsInTask = 0
  private var turn: ActiveTurn?
  private var settle: Settle?
  private var pendingNotes: [String] = []
  private var awaitingScreen = false
  private var deferredUserText: String?
  /// `false` while capture is paused between tasks; screenshots still in flight are ignored.
  private var screenWanted = true

  public init(configuration: EngineConfiguration = EngineConfiguration()) {
    let (events, sink) = AsyncStream.makeStream(of: EngineEvent.self)
    let (inputStream, inputs) = AsyncStream.makeStream(of: Input.self)
    self.events = events
    self.sink = sink
    self.inputs = inputs
    self.configuration = configuration
    self.selector = FrameSelector(policy: configuration.frameSelection)
    Task { [self] in
      await self.run(inputStream)
    }
  }

  /// Delivers an event from the client. Safe to call from any thread.
  public nonisolated func send(_ event: ClientEvent) {
    inputs.yield(.client(event))
  }

  /// Stops the engine and finishes `events`.
  public nonisolated func shutdown() {
    inputs.finish()
  }

  private func run(_ stream: AsyncStream<Input>) async {
    for await input in stream {
      handle(input)
    }
    cancelActiveTurn(.shutdown)
    sink.finish()
  }

  // MARK: - Input handling

  private func handle(_ input: Input) {
    switch input {
    case .client(let event):
      handle(event)
    case .backend(let turnID, let output):
      guard turn?.id == turnID else { return }
      handle(output)
    case .settleQuiet(let settleID, let sequence):
      guard settle?.id == settleID, settle?.quietSequence == sequence else { return }
      settle?.quietElapsed = true
      completeSettleIfReady()
    case .settleMax(let settleID):
      guard settle?.id == settleID else { return }
      finishSettle(.maxWait)
    }
  }

  private func handle(_ event: ClientEvent) {
    switch event {
    case .frame(let frame):
      handle(frame: frame)

    case .utterance(let text):
      let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return }
      if turn != nil {
        cancelActiveTurn(.newMessage)
        emit(.cancelPending)
        pendingNotes.append(
          "The user sent a new message, so your previous commands were discarded.")
      }
      stepsInTask = 0
      beginTurn(userText: text)

    case .commandFinished(let result):
      handle(result: result)

    case .userIntervened(let scope, _):
      guard turn != nil else { return }
      cancelActiveTurn(.userIntervened(scope))
      emit(.cancelPending)
      let what =
        switch scope {
        case .pointer: "The user took over the mouse while you were working"
        case .keyboard: "The user took over the keyboard while you were working"
        case .all: "The user took over the mouse and keyboard while you were working"
        case .voice: "The user said no to the action you were about to take"
        }
      pendingNotes.append(
        "\(what), so your remaining commands were discarded. Do not continue until they tell you to.")
      setStatus(.paused(scope))

    case .stop:
      cancelActiveTurn(.stopped)
      awaitingScreen = false
      deferredUserText = nil
      stepsInTask = 0
      emit(.cancelPending)
      setStatus(.stopped)

    case .pauseScreen:
      guard screenWanted, turn == nil, settle == nil, !awaitingScreen else { return }
      screenWanted = false
      latestScreen = nil
      emit(.screenWanted(false))

    case .resumeScreen:
      wantScreen()

    case .captureFailed(let message):
      cancelActiveTurn(.stopped)
      awaitingScreen = false
      deferredUserText = nil
      stepsInTask = 0
      emit(.cancelPending)
      latestScreen = nil
      if screenWanted {
        screenWanted = false
        emit(.screenWanted(false))
      }
      setStatus(.failed(message))
    }
  }

  private func wantScreen() {
    guard !screenWanted else { return }
    screenWanted = true
    emit(.screenWanted(true))
  }

  private func handle(frame: Frame) {
    guard frame.isValid else { return }
    switch frame.kind {
    case .screen:
      guard screenWanted else { return }
      latestScreen = frame
      let changed = selector.observe(frame)
      if awaitingScreen {
        awaitingScreen = false
        let text = deferredUserText
        deferredUserText = nil
        beginTurn(userText: text)
      } else if settle != nil, changed {
        settle!.changes += 1
        restartQuietTimer()
      }
    case .zoom:
      guard settle != nil, settle!.zoomsWaiting > 0 else { return }
      settle!.zoomFrames.append(frame)
      settle!.zoomsWaiting -= 1
      completeSettleIfReady()
    }
  }

  private func handle(result: CommandResult) {
    guard let envelope = turn?.inFlight.removeValue(forKey: result.id) else { return }
    switch result.outcome {
    case .completed:
      emit(
        .commandLatency(
          CommandLatency(
            command: envelope.id,
            turn: envelope.turn,
            frameCapturedAt: envelope.basisCapturedAt,
            readyAt: envelope.readyAt,
            executedAt: result.executedAt
          )))
    case .failed(let reason):
      pendingNotes.append("The command `\(envelope.command.line)` failed: \(reason)")
    case .cancelled:
      break
    }
    checkTurnProgress()
  }

  private func handle(_ output: BackendOutput) {
    guard turn != nil else { return }
    switch output {
    case .chunk(.text(let text)):
      if turn!.firstChunkAt == nil { turn!.firstChunkAt = now }
      turn!.assistantText += text
      process(turn!.parser.feed(text))

    case .chunk(.usage(let usage)):
      turn!.usage = usage

    case .finished:
      process(turn!.parser.finish())
      guard turn != nil else { return }
      appendAssistantIfNeeded()
      reportTurnEnd(.finished)
      checkTurnProgress()

    case .failed(let message):
      let hadCommands = !(turn?.inFlight.isEmpty ?? true)
      reportTurnEnd(.failed(message))
      cancelActiveTurn(.stopped)
      if hadCommands { emit(.cancelPending) }
      setStatus(.failed(message))
    }
  }

  /// Marks the model call over and reports how long it took and how it ended. Once per turn.
  private func reportTurnEnd(_ outcome: TurnOutcome) {
    guard let active = turn, !active.replyFinished else { return }
    turn!.replyFinished = true
    let latency = TurnLatency(
      turn: active.id,
      frame: active.basisFrame,
      frameCapturedAt: active.basisCapturedAt,
      requestSentAt: active.requestSentAt,
      firstChunkAt: active.firstChunkAt,
      finishedAt: now,
      usage: active.usage,
      outcome: outcome
    )
    emit(.turnLatency(latency))
    let firstText = latency.firstChunkAt.map { Int($0.timeIntervalSince(latency.requestSentAt) * 1000) }
    let total = Int(latency.finishedAt.timeIntervalSince(latency.requestSentAt) * 1000)
    switch outcome {
    case .finished:
      log.info(
        "\(active.id, privacy: .public) reply finished: first text \(firstText ?? -1, privacy: .public) ms, total \(total, privacy: .public) ms, \(active.forwardedCommands, privacy: .public) commands, tokens in \(active.usage?.inputTokens ?? -1, privacy: .public) cached \(active.usage?.cachedInputTokens ?? -1, privacy: .public) out \(active.usage?.outputTokens ?? -1, privacy: .public)"
      )
    case .failed(let message):
      log.error("\(active.id, privacy: .public) failed after \(total, privacy: .public) ms: \(message, privacy: .public)")
    case .cancelled(let reason):
      log.notice("\(active.id, privacy: .public) cancelled after \(total, privacy: .public) ms: \(String(describing: reason), privacy: .public)")
    }
  }

  // MARK: - Turns

  private func beginTurn(userText: String?, zooms: [Frame] = []) {
    guard let screen = latestScreen else {
      awaitingScreen = true
      let combined = [deferredUserText, userText].compactMap { $0 }.joined(separator: "\n")
      deferredUserText = combined.isEmpty ? nil : combined
      setStatus(.waitingForScreen)
      wantScreen()
      return
    }

    stepsInTask += 1
    guard stepsInTask <= configuration.maxStepsPerTask else {
      stepsInTask = 0
      emit(.cancelPending)
      setStatus(.failed("Stopped after \(configuration.maxStepsPerTask) steps without finishing"))
      return
    }

    if transcript == nil || transcript!.pictureSize != screen.size {
      transcript = Transcript(pictureSize: screen.size, policy: configuration.compaction)
      sessionID = uuid()
      selector.reset()
      selector.observe(screen)
      emit(.trace(.conversationStarted(sessionID: sessionID, pictureSize: screen.size)))
    }

    let turnID = TurnID(nextTurn)
    nextTurn += 1

    let changedCells = selector.changedCellsSinceSent(screen)
    let update: ScreenUpdate
    if selector.differsFromSent(screen) {
      update = .frame(screen)
      selector.markSent(screen)
    } else {
      update = .unchanged
    }
    emit(
      .trace(
        .screenChosen(
          turn: turnID, frame: screen.id, capturedAt: screen.capturedAt,
          sent: { if case .frame = update { true } else { false } }(), changedCells: changedCells)))

    let notes = pendingNotes
    pendingNotes = []
    transcript!.appendUserTurn(userText: userText, notes: notes, screen: update, zooms: zooms)
    let compacted = transcript!.compactIfNeeded()
    log.info(
      "\(turnID, privacy: .public) request: \(userText == nil ? "continuing" : "new request", privacy: .public), \(screen.id, privacy: .public) \({ if case .frame = update { "sent" } else { "unchanged" } }(), privacy: .public) (\(changedCells ?? -1, privacy: .public) cells changed), \(notes.count, privacy: .public) notes, \(zooms.count, privacy: .public) zooms\(compacted ? ", compacted" : "", privacy: .public)"
    )
    let request = ModelRequest(
      sessionID: sessionID,
      turn: turnID,
      messages: transcript!.messages,
      options: configuration.modelOptions
    )
    let backend = self.backend
    let inputs = self.inputs

    var active = ActiveTurn(
      id: turnID,
      basisFrame: screen.id,
      basisCapturedAt: screen.capturedAt,
      requestSentAt: now
    )
    active.backendTask = Task {
      do {
        for try await chunk in backend.respond(to: request) {
          try Task.checkCancellation()
          inputs.yield(.backend(turnID, .chunk(chunk)))
        }
        inputs.yield(.backend(turnID, .finished))
      } catch is CancellationError {
      } catch {
        inputs.yield(.backend(turnID, .failed("\(error)")))
      }
    }
    turn = active
    emit(.backendActive(backend.descriptor))
    setStatus(.thinking(turnID))
  }

  private func process(_ parsed: [StreamParser.Event]) {
    for event in parsed {
      guard turn != nil else { return }
      switch event {
      case .command(let command, _):
        guard !turn!.isDone else { continue }
        switch command {
        case .done(let message):
          turn!.isDone = true
          turn!.doneMessage = message
        case .zoom(let rect):
          turn!.pendingZooms.append(rect)
        default:
          forward(command)
        }
      case .error(let error):
        log.notice("\(self.turn!.id, privacy: .public) could not parse a line: \(error.message, privacy: .public)")
        turn!.sawParseError = true
        pendingNotes.append("Could not run `\(error.line)`: \(error.message)")
        emit(.parseError(error))
      }
    }
  }

  private func forward(_ command: Command) {
    guard let active = turn else { return }
    let envelope = CommandEnvelope(
      id: CommandID(nextCommand),
      turn: active.id,
      command: command,
      basisFrame: active.basisFrame,
      basisCapturedAt: active.basisCapturedAt,
      readyAt: now
    )
    nextCommand += 1
    turn!.inFlight[envelope.id] = envelope
    turn!.forwardedCommands += 1
    emit(.command(envelope))
  }

  private func checkTurnProgress() {
    guard let active = turn, active.replyFinished else { return }
    guard active.inFlight.isEmpty else {
      setStatus(.acting(active.id))
      return
    }
    guard settle == nil else { return }

    if active.isDone {
      conclude(message: active.doneMessage)
    } else if active.forwardedCommands == 0, active.pendingZooms.isEmpty, !active.sawParseError {
      // The model answered without acting or asking to look again: treat its reply as the result.
      let reply = active.assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
      conclude(message: reply.isEmpty ? nil : reply)
    } else {
      startSettle()
    }
  }

  private func conclude(message: String?) {
    turn = nil
    stepsInTask = 0
    emit(.finished(message: message))
    setStatus(.finished(message: message))
  }

  private func appendAssistantIfNeeded() {
    guard var active = turn, !active.assistantAppended else { return }
    active.assistantAppended = true
    turn = active
    if !active.assistantText.isEmpty {
      transcript?.appendAssistant(active.assistantText)
    }
  }

  /// Ends the current turn without finishing the task: stops the model stream and timers and
  /// records whatever the model had written so far.
  private func cancelActiveTurn(_ reason: TurnCancellation) {
    guard let active = turn else { return }
    active.backendTask?.cancel()
    reportTurnEnd(.cancelled(reason))
    appendAssistantIfNeeded()
    if let current = settle {
      current.quietTask?.cancel()
      current.maxTask?.cancel()
      emit(
        .trace(.settleEnded(turn: current.turn, reason: .cancelled, screenChanges: current.changes, at: now)))
    }
    settle = nil
    turn = nil
  }

  // MARK: - Settling

  private func startSettle() {
    guard let active = turn else { return }
    let settleID = nextSettle
    nextSettle += 1
    let zooms = active.pendingZooms
    turn?.pendingZooms = []
    settle = Settle(id: settleID, turn: active.id, startedAt: now, zoomsWaiting: zooms.count)
    emit(.trace(.settleStarted(turn: active.id, zooms: zooms.count, at: now)))
    for rect in zooms { emit(.captureZoom(rect)) }
    setStatus(.settling(active.id))

    let clock = self.clock
    let inputs = self.inputs
    let maxDuration = configuration.settleMax
    settle?.maxTask = Task {
      do { try await clock.sleep(for: maxDuration) } catch { return }
      inputs.yield(.settleMax(settle: settleID))
    }
    restartQuietTimer()
  }

  private func restartQuietTimer() {
    guard var current = settle else { return }
    current.quietTask?.cancel()
    current.quietElapsed = false
    current.quietSequence += 1
    let settleID = current.id
    let sequence = current.quietSequence
    let clock = self.clock
    let inputs = self.inputs
    let quiet = configuration.settleQuiet
    current.quietTask = Task {
      do { try await clock.sleep(for: quiet) } catch { return }
      inputs.yield(.settleQuiet(settle: settleID, sequence: sequence))
    }
    settle = current
  }

  private func completeSettleIfReady() {
    guard let current = settle, current.quietElapsed, current.zoomsWaiting == 0 else { return }
    finishSettle(.quiet)
  }

  private func finishSettle(_ reason: SettleEnd) {
    guard let current = settle else { return }
    current.quietTask?.cancel()
    current.maxTask?.cancel()
    emit(.trace(.settleEnded(turn: current.turn, reason: reason, screenChanges: current.changes, at: now)))
    let waited = Int(now.timeIntervalSince(current.startedAt) * 1000)
    if reason == .maxWait {
      log.notice(
        "\(current.turn, privacy: .public) screen did not settle: took the latest screenshot after \(waited, privacy: .public) ms (\(current.changes, privacy: .public) changes, \(current.zoomsWaiting, privacy: .public) zooms missing)"
      )
    } else {
      log.debug("\(current.turn, privacy: .public) screen settled after \(waited, privacy: .public) ms (\(current.changes, privacy: .public) changes)")
    }
    settle = nil
    turn = nil
    beginTurn(userText: nil, zooms: current.zoomFrames)
  }

  // MARK: - Output

  private func emit(_ event: EngineEvent) {
    sink.yield(event)
  }

  private func setStatus(_ new: EngineStatus) {
    guard new != status else { return }
    status = new
    log.debug("status \(String(describing: new), privacy: .public)")
    emit(.status(new))
  }
}
