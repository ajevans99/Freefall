import CommandLanguage
import Engine
import Foundation

/// Who asked for a task.
public enum RequestSource: String, Hashable, Sendable, Codable {
  case typed
  case voice
}

/// Something that happened in a session, as the app saw it. The recorder writes these to disk and
/// the tracer turns them into spans.
public enum SessionEvent: Hashable, Sendable, Codable {
  /// The user asked for something by typing it.
  case request(text: String, source: RequestSource)
  case engine(event: EngineEvent)
  case commandResult(result: CommandResult)
  /// The user took over (or said "no" to a confirm).
  case intervention(scope: InputScope)
  case confirmArmed(label: String, milliseconds: Int)
  case confirmEnded
  /// Something the user was told that isn't part of the engine's story, such as a failed zoom.
  case notice(text: String)
  case voice(record: VoiceRecord)
  /// What went to the model and what came back. Recorded by `RecordingBackend`.
  case model(record: ModelRecord)
}

/// A voice conversation, in plain values so this module doesn't depend on the voice module.
public enum VoiceRecord: Hashable, Sendable, Codable {
  public enum Speaker: String, Hashable, Sendable, Codable {
    case user
    case assistant
  }

  case listening(sessionID: String)
  /// A transcript phrase. Phrases grow as speech arrives; the last record for an `id` is the whole
  /// phrase.
  case phrase(id: Int, speaker: Speaker, text: String)
  /// GPT-Live delegated, and this request went to the engine.
  case delegated(request: String)
  /// Freefall acted on a spoken "stop", "yes" or "no" itself.
  case heard(intent: String)
  case latency(VoiceLatency)
  case problem(message: String)
  case ended(reason: String, usageSeconds: Int?, confirmed: Bool)
}

/// One side of a model call.
public enum ModelRecord: Hashable, Sendable, Codable {
  /// A request went out. `newMessages` are the messages added since the previous request of the
  /// same conversation, or every message after the system prompt when the conversation is new or
  /// was compacted.
  case request(
    turn: TurnID, conversation: UUID, messageCount: Int, newMessages: [RecordedMessage],
    compacted: Bool, maxOutputTokens: Int)
  /// Streamed text, as it arrived.
  case chunk(turn: TurnID, text: String)
  case usage(turn: TurnID, usage: ModelUsage)
  case finished(turn: TurnID)
  case failed(turn: TurnID, message: String)
  case cancelled(turn: TurnID)

  public var turn: TurnID {
    switch self {
    case .request(let turn, _, _, _, _, _), .chunk(let turn, _), .usage(let turn, _), .finished(let turn),
      .failed(let turn, _), .cancelled(let turn):
      turn
    }
  }
}

public struct RecordedMessage: Hashable, Sendable, Codable {
  public var role: ModelMessage.Role
  public var parts: [RecordedPart]

  public init(role: ModelMessage.Role, parts: [RecordedPart]) {
    self.role = role
    self.parts = parts
  }

  public var text: String {
    parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
  }

  public var frames: [FrameRef] {
    parts.compactMap { if case .frame(let frame) = $0 { frame } else { nil } }
  }
}

public enum RecordedPart: Hashable, Sendable, Codable {
  case text(String)
  case frame(FrameRef)
}

/// A screenshot or zoom crop that was sent to the model.
public struct FrameRef: Hashable, Sendable, Codable {
  public var id: FrameID
  /// The area a zoom crop shows, in picture coordinates. `nil` for a whole-screen frame.
  public var zoom: PictureRect?
  public var capturedAt: Date
  public var width: Int
  public var height: Int
  /// Size of the image as sent, when it could be encoded.
  public var bytes: Int?
  /// The JPEG in the recording's `frames` folder, when screenshots are kept.
  public var file: String?

  public init(
    id: FrameID, zoom: PictureRect?, capturedAt: Date, width: Int, height: Int, bytes: Int? = nil,
    file: String? = nil
  ) {
    self.id = id
    self.zoom = zoom
    self.capturedAt = capturedAt
    self.width = width
    self.height = height
    self.bytes = bytes
    self.file = file
  }

  init(_ frame: Frame, bytes: Int?) {
    let zoom: PictureRect? = if case .zoom(let rect) = frame.kind { rect } else { nil }
    self.init(
      id: frame.id, zoom: zoom, capturedAt: frame.capturedAt, width: frame.width, height: frame.height,
      bytes: bytes)
  }

  static func fileName(for id: FrameID) -> String {
    "frame-\(id.rawValue).jpg"
  }
}

/// One line of `events.jsonl`.
public struct RecordedEvent: Hashable, Sendable, Codable {
  public var at: Date
  public var event: SessionEvent

  public init(at: Date, event: SessionEvent) {
    self.at = at
    self.event = event
  }
}

/// How a recorded session ended: the last thing the engine said about its task.
public enum SessionOutcome: String, Hashable, Sendable, Codable {
  case finished
  case stopped
  case failed
  case paused
  /// The session ended while a task was still running, for example because Freefall quit.
  case interrupted
  /// Nothing ran.
  case empty
}

/// `session.json`: what a recording is, written when it starts and again when it ends.
public struct SessionInfo: Hashable, Sendable, Codable {
  public static let currentVersion = 1

  public var version = SessionInfo.currentVersion
  public var startedAt: Date
  public var endedAt: Date?
  /// The first request, as typed or spoken.
  public var title: String?
  public var backend: String
  public var host: String?
  public var isRemote: Bool
  public var model: String?
  public var reasoningEffort: String?
  public var imageDetail: String?
  public var dryRun: Bool
  /// A voice conversation was on at some point.
  public var voice: Bool
  public var appVersion: String?
  public var keepsScreenshots: Bool
  public var outcome: SessionOutcome?
  public var outcomeMessage: String?
  public var turns = 0
  public var commands = 0
  public var failedTurns = 0
  public var cancelledTurns = 0
  public var screenshots = 0

  public init(
    startedAt: Date, backend: String, host: String? = nil, isRemote: Bool = false, model: String? = nil,
    reasoningEffort: String? = nil, imageDetail: String? = nil, dryRun: Bool = false, voice: Bool = false,
    appVersion: String? = nil, keepsScreenshots: Bool = true
  ) {
    self.startedAt = startedAt
    self.backend = backend
    self.host = host
    self.isRemote = isRemote
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.imageDetail = imageDetail
    self.dryRun = dryRun
    self.voice = voice
    self.appVersion = appVersion
    self.keepsScreenshots = keepsScreenshots
  }

  public var duration: TimeInterval? {
    endedAt.map { $0.timeIntervalSince(startedAt) }
  }
}

/// Something that wants to hear about a session as it happens: the recorder, the tracer.
public protocol SessionObserver: Sendable {
  func record(_ event: SessionEvent, at date: Date)
  /// The session is over. Returns once everything has been written or sent.
  func finish() async
}

extension JSONEncoder {
  static var diagnostics: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .secondsSince1970
    return encoder
  }
}

extension JSONDecoder {
  static var diagnostics: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
  }
}
