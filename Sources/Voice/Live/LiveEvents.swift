import Foundation

/// A command Freefall sends to GPT-Live. Encoded as one JSON text message (WebSocket) or one data
/// channel message (WebRTC).
public enum LiveClientEvent: Hashable, Sendable {
  /// WebSocket only, and only as the first message. WebRTC starts the session with its HTTP request.
  case sessionStart(LiveSessionConfiguration)
  /// WebSocket only: raw audio in the session's format. Must hold whole samples.
  case inputAudioAppend(Data)
  /// Steers the live model. Not spoken.
  case instructionsAppend(String, delegationID: String?)
  /// Facts or progress the live model can use later. Not spoken when they arrive.
  case thinkingAppend(String, delegationID: String?)
  /// Something the live model should say (in its own words) now.
  case commentaryAppend(String, delegationID: String?)
  case inputAudioMute
  case inputAudioUnmute
  /// Ask the session to finish. It answers with `session.closed` and the final usage.
  case close

  public var type: String {
    switch self {
    case .sessionStart: return "session.start"
    case .inputAudioAppend: return "session.input_audio.append"
    case .instructionsAppend: return "session.instructions.append"
    case .thinkingAppend: return "session.thinking.append"
    case .commentaryAppend: return "session.commentary.append"
    case .inputAudioMute: return "session.input_audio.mute"
    case .inputAudioUnmute: return "session.input_audio.unmute"
    case .close: return "session.close"
    }
  }

  /// The JSON message, tagged with `eventID` so errors and acknowledgements can be matched to it.
  public func encoded(eventID: String?) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(Wire(event: self, eventID: eventID))
  }

  private struct Wire: Encodable {
    var event: LiveClientEvent
    var eventID: String?

    enum CodingKeys: String, CodingKey {
      case type, session, audio, content
      case eventID = "event_id"
      case delegationID = "delegation_id"
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(event.type, forKey: .type)
      try container.encodeIfPresent(eventID, forKey: .eventID)
      switch event {
      case .sessionStart(let configuration):
        try container.encode(configuration, forKey: .session)
      case .inputAudioAppend(let audio):
        try container.encode(audio.base64EncodedString(), forKey: .audio)
      case .instructionsAppend(let content, let delegationID),
        .thinkingAppend(let content, let delegationID),
        .commentaryAppend(let content, let delegationID):
        try container.encode(content, forKey: .content)
        // Required but nullable: `null` means general context rather than a reply to a delegation.
        try container.encode(delegationID, forKey: .delegationID)
      case .inputAudioMute, .inputAudioUnmute, .close:
        break
      }
    }
  }
}

/// A transcript fragment. GPT-Live sends no "turn finished" event: fragments simply accumulate.
public struct LiveTranscriptDelta: Hashable, Sendable {
  public var text: String
  /// Milliseconds from the start of the session.
  public var startMilliseconds: Int
  public var endMilliseconds: Int

  public init(text: String, startMilliseconds: Int, endMilliseconds: Int) {
    self.text = text
    self.startMilliseconds = startMilliseconds
    self.endMilliseconds = endMilliseconds
  }
}

public struct LiveErrorInfo: Hashable, Sendable, Error {
  public var type: String
  public var code: String?
  public var message: String
  public var param: String?
  public var clientEventID: String?

  public init(
    type: String, code: String? = nil, message: String, param: String? = nil, clientEventID: String? = nil
  ) {
    self.type = type
    self.code = code
    self.message = message
    self.param = param
    self.clientEventID = clientEventID
  }
}

/// What GPT-Live tells Freefall. Only the events Freefall acts on are modelled; anything else
/// decodes as `.other` so a new server event never breaks a session.
public enum LiveServerEvent: Hashable, Sendable {
  public enum AppendKind: String, Hashable, Sendable {
    case instructions
    case thinking
    case commentary
  }

  public enum CloseReason: Hashable, Sendable {
    case closeRequested
    case expired
    /// A safety filter ended the session.
    case content
    case remoteHangup
    case connectionLost
    case other(String)

    init(_ raw: String) {
      switch raw {
      case "close_requested": self = .closeRequested
      case "expired": self = .expired
      case "content": self = .content
      case "remote_hangup": self = .remoteHangup
      case "connection_lost": self = .connectionLost
      default: self = .other(raw)
      }
    }

    public var rawValue: String {
      switch self {
      case .closeRequested: return "close_requested"
      case .expired: return "expired"
      case .content: return "content"
      case .remoteHangup: return "remote_hangup"
      case .connectionLost: return "connection_lost"
      case .other(let raw): return raw
      }
    }
  }

  case started(sessionID: String, expiresAt: Date?)
  case inputTranscript(LiveTranscriptDelta)
  case outputTranscript(LiveTranscriptDelta)
  /// GPT-Live handed work to Freefall. It carries no task text: the request is in the transcript.
  case delegationCreated(id: String, offsetMilliseconds: Int)
  case appended(AppendKind, clientEventID: String?)
  /// WebSocket only.
  case outputAudio(Data)
  case muted
  case unmuted
  /// Cumulative billable seconds so far.
  case usage(seconds: Int, contextUsage: Double?)
  case closed(reason: CloseReason, usageSeconds: Int?)
  case error(LiveErrorInfo)
  case info(code: String, message: String)
  case other(type: String)

  public static func decode(_ data: Data) throws -> LiveServerEvent {
    try JSONDecoder().decode(Wire.self, from: data).event
  }

  private struct Wire: Decodable {
    var event: LiveServerEvent

    private struct Session: Decodable {
      var id: String
      var expiresAt: Int?

      enum CodingKeys: String, CodingKey {
        case id
        case expiresAt = "expires_at"
      }
    }

    private struct Delegation: Decodable {
      var id: String
      var target: String?
    }

    private struct Usage: Decodable {
      var seconds: Int?
    }

    private struct ContextWindow: Decodable {
      var usageRatio: Double?

      enum CodingKeys: String, CodingKey {
        case usageRatio = "usage_ratio"
      }
    }

    private struct ErrorBody: Decodable {
      var type: String?
      var code: String?
      var message: String?
      var param: String?
      var clientEventID: String?

      enum CodingKeys: String, CodingKey {
        case type, code, message, param
        case clientEventID = "client_event_id"
      }
    }

    enum CodingKeys: String, CodingKey {
      case type, session, delta, delegation, usage, reason, error, code, message
      case startMilliseconds = "start_ms"
      case endMilliseconds = "end_ms"
      case offsetMilliseconds = "offset_ms"
      case clientEventID = "client_event_id"
      case contextWindow = "context_window"
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let type = try container.decode(String.self, forKey: .type)

      func transcript() throws -> LiveTranscriptDelta {
        LiveTranscriptDelta(
          text: try container.decode(String.self, forKey: .delta),
          startMilliseconds: try container.decodeIfPresent(Int.self, forKey: .startMilliseconds) ?? 0,
          endMilliseconds: try container.decodeIfPresent(Int.self, forKey: .endMilliseconds) ?? 0)
      }
      func clientEventID() -> String? {
        (try? container.decodeIfPresent(String.self, forKey: .clientEventID)) ?? nil
      }

      switch type {
      case "session.started":
        let session = try container.decode(Session.self, forKey: .session)
        event = .started(
          sessionID: session.id,
          expiresAt: session.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
      case "session.input_transcript.delta":
        event = .inputTranscript(try transcript())
      case "session.output_transcript.delta":
        event = .outputTranscript(try transcript())
      case "session.delegation.created":
        let delegation = try container.decode(Delegation.self, forKey: .delegation)
        event = .delegationCreated(
          id: delegation.id,
          offsetMilliseconds: try container.decodeIfPresent(Int.self, forKey: .offsetMilliseconds) ?? 0)
      case "session.instructions.appended":
        event = .appended(.instructions, clientEventID: clientEventID())
      case "session.thinking.appended":
        event = .appended(.thinking, clientEventID: clientEventID())
      case "session.commentary.appended":
        event = .appended(.commentary, clientEventID: clientEventID())
      case "session.output_audio.delta":
        let base64 = try container.decode(String.self, forKey: .delta)
        event = .outputAudio(Data(base64Encoded: base64) ?? Data())
      case "session.input_audio.muted":
        event = .muted
      case "session.input_audio.unmuted":
        event = .unmuted
      case "session.usage.updated":
        let usage = try container.decodeIfPresent(Usage.self, forKey: .usage)
        let window = try? container.decodeIfPresent(ContextWindow.self, forKey: .contextWindow)
        event = .usage(seconds: usage?.seconds ?? 0, contextUsage: window?.usageRatio)
      case "session.closed":
        let reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? "unknown"
        let usage = try? container.decodeIfPresent(Usage.self, forKey: .usage)
        event = .closed(reason: CloseReason(reason), usageSeconds: usage?.seconds)
      case "error":
        let body = try container.decodeIfPresent(ErrorBody.self, forKey: .error)
        event = .error(
          LiveErrorInfo(
            type: body?.type ?? "error",
            code: body?.code,
            message: body?.message ?? "GPT-Live reported an error.",
            param: body?.param,
            clientEventID: body?.clientEventID ?? clientEventID()))
      case "info":
        event = .info(
          code: try container.decodeIfPresent(String.self, forKey: .code) ?? "",
          message: try container.decodeIfPresent(String.self, forKey: .message) ?? "")
      default:
        event = .other(type: type)
      }
    }
  }
}
