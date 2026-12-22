import CustomDump
import Engine
import Foundation
import Testing

@testable import Backends

@Suite struct ServerSentEventDecoderTests {
  static func events(_ text: String) -> [ServerSentEventDecoder.Event] {
    var decoder = ServerSentEventDecoder()
    var events: [ServerSentEventDecoder.Event] = []
    for byte in text.utf8 {
      if let event = decoder.feed(byte) { events.append(event) }
    }
    if let event = decoder.finish() { events.append(event) }
    return events
  }

  @Test func eventsAreSeparatedByBlankLines() {
    let events = Self.events("data: one\n\ndata: two\n\n")
    expectNoDifference(events.map(\.data), ["one", "two"])
  }

  @Test func allLineEndingsAreUnderstood() {
    expectNoDifference(Self.events("data: a\r\n\r\ndata: b\r\rdata: c\n\n").map(\.data), ["a", "b", "c"])
  }

  @Test func commentsAreIgnoredAndMultipleDataLinesAreJoined() {
    let events = Self.events(": keep-alive\ndata: first\ndata: second\nevent: update\nid: 7\n\n")
    expectNoDifference(
      events, [ServerSentEventDecoder.Event(name: "update", data: "first\nsecond", id: "7")])
  }

  @Test func theSpaceAfterTheColonIsOptional() {
    expectNoDifference(Self.events("data:tight\n\ndata:  two spaces\n\n").map(\.data), ["tight", " two spaces"])
  }

  @Test func anEventWithoutATrailingBlankLineIsStillDelivered() {
    expectNoDifference(Self.events("data: last").map(\.data), ["last"])
  }

  @Test func multiByteCharactersSurviveBeingSplitAcrossBytes() {
    expectNoDifference(Self.events("data: héllo 👋\n\n").map(\.data), ["héllo 👋"])
  }
}

@Suite struct OpenAICompatibleConfigurationTests {
  static func configuration(_ url: String) -> OpenAICompatibleConfiguration {
    OpenAICompatibleConfiguration(name: "Test", baseURL: URL(string: url)!, model: "m")
  }

  @Test(arguments: [
    "http://localhost:1234/v1", "http://127.0.0.1:11434/v1", "http://127.4.5.6/v1",
    "http://[::1]:8080/v1", "http://llm.localhost/v1",
  ])
  func loopbackServersAreLocal(url: String) {
    #expect(Self.configuration(url).isRemote == false)
  }

  @Test(arguments: [
    "https://api.openai.com/v1", "https://openrouter.ai/api/v1", "http://192.168.1.20:1234/v1",
    "http://10.0.0.2/v1", "http://localhost.evil.example/v1", "http://128.0.0.1/v1",
  ])
  func everythingElseIsRemote(url: String) {
    #expect(Self.configuration(url).isRemote)
  }

  @Test(arguments: [
    "localhost", "127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.1", "192.168.1.9",
    "169.254.1.1", "mac-studio.local", "mac-studio", "fe80::1", "fd12::1", "::1",
  ])
  func hostsOnYourOwnNetworkMayUsePlainHTTP(host: String) {
    #expect(OpenAICompatibleConfiguration.isPrivateNetworkHost(host))
  }

  @Test(arguments: [
    "8.8.8.8", "172.32.0.1", "172.15.0.1", "203.0.113.5", "api.openai.com", "192.169.0.1",
    "2001:db8::1", "fcexample.com", "10.0.0.2.evil.com",
  ])
  func publicHostsMustUseHTTPS(host: String) {
    let authority = host.contains(":") ? "[\(host)]" : host
    #expect(!OpenAICompatibleConfiguration.isPrivateNetworkHost(host))
    #expect(!Self.configuration("http://\(authority)/v1").allowsCleartext)
    #expect(Self.configuration("https://\(authority)/v1").allowsCleartext)
  }

  @Test func theEndpointIsAppendedWithoutDoubledSlashes() {
    #expect(Self.configuration("https://api.openai.com/v1").endpoint.absoluteString == "https://api.openai.com/v1/chat/completions")
    #expect(Self.configuration("https://api.openai.com/v1/").endpoint.absoluteString == "https://api.openai.com/v1/chat/completions")
  }

  @Test func descriptorReportsTheHostAndWhetherScreenshotsLeaveThisMac() {
    var configuration = Self.configuration("https://openrouter.ai/api/v1")
    configuration.name = "OpenRouter"
    expectNoDifference(
      configuration.descriptor,
      BackendDescriptor(name: "OpenRouter", isRemote: true, host: "openrouter.ai"))
  }
}

@Suite struct ChatCompletionsBodyTests {
  static func configuration(
    key: String? = "sk-test", _ edit: (inout OpenAICompatibleConfiguration) -> Void = { _ in }
  ) -> OpenAICompatibleConfiguration {
    var configuration = OpenAICompatibleConfiguration(
      name: "Test", baseURL: URL(string: "https://api.stub.example/v1")!, model: "vision-1",
      apiKey: key)
    edit(&configuration)
    return configuration
  }

  static func request(frames: [Frame] = []) -> ModelRequest {
    ModelRequest(
      sessionID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!,
      turn: TurnID(1),
      messages: [
        ModelMessage(role: .system, text: "You are Freefall."),
        ModelMessage(
          role: .user,
          parts: [.text("User: open Safari")] + frames.map { .frame($0) }),
        ModelMessage(role: .assistant, text: "key spotlight\n"),
      ],
      options: ModelOptions(maxOutputTokens: 300, temperature: 0.2))
  }

  static func json(_ body: ChatCompletionsBody) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: body.encoded()) as! [String: Any]
  }

  @Test func textOnlyMessagesUsePlainStringContent() throws {
    let body = ChatCompletionsBody(request: Self.request(), configuration: Self.configuration()) { _ in nil }
    let json = try Self.json(body)
    let messages = json["messages"] as! [[String: Any]]
    #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant"])
    #expect(messages.map { $0["content"] as? String } == ["You are Freefall.", "User: open Safari", "key spotlight\n"])
    #expect(json["model"] as? String == "vision-1")
    #expect(json["stream"] as? Bool == true)
    #expect(json["temperature"] as? Double == 0.2)
  }

  @Test func screenshotsBecomeImageURLPartsInOrder() throws {
    let frame = Frame.solid(id: FrameID(4), width: 32, height: 32, red: 255)
    let body = ChatCompletionsBody(
      request: Self.request(frames: [frame]), configuration: Self.configuration { $0.imageDetail = .low }
    ) { _ in "data:image/jpeg;base64,AAAA" }
    let messages = try Self.json(body)["messages"] as! [[String: Any]]
    let parts = messages[1]["content"] as! [[String: Any]]
    #expect(parts.map { $0["type"] as? String } == ["text", "image_url"])
    let image = parts[1]["image_url"] as! [String: Any]
    #expect(image["url"] as? String == "data:image/jpeg;base64,AAAA")
    #expect(image["detail"] as? String == "low")
  }

  @Test func aFrameThatCannotBeEncodedIsReplacedByANoteInsteadOfFailingTheTurn() throws {
    let frame = Frame.solid(id: FrameID(4))
    let body = ChatCompletionsBody(request: Self.request(frames: [frame]), configuration: Self.configuration()) { _ in nil }
    let messages = try Self.json(body)["messages"] as! [[String: Any]]
    let parts = messages[1]["content"] as! [[String: Any]]
    #expect(parts.last?["text"] as? String == ChatCompletionsBody.unavailableFrameText)
  }

  @Test func theTokenLimitUsesTheConfiguredField() throws {
    let legacy = try Self.json(
      ChatCompletionsBody(request: Self.request(), configuration: Self.configuration { $0.tokenLimitField = .maxTokens }) { _ in nil })
    #expect(legacy["max_tokens"] as? Int == 300)
    #expect(legacy["max_completion_tokens"] == nil)

    let modern = try Self.json(
      ChatCompletionsBody(request: Self.request(), configuration: Self.configuration { $0.tokenLimitField = .maxCompletionTokens }) { _ in nil })
    #expect(modern["max_completion_tokens"] as? Int == 300)
    #expect(modern["max_tokens"] == nil)
  }

  @Test func openAIsOwnAPIGetsItsFieldsWhateverThePreset() throws {
    let body = try Self.json(
      ChatCompletionsBody(
        request: Self.request(),
        configuration: Self.configuration {
          $0.baseURL = URL(string: "https://API.openai.com/v1")!
          $0.tokenLimitField = .maxTokens
          $0.sendsPromptCacheKey = false
        }
      ) { _ in nil })
    #expect(body["max_completion_tokens"] as? Int == 300)
    #expect(body["max_tokens"] == nil)
    #expect(body["prompt_cache_key"] as? String == "00000000-0000-0000-0000-0000000000AB")
  }

  @Test func optionalFieldsAreOnlySentWhenConfigured() throws {
    let plain = try Self.json(
      ChatCompletionsBody(request: Self.request(), configuration: Self.configuration { $0.includeUsage = false }) { _ in nil })
    #expect(plain["stream_options"] == nil)
    #expect(plain["reasoning_effort"] == nil)
    #expect(plain["prompt_cache_key"] == nil)

    let full = try Self.json(
      ChatCompletionsBody(
        request: Self.request(),
        configuration: Self.configuration {
          $0.reasoningEffort = "minimal"
          $0.sendsPromptCacheKey = true
        }
      ) { _ in nil })
    #expect((full["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
    #expect(full["reasoning_effort"] as? String == "minimal")
    #expect(full["prompt_cache_key"] as? String == "00000000-0000-0000-0000-0000000000AB")
  }

  @Test func recordingsGetTheExactJPEGThatWasSent() throws {
    let backend = OpenAICompatibleBackend(configuration: Self.configuration())
    let frame = Frame.solid(id: FrameID(7), width: 64, height: 48, green: 90)
    let urlRequest = try backend.urlRequest(for: Self.request(frames: [frame]))
    let body = try #require(urlRequest.httpBody)
    let sent = try #require(String(decoding: body, as: UTF8.self).firstMatch(of: /data:image\/jpeg;base64,([A-Za-z0-9+\/=]+)/))
    let recorded = try #require(backend.encodedImage(for: frame))
    #expect(Data(base64Encoded: String(sent.1)) == recorded)
  }

  @Test func theSameRequestEncodesToIdenticalBytes() throws {
    let configuration = Self.configuration()
    let first = try ChatCompletionsBody(request: Self.request(), configuration: configuration) { _ in nil }.encoded()
    let second = try ChatCompletionsBody(request: Self.request(), configuration: configuration) { _ in nil }.encoded()
    #expect(first == second)
  }
}

@Suite struct FrameEncodingCacheTests {
  @Test func eachFrameIsEncodedOnceAndAsValidJPEG() throws {
    let cache = FrameEncodingCache()
    let frame = Frame.solid(id: FrameID(1), width: 64, height: 48, red: 200)
    let first = try #require(cache.dataURL(for: frame, quality: 0.7))
    let second = try #require(cache.dataURL(for: frame, quality: 0.1))
    #expect(first == second)
    #expect(first.hasPrefix("data:image/jpeg;base64,"))
    let bytes = try #require(Data(base64Encoded: String(first.dropFirst("data:image/jpeg;base64,".count))))
    #expect(Array(bytes.prefix(2)) == [0xFF, 0xD8])
  }

  @Test func theOldestEntriesAreEvictedWhenFull() throws {
    let cache = FrameEncodingCache(capacity: 2)
    let frames = (1...3).map { Frame.solid(id: FrameID($0), width: 16, height: 16, red: UInt8($0 * 40)) }
    let first = try #require(cache.dataURL(for: frames[0], quality: 0.9))
    for frame in frames.dropFirst() { _ = cache.dataURL(for: frame, quality: 0.9) }
    let again = try #require(cache.dataURL(for: frames[0], quality: 0.5))
    #expect(again != first)
  }

  @Test func aMalformedFrameIsNotEncoded() {
    let frame = Frame(id: FrameID(1), capturedAt: Date(), width: 10, height: 10, bgra: Data())
    #expect(FrameEncodingCache().dataURL(for: frame, quality: 0.7) == nil)
  }
}
