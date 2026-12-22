import CustomDump
import Foundation
import Testing

@testable import Engine

@Suite struct LatencyRecorderTests {
  static let t0 = Date(timeIntervalSince1970: 1_000)

  static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  static func command(_ id: Int, turn: Int, captured: TimeInterval?, ready: TimeInterval, executed: TimeInterval)
    -> CommandLatency
  {
    CommandLatency(
      command: CommandID(id), turn: TurnID(turn), frameCapturedAt: captured.map(at),
      readyAt: at(ready), executedAt: at(executed))
  }

  @Test func percentilesAreNearestRankMeasurements() throws {
    let samples = (1...10).map { Double($0) }
    let distribution = try #require(LatencyDistribution(samples: samples.shuffled()))
    expectNoDifference(
      distribution,
      LatencyDistribution(samples: samples)!)
    #expect(distribution.count == 10)
    #expect(distribution.min == 1)
    #expect(distribution.p50 == 5)
    #expect(distribution.p90 == 9)
    #expect(distribution.max == 10)
  }

  @Test func oneSampleIsEveryPercentileAndNoSamplesIsNoDistribution() throws {
    let single = try #require(LatencyDistribution(samples: [0.25]))
    #expect([single.min, single.p50, single.p90, single.max] == [0.25, 0.25, 0.25, 0.25])
    #expect(LatencyDistribution(samples: []) == nil)
  }

  @Test func eventsAreCollectedAndEverythingElseIsIgnored() {
    var recorder = LatencyRecorder()
    #expect(recorder.isEmpty)
    recorder.record(.status(.idle))
    recorder.record(.cancelPending)
    #expect(recorder.isEmpty)

    recorder.record(.backendActive(BackendDescriptor(name: "OpenAI", isRemote: true, host: "api.openai.com")))
    recorder.record(.commandLatency(Self.command(1, turn: 1, captured: 0, ready: 0.5, executed: 0.53)))
    #expect(recorder.commands.count == 1)
    #expect(recorder.turns.isEmpty)
    #expect(recorder.backend?.name == "OpenAI")
  }

  @Test func theSummaryMeasuresCaptureToReadyAndReadyToExecuted() throws {
    var recorder = LatencyRecorder()
    recorder.record(.commandLatency(Self.command(1, turn: 1, captured: 0, ready: 0.6, executed: 0.63)))
    recorder.record(.commandLatency(Self.command(2, turn: 1, captured: 0, ready: 0.9, executed: 0.95)))
    recorder.record(.commandLatency(Self.command(3, turn: 2, captured: 10, ready: 10.4, executed: 10.43)))
    recorder.record(.commandLatency(Self.command(4, turn: 2, captured: nil, ready: 11, executed: 11.1)))

    let summary = recorder.summary
    #expect(summary.commands == 4)
    let captureToReady = try #require(summary.captureToReady)
    #expect(captureToReady.count == 3)
    #expect(abs(captureToReady.min - 0.4) < 1e-5)
    #expect(abs(captureToReady.max - 0.9) < 1e-5)

    let first = try #require(summary.captureToFirstCommand)
    #expect(first.count == 2)
    #expect(abs(first.min - 0.4) < 1e-5)
    #expect(abs(first.max - 0.6) < 1e-5)

    let executed = try #require(summary.readyToExecuted)
    #expect(executed.count == 4)
    #expect(abs(executed.min - 0.03) < 1e-5)
    #expect(abs(executed.max - 0.1) < 1e-5)
  }

  @Test func theSummaryMeasuresTheModelCall() throws {
    var recorder = LatencyRecorder()
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(1), frame: FrameID(1), frameCapturedAt: Self.at(0), requestSentAt: Self.at(0.4),
          firstChunkAt: Self.at(0.9), finishedAt: Self.at(1.4),
          usage: ModelUsage(inputTokens: 1000, outputTokens: 20, cachedInputTokens: 750))))
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(2), frame: nil, frameCapturedAt: nil, requestSentAt: Self.at(5),
          firstChunkAt: nil, finishedAt: Self.at(5.2),
          usage: ModelUsage(inputTokens: 1000, outputTokens: 5))))

    let summary = recorder.summary
    #expect(summary.turns == 2)
    #expect(abs(try #require(summary.captureToRequest).p50 - 0.4) < 1e-5)
    #expect(abs(try #require(summary.timeToFirstText).p50 - 0.5) < 1e-5)
    #expect(try #require(summary.replyDuration).count == 2)
    #expect(summary.cachedInputFraction == 0.75)
  }

  @Test func failedAndCancelledCallsAreCountedButNotTimed() throws {
    var recorder = LatencyRecorder()
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(1), frame: nil, frameCapturedAt: nil, requestSentAt: Self.at(0),
          firstChunkAt: Self.at(0.5), finishedAt: Self.at(1))))
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(2), frame: nil, frameCapturedAt: nil, requestSentAt: Self.at(2),
          firstChunkAt: nil, finishedAt: Self.at(21), outcome: .failed("timed out"))))
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(3), frame: nil, frameCapturedAt: nil, requestSentAt: Self.at(30),
          firstChunkAt: Self.at(31), finishedAt: Self.at(32), outcome: .cancelled(.newMessage))))

    let summary = recorder.summary
    #expect(summary.turns == 1)
    #expect(summary.failedTurns == 1)
    #expect(summary.cancelledTurns == 1)
    #expect(try #require(summary.replyDuration).max == 1)

    let lines = try recorder.jsonLines().split(separator: "\n")
    #expect(lines[2].contains(#""outcome":{"kind":"failed","message":"timed out"}"#))
  }

  @Test func anEmptyRecorderSummarizesToNothing() {
    let summary = LatencyRecorder().summary
    #expect(summary.turns == 0)
    #expect(summary.captureToFirstCommand == nil)
    #expect(summary.cachedInputFraction == nil)
  }

  @Test func oldestRecordsAreDroppedBeyondTheCapacity() {
    var recorder = LatencyRecorder()
    for index in 0..<(LatencyRecorder.capacity + 5) {
      recorder.record(.commandLatency(Self.command(index, turn: 1, captured: 0, ready: 1, executed: 1)))
    }
    #expect(recorder.records.count == LatencyRecorder.capacity)
    #expect(recorder.commands.first?.command == CommandID(5))
  }

  @Test func exportIsOneJSONObjectPerLine() throws {
    var recorder = LatencyRecorder()
    recorder.record(.backendActive(BackendDescriptor(name: "LM Studio", isRemote: false, host: "localhost")))
    recorder.record(.commandLatency(Self.command(1, turn: 1, captured: 0, ready: 0.5, executed: 0.55)))
    recorder.record(
      .turnLatency(
        TurnLatency(
          turn: TurnID(1), frame: FrameID(1), frameCapturedAt: Self.at(0), requestSentAt: Self.at(0.1),
          firstChunkAt: Self.at(0.4), finishedAt: Self.at(0.8))))

    let text = try recorder.jsonLines()
    #expect(text.hasSuffix("\n"))
    let lines = text.split(separator: "\n").map { line in
      try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }
    #expect(lines.map { $0["type"] as? String } == ["session", "command", "turn"])
    #expect(lines[0]["backend"] as? String == "LM Studio")
    #expect(lines[0]["remote"] as? Bool == false)
    let command = try #require(lines[1]["command"] as? [String: Any])
    #expect(abs((command["readyAt"] as? Double ?? 0) - 1_000.5) < 1e-5)
    let turn = try #require(lines[2]["turn"] as? [String: Any])
    #expect(abs((turn["firstChunkAt"] as? Double ?? 0) - 1_000.4) < 1e-5)
  }

  @Test func voiceRequestsAreSummarizedWithoutTheOnesThatWereIgnored() throws {
    var recorder = LatencyRecorder()
    recorder.record(
      VoiceLatency(
        delegation: "del_1", speechEndToDelegationMilliseconds: 400, delegatedAt: Self.at(0),
        handedOffAt: Self.at(0.1), firstCommandAt: Self.at(1.5), resultSentAt: Self.at(6), outcome: .finished))
    recorder.record(
      VoiceLatency(
        delegation: "del_2", speechEndToDelegationMilliseconds: 300, delegatedAt: Self.at(10), outcome: .ignored))
    recorder.record(
      VoiceSessionRecord(
        startedAt: Self.at(-5), endedAt: Self.at(20), usageSeconds: 25, confirmed: true, reason: "close_requested"))

    let summary = recorder.summary
    #expect(summary.delegations == 1)
    #expect(summary.speechEndToDelegation?.p50 == 0.4)
    #expect(summary.delegationToFirstCommand?.p50 == 1.5)
    #expect(summary.delegationToResult?.p50 == 6)
    #expect(summary.voiceSeconds == 25)

    let lines = try recorder.jsonLines().split(separator: "\n").map { line in
      try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }
    #expect(lines.map { $0["type"] as? String } == ["session", "delegation", "delegation", "voice_session"])
    let session = try #require(lines[3]["voice_session"] as? [String: Any])
    #expect(session["usageSeconds"] as? Int == 25)
  }
}
