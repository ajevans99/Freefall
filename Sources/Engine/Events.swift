import CommandLanguage
import Foundation

/// How the user took over: physical input, or saying no out loud to a confirm countdown.
public enum InputScope: String, Hashable, Sendable, Codable {
  case pointer
  case keyboard
  case all
  /// The user said no (or wait) to a confirm countdown in a voice conversation.
  case voice
}

public struct CommandResult: Hashable, Sendable, Codable {
  public enum Outcome: Hashable, Sendable, Codable {
    case completed
    case failed(String)
    /// Dropped before running because the user took over, the task was stopped, or a newer message replaced it.
    case cancelled
  }

  public var id: CommandID
  public var outcome: Outcome
  /// When the client started running it (after any commands queued ahead of it). `nil` if it never started.
  public var startedAt: Date?
  public var executedAt: Date

  public init(id: CommandID, outcome: Outcome, startedAt: Date? = nil, executedAt: Date) {
    self.id = id
    self.outcome = outcome
    self.startedAt = startedAt
    self.executedAt = executedAt
  }
}

/// A parsed command plus the bookkeeping that ties it to the screenshot the model was looking at.
public struct CommandEnvelope: Hashable, Sendable, Codable {
  public var id: CommandID
  public var turn: TurnID
  public var command: Command
  /// The screen frame the model saw when it wrote this command, if one was sent that turn.
  public var basisFrame: FrameID?
  public var basisCapturedAt: Date?
  /// When the engine finished parsing this command's line.
  public var readyAt: Date

  public init(
    id: CommandID,
    turn: TurnID,
    command: Command,
    basisFrame: FrameID?,
    basisCapturedAt: Date?,
    readyAt: Date
  ) {
    self.id = id
    self.turn = turn
    self.command = command
    self.basisFrame = basisFrame
    self.basisCapturedAt = basisCapturedAt
    self.readyAt = readyAt
  }
}

/// Everything the client (screen, input, overlay, UI) can tell the engine.
public enum ClientEvent: Hashable, Sendable, Codable {
  /// A new screenshot, or a native-resolution crop requested with `captureZoom`.
  case frame(Frame)
  /// The user said or typed something. Starts a task, or redirects a running one.
  case utterance(String)
  case commandFinished(CommandResult)
  /// The user physically used the mouse or keyboard while Freefall was acting.
  case userIntervened(InputScope, at: Date)
  /// Abort everything immediately.
  case stop
  /// Ask to stop capturing between tasks. Ignored while a task is running. Otherwise the engine
  /// forgets its last screenshot, keeps the conversation and answers `screenWanted(false)`.
  case pauseScreen
  /// Capture again even without a task, for example so a voice conversation can see the screen.
  case resumeScreen
  /// Capture couldn't start, or stopped by itself. Fails the running task, if any, and leaves
  /// capture off until the next message asks for it again.
  case captureFailed(String)
}

public enum EngineStatus: Hashable, Sendable, Codable {
  case idle
  /// Waiting for the first screenshot before the first model call.
  case waitingForScreen
  case thinking(TurnID)
  /// The model finished writing; commands are still running on the client.
  case acting(TurnID)
  /// Waiting for the screen to stop changing before the next model call.
  case settling(TurnID)
  case paused(InputScope)
  case finished(message: String?)
  case stopped
  case failed(String)
}

/// Why a model call was abandoned before the model finished writing.
public enum TurnCancellation: Hashable, Sendable {
  case userIntervened(InputScope)
  case newMessage
  case stopped
  /// The engine shut down, for example because the session ended.
  case shutdown
}

/// How a model call ended.
public enum TurnOutcome: Hashable, Sendable {
  case finished
  /// The backend failed; the task stopped with this message.
  case failed(String)
  case cancelled(TurnCancellation)

  public var isFinished: Bool { self == .finished }
}

extension TurnOutcome: Codable {
  // Flat, so JSON lines read as {"kind":"cancelled","reason":"userIntervened","scope":"pointer"}.
  private enum CodingKeys: String, CodingKey {
    case kind, message, reason, scope
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .kind) {
    case "finished":
      self = .finished
    case "failed":
      self = .failed(try container.decodeIfPresent(String.self, forKey: .message) ?? "")
    case "cancelled":
      switch try container.decode(String.self, forKey: .reason) {
      case "userIntervened":
        self = .cancelled(.userIntervened(try container.decode(InputScope.self, forKey: .scope)))
      case "newMessage": self = .cancelled(.newMessage)
      case "stopped": self = .cancelled(.stopped)
      default: self = .cancelled(.shutdown)
      }
    case let kind:
      throw DecodingError.dataCorruptedError(
        forKey: .kind, in: container, debugDescription: "Unknown turn outcome \(kind)")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .finished:
      try container.encode("finished", forKey: .kind)
    case .failed(let message):
      try container.encode("failed", forKey: .kind)
      try container.encode(message, forKey: .message)
    case .cancelled(let cancellation):
      try container.encode("cancelled", forKey: .kind)
      switch cancellation {
      case .userIntervened(let scope):
        try container.encode("userIntervened", forKey: .reason)
        try container.encode(scope, forKey: .scope)
      case .newMessage: try container.encode("newMessage", forKey: .reason)
      case .stopped: try container.encode("stopped", forKey: .reason)
      case .shutdown: try container.encode("shutdown", forKey: .reason)
      }
    }
  }
}

/// Where the time went for one model call, and how it ended.
public struct TurnLatency: Hashable, Sendable, Codable {
  public var turn: TurnID
  public var frame: FrameID?
  public var frameCapturedAt: Date?
  public var requestSentAt: Date
  public var firstChunkAt: Date?
  /// When the reply finished, or when the call failed or was cancelled.
  public var finishedAt: Date
  public var usage: ModelUsage?
  public var outcome: TurnOutcome

  public init(
    turn: TurnID,
    frame: FrameID?,
    frameCapturedAt: Date?,
    requestSentAt: Date,
    firstChunkAt: Date?,
    finishedAt: Date,
    usage: ModelUsage? = nil,
    outcome: TurnOutcome = .finished
  ) {
    self.turn = turn
    self.frame = frame
    self.frameCapturedAt = frameCapturedAt
    self.requestSentAt = requestSentAt
    self.firstChunkAt = firstChunkAt
    self.finishedAt = finishedAt
    self.usage = usage
    self.outcome = outcome
  }
}

/// How waiting for the screen to settle ended.
public enum SettleEnd: String, Hashable, Sendable, Codable {
  /// The screen stopped changing for `settleQuiet` (and any zoom crops arrived).
  case quiet
  /// `settleMax` ran out while the screen was still changing or a zoom was outstanding.
  case maxWait
  /// The task was stopped, redirected or taken over while waiting.
  case cancelled
}

/// What the engine decided and why. For recordings, logs and traces; the client needn't act on it.
public enum EngineTrace: Hashable, Sendable, Codable {
  /// A new conversation began: the first task of a session, or the screen size changed.
  case conversationStarted(sessionID: UUID, pictureSize: PictureSize)
  /// The screenshot behind a turn. `sent` is false when the model was told the screen had not
  /// changed. `changedCells` counts fingerprint cells that differ from the last screenshot sent
  /// (out of 96×54), `nil` when none had been sent.
  case screenChosen(turn: TurnID, frame: FrameID, capturedAt: Date, sent: Bool, changedCells: Int?)
  case settleStarted(turn: TurnID, zooms: Int, at: Date)
  /// `screenChanges` counts the frames that differed from the one before while waiting.
  case settleEnded(turn: TurnID, reason: SettleEnd, screenChanges: Int, at: Date)
}

/// Frame capture → command ready → command executed, for one command.
public struct CommandLatency: Hashable, Sendable, Codable {
  public var command: CommandID
  public var turn: TurnID
  public var frameCapturedAt: Date?
  public var readyAt: Date
  public var executedAt: Date

  public init(
    command: CommandID, turn: TurnID, frameCapturedAt: Date?, readyAt: Date, executedAt: Date
  ) {
    self.command = command
    self.turn = turn
    self.frameCapturedAt = frameCapturedAt
    self.readyAt = readyAt
    self.executedAt = executedAt
  }

  /// Seconds from the screenshot being captured to the command being parsed.
  public var captureToReady: TimeInterval? {
    frameCapturedAt.map { readyAt.timeIntervalSince($0) }
  }

  /// Seconds from the command being parsed to the client reporting it executed.
  public var readyToExecuted: TimeInterval {
    executedAt.timeIntervalSince(readyAt)
  }
}

/// Everything the engine can tell the client.
public enum EngineEvent: Hashable, Sendable, Codable {
  /// Run this command now (in order). Sent as soon as its line is complete, possibly mid-stream.
  case command(CommandEnvelope)
  /// Drop everything queued and release held input. Sent on stop, intervention and redirection.
  case cancelPending
  /// Capture a native-resolution crop of this region and send it back as a `.zoom` frame.
  case captureZoom(PictureRect)
  case status(EngineStatus)
  /// The model wrote something that is not a valid command. The model is told on its next turn.
  case parseError(ParseError)
  /// Announces which backend is about to receive screenshots, so the UI can show a cloud indicator.
  case backendActive(BackendDescriptor)
  case turnLatency(TurnLatency)
  case commandLatency(CommandLatency)
  /// The task ended with `done`.
  case finished(message: String?)
  /// Start (`true`) or stop (`false`) capturing the screen. Capture pauses between tasks when the
  /// client asks with `pauseScreen`, and resumes as soon as a message needs a fresh screenshot.
  case screenWanted(Bool)
  /// Diagnostics: why the engine did what it did.
  case trace(EngineTrace)
}
