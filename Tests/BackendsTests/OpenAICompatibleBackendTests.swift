import CustomDump
import Engine
import Foundation
import Testing

@testable import Backends

@Suite(.timeLimit(.minutes(1))) struct OpenAICompatibleBackendTests {
  static func sse(_ texts: [String], usage: String? = nil, done: Bool = true) -> String {
    var lines = texts.map { text -> String in
      let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
      return "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(escaped)\"}}]}\n\n"
    }
    if let usage { lines.append("data: \(usage)\n\n") }
    if done { lines.append("data: [DONE]\n\n") }
    return lines.joined()
  }

  static func backend(
    _ script: StubURLProtocol.Script,
    remote: Bool = false,
    apiKey: String? = nil,
    edit: (inout OpenAICompatibleConfiguration) -> Void = { _ in }
  ) -> (backend: OpenAICompatibleBackend, key: String) {
    let (key, baseURL) = StubURLProtocol.register(script, remote: remote)
    var configuration = OpenAICompatibleConfiguration(
      name: "Stub", baseURL: baseURL, model: "vision-1", apiKey: apiKey)
    edit(&configuration)
    return (OpenAICompatibleBackend(configuration: configuration, session: StubURLProtocol.session()), key)
  }

  static func request(frame: Frame? = nil) -> ModelRequest {
    var parts: [ModelMessage.Part] = [.text("User: hi")]
    if let frame { parts.append(.frame(frame)) }
    return ModelRequest(
      sessionID: UUID(), turn: TurnID(1),
      messages: [ModelMessage(role: .system, text: "sys"), ModelMessage(role: .user, parts: parts)],
      options: ModelOptions())
  }

  static func collect(
    _ stream: AsyncThrowingStream<ModelChunk, any Error>
  ) async -> (chunks: [ModelChunk], error: (any Error)?) {
    var chunks: [ModelChunk] = []
    do {
      for try await chunk in stream { chunks.append(chunk) }
      return (chunks, nil)
    } catch {
      return (chunks, error)
    }
  }

  @Test func streamsTextDeltasInOrderThenUsage() async {
    let usage = #"{"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":9,"prompt_tokens_details":{"cached_tokens":100}}}"#
    let (backend, _) = Self.backend(
      .init(sse: Self.sse(["move 10", " 20\n", "click\n"], usage: usage)))
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(result.error == nil)
    expectNoDifference(
      result.chunks,
      [
        .text("move 10"), .text(" 20\n"), .text("click\n"),
        .usage(ModelUsage(inputTokens: 120, outputTokens: 9, cachedInputTokens: 100)),
      ])
  }

  @Test func theReplyIsTheSameHoweverTheBytesAreSplit() async {
    let body = Self.sse(["héllo ", "👋\n"])
    for size in [1, 2, 5, 13] {
      let (backend, _) = Self.backend(.init(sse: body, splitEvery: size))
      let result = await Self.collect(backend.respond(to: Self.request()))
      #expect(result.error == nil, "split every \(size)")
      expectNoDifference(result.chunks, [.text("héllo "), .text("👋\n")])
    }
  }

  @Test func contentGivenAsAnArrayOfPartsIsJoined() async {
    let body = #"data: {"choices":[{"delta":{"content":[{"type":"text","text":"do"},{"type":"text","text":"ne\n"}]}}]}"# + "\n\n"
    let (backend, _) = Self.backend(.init(sse: body))
    let result = await Self.collect(backend.respond(to: Self.request()))
    expectNoDifference(result.chunks, [.text("done\n")])
  }

  @Test func deltasWithoutTextAndReasoningFieldsAreSkipped() async {
    let body = """
      data: {"choices":[{"delta":{"role":"assistant","content":""}}]}

      data: {"choices":[{"delta":{"reasoning_content":"thinking…"}}]}

      data: {"choices":[{"delta":{"content":"wait 100\\n"},"finish_reason":"stop"}]}

      data: [DONE]


      """
    let (backend, _) = Self.backend(.init(sse: body))
    let result = await Self.collect(backend.respond(to: Self.request()))
    expectNoDifference(result.chunks, [.text("wait 100\n")])
  }

  @Test func aServerThatIgnoresStreamingStillWorks() async {
    let body = #"{"choices":[{"message":{"role":"assistant","content":"done\n"}}],"usage":{"prompt_tokens":5,"completion_tokens":1}}"#
    let (backend, _) = Self.backend(
      .init(headers: ["Content-Type": "application/json"], chunks: [Data(body.utf8)]))
    let result = await Self.collect(backend.respond(to: Self.request()))
    expectNoDifference(
      result.chunks, [.text("done\n"), .usage(ModelUsage(inputTokens: 5, outputTokens: 1))])
  }

  @Test func sendsTheKeyHeadersAndBodyToTheChatCompletionsEndpoint() async throws {
    let (backend, key) = Self.backend(
      .init(sse: Self.sse(["ok\n"])), remote: true, apiKey: "  sk-secret \n"
    ) {
      $0.extraHeaders = ["X-Title": "Freefall"]
    }
    let frame = Frame.solid(id: FrameID(1), width: 64, height: 36, red: 255)
    _ = await Self.collect(backend.respond(to: Self.request(frame: frame)))

    let recorded = try #require(StubURLProtocol.requests(key).first)
    #expect(recorded.method == "POST")
    #expect(recorded.url.path == "/v1/chat/completions")
    #expect(recorded.headers["Authorization"] == "Bearer sk-secret")
    #expect(recorded.headers["Content-Type"] == "application/json")
    #expect(recorded.headers["Accept"] == "text/event-stream")
    #expect(recorded.headers["X-Title"] == "Freefall")
    let messages = try #require(recorded.json["messages"] as? [[String: Any]])
    let parts = try #require(messages.last?["content"] as? [[String: Any]])
    let url = try #require((parts.last?["image_url"] as? [String: Any])?["url"] as? String)
    #expect(url.hasPrefix("data:image/jpeg;base64,/9j/"))
  }

  @Test func aLocalServerNeedsNoKeyAndGetsNoAuthorizationHeader() async throws {
    let (backend, key) = Self.backend(.init(sse: Self.sse(["ok\n"])), remote: false)
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(result.error == nil)
    let recorded = try #require(StubURLProtocol.requests(key).first)
    #expect(recorded.headers["Authorization"] == nil)
  }

  @Test func plainHTTPToAPublicHostIsRefusedBeforeAnythingIsSent() async {
    let (_, baseURL) = StubURLProtocol.register(.init(sse: Self.sse(["ok\n"])), remote: true)
    var insecure = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
    insecure.scheme = "http"
    let backend = OpenAICompatibleBackend(
      configuration: OpenAICompatibleConfiguration(
        name: "Stub", baseURL: insecure.url!, model: "m", apiKey: "sk-secret"),
      session: StubURLProtocol.session())
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(
      result.error as? OpenAIBackendError
        == .insecureConnection(provider: "Stub", host: "api.stub.example"))
    #expect(result.chunks.isEmpty)
  }

  @Test func aRemoteServerWithoutAKeyFailsBeforeAnythingIsSent() async {
    let (backend, key) = Self.backend(.init(sse: Self.sse(["ok\n"])), remote: true, apiKey: "  ")
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(result.error as? OpenAIBackendError == .missingAPIKey(provider: "Stub"))
    #expect(StubURLProtocol.requests(key).isEmpty)
  }

  @Test func theSecondTurnReusesTheEncodedScreenshotBytes() async throws {
    let (backend, key) = Self.backend(.init(sse: Self.sse(["ok\n"])))
    let frame = Frame.solid(id: FrameID(1), width: 64, height: 36, green: 255)
    _ = await Self.collect(backend.respond(to: Self.request(frame: frame)))
    _ = await Self.collect(backend.respond(to: Self.request(frame: frame)))
    let bodies = StubURLProtocol.requests(key).map(\.body)
    #expect(bodies.count == 2)
    let urls = try bodies.map { body -> String in
      let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
      let messages = try #require(json["messages"] as? [[String: Any]])
      let parts = try #require(messages.last?["content"] as? [[String: Any]])
      return try #require((parts.last?["image_url"] as? [String: Any])?["url"] as? String)
    }
    #expect(urls[0] == urls[1])
  }

  @Test(arguments: [
    (401, #"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error"}}"#,
     OpenAIBackendError.unauthorized(provider: "Stub", message: "Incorrect API key provided")),
    (429, #"{"error":{"message":"Slow down"}}"#,
     OpenAIBackendError.rateLimited(provider: "Stub", retryAfter: 3, message: "Slow down")),
    (503, #"{"error":"overloaded"}"#,
     OpenAIBackendError.serverFailure(provider: "Stub", status: 503, message: "overloaded")),
    (404, "model not found",
     OpenAIBackendError.rejected(provider: "Stub", status: 404, message: "model not found")),
    (400, "<html>Bad gateway</html>",
     OpenAIBackendError.rejected(provider: "Stub", status: 400, message: nil)),
  ])
  func httpFailuresAreMappedToReadableErrors(
    status: Int, body: String, expected: OpenAIBackendError
  ) async {
    let (backend, _) = Self.backend(
      .init(
        status: status, headers: ["Content-Type": "application/json", "Retry-After": "3"],
        chunks: [Data(body.utf8)]))
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(result.chunks.isEmpty)
    #expect(result.error as? OpenAIBackendError == expected)
  }

  @Test func anErrorInsideTheStreamEndsItWithThatMessage() async {
    let body = Self.sse(["move 1 1\n"], done: false)
      + #"data: {"error":{"message":"context length exceeded","code":400}}"# + "\n\n"
    let (backend, _) = Self.backend(.init(sse: body))
    let result = await Self.collect(backend.respond(to: Self.request()))
    expectNoDifference(result.chunks, [.text("move 1 1\n")])
    #expect(
      result.error as? OpenAIBackendError
        == .stream(provider: "Stub", message: "context length exceeded"))
  }

  @Test func garbageInsideTheStreamIsReportedRatherThanSwallowed() async {
    let (backend, _) = Self.backend(.init(sse: "data: <html>oops</html>\n\n"))
    let result = await Self.collect(backend.respond(to: Self.request()))
    guard case .stream? = result.error as? OpenAIBackendError else {
      Issue.record("Expected a stream error, got \(String(describing: result.error))")
      return
    }
  }

  @Test func aDroppedConnectionKeepsTheTextAlreadyReceivedAndThenFails() async {
    let (backend, _) = Self.backend(
      .init(
        chunks: [Data(Self.sse(["click\n"], done: false).utf8)],
        failure: URLError(.networkConnectionLost)))
    let result = await Self.collect(backend.respond(to: Self.request()))
    expectNoDifference(result.chunks, [.text("click\n")])
    guard case .network? = result.error as? OpenAIBackendError else {
      Issue.record("Expected a network error, got \(String(describing: result.error))")
      return
    }
  }

  @Test func aServerThatIsNotRunningGetsAHelpfulMessage() async {
    let (backend, key) = Self.backend(.init(failure: URLError(.cannotConnectToHost)))
    let result = await Self.collect(backend.respond(to: Self.request()))
    #expect(StubURLProtocol.requests(key).count == 1)
    let message = (result.error as? OpenAIBackendError)?.description ?? ""
    #expect(message.contains("Is the server running?"))
  }

  @Test func textArrivesWhileTheServerIsStillTalkingAndCancellingClosesTheConnection() async throws {
    let (backend, key) = Self.backend(
      .init(chunks: [Data(Self.sse(["move 5 5\n"], done: false).utf8)], holdsConnectionOpen: true))
    let received = Task { () -> [ModelChunk] in
      var chunks: [ModelChunk] = []
      for try await chunk in backend.respond(to: Self.request()) {
        chunks.append(chunk)
        break
      }
      return chunks
    }
    let first = try await received.value
    expectNoDifference(first, [.text("move 5 5\n")])

    for _ in 0..<200 where StubURLProtocol.stoppedCount(key) == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(StubURLProtocol.stoppedCount(key) >= 1)
  }

  @Test func cancellingTheConsumerStopsAStalledRequest() async throws {
    let (backend, key) = Self.backend(.init(holdsConnectionOpen: true))
    let consumer = Task { () -> Bool in
      do {
        for try await _ in backend.respond(to: Self.request()) {}
        return false
      } catch {
        return error is CancellationError
      }
    }
    for _ in 0..<200 where StubURLProtocol.requests(key).isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    consumer.cancel()
    _ = await consumer.value
    for _ in 0..<200 where StubURLProtocol.stoppedCount(key) == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(StubURLProtocol.stoppedCount(key) >= 1)
  }

  @Test func checkingTheConnectionSendsATestImageAndReportsTheReply() async throws {
    let (backend, key) = Self.backend(.init(sse: Self.sse(["Re", "d"])))
    let report = try await backend.checkConnection()
    #expect(report.reply == "Red")
    #expect(report.timeToFirstText != nil)
    let recorded = try #require(StubURLProtocol.requests(key).first)
    let messages = try #require(recorded.json["messages"] as? [[String: Any]])
    let parts = try #require(messages.first?["content"] as? [[String: Any]])
    #expect(parts.contains { $0["type"] as? String == "image_url" })
  }

  @Test func checkingTheConnectionSurfacesTheServersComplaint() async {
    let (backend, _) = Self.backend(
      .init(
        status: 401, headers: ["Content-Type": "application/json"],
        chunks: [Data(#"{"error":{"message":"bad key"}}"#.utf8)]),
      remote: true, apiKey: "sk-wrong")
    await #expect(throws: OpenAIBackendError.unauthorized(provider: "Stub", message: "bad key")) {
      _ = try await backend.checkConnection()
    }
  }

  @Test func errorsReadAsSentencesForTheUI() {
    #expect(
      OpenAIBackendError.unauthorized(provider: "OpenAI", message: "Incorrect API key").description
        == "OpenAI rejected the API key: Incorrect API key")
    #expect(
      OpenAIBackendError.rateLimited(provider: "OpenAI", retryAfter: 2.2, message: nil).description
        == "OpenAI is rate limiting requests. Try again in 3 s.")
    #expect(
      OpenAIBackendError.missingAPIKey(provider: "OpenAI").description
        == "OpenAI needs an API key. Add one in Settings.")
  }
}
