import Clocks
import CommandLanguage
import CustomDump
import Engine
import Foundation
import Synchronization
import Testing

@testable import Voice

/// Records what the conversation asked the task side to do.
final class TaskRecorder: Sendable {
  private let storage = Mutex<[String]>([])

  var calls: [String] { storage.withLock { $0 } }

  func record(_ call: String) { storage.withLock { $0.append(call) } }

  var control: VoiceTaskControl {
    VoiceTaskControl(
      send: { [self] text in
        // Every spoken request carries the same note for the engine; `spokenRequestCarriesANote` checks it.
        record("send: \(text.replacingOccurrences(of: "\n" + VoiceConversation.engineNote, with: ""))")
      },
      proceedConfirm: { [self] in record("proceed") },
      declineConfirm: { [self] in
        record("decline")
        return true
      },
      stop: { [self] in record("stop") })
  }
}

/// A running conversation over a fake transport.
struct ConversationRig {
  let transport = FakeLiveTransport()
  let recorder = TaskRecorder()
  let conversation: VoiceConversation
  let clock: TestClock<Duration>
  var events: AsyncStream<VoiceEvent>.Iterator

  init(clock: TestClock<Duration> = TestClock(), configuration: VoiceConfiguration = VoiceConfiguration()) async throws {
    self.clock = clock
    let session = LiveSession(transport: transport, configuration: .init(instructions: ""), clock: clock)
    conversation = VoiceConversation(
      session: session, control: recorder.control, configuration: configuration, clock: clock,
      now: { Date(timeIntervalSince1970: 1_000) })
    events = conversation.events.makeAsyncIterator()
    try await conversation.start()
    #expect(await events.next() == .listening(sessionID: "live_fake"))
  }

  func user(_ text: String, _ start: Int, _ end: Int) {
    transport.push(.inputTranscript(.init(text: text, startMilliseconds: start, endMilliseconds: end)))
  }

  func assistant(_ text: String, _ start: Int, _ end: Int) {
    transport.push(.outputTranscript(.init(text: text, startMilliseconds: start, endMilliseconds: end)))
  }

  func delegate(_ id: String, at offset: Int) {
    transport.push(.delegationCreated(id: id, offsetMilliseconds: offset))
  }

  func status(_ status: EngineStatus) async {
    await conversation.handle(.engine(.status(status)))
  }

  /// Lets pending work reach its next sleep, then moves time on.
  func advance(by duration: Duration) async {
    await settle()
    await clock.advance(by: duration)
    await settle()
  }

  /// Skips events until one matches.
  mutating func next(where predicate: (VoiceEvent) -> Bool) async -> VoiceEvent? {
    while let event = await events.next() {
      if predicate(event) { return event }
    }
    return nil
  }

  mutating func nextDelegated() async -> String? {
    if case .delegated(let text) = await next(where: { if case .delegated = $0 { true } else { false } }) {
      return text
    }
    return nil
  }

  mutating func nextLatency() async -> VoiceLatency? {
    if case .latency(let latency) = await next(where: { if case .latency = $0 { true } else { false } }) {
      return latency
    }
    return nil
  }

  mutating func nextHeard() async -> SpokenIntent? {
    if case .heard(let intent) = await next(where: { if case .heard = $0 { true } else { false } }) {
      return intent
    }
    return nil
  }
}

/// Lets queued tasks and actor hops run before the test moves a `TestClock`.
func settle() async {
  for _ in 0..<200 { await Task.yield() }
}

// Serialized: the clock-driven tests rely on queued work reaching its sleep before time moves.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct VoiceConversationTests {
  @Test func aDelegationHandsWhatTheUserSaidToTheEngine() async throws {
    var rig = try await ConversationRig()
    rig.user("Open Safari", 0, 800)
    rig.delegate("del_1", at: 900)
    #expect(await rig.nextDelegated() == "Open Safari")
    #expect(rig.recorder.calls == ["send: Open Safari"])
  }

  @Test func aSpokenRequestTellsTheEngineItWasSpoken() async throws {
    let recorder = Mutex<[String]>([])
    let transport = FakeLiveTransport()
    let clock = TestClock<Duration>()
    let conversation = VoiceConversation(
      session: LiveSession(transport: transport, configuration: .init(instructions: ""), clock: clock),
      control: VoiceTaskControl(
        send: { text in recorder.withLock { $0.append(text) } }, proceedConfirm: {}, declineConfirm: { true },
        stop: {}),
      clock: clock)
    var events = conversation.events.makeAsyncIterator()
    try await conversation.start()
    transport.push(.inputTranscript(.init(text: "Open Safari", startMilliseconds: 0, endMilliseconds: 800)))
    transport.push(.delegationCreated(id: "del_1", offsetMilliseconds: 900))
    while let event = await events.next() {
      if case .delegated = event { break }
    }
    expectNoDifference(
      recorder.withLock { $0 },
      [
        """
        Open Safari
        [freefall] This was spoken, so the words above are a speech transcript and may contain mistakes. \
        Your done message is read aloud: one short, plain sentence.
        """
      ])
  }

  @Test func whatTheAssistantJustAskedGoesAlongAsContext() async throws {
    var rig = try await ConversationRig()
    rig.user("Open my report", 0, 800)
    rig.delegate("del_1", at: 900)
    _ = await rig.nextDelegated()
    rig.assistant("Which one, the March or the April report?", 1_000, 3_000)
    rig.user("April", 3_500, 4_000)
    rig.delegate("del_2", at: 4_100)
    let request = await rig.nextDelegated()
    expectNoDifference(
      request,
      "April\n[freefall] Before this, the voice assistant said: \"Which one, the March or the April report?\"")
  }

  @Test func aTranscriptThatArrivesAfterTheDelegationIsWaitedFor() async throws {
    var rig = try await ConversationRig()
    rig.delegate("del_1", at: 1_000)
    await rig.advance(by: .milliseconds(200))
    #expect(rig.recorder.calls.isEmpty)
    rig.user("Open Notes", 100, 950)
    await rig.advance(by: .milliseconds(100))
    #expect(await rig.nextDelegated() == "Open Notes")
  }

  @Test func aDelegationWithoutAnyTranscriptGivesUpAfterTheGrace() async throws {
    var rig = try await ConversationRig()
    rig.delegate("del_1", at: 1_000)
    await rig.advance(by: .milliseconds(600))
    #expect(try #require(await rig.nextLatency()).outcome == .ignored)
    #expect(rig.recorder.calls.isEmpty)
  }

  @Test func theResultIsSpokenUnderTheDelegationAndItsLatencyRecorded() async throws {
    var rig = try await ConversationRig()
    rig.user("Open Safari", 0, 800)
    rig.delegate("del_1", at: 1_000)
    _ = await rig.nextDelegated()
    await rig.status(.thinking(TurnID(1)))
    await rig.conversation.handle(
      .engine(
        .command(
          CommandEnvelope(
            id: CommandID(1), turn: TurnID(1), command: .key(KeyChord(parsing: "spotlight")!), basisFrame: nil,
            basisCapturedAt: nil, readyAt: Date()))))
    await rig.status(.finished(message: "Safari is open."))
    #expect(rig.transport.appends == ["commentary[del_1]: Freefall finished the task: Safari is open."])

    rig.transport.push(.appended(.commentary, clientEventID: "freefall_1"))
    let latency = try #require(await rig.nextLatency())
    expectNoDifference(
      latency,
      VoiceLatency(
        delegation: "del_1", speechEndToDelegationMilliseconds: 200, delegatedAt: Date(timeIntervalSince1970: 1_000),
        handedOffAt: Date(timeIntervalSince1970: 1_000), firstCommandAt: Date(timeIntervalSince1970: 1_000),
        resultSentAt: Date(timeIntervalSince1970: 1_000), resultAcknowledgedAt: Date(timeIntervalSince1970: 1_000),
        outcome: .finished))
  }

  @Test func aQuestionFromFreefallIsPutToTheUser() async throws {
    var rig = try await ConversationRig()
    rig.user("Email Sam", 0, 800)
    rig.delegate("del_1", at: 900)
    _ = await rig.nextDelegated()
    await rig.status(.finished(message: "Which Sam, Sam Lee or Sam Ortiz?"))
    #expect(
      rig.transport.appends == [
        "commentary[del_1]: Freefall needs an answer to continue. Ask the user: Which Sam, Sam Lee or Sam Ortiz?"
      ])
  }

  @Test func aSpokenStopStopsTheTaskAtOnceAndIsNotARequest() async throws {
    var rig = try await ConversationRig()
    rig.user("Open Mail", 0, 800)
    rig.delegate("del_1", at: 900)
    _ = await rig.nextDelegated()
    await rig.status(.acting(TurnID(1)))

    rig.user("Stop!", 2_000, 2_300)
    #expect(await rig.nextHeard() == .stop)
    #expect(rig.recorder.calls == ["send: Open Mail", "stop"])

    rig.delegate("del_2", at: 2_400)
    let ignored = try #require(await rig.nextLatency())
    #expect(ignored.outcome == .ignored)
    #expect(rig.recorder.calls == ["send: Open Mail", "stop"])
    #expect(rig.transport.appends.last?.hasPrefix("thinking[del_2]: There is no new request") == true)
  }

  @Test func aStopThatTurnsIntoARequestIsStillPassedOn() async throws {
    var rig = try await ConversationRig()
    await rig.status(.acting(TurnID(1)))
    rig.user("Stop", 0, 300)
    #expect(await rig.nextHeard() == .stop)
    rig.user(" the music in Spotify", 300, 1_200)
    rig.delegate("del_1", at: 1_300)
    #expect(await rig.nextDelegated() == "Stop the music in Spotify")
  }

  @Test func sayingStopWhenNothingIsRunningIsJustConversation() async throws {
    var rig = try await ConversationRig()
    rig.user("Stop", 0, 300)
    rig.user(" talking so fast", 300, 900)
    rig.delegate("del_1", at: 1_000)
    #expect(await rig.nextDelegated() == "Stop talking so fast")
    #expect(!rig.recorder.calls.contains("stop"))
  }

  @Test func yesDuringAConfirmRunsItNow() async throws {
    var rig = try await ConversationRig()
    rig.user("Send the email", 0, 800)
    rig.delegate("del_1", at: 900)
    _ = await rig.nextDelegated()
    await rig.conversation.handle(.confirmArmed(label: "send the email", milliseconds: 3_000))
    #expect(rig.transport.appends.first?.hasPrefix("commentary[del_1]: Freefall is about to send the email in 3 seconds") == true)

    rig.user("Yes, send it.", 2_000, 2_600)
    await rig.advance(by: .milliseconds(300))
    #expect(await rig.nextHeard() == .affirm)
    #expect(rig.recorder.calls == ["send: Send the email", "proceed"])

    // GPT-Live delegating the same "yes" must not reach the engine, which would cancel the action.
    rig.delegate("del_2", at: 2_700)
    #expect(try #require(await rig.nextLatency()).outcome == .ignored)
    #expect(rig.recorder.calls == ["send: Send the email", "proceed"])
  }

  @Test func noDuringAConfirmCancelsItWithoutCallingItATakeover() async throws {
    var rig = try await ConversationRig()
    await rig.conversation.handle(.confirmArmed(label: "delete the file", milliseconds: 3_000))
    rig.user("No, don't.", 0, 500)
    await rig.advance(by: .milliseconds(300))
    #expect(await rig.nextHeard() == .decline)
    #expect(rig.recorder.calls == ["decline"])
    await rig.status(.paused(.voice))
    #expect(!rig.transport.appends.contains { $0.contains("took over") })
  }

  @Test func aPhysicalTakeoverIsMentioned() async throws {
    let rig = try await ConversationRig()
    await rig.status(.acting(TurnID(1)))
    await rig.status(.paused(.pointer))
    #expect(
      rig.transport.appends == [
        "thinking[-]: The user took over the mouse, so Freefall paused. It continues when the user asks it to."
      ])
  }

  @Test func aDelegatedYesBeforeTheSettleTimeStillAnswersTheConfirm() async throws {
    var rig = try await ConversationRig()
    await rig.conversation.handle(.confirmArmed(label: "post it", milliseconds: 3_000))
    rig.user("Go ahead", 0, 500)
    rig.delegate("del_1", at: 600)
    #expect(await rig.nextHeard() == .affirm)
    #expect(rig.recorder.calls == ["proceed"])
  }

  @Test func typedPromptsAreMirroredSilently() async throws {
    let rig = try await ConversationRig()
    await rig.conversation.handle(.typed("rename the file to notes.txt"))
    #expect(rig.transport.appends == [#"thinking[-]: The user typed this request to Freefall: "rename the file to notes.txt""#])
  }

  @Test func progressIsSummarizedAtMostEveryFewSecondsWithoutTypedText() async throws {
    let rig = try await ConversationRig()
    for (index, command) in [Command.click(.init()), .click(.init()), .type("hunter2"), .key(KeyChord(parsing: "cmd+s")!)]
      .enumerated()
    {
      await rig.conversation.handle(
        .engine(
          .command(
            CommandEnvelope(
              id: CommandID(index), turn: TurnID(1), command: command, basisFrame: nil, basisCapturedAt: nil,
              readyAt: Date()))))
    }
    #expect(rig.transport.appends.isEmpty)
    await rig.advance(by: .seconds(4))
    expectNoDifference(
      rig.transport.appends, ["thinking[-]: Freefall's progress: clicked (2 times), typed some text, pressed command-S."])
  }

  @Test func nobodySpeakingEndsTheConversationAfterTheIdleTimeout() async throws {
    var rig = try await ConversationRig(configuration: VoiceConfiguration(idleTimeout: .seconds(5)))
    for _ in 0..<4 { await rig.advance(by: .seconds(1)) }
    #expect(!rig.transport.sent.contains(.close))
    await rig.advance(by: .seconds(1))
    let ended = await rig.next(where: { if case .ended = $0 { true } else { false } })
    expectNoDifference(
      ended,
      .ended(
        VoiceEnding(
          reason: .idle,
          summary: LiveSessionSummary(sessionID: "live_fake", reason: .closeRequested, usageSeconds: 7, confirmed: true))))
  }

  @Test func aRunningTaskKeepsTheConversationOpen() async throws {
    let rig = try await ConversationRig(configuration: VoiceConfiguration(idleTimeout: .seconds(3)))
    await rig.status(.acting(TurnID(1)))
    for _ in 0..<6 { await rig.advance(by: .seconds(1)) }
    #expect(!rig.transport.sent.contains(.close))
  }

  @Test func openAIEndingTheSessionEndsTheConversation() async throws {
    var rig = try await ConversationRig()
    rig.transport.push(.closed(reason: .expired, usageSeconds: 3_600))
    let ended = await rig.next(where: { if case .ended = $0 { true } else { false } })
    expectNoDifference(
      ended,
      .ended(
        VoiceEnding(
          reason: .closed(.expired),
          summary: LiveSessionSummary(sessionID: "live_fake", reason: .expired, usageSeconds: 3_600, confirmed: true))))
  }

  @Test func mutingStopsTheMicrophoneAndTellsGPTLive() async throws {
    let rig = try await ConversationRig()
    await rig.conversation.setMuted(true)
    #expect(rig.transport.muted == [true])
    #expect(rig.transport.sent.contains(.inputAudioMute))
  }
}

struct SpokenIntentTests {
  @Test(arguments: ["stop", "Stop!", "stop it", "wait", "Wait, wait.", "hold on", "cancel that", "no stop", "Wait a second"])
  func shortStopsAreStops(phrase: String) {
    #expect(SpokenIntent.stop(in: phrase))
  }

  @Test(arguments: [
    "don't stop", "keep going, don't stop", "stop the music", "open the stopwatch", "please continue", "",
    "wait until the page loads then click save",
  ])
  func anythingElseIsNot(phrase: String) {
    #expect(!SpokenIntent.stop(in: phrase))
  }

  @Test func confirmAnswers() {
    let cases: [(String, SpokenIntent?)] = [
      ("yes", .affirm), ("Yeah, go ahead.", .affirm), ("do it", .affirm), ("send it", .affirm), ("okay", .affirm),
      ("no", .decline), ("Nope.", .decline), ("don't", .decline), ("don't send it", .decline), ("never mind", .decline),
      ("not yet", .decline), ("wait", .decline), ("cancel", .decline),
      ("yes but change the subject first", nil), ("no, go ahead", nil), ("what is it sending?", nil),
      ("don't stop", nil), ("", nil),
    ]
    for (phrase, expected) in cases {
      #expect(SpokenIntent.confirmAnswer(in: phrase) == expected, "\(phrase)")
    }
  }
}

struct ConversationLedgerTests {
  @Test func fragmentsJoinIntoPhrasesUntilAPauseOrTheOtherSpeaker() {
    var ledger = ConversationLedger(phraseGap: 900)
    ledger.append(.user, .init(text: "Open", startMilliseconds: 0, endMilliseconds: 300))
    ledger.append(.user, .init(text: " Safari", startMilliseconds: 350, endMilliseconds: 700))
    ledger.append(.assistant, .init(text: "Sure.", startMilliseconds: 900, endMilliseconds: 1_200))
    ledger.append(.user, .init(text: "Thanks", startMilliseconds: 5_000, endMilliseconds: 5_400))
    expectNoDifference(ledger.phrases.map(\.trimmedText), ["Open Safari", "Sure.", "Thanks"])
    expectNoDifference(ledger.phrases.map(\.id), [1, 2, 3])
  }

  @Test func aHandoffTakesOnlyWhatIsNewAndSkipsHandledCommands() {
    var ledger = ConversationLedger()
    ledger.append(.user, .init(text: "Open Safari", startMilliseconds: 0, endMilliseconds: 500))
    #expect(ledger.handoff().userText == "Open Safari")
    let stop = ledger.append(.user, .init(text: "Stop", startMilliseconds: 2_000, endMilliseconds: 2_200))
    ledger.markHandled(stop.id, as: .stop)
    #expect(!ledger.hasNewUserSpeech)
    #expect(ledger.handoff() == .init(userText: "", assistantText: "", lastUserSpeechEnd: 2_200))
    ledger.append(.user, .init(text: "late words", startMilliseconds: 2_250, endMilliseconds: 2_600))
    #expect(ledger.handoff().userText == "late words")
  }
}

struct AppendChunkerTests {
  @Test func shortTextIsOneChunk() {
    #expect(AppendChunker.chunks("  Done.  ") == ["Done."])
    #expect(AppendChunker.chunks("") == [])
  }

  @Test func longTextSplitsAtSpacesWithinTheByteLimit() {
    let text = Array(repeating: "héllo", count: 200).joined(separator: " ")
    let chunks = AppendChunker.chunks(text, maximumBytes: 400)
    #expect(chunks.allSatisfy { $0.utf8.count <= 400 })
    #expect(chunks.joined(separator: " ") == text)
  }

  @Test func aWordLongerThanTheLimitIsCutOnACharacterBoundary() {
    let text = String(repeating: "é", count: 300)
    let chunks = AppendChunker.chunks(text, maximumBytes: 401)
    #expect(chunks.map(\.utf8.count) == [400, 200])
    #expect(chunks.joined() == text)
  }
}
