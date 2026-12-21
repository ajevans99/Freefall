import Foundation

public enum OpenAIBackendError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
  case missingAPIKey(provider: String)
  case insecureConnection(provider: String, host: String)
  case unauthorized(provider: String, message: String?)
  case rateLimited(provider: String, retryAfter: TimeInterval?, message: String?)
  case rejected(provider: String, status: Int, message: String?)
  case serverFailure(provider: String, status: Int, message: String?)
  case network(provider: String, message: String)
  case stream(provider: String, message: String)
  case invalidResponse(provider: String)

  public var description: String {
    switch self {
    case .missingAPIKey(let provider):
      return "\(provider) needs an API key. Add one in Settings."
    case .insecureConnection(_, let host):
      return "Freefall will not send your screenshots and API key to \(host) over unencrypted http. Use an https:// address; plain http is only allowed for servers on your own network."
    case .unauthorized(let provider, let message):
      return "\(provider) rejected the API key" + Self.detail(message)
    case .rateLimited(let provider, let retryAfter, let message):
      let wait = retryAfter.map { " Try again in \(Int($0.rounded(.up))) s." } ?? ""
      let reason = message.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
      return "\(provider) is rate limiting requests." + wait + reason
    case .rejected(let provider, let status, let message):
      return "\(provider) rejected the request (HTTP \(status))" + Self.detail(message)
    case .serverFailure(let provider, let status, let message):
      return "\(provider) had a server error (HTTP \(status))" + Self.detail(message)
    case .network(let provider, let message):
      return "Could not reach \(provider): \(message)"
    case .stream(let provider, let message):
      return "\(provider) stopped the reply: \(message)"
    case .invalidResponse(let provider):
      return "\(provider) sent a reply Freefall could not understand."
    }
  }

  public var errorDescription: String? { description }

  private static func detail(_ message: String?) -> String {
    guard let message, !message.isEmpty else { return "." }
    return ": \(message)"
  }

  static func http(
    provider: String, status: Int, body: Data, retryAfter: TimeInterval?
  ) -> OpenAIBackendError {
    let message = ErrorEnvelope.message(in: body)
    switch status {
    case 401, 403:
      return .unauthorized(provider: provider, message: message)
    case 429:
      return .rateLimited(provider: provider, retryAfter: retryAfter, message: message)
    case 500...599:
      return .serverFailure(provider: provider, status: status, message: message)
    default:
      return .rejected(provider: provider, status: status, message: message)
    }
  }
}

/// The error shapes servers use: `{"error": {"message": …}}`, `{"error": "…"}` and `{"message": …}`.
struct ErrorPayload: Decodable, Hashable {
  var message: String

  init(message: String) {
    self.message = message
  }

  init(from decoder: any Decoder) throws {
    if let text = try? decoder.singleValueContainer().decode(String.self) {
      message = text
      return
    }
    struct Keys: CodingKey {
      var stringValue: String
      var intValue: Int? { nil }
      init?(stringValue: String) { self.stringValue = stringValue }
      init?(intValue: Int) { nil }
    }
    let container = try decoder.container(keyedBy: Keys.self)
    let text = try container.decode(String.self, forKey: Keys(stringValue: "message")!)
    message = text
  }
}

struct ErrorEnvelope: Decodable {
  var error: ErrorPayload?
  var message: String?

  static func message(in body: Data) -> String? {
    guard !body.isEmpty else { return nil }
    if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: body) {
      if let message = envelope.error?.message ?? envelope.message, !message.isEmpty {
        return message
      }
    }
    let text = String(decoding: body.prefix(300), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty || text.hasPrefix("<") ? nil : text
  }
}
