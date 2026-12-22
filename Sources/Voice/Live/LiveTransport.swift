import Engine
import Foundation

/// A connection to a GPT-Live session: WebSocket (tests, the settings check) or WebRTC (the app).
public protocol LiveTransport: Sendable {
  /// Opens the connection and starts the session. Every server event, `session.started` included,
  /// arrives on the returned stream, which ends when the connection does.
  func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<
    LiveServerEvent, any Error
  >
  func send(_ event: LiveClientEvent, eventID: String?) async throws
  /// Drops the connection at once. Call `LiveSession.close` first to get the final usage.
  func disconnect() async

  /// Stops (or resumes) sending microphone audio from this Mac. No-op where there is no microphone.
  func setMicrophoneMuted(_ muted: Bool) async
  /// The latest screen image for the video track, when screen sharing was negotiated. No-op otherwise.
  func shareFrame(_ frame: Frame) async
  /// Whether this connection can carry screen video.
  var canShareScreen: Bool { get async }
}

extension LiveTransport {
  public func setMicrophoneMuted(_ muted: Bool) async {}
  public func shareFrame(_ frame: Frame) async {}
  public var canShareScreen: Bool { get async { false } }
}

public enum LiveConnectionError: Error, LocalizedError, Hashable, Sendable {
  case missingAPIKey
  /// Plain `ws://` or `http://` to anything but this Mac.
  case insecureURL(String)
  case http(status: Int, message: String?)
  case timedOut(String)
  case closedBeforeStart
  case unsupported(String)
  case server(LiveErrorInfo)
  case transport(String)

  public var errorDescription: String? {
    switch self {
    case .missingAPIKey:
      return "Voice needs an OpenAI API key. Add it in Settings."
    case .insecureURL(let url):
      return "Refusing to send the API key over an unencrypted connection to \(url)."
    case .http(401, _):
      return "OpenAI rejected the API key (HTTP 401)."
    case .http(403, let message):
      return "This API key can't use GPT-Live (HTTP 403)." + Self.suffix(message)
    case .http(404, let message):
      return "GPT-Live wasn't found at this address (HTTP 404)." + Self.suffix(message)
    case .http(429, let message):
      return "OpenAI is rate limiting this key, or the account is out of credit (HTTP 429)."
        + Self.suffix(message)
    case .http(let status, let message):
      return "GPT-Live couldn't start (HTTP \(status))." + Self.suffix(message)
    case .timedOut(let what):
      return "GPT-Live didn't answer in time (\(what))."
    case .closedBeforeStart:
      return "The connection to GPT-Live closed before the session started."
    case .unsupported(let what):
      return what
    case .server(let info):
      return "GPT-Live: \(info.message)"
    case .transport(let message):
      return "The connection to GPT-Live failed: \(message)"
    }
  }

  private static func suffix(_ message: String?) -> String {
    guard let message, !message.isEmpty else { return "" }
    return " " + message
  }

  /// The `error.message` in an OpenAI error body, if there is one.
  static func message(fromBody data: Data) -> String? {
    struct Body: Decodable {
      struct Inner: Decodable { var message: String? }
      var error: Inner?
    }
    guard let message = (try? JSONDecoder().decode(Body.self, from: data))?.error?.message else {
      return nil
    }
    return String(message.prefix(300))
  }
}

enum LiveURL {
  /// The API key only travels encrypted, except to a test server on this Mac.
  static func isAllowed(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "wss", "https": return true
    case "ws", "http": return isLoopback(url.host(percentEncoded: false))
    default: return false
    }
  }

  static func isLoopback(_ host: String?) -> Bool {
    guard let host = host?.lowercased() else { return false }
    return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
  }
}
