import Foundation

/// Starts a WebRTC GPT-Live session: posts this Mac's SDP offer with the session configuration and
/// returns OpenAI's answer. The HTTP request itself starts the session, so `session.start` is never
/// sent on the data channel.
public struct LiveWebRTCSignaling: Sendable {
  public static let defaultURL = URL(string: "https://api.openai.com/v1/live/sessions")!

  public struct Answer: Hashable, Sendable {
    public var sessionID: String
    public var sdp: String
  }

  public var url: URL
  public var apiKey: String
  public var session: URLSession

  public init(url: URL = LiveWebRTCSignaling.defaultURL, apiKey: String, session: URLSession = .shared) {
    self.url = url
    self.apiKey = apiKey
    self.session = session
  }

  public func request(
    configuration: LiveSessionConfiguration, offer: String
  ) throws -> URLRequest {
    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { throw LiveConnectionError.missingAPIKey }
    guard LiveURL.isAllowed(url) else { throw LiveConnectionError.insecureURL(url.absoluteString) }

    var webRTCConfiguration = configuration
    // WebRTC negotiates the codec in SDP; sending a PCM format here is an error.
    webRTCConfiguration.audioFormat = nil
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    request.httpBody = try encoder.encode(
      Body(session: webRTCConfiguration, transport: .init(sdp: offer)))
    return request
  }

  public func createSession(
    configuration: LiveSessionConfiguration, offer: String
  ) async throws -> Answer {
    let request = try request(configuration: configuration, offer: offer)
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw LiveConnectionError.transport(error.localizedDescription)
    }
    guard let http = response as? HTTPURLResponse else {
      throw LiveConnectionError.transport("no HTTP response")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw LiveConnectionError.http(
        status: http.statusCode, message: LiveConnectionError.message(fromBody: data))
    }
    guard let reply = try? JSONDecoder().decode(Reply.self, from: data), !reply.transport.sdp.isEmpty
    else {
      throw LiveConnectionError.transport("GPT-Live's answer had no SDP")
    }
    return Answer(sessionID: reply.session.id, sdp: reply.transport.sdp)
  }

  private struct Body: Encodable {
    struct Transport: Encodable {
      var type = "webrtc"
      var sdp: String
    }
    var session: LiveSessionConfiguration
    var transport: Transport
  }

  private struct Reply: Decodable {
    struct Session: Decodable { var id: String }
    struct Transport: Decodable { var sdp: String }
    var session: Session
    var transport: Transport
  }
}
