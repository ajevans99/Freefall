import Foundation

/// Spread of a set of durations, in seconds. Percentiles use the nearest-rank method, so each
/// reported value is a real measurement rather than an interpolation.
public struct LatencyDistribution: Hashable, Sendable, Codable {
  public var count: Int
  public var min: TimeInterval
  public var p50: TimeInterval
  public var p90: TimeInterval
  public var max: TimeInterval

  public init?(samples: [TimeInterval]) {
    guard !samples.isEmpty else { return nil }
    let sorted = samples.sorted()
    count = sorted.count
    min = sorted[0]
    max = sorted[sorted.count - 1]
    p50 = Self.nearestRank(0.5, in: sorted)
    p90 = Self.nearestRank(0.9, in: sorted)
  }

  static func nearestRank(_ fraction: Double, in sorted: [TimeInterval]) -> TimeInterval {
    let rank = Int((fraction * Double(sorted.count)).rounded(.up))
    return sorted[Swift.min(Swift.max(rank, 1), sorted.count) - 1]
  }
}

/// One spoken request handled through GPT-Live, from the user's speech to the spoken result.
public struct VoiceLatency: Hashable, Sendable, Codable {
  public enum Outcome: String, Hashable, Sendable, Codable {
    case finished
    /// Freefall ended with a question for the user.
    case question
    case failed
    case stopped
    /// Another request replaced it before it finished.
    case replaced
    /// No new speech to act on (for example a "yes" Freefall had already used for a confirm).
    case ignored
  }

  public var delegation: String
  /// The user stopped speaking → GPT-Live delegated, in milliseconds on GPT-Live's own timeline.
  public var speechEndToDelegationMilliseconds: Int?
  /// The delegation event arrived on this Mac.
  public var delegatedAt: Date
  /// The transcript was handed to the engine as a request.
  public var handedOffAt: Date?
  public var firstCommandAt: Date?
  /// The result was sent to GPT-Live to say.
  public var resultSentAt: Date?
  /// GPT-Live accepted the result into the conversation.
  public var resultAcknowledgedAt: Date?
  public var outcome: Outcome?

  public init(
    delegation: String,
    speechEndToDelegationMilliseconds: Int? = nil,
    delegatedAt: Date,
    handedOffAt: Date? = nil,
    firstCommandAt: Date? = nil,
    resultSentAt: Date? = nil,
    resultAcknowledgedAt: Date? = nil,
    outcome: Outcome? = nil
  ) {
    self.delegation = delegation
    self.speechEndToDelegationMilliseconds = speechEndToDelegationMilliseconds
    self.delegatedAt = delegatedAt
    self.handedOffAt = handedOffAt
    self.firstCommandAt = firstCommandAt
    self.resultSentAt = resultSentAt
    self.resultAcknowledgedAt = resultAcknowledgedAt
    self.outcome = outcome
  }

  /// Seconds from GPT-Live delegating to Freefall's first command.
  public var delegationToFirstCommand: TimeInterval? {
    firstCommandAt.map { $0.timeIntervalSince(delegatedAt) }
  }

  /// Seconds from GPT-Live delegating to the result going back to it.
  public var delegationToResult: TimeInterval? {
    resultSentAt.map { $0.timeIntervalSince(delegatedAt) }
  }
}

/// A whole GPT-Live conversation: how long it was billed for and how it ended.
public struct VoiceSessionRecord: Hashable, Sendable, Codable {
  public var startedAt: Date
  public var endedAt: Date
  /// Billable seconds as OpenAI reported them.
  public var usageSeconds: Int?
  /// `session.closed` arrived, so `usageSeconds` is final.
  public var confirmed: Bool
  public var reason: String

  public init(startedAt: Date, endedAt: Date, usageSeconds: Int?, confirmed: Bool, reason: String) {
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.usageSeconds = usageSeconds
    self.confirmed = confirmed
    self.reason = reason
  }
}

/// The numbers that decide how fast Freefall feels.
public struct LatencySummary: Hashable, Sendable {
  /// Model calls that finished. The distributions below cover only these.
  public var turns: Int
  /// Model calls that ended in a backend error.
  public var failedTurns: Int = 0
  /// Model calls abandoned because the user took over, sent a new message or stopped.
  public var cancelledTurns: Int = 0
  public var commands: Int
  /// Screenshot captured → the first command it led to was parsed. The headline number: how long
  /// the user waits before anything starts to happen.
  public var captureToFirstCommand: LatencyDistribution?
  /// Screenshot captured → each command parsed (later commands in a reply take longer).
  public var captureToReady: LatencyDistribution?
  /// Command parsed → the client reported it executed.
  public var readyToExecuted: LatencyDistribution?
  /// Screenshot captured → request handed to the backend (screen settling, encoding, queueing).
  public var captureToRequest: LatencyDistribution?
  /// Request sent → first text from the model.
  public var timeToFirstText: LatencyDistribution?
  /// Request sent → reply complete.
  public var replyDuration: LatencyDistribution?
  /// Share of prompt tokens served from the provider's cache, when the provider reports it.
  public var cachedInputFraction: Double?
  /// Spoken requests GPT-Live handed to Freefall.
  public var delegations: Int = 0
  /// User stopped speaking → GPT-Live delegated (GPT-Live's timeline).
  public var speechEndToDelegation: LatencyDistribution?
  /// GPT-Live delegated → Freefall's first command.
  public var delegationToFirstCommand: LatencyDistribution?
  /// GPT-Live delegated → the result went back to GPT-Live to say.
  public var delegationToResult: LatencyDistribution?
  /// Billable GPT-Live seconds across the voice conversations in this log.
  public var voiceSeconds: Int?
}

/// Collects latency events for a session and summarizes or exports them.
public struct LatencyRecorder: Sendable {
  public enum Record: Hashable, Sendable {
    case turn(TurnLatency)
    case command(CommandLatency)
    case voice(VoiceLatency)
    case voiceSession(VoiceSessionRecord)
  }

  public static let capacity = 2_000

  public private(set) var backend: BackendDescriptor?
  public private(set) var records: [Record] = []

  public init() {}

  public var isEmpty: Bool { records.isEmpty }

  public mutating func record(_ event: EngineEvent) {
    switch event {
    case .backendActive(let descriptor):
      backend = descriptor
    case .turnLatency(let latency):
      append(.turn(latency))
    case .commandLatency(let latency):
      append(.command(latency))
    default:
      break
    }
  }

  /// Records a finished spoken request.
  public mutating func record(_ voice: VoiceLatency) {
    append(.voice(voice))
  }

  public mutating func record(_ session: VoiceSessionRecord) {
    append(.voiceSession(session))
  }

  public mutating func removeAll() {
    records.removeAll()
  }

  private mutating func append(_ record: Record) {
    records.append(record)
    if records.count > Self.capacity {
      records.removeFirst(records.count - Self.capacity)
    }
  }

  public var turns: [TurnLatency] {
    records.compactMap { if case .turn(let turn) = $0 { return turn } else { return nil } }
  }

  public var commands: [CommandLatency] {
    records.compactMap { if case .command(let command) = $0 { return command } else { return nil } }
  }

  public var voice: [VoiceLatency] {
    records.compactMap { if case .voice(let voice) = $0 { return voice } else { return nil } }
  }

  public var voiceSessions: [VoiceSessionRecord] {
    records.compactMap { if case .voiceSession(let session) = $0 { return session } else { return nil } }
  }

  public var summary: LatencySummary {
    let allTurns = turns
    let turns = allTurns.filter(\.outcome.isFinished)
    let commands = commands
    let voice = voice.filter { $0.outcome != .ignored }
    let voiceSessions = voiceSessions

    var firstReadyPerTurn: [TurnID: TimeInterval] = [:]
    for command in commands {
      guard let value = command.captureToReady else { continue }
      firstReadyPerTurn[command.turn] = Swift.min(firstReadyPerTurn[command.turn] ?? value, value)
    }

    var input = 0
    var cached = 0
    for usage in turns.compactMap(\.usage) {
      guard let inputTokens = usage.inputTokens, let cachedTokens = usage.cachedInputTokens else {
        continue
      }
      input += inputTokens
      cached += cachedTokens
    }

    return LatencySummary(
      turns: turns.count,
      failedTurns: allTurns.count { if case .failed = $0.outcome { true } else { false } },
      cancelledTurns: allTurns.count { if case .cancelled = $0.outcome { true } else { false } },
      commands: commands.count,
      captureToFirstCommand: LatencyDistribution(samples: Array(firstReadyPerTurn.values)),
      captureToReady: LatencyDistribution(samples: commands.compactMap(\.captureToReady)),
      readyToExecuted: LatencyDistribution(samples: commands.map(\.readyToExecuted)),
      captureToRequest: LatencyDistribution(
        samples: turns.compactMap { turn in
          turn.frameCapturedAt.map { turn.requestSentAt.timeIntervalSince($0) }
        }),
      timeToFirstText: LatencyDistribution(
        samples: turns.compactMap { turn in
          turn.firstChunkAt.map { $0.timeIntervalSince(turn.requestSentAt) }
        }),
      replyDuration: LatencyDistribution(
        samples: turns.map { $0.finishedAt.timeIntervalSince($0.requestSentAt) }),
      cachedInputFraction: input > 0 ? Double(cached) / Double(input) : nil,
      delegations: voice.count,
      speechEndToDelegation: LatencyDistribution(
        samples: voice.compactMap { $0.speechEndToDelegationMilliseconds.map { Double($0) / 1000 } }),
      delegationToFirstCommand: LatencyDistribution(samples: voice.compactMap(\.delegationToFirstCommand)),
      delegationToResult: LatencyDistribution(samples: voice.compactMap(\.delegationToResult)),
      voiceSeconds: voiceSessions.isEmpty ? nil : voiceSessions.compactMap(\.usageSeconds).reduce(0, +)
    )
  }

  /// One JSON object per line: a `session` header naming the backend, then every `turn`, `command`,
  /// `delegation` and `voice_session` record in arrival order, with dates as seconds since 1970.
  public func jsonLines() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .secondsSince1970

    var lines: [String] = []
    func append(_ value: some Encodable) throws {
      lines.append(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    try append(SessionLine(backend: backend))
    for record in records {
      switch record {
      case .turn(let turn): try append(TurnLine(turn: turn))
      case .command(let command): try append(CommandLine(command: command))
      case .voice(let voice): try append(DelegationLine(delegation: voice))
      case .voiceSession(let session): try append(VoiceSessionLine(voiceSession: session))
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }

  private struct SessionLine: Encodable {
    var type = "session"
    var backend: String?
    var host: String?
    var remote: Bool?

    init(backend: BackendDescriptor?) {
      self.backend = backend?.name
      host = backend?.host
      remote = backend?.isRemote
    }
  }

  private struct TurnLine: Encodable {
    var type = "turn"
    var turn: TurnLatency
  }

  private struct CommandLine: Encodable {
    var type = "command"
    var command: CommandLatency
  }

  private struct DelegationLine: Encodable {
    var type = "delegation"
    var delegation: VoiceLatency
  }

  private struct VoiceSessionLine: Encodable {
    var type = "voice_session"
    var voiceSession: VoiceSessionRecord

    enum CodingKeys: String, CodingKey {
      case type
      case voiceSession = "voice_session"
    }
  }
}
