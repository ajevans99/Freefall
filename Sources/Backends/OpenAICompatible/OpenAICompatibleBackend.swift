import Engine
import Foundation
import os

private let log = FreefallLog.logger(.backend)

/// Streams command-language text from any server that speaks OpenAI's Chat Completions API.
///
/// Each turn sends the whole append-only conversation, with screenshots as JPEG data URLs, and
/// yields text deltas as they arrive so the engine can run each command line as soon as it is
/// complete. Cancelling the consuming task closes the connection.
public struct OpenAICompatibleBackend: ModelBackend {
  public var configuration: OpenAICompatibleConfiguration
  private let session: URLSession
  private let frames = FrameEncodingCache()

  public init(
    configuration: OpenAICompatibleConfiguration,
    session: URLSession = OpenAICompatibleBackend.makeSession()
  ) {
    self.configuration = configuration
    self.session = session
  }

  /// A session without cookies or on-disk caching, so screenshots are never written to a URL cache.
  public static func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }

  public var descriptor: BackendDescriptor {
    configuration.descriptor
  }

  public func encodedImage(for frame: Frame) -> Data? {
    frames.jpeg(for: frame, quality: configuration.jpegQuality)
  }

  public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    let backend = self
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await backend.stream(request, into: continuation)
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  func urlRequest(for request: ModelRequest) throws -> URLRequest {
    guard configuration.allowsCleartext else {
      throw OpenAIBackendError.insecureConnection(
        provider: configuration.name, host: configuration.host ?? "this server")
    }
    if configuration.isRemote, !configuration.hasAPIKey {
      throw OpenAIBackendError.missingAPIKey(provider: configuration.name)
    }
    let body = ChatCompletionsBody(request: request, configuration: configuration) { frame in
      frames.dataURL(for: frame, quality: configuration.jpegQuality)
    }
    var urlRequest = URLRequest(url: configuration.endpoint, timeoutInterval: configuration.timeout)
    urlRequest.httpMethod = "POST"
    urlRequest.httpBody = try body.encoded()
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    if configuration.hasAPIKey, let key = configuration.apiKey {
      urlRequest.setValue(
        "Bearer \(key.trimmingCharacters(in: .whitespacesAndNewlines))",
        forHTTPHeaderField: "Authorization")
    }
    for (name, value) in configuration.extraHeaders {
      urlRequest.setValue(value, forHTTPHeaderField: name)
    }
    return urlRequest
  }

  private func stream(
    _ request: ModelRequest,
    into continuation: AsyncThrowingStream<ModelChunk, any Error>.Continuation
  ) async throws {
    let urlRequest = try urlRequest(for: request)
    let bytes: URLSession.AsyncBytes
    let response: URLResponse
    do {
      (bytes, response) = try await session.bytes(for: urlRequest)
    } catch {
      throw mapped(error)
    }
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIBackendError.invalidResponse(provider: configuration.name)
    }
    guard (200..<300).contains(http.statusCode) else {
      log.error(
        "\(request.turn, privacy: .public) HTTP \(http.statusCode, privacy: .public) from \(configuration.host ?? "?", privacy: .public)"
      )
      throw await httpError(http, bytes)
    }
    log.debug(
      "\(request.turn, privacy: .public) streaming from \(configuration.host ?? "?", privacy: .public) (\(configuration.model, privacy: .public))"
    )

    let parser = ChatCompletionStreamParser(provider: configuration.name)
    let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
    do {
      if contentType.contains("application/json") {
        var body = Data()
        for try await byte in bytes {
          body.append(byte)
          if body.count > 4_000_000 { break }
        }
        for chunk in try parser.chunks(in: String(decoding: body, as: UTF8.self)) {
          continuation.yield(chunk)
        }
        return
      }

      var decoder = ServerSentEventDecoder()
      for try await byte in bytes {
        guard let event = decoder.feed(byte) else { continue }
        switch try parser.interpret(event) {
        case .chunks(let chunks):
          for chunk in chunks { continuation.yield(chunk) }
        case .done:
          return
        }
      }
      if let event = decoder.finish(), case .chunks(let chunks) = try parser.interpret(event) {
        for chunk in chunks { continuation.yield(chunk) }
      }
    } catch let error as OpenAIBackendError {
      throw error
    } catch {
      throw mapped(error)
    }
  }

  private func httpError(
    _ response: HTTPURLResponse, _ bytes: URLSession.AsyncBytes
  ) async -> OpenAIBackendError {
    var body = Data()
    do {
      for try await byte in bytes {
        body.append(byte)
        if body.count >= 16_384 { break }
      }
    } catch {}
    let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
    return .http(
      provider: configuration.name, status: response.statusCode, body: body, retryAfter: retryAfter)
  }

  private func mapped(_ error: any Error) -> any Error {
    guard let urlError = error as? URLError else { return error }
    if urlError.code == .cancelled { return CancellationError() }
    let host = configuration.host ?? "the server"
    let message =
      switch urlError.code {
      case .cannotConnectToHost, .cannotFindHost:
        "nothing is listening at \(host). Is the server running?"
      case .timedOut:
        "\(host) did not answer in time."
      case .notConnectedToInternet:
        "this Mac is offline."
      default:
        urlError.localizedDescription
      }
    return OpenAIBackendError.network(provider: configuration.name, message: message)
  }
}

/// The result of `OpenAICompatibleBackend.checkConnection()`.
public struct ConnectionReport: Hashable, Sendable {
  /// What the model said about a test image (may be empty for models that spend the whole token limit thinking).
  public var reply: String
  public var timeToFirstText: TimeInterval?
  public var total: TimeInterval

  public init(reply: String, timeToFirstText: TimeInterval?, total: TimeInterval) {
    self.reply = reply
    self.timeToFirstText = timeToFirstText
    self.total = total
  }
}

extension OpenAICompatibleBackend {
  /// Sends one small request containing a red test image, to prove the URL, key, model and image
  /// input all work. Throws the same errors a real turn would.
  public func checkConnection() async throws -> ConnectionReport {
    let frame = Frame.solid(
      id: FrameID(0), capturedAt: Date(timeIntervalSince1970: 0), width: 64, height: 64, red: 255)
    let request = ModelRequest(
      sessionID: UUID(),
      turn: TurnID(0),
      messages: [
        ModelMessage(
          role: .user,
          parts: [.text("What color is this image? Answer with one word."), .frame(frame)])
      ],
      options: ModelOptions(maxOutputTokens: 256, temperature: nil))
    let start = Date()
    var first: TimeInterval?
    var reply = ""
    for try await chunk in respond(to: request) {
      if case .text(let text) = chunk {
        if first == nil { first = Date().timeIntervalSince(start) }
        reply += text
      }
    }
    return ConnectionReport(
      reply: reply.trimmingCharacters(in: .whitespacesAndNewlines),
      timeToFirstText: first,
      total: Date().timeIntervalSince(start))
  }
}
