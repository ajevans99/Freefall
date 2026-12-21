import Foundation

/// GPT-Live over one WebSocket: JSON events and base64 PCM audio on the same connection.
///
/// Freefall's app uses WebRTC for voice. This transport exists for the headless tests, the opt-in
/// live tests (which feed it synthetic speech) and the Settings check, none of which need a
/// microphone or speakers.
public actor WebSocketLiveTransport: LiveTransport {
  public static let defaultURL = URL(string: "wss://api.openai.com/v1/live/sessions")!

  private let url: URL
  private let apiKey: String
  private let session: URLSession
  private var task: URLSessionWebSocketTask?

  public init(url: URL = WebSocketLiveTransport.defaultURL, apiKey: String, session: URLSession = .shared) {
    self.url = url
    self.apiKey = apiKey
    self.session = session
  }

  public func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<
    LiveServerEvent, any Error
  > {
    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { throw LiveConnectionError.missingAPIKey }
    guard LiveURL.isAllowed(url) else { throw LiveConnectionError.insecureURL(url.absoluteString) }

    var request = URLRequest(url: url)
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = 16 * 1024 * 1024
    self.task = task
    task.resume()

    var start = configuration
    if start.audioFormat == nil { start.audioFormat = .init() }
    do {
      // Sent before the handshake finishes: URLSession queues it, and a refused handshake fails it.
      try await task.send(.string(Self.text(try LiveClientEvent.sessionStart(start).encoded(eventID: "start"))))
    } catch {
      task.cancel(with: .goingAway, reason: nil)
      throw Self.mapped(error, task: task)
    }

    return AsyncThrowingStream { continuation in
      let reader = Task {
        while !Task.isCancelled {
          do {
            let message = try await task.receive()
            let data: Data
            switch message {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            // A known event missing a field is skipped rather than ending the conversation.
            if let event = try? LiveServerEvent.decode(data) { continuation.yield(event) }
          } catch {
            if Task.isCancelled || task.closeCode == .normalClosure || task.closeCode == .goingAway {
              continuation.finish()
            } else {
              continuation.finish(throwing: Self.mapped(error, task: task))
            }
            return
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in reader.cancel() }
    }
  }

  public func send(_ event: LiveClientEvent, eventID: String?) async throws {
    guard let task else { throw LiveConnectionError.closedBeforeStart }
    do {
      try await task.send(.string(Self.text(try event.encoded(eventID: eventID))))
    } catch let error as EncodingError {
      throw error
    } catch {
      throw Self.mapped(error, task: task)
    }
  }

  public func disconnect() async {
    task?.cancel(with: .normalClosure, reason: nil)
    task = nil
  }

  private static func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
  }

  /// A refused handshake surfaces as a generic URL error; the HTTP status is on the task's response.
  private static func mapped(_ error: any Error, task: URLSessionWebSocketTask) -> any Error {
    if error is LiveConnectionError { return error }
    if let response = task.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode),
      response.statusCode != 101
    {
      return LiveConnectionError.http(status: response.statusCode, message: nil)
    }
    return LiveConnectionError.transport(error.localizedDescription)
  }
}
