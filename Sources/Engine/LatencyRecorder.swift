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

/// The numbers that decide how fast Freefall feels.
public struct LatencySummary: Hashable, Sendable {
  public var turns: Int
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
}

/// Collects latency events for a session and summarizes or exports them.
public struct LatencyRecorder: Sendable {
  public enum Record: Hashable, Sendable {
    case turn(TurnLatency)
    case command(CommandLatency)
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

  public var summary: LatencySummary {
    let turns = turns
    let commands = commands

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
      cachedInputFraction: input > 0 ? Double(cached) / Double(input) : nil
    )
  }

  /// One JSON object per line: a `session` header naming the backend, then every `turn` and
  /// `command` measurement in arrival order, with dates as seconds since 1970.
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
}
