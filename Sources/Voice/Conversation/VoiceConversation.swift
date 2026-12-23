import CommandLanguage
import Engine
import Foundation
import os

private let log = FreefallLog.logger(.voice)

/// What a voice conversation can ask of the task side. The app wires these to `ClientRuntime`, so
/// this module never depends on the client and can be tested with plain closures.
public struct VoiceTaskControl: Sendable {
  /// Starts a task, or redirects the running one, exactly like a typed prompt.
  public var send: @Sendable (String) async -> Void
  /// Runs the action behind a confirm countdown now.
  public var proceedConfirm: @Sendable () async -> Void
  /// Cancels the action behind a confirm countdown and pauses, like pressing Esc. Returns `false` if
  /// the countdown had already run out, so the action happened.
  public var declineConfirm: @Sendable () async -> Bool
  /// Emergency stop, like the Stop button.
  public var stop: @Sendable () async -> Void

  public init(
    send: @escaping @Sendable (String) async -> Void,
    proceedConfirm: @escaping @Sendable () async -> Void,
    declineConfirm: @escaping @Sendable () async -> Bool,
    stop: @escaping @Sendable () async -> Void
  ) {
    self.send = send
    self.proceedConfirm = proceedConfirm
    self.declineConfirm = declineConfirm
    self.stop = stop
  }
}

/// What the task side tells a voice conversation.
public enum VoiceTaskEvent: Sendable {
  case engine(EngineEvent)
  case confirmArmed(label: String, milliseconds: Int)
  case confirmEnded
  /// The user typed a prompt while voice was on.
  case typed(String)
  /// A new screenshot, shared with GPT-Live only when screen sharing was turned on.
  case frame(Frame)
}

public struct VoiceEnding: Hashable, Sendable {
  public enum Reason: Hashable, Sendable {
    case userEnded
    /// Nobody spoke and no task ran for the idle timeout.
    case idle
    /// OpenAI ended it: the session expired, a safety filter, or the connection dropped.
    case closed(LiveServerEvent.CloseReason)
  }

  public var reason: Reason
  public var summary: LiveSessionSummary

  public init(reason: Reason, summary: LiveSessionSummary) {
    self.reason = reason
    self.summary = summary
  }
}

/// What a voice conversation reports to the app.
public enum VoiceEvent: Hashable, Sendable {
  case listening(sessionID: String)
  /// A transcript phrase, new or grown. The app shows it in the log, updated in place by `id`.
  case phrase(ConversationLedger.Phrase)
  /// A spoken request handed to the engine.
  case delegated(String)
  /// Freefall acted on a spoken "stop", "yes" or "no" by itself.
  case heard(SpokenIntent)
  case muted(Bool)
  case usage(seconds: Int)
  case latency(VoiceLatency)
  /// Something GPT-Live rejected or reported. The conversation goes on.
  case problem(String)
  case ended(VoiceEnding)
}

public struct VoiceConfiguration: Sendable {
  /// No speech and no running task for this long ends the conversation.
  public var idleTimeout: Duration
  /// Longest Freefall waits after a delegation for the transcript to catch up with it.
  public var delegationGrace: Duration
  /// How long a "yes" or "no" must stand before it answers a confirm, so "yes, but…" doesn't count.
  public var confirmSettle: Duration
  /// Progress goes to GPT-Live (silently) at most this often.
  public var progressInterval: Duration
  /// Whether screenshots are shared with GPT-Live as video.
  public var sharesScreen: Bool

  public init(
    idleTimeout: Duration = .seconds(120),
    delegationGrace: Duration = .milliseconds(600),
    confirmSettle: Duration = .milliseconds(300),
    progressInterval: Duration = .seconds(4),
    sharesScreen: Bool = false
  ) {
    self.idleTimeout = idleTimeout
    self.delegationGrace = delegationGrace
    self.confirmSettle = confirmSettle
    self.progressInterval = progressInterval
    self.sharesScreen = sharesScreen
  }
}

/// The bridge between GPT-Live and Freefall's engine, for client delegation.
///
///     GPT-Live ──transcripts──▶ ledger            (who said what, grouped into phrases)
///     GPT-Live ──delegation──▶ ledger.handoff ──▶ control.send(request)   (the engine does the work)
///     engine ──status, commands──▶ commentary (spoken) / thinking (silent) ──▶ GPT-Live
///     "stop" / "yes" / "no" ──▶ control.stop / proceedConfirm / declineConfirm   (without waiting)
public actor VoiceConversation {
  public nonisolated let events: AsyncStream<VoiceEvent>

  private let sink: AsyncStream<VoiceEvent>.Continuation
  private let session: LiveSession
  private let control: VoiceTaskControl
  private let configuration: VoiceConfiguration
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date

  private var ledger = ConversationLedger()
  private var progress = ProgressSummary()
  private var progressFlush: Task<Void, Never>?
  private var confirmCheck: Task<Void, Never>?
  private var delegation: Task<Void, Never>?
  private var pump: Task<Void, Never>?
  private var idleWatch: Task<Void, Never>?

  private var taskRunning = false
  private var confirm: (label: String, milliseconds: Int)?
  /// The delegation the current task came from, so results go back under its ID.
  private var active: VoiceLatency?
  private var awaitingAcknowledgement: [String: VoiceLatency] = [:]
  /// The next pause was caused by a spoken "no", not by the user taking over.
  private var idleFor: Duration = .zero
  private var ended = false

  public init(
    session: LiveSession,
    control: VoiceTaskControl,
    configuration: VoiceConfiguration = VoiceConfiguration(),
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    (events, sink) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .unbounded)
    self.session = session
    self.control = control
    self.configuration = configuration
    self.clock = clock
    self.now = now
  }

  /// Connects and starts listening. Throws if GPT-Live can't be reached or refuses the session.
  public func start() async throws {
    let id = try await session.start()
    log.info("GPT-Live session \(id, privacy: .public) started (screen shared: \(self.configuration.sharesScreen, privacy: .public))")
    sink.yield(.listening(sessionID: id))
    let events = session.events
    pump = Task { [weak self] in
      for await event in events {
        await self?.receive(event)
      }
      await self?.sessionEnded()
    }
    idleWatch = Task { [weak self, clock] in
      let tick = Duration.seconds(1)
      while !Task.isCancelled {
        do { try await clock.sleep(for: tick) } catch { return }
        await self?.tickIdle(tick)
      }
    }
  }

  /// Closes the session gracefully. A task that is running keeps running.
  public func end() async {
    await finish(.userEnded)
  }

  public func setMuted(_ muted: Bool) async {
    guard !ended else { return }
    await session.setMicrophoneMuted(muted)
    _ = try? await session.send(muted ? .inputAudioMute : .inputAudioUnmute)
    sink.yield(.muted(muted))
  }

  // MARK: - The task side

  public func handle(_ event: VoiceTaskEvent) async {
    guard !ended else { return }
    switch event {
    case .engine(let engineEvent):
      await handle(engineEvent)
    case .confirmArmed(let label, let milliseconds):
      idleFor = .zero
      confirm = (label, milliseconds)
      let seconds = max(1, Int((Double(milliseconds) / 1000).rounded()))
      await append(
        .commentary,
        "Freefall is about to \(label) in \(seconds) seconds. The user can say yes to do it now or no to "
          + "cancel; if they say nothing, it goes ahead.",
        delegationID: active?.delegation)
    case .confirmEnded:
      confirm = nil
      confirmCheck?.cancel()
    case .typed(let text):
      idleFor = .zero
      // A typed prompt replaces whatever was asked by voice.
      close(active, as: .replaced)
      active = nil
      await append(.thinking, "The user typed this request to Freefall: \"\(text)\"", delegationID: nil)
    case .frame(let frame):
      if configuration.sharesScreen { await session.shareFrame(frame) }
    }
  }

  private func handle(_ event: EngineEvent) async {
    switch event {
    case .command(let envelope):
      idleFor = .zero
      if active != nil, active?.firstCommandAt == nil { active?.firstCommandAt = now() }
      progress.record(envelope.command)
      scheduleProgress()

    case .status(let status):
      switch status {
      case .waitingForScreen, .thinking, .acting, .settling:
        taskRunning = true
        idleFor = .zero
      case .idle:
        taskRunning = false
      case .paused(let scope):
        taskRunning = false
        let what: String? =
          switch scope {
          case .pointer: "the mouse"
          case .keyboard: "the keyboard"
          case .all: "the mouse and keyboard"
          // Already said when the user's "no" was acted on.
          case .voice: nil
          }
        if let what {
          await append(
            .thinking,
            "The user took over \(what), so Freefall paused. It continues when the user asks it to.",
            delegationID: active?.delegation)
        }
      case .stopped:
        taskRunning = false
        progress = ProgressSummary()
        await append(.thinking, "Freefall's task was stopped.", delegationID: active?.delegation)
        close(active, as: .stopped)
        active = nil
      case .failed(let reason):
        taskRunning = false
        await result(.failed, "Freefall couldn't finish the task: \(reason)")
      case .finished(let message):
        taskRunning = false
        let message = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if message.isEmpty {
          await result(.finished, "Freefall finished the task.")
        } else if message.hasSuffix("?") {
          await result(.question, "Freefall needs an answer to continue. Ask the user: \(message)")
        } else {
          await result(.finished, "Freefall finished the task: \(message)")
        }
      }

    case .cancelPending, .captureZoom, .parseError, .backendActive, .turnLatency, .commandLatency, .finished,
      .screenWanted, .trace:
      break
    }
  }

  /// Reports the end of a task for GPT-Live to say.
  private func result(_ outcome: VoiceLatency.Outcome, _ text: String) async {
    progressFlush?.cancel()
    progress = ProgressSummary()
    var latency = active
    active = nil
    let eventID = await append(.commentary, text, delegationID: latency?.delegation)
    guard latency != nil else { return }
    latency?.resultSentAt = now()
    latency?.outcome = outcome
    if let eventID, let latency {
      awaitingAcknowledgement[eventID] = latency
    } else {
      close(latency, as: outcome)
    }
  }

  private func scheduleProgress() {
    guard progressFlush == nil else { return }
    let clock = self.clock
    let interval = configuration.progressInterval
    progressFlush = Task { [weak self] in
      try? await clock.sleep(for: interval)
      await self?.flushProgress()
    }
  }

  private func flushProgress() async {
    progressFlush = nil
    guard !ended, let text = progress.take() else { return }
    await append(.thinking, text, delegationID: active?.delegation)
  }

  // MARK: - GPT-Live

  private func receive(_ event: LiveServerEvent) async {
    guard !ended else { return }
    switch event {
    case .inputTranscript(let delta):
      idleFor = .zero
      let phrase = ledger.append(.user, delta)
      sink.yield(.phrase(phrase))
      await listen(to: phrase)
    case .outputTranscript(let delta):
      idleFor = .zero
      sink.yield(.phrase(ledger.append(.assistant, delta)))
    case .delegationCreated(let id, let offset):
      idleFor = .zero
      log.info("delegation \(id, privacy: .public) at \(offset, privacy: .public) ms")
      // Off the pump, so transcripts keep arriving while it waits; in order, behind any earlier one.
      let previous = delegation
      delegation = Task { [weak self] in
        await previous?.value
        await self?.delegate(id: id, offset: offset)
      }
    case .appended(_, let clientEventID):
      if let clientEventID, var latency = awaitingAcknowledgement.removeValue(forKey: clientEventID) {
        latency.resultAcknowledgedAt = now()
        sink.yield(.latency(latency))
      }
    case .usage(let seconds, _):
      sink.yield(.usage(seconds: seconds))
    case .error(let info):
      log.error("GPT-Live error: \(info.message, privacy: .public)")
      sink.yield(.problem(info.message))
    case .started, .outputAudio, .muted, .unmuted, .closed, .info, .other:
      break
    }
  }

  /// Acts on a spoken "stop" at once, and on "yes" or "no" during a confirm once it has settled.
  private func listen(to phrase: ConversationLedger.Phrase) async {
    guard phrase.speaker == .user, phrase.handledAs == nil, !phrase.handedOff else { return }
    if confirm != nil {
      if SpokenIntent.stop(in: phrase.text) {
        await act(.decline, on: phrase.id)
        return
      }
      confirmCheck?.cancel()
      let clock = self.clock
      let settle = configuration.confirmSettle
      let id = phrase.id
      confirmCheck = Task { [weak self] in
        do { try await clock.sleep(for: settle) } catch { return }
        await self?.answerConfirm(phraseID: id)
      }
    } else if taskRunning, SpokenIntent.stop(in: phrase.text) {
      await act(.stop, on: phrase.id)
    }
  }

  private func answerConfirm(phraseID: Int) async {
    guard confirm != nil, let phrase = ledger.openUserPhrase, phrase.id == phraseID,
      let answer = SpokenIntent.confirmAnswer(in: phrase.text)
    else { return }
    await act(answer, on: phrase.id)
  }

  private func act(_ intent: SpokenIntent, on phraseID: Int) async {
    log.info("acting on a spoken \(String(describing: intent), privacy: .public)")
    ledger.markHandled(phraseID, as: intent)
    confirmCheck?.cancel()
    switch intent {
    case .stop:
      await control.stop()
      sink.yield(.heard(intent))
    case .affirm:
      confirm = nil
      await control.proceedConfirm()
      sink.yield(.heard(intent))
      await append(.thinking, "The user said yes, so Freefall went ahead.", delegationID: active?.delegation)
    case .decline:
      let label = confirm?.label ?? "that action"
      confirm = nil
      let cancelled = await control.declineConfirm()
      sink.yield(.heard(intent))
      let text =
        cancelled
        ? "The user said no, so Freefall cancelled \"\(label)\" and paused. It continues when asked."
        : "The user said no, but the countdown had already run out, so \"\(label)\" happened. Freefall paused. It continues when asked."
      await append(.thinking, text, delegationID: active?.delegation)
    }
  }

  private func delegate(id: String, offset: Int) async {
    var latency = VoiceLatency(delegation: id, delegatedAt: now())

    // The delegation can arrive before the transcript of what triggered it.
    var waited = Duration.zero
    let step = Duration.milliseconds(100)
    while waited < configuration.delegationGrace, (ledger.lastUserSpeechEnd ?? -1) < offset - 250 {
      do { try await clock.sleep(for: step) } catch { return }
      waited += step
    }
    guard !ended else { return }

    // A "yes", "no" or "stop" that GPT-Live also delegated is Freefall's to handle, not a new task.
    if let phrase = ledger.openUserPhrase {
      if confirm != nil, let answer = SpokenIntent.confirmAnswer(in: phrase.text) {
        await act(answer, on: phrase.id)
      } else if taskRunning, SpokenIntent.stop(in: phrase.text) {
        await act(.stop, on: phrase.id)
      }
    }

    let handoff = ledger.handoff()
    if let end = handoff.lastUserSpeechEnd ?? ledger.lastUserSpeechEnd {
      latency.speechEndToDelegationMilliseconds = max(0, offset - end)
    }
    guard !handoff.userText.isEmpty else {
      log.info("delegation \(id, privacy: .public): nothing new to do")
      latency.outcome = .ignored
      let state = taskRunning ? "Freefall is still working on the current task." : "Freefall has nothing new to do."
      await append(
        .thinking, "There is no new request: Freefall already acted on what the user said. \(state)",
        delegationID: id)
      sink.yield(.latency(latency))
      return
    }

    close(active, as: .replaced)
    let request = Self.request(from: handoff)
    latency.handedOffAt = now()
    active = latency
    log.info(
      "delegation \(id, privacy: .public) handed to the engine (\(request.count, privacy: .public) characters, waited \(Int(waited / .milliseconds(1)), privacy: .public) ms for the transcript)"
    )
    await control.send(request + "\n" + Self.engineNote)
    sink.yield(.delegated(request))
  }

  /// The engine sees the user's words; what GPT-Live had just said goes along as an app note so a
  /// short answer such as "the second one" makes sense.
  static func request(from handoff: ConversationLedger.Handoff) -> String {
    guard !handoff.assistantText.isEmpty else { return handoff.userText }
    let said = String(handoff.assistantText.suffix(400))
    return handoff.userText + "\n\(Transcript.appNotePrefix) Before this, the voice assistant said: \"\(said)\""
  }

  /// Goes with every spoken request instead of living in the system prompt, so the prompt (and its
  /// cache) stays the same whether or not a voice conversation is on.
  static let engineNote =
    "\(Transcript.appNotePrefix) This was spoken, so the words above are a speech transcript and may "
    + "contain mistakes. Your done message is read aloud: one short, plain sentence."

  // MARK: - Sending

  private enum AppendKind {
    case thinking
    case commentary
  }

  /// Sends text in chunks GPT-Live accepts. Returns the event ID of the last chunk.
  @discardableResult
  private func append(_ kind: AppendKind, _ text: String, delegationID: String?) async -> String? {
    guard !ended else { return nil }
    var lastID: String?
    for chunk in AppendChunker.chunks(text) {
      let event: LiveClientEvent =
        kind == .commentary
        ? .commentaryAppend(chunk, delegationID: delegationID) : .thinkingAppend(chunk, delegationID: delegationID)
      do {
        lastID = try await session.send(event)
      } catch {
        sink.yield(.problem(error.localizedDescription))
        return nil
      }
    }
    return lastID
  }

  private func close(_ latency: VoiceLatency?, as outcome: VoiceLatency.Outcome) {
    guard var latency else { return }
    latency.outcome = latency.outcome ?? outcome
    sink.yield(.latency(latency))
  }

  // MARK: - Ending

  private func tickIdle(_ tick: Duration) async {
    guard !ended else { return }
    if taskRunning || confirm != nil {
      idleFor = .zero
      return
    }
    idleFor += tick
    if idleFor >= configuration.idleTimeout {
      await finish(.idle)
    }
  }

  private func finish(_ reason: VoiceEnding.Reason) async {
    guard !ended else { return }
    ended = true
    idleWatch?.cancel()
    confirmCheck?.cancel()
    progressFlush?.cancel()
    delegation?.cancel()
    let summary = await session.close()
    log.info("voice ended (\(String(describing: reason), privacy: .public)), \(summary.usageSeconds ?? -1, privacy: .public) s billed")
    flushLatency()
    sink.yield(.ended(VoiceEnding(reason: reason, summary: summary)))
    sink.finish()
    pump?.cancel()
  }

  /// OpenAI ended the session (or the connection dropped) without Freefall asking.
  private func sessionEnded() async {
    guard !ended else { return }
    ended = true
    idleWatch?.cancel()
    confirmCheck?.cancel()
    progressFlush?.cancel()
    delegation?.cancel()
    let summary = await session.summary
    log.notice("GPT-Live ended the session: \(String(describing: summary.reason), privacy: .public), \(summary.usageSeconds ?? -1, privacy: .public) s billed")
    flushLatency()
    sink.yield(.ended(VoiceEnding(reason: .closed(summary.reason ?? .connectionLost), summary: summary)))
    sink.finish()
  }

  private func flushLatency() {
    for latency in awaitingAcknowledgement.values { sink.yield(.latency(latency)) }
    awaitingAcknowledgement = [:]
    // A task still running when voice ends has no outcome yet.
    if let active { sink.yield(.latency(active)) }
    active = nil
  }
}
