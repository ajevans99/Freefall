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
  public var executedAt: Date

  public init(id: CommandID, outcome: Outcome, executedAt: Date) {
    self.id = id
    self.outcome = outcome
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

/// Where the time went for one model call.
public struct TurnLatency: Hashable, Sendable, Codable {
  public var turn: TurnID
  public var frame: FrameID?
  public var frameCapturedAt: Date?
  public var requestSentAt: Date
  public var firstChunkAt: Date?
  public var finishedAt: Date
  public var usage: ModelUsage?

  public init(
    turn: TurnID,
    frame: FrameID?,
    frameCapturedAt: Date?,
    requestSentAt: Date,
    firstChunkAt: Date?,
    finishedAt: Date,
    usage: ModelUsage? = nil
  ) {
    self.turn = turn
    self.frame = frame
    self.frameCapturedAt = frameCapturedAt
    self.requestSentAt = requestSentAt
    self.firstChunkAt = firstChunkAt
    self.finishedAt = finishedAt
    self.usage = usage
  }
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
}
