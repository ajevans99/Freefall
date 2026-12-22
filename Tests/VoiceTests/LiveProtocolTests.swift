import Clocks
import CustomDump
import Engine
import Foundation
import Synchronization
import Testing

@testable import Voice

struct LiveEventsTests {
  static func json(_ event: LiveClientEvent, id: String? = "e1") throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: event.encoded(eventID: id)) as? [String: Any])
  }

  @Test func theWebSocketStartAsksForClientDelegationAndPCMAudio() throws {
    var configuration = LiveSessionConfiguration(
      instructions: "Be brief.", speechEagerness: .low, acknowledgementDelayMilliseconds: 2000)
    configuration.audioFormat = .init()
    let json = try Self.json(.sessionStart(configuration))
    #expect(json["type"] as? String == "session.start")
    #expect(json["event_id"] as? String == "e1")
    let session = try #require(json["session"] as? [String: Any])
    #expect(session["model"] as? String == "gpt-live-1.2")
    #expect(session["instructions"] as? String == "Be brief.")
    #expect(session["speech_eagerness"] as? String == "low")
    #expect(session["store"] as? Bool == false)
    let delegation = try #require(session["delegation"] as? [String: Any])
    #expect(delegation["type"] as? String == "client")
    #expect(delegation["acknowledgement_delay_ms"] as? Int == 800)
    let audio = try #require(session["audio"] as? [String: Any])
    #expect((audio["format"] as? [String: Any])?["rate"] as? Int == 24_000)
    #expect((audio["output"] as? [String: Any])?["voice"] as? String == "marin")
  }

  @Test func appendsAlwaysCarryADelegationIDEvenWhenItIsNull() throws {
    let general = try Self.json(.thinkingAppend("context", delegationID: nil))
    #expect(general["type"] as? String == "session.thinking.append")
    #expect(general.keys.contains("delegation_id"))
    #expect(general["delegation_id"] is NSNull)

    let reply = try Self.json(.commentaryAppend("Done.", delegationID: "del_1"))
    #expect(reply["delegation_id"] as? String == "del_1")
    #expect(reply["content"] as? String == "Done.")
  }

  @Test func audioIsBase64() throws {
    let json = try Self.json(.inputAudioAppend(Data([0, 1, 2, 3])), id: nil)
    #expect(json["audio"] as? String == "AAECAw==")
    #expect(json["event_id"] == nil)
  }

  @Test func serverEventsDecode() throws {
    func decode(_ text: String) throws -> LiveServerEvent { try LiveServerEvent.decode(Data(text.utf8)) }

    expectNoDifference(
      try decode(#"{"type":"session.started","event_id":"x","session":{"id":"live_1","expires_at":10}}"#),
      .started(sessionID: "live_1", expiresAt: Date(timeIntervalSince1970: 10)))
    expectNoDifference(
      try decode(#"{"type":"session.input_transcript.delta","event_id":"x","delta":"Open","start_ms":5,"end_ms":9}"#),
      .inputTranscript(.init(text: "Open", startMilliseconds: 5, endMilliseconds: 9)))
    expectNoDifference(
      try decode(
        #"{"type":"session.delegation.created","event_id":"x","offset_ms":3600,"delegation":{"id":"del_1","type":"delegation","target":"client"}}"#
      ),
      .delegationCreated(id: "del_1", offsetMilliseconds: 3600))
    expectNoDifference(
      try decode(#"{"type":"session.commentary.appended","event_id":"x","client_event_id":"c9","start_ms":1,"end_ms":1}"#),
      .appended(.commentary, clientEventID: "c9"))
    expectNoDifference(
      try decode(#"{"type":"session.usage.updated","event_id":"x","usage":{"seconds":32},"context_window":{"usage_ratio":0.5}}"#),
      .usage(seconds: 32, contextUsage: 0.5))
    expectNoDifference(
      try decode(#"{"type":"session.closed","event_id":"x","reason":"expired","usage":{"seconds":45}}"#),
      .closed(reason: .expired, usageSeconds: 45))
    expectNoDifference(
      try decode(
        #"{"type":"error","event_id":"x","error":{"type":"invalid_request_error","code":"unknown_parameter","message":"Bad.","param":"session.voice","client_event_id":"e2"}}"#
      ),
      .error(
        LiveErrorInfo(
          type: "invalid_request_error", code: "unknown_parameter", message: "Bad.", param: "session.voice",
          clientEventID: "e2")))
    expectNoDifference(
      try decode(#"{"type":"session.output_audio.delta","delta":"AAECAw=="}"#), .outputAudio(Data([0, 1, 2, 3])))
    expectNoDifference(try decode(#"{"type":"decision.event","event_id":"x"}"#), .other(type: "decision.event"))
  }
}

struct WebSocketTransportTests {
  @Test(.timeLimit(.minutes(1)))
  func aSessionStartsTalksAndClosesWithItsFinalUsage() async throws {
    let server = try await LoopbackLiveServer.start(
      afterStart: [#"{"type":"session.input_transcript.delta","event_id":"t1","delta":"Hi","start_ms":0,"end_ms":300}"#])
    defer { server.stop() }

    let session = LiveSession(
      transport: WebSocketLiveTransport(url: server.url, apiKey: "sk-test"),
      configuration: LiveSessionConfiguration(instructions: "Test."))
    var events = session.events.makeAsyncIterator()

    let id = try await session.start()
    #expect(id == "live_test")
    #expect(server.authorization == ["Bearer sk-test"])
    #expect(server.receivedTypes == ["session.start"])
    let start = try #require(server.received.first?["session"] as? [String: Any])
    #expect((start["audio"] as? [String: Any])?["format"] != nil)

    #expect(await events.next() == .started(sessionID: "live_test", expiresAt: Date(timeIntervalSince1970: 1_788_555_600)))
    #expect(await events.next() == .inputTranscript(.init(text: "Hi", startMilliseconds: 0, endMilliseconds: 300)))

    let eventID = try await session.send(.commentaryAppend("Done.", delegationID: "del_1"))
    #expect(await events.next() == .appended(.commentary, clientEventID: eventID))

    let summary = await session.close()
    #expect(summary == LiveSessionSummary(sessionID: "live_test", reason: .closeRequested, usageSeconds: 3, confirmed: true))
    #expect(server.receivedTypes == ["session.start", "session.commentary.append", "session.close"])
  }

  @Test(.timeLimit(.minutes(1)))
  func aRefusedHandshakeExplainsTheStatus() async throws {
    let server = try await RefusingHTTPServer.start(status: "401 Unauthorized")
    defer { server.stop() }
    let session = LiveSession(
      transport: WebSocketLiveTransport(url: server.url, apiKey: "sk-bad"),
      configuration: LiveSessionConfiguration(instructions: "Test."))
    await #expect(throws: LiveConnectionError.http(status: 401, message: nil)) {
      try await session.start()
    }
  }

  @Test func theKeyNeverTravelsUnencryptedToAnotherMachine() async {
    let transport = WebSocketLiveTransport(url: URL(string: "ws://example.com/v1/live/sessions")!, apiKey: "sk-test")
    await #expect(throws: LiveConnectionError.insecureURL("ws://example.com/v1/live/sessions")) {
      _ = try await transport.connect(LiveSessionConfiguration(instructions: ""))
    }
    let keyless = WebSocketLiveTransport(apiKey: "  ")
    await #expect(throws: LiveConnectionError.missingAPIKey) {
      _ = try await keyless.connect(LiveSessionConfiguration(instructions: ""))
    }
  }
}

/// A transport driven by the test: events are pushed in, commands are recorded.
final class FakeLiveTransport: LiveTransport, Sendable {
  private struct State {
    var sent: [LiveClientEvent] = []
    var continuation: AsyncThrowingStream<LiveServerEvent, any Error>.Continuation?
    var muted: [Bool] = []
    var frames: [FrameID] = []
    var disconnected = false
    var startReply: [LiveServerEvent] = [.started(sessionID: "live_fake", expiresAt: nil)]
    var closeReply: [LiveServerEvent] = [.closed(reason: .closeRequested, usageSeconds: 7)]
  }

  private let state = Mutex(State())
  let sharesScreen: Bool

  init(startReply: [LiveServerEvent]? = nil, closeReply: [LiveServerEvent]? = nil, sharesScreen: Bool = false) {
    self.sharesScreen = sharesScreen
    state.withLock {
      if let startReply { $0.startReply = startReply }
      if let closeReply { $0.closeReply = closeReply }
    }
  }

  var sent: [LiveClientEvent] { state.withLock { $0.sent } }
  var muted: [Bool] { state.withLock { $0.muted } }
  var frames: [FrameID] { state.withLock { $0.frames } }
  var disconnected: Bool { state.withLock { $0.disconnected } }

  /// What was sent, without the bookkeeping, for compact assertions.
  var appends: [String] {
    sent.compactMap {
      switch $0 {
      case .commentaryAppend(let text, let id): return "commentary[\(id ?? "-")]: \(text)"
      case .thinkingAppend(let text, let id): return "thinking[\(id ?? "-")]: \(text)"
      case .instructionsAppend(let text, let id): return "instructions[\(id ?? "-")]: \(text)"
      default: return nil
      }
    }
  }

  func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<LiveServerEvent, any Error> {
    let (stream, continuation) = AsyncThrowingStream<LiveServerEvent, any Error>.makeStream()
    let reply = state.withLock {
      $0.continuation = continuation
      return $0.startReply
    }
    for event in reply { continuation.yield(event) }
    return stream
  }

  func send(_ event: LiveClientEvent, eventID: String?) async throws {
    let reply = state.withLock {
      $0.sent.append(event)
      return event == .close ? $0.closeReply : []
    }
    for event in reply { push(event) }
  }

  func disconnect() async {
    state.withLock {
      $0.disconnected = true
      $0.continuation?.finish()
    }
  }

  func setMicrophoneMuted(_ muted: Bool) async { state.withLock { $0.muted.append(muted) } }
  func shareFrame(_ frame: Frame) async { state.withLock { $0.frames.append(frame.id) } }
  var canShareScreen: Bool { get async { sharesScreen } }

  func push(_ event: LiveServerEvent) {
    _ = state.withLock { $0.continuation?.yield(event) }
  }

  func drop(_ error: (any Error)? = nil) {
    state.withLock {
      if let error { $0.continuation?.finish(throwing: error) } else { $0.continuation?.finish() }
    }
  }
}

struct LiveSessionTests {
  @Test func noSessionStartedTimesOut() async throws {
    let clock = TestClock()
    let session = LiveSession(
      transport: FakeLiveTransport(startReply: []), configuration: .init(instructions: ""), clock: clock)
    let start = Task { try await session.start(timeout: .seconds(5)) }
    await clock.advance(by: .seconds(5))
    await #expect(throws: LiveConnectionError.timedOut("waiting for session.started")) { try await start.value }
  }

  @Test func anErrorBeforeTheStartIsTheReasonItFailed() async throws {
    let info = LiveErrorInfo(type: "invalid_request_error", message: "Unknown model.")
    let session = LiveSession(
      transport: FakeLiveTransport(startReply: [.error(info)]), configuration: .init(instructions: ""))
    await #expect(throws: LiveConnectionError.server(info)) { try await session.start() }
  }

  @Test func aDroppedConnectionEndsTheEventsWithConnectionLost() async throws {
    let transport = FakeLiveTransport()
    let session = LiveSession(transport: transport, configuration: .init(instructions: ""))
    try await session.start()
    transport.push(.usage(seconds: 12, contextUsage: nil))
    transport.drop(LiveConnectionError.transport("gone"))

    var events: [LiveServerEvent] = []
    for await event in session.events { events.append(event) }
    expectNoDifference(
      events,
      [
        .started(sessionID: "live_fake", expiresAt: nil),
        .usage(seconds: 12, contextUsage: nil),
        .error(LiveErrorInfo(type: "transport", message: "The connection to GPT-Live failed: gone")),
        .closed(reason: .connectionLost, usageSeconds: 12),
      ])
    let summary = await session.summary
    #expect(summary == LiveSessionSummary(sessionID: "live_fake", reason: .connectionLost, usageSeconds: 12, confirmed: false))
  }

  @Test func closingWithoutAnAnswerGivesUpAfterTheTimeout() async throws {
    let clock = TestClock()
    let transport = FakeLiveTransport(closeReply: [])
    let session = LiveSession(transport: transport, configuration: .init(instructions: ""), clock: clock)
    try await session.start()
    transport.push(.usage(seconds: 4, contextUsage: nil))
    let close = Task { await session.close(timeout: .seconds(15)) }
    await clock.advance(by: .seconds(15))
    let summary = await close.value
    #expect(summary.confirmed == false)
    #expect(summary.usageSeconds == 4)
    #expect(transport.disconnected)
  }
}

struct LiveWebRTCSignalingTests {
  @Test func theOfferAndSessionArePostedWithoutAnAudioFormat() throws {
    var configuration = LiveSessionConfiguration(instructions: "Hi.")
    configuration.audioFormat = .init()
    let request = try LiveWebRTCSignaling(apiKey: "sk-test").request(configuration: configuration, offer: "v=0\r\n")
    #expect(request.url?.absoluteString == "https://api.openai.com/v1/live/sessions")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    let transport = try #require(body["transport"] as? [String: Any])
    #expect(transport["type"] as? String == "webrtc")
    #expect(transport["sdp"] as? String == "v=0\r\n")
    let session = try #require(body["session"] as? [String: Any])
    #expect((session["audio"] as? [String: Any])?["format"] == nil)
    #expect((session["delegation"] as? [String: Any])?["type"] as? String == "client")
  }

  @Test func theAnswerIsReadFromA201() async throws {
    let signaling = StubHTTP.signaling(
      status: 201, body: #"{"session":{"id":"live_9"},"transport":{"type":"webrtc","sdp":"v=0 answer"}}"#)
    let answer = try await signaling.createSession(configuration: .init(instructions: ""), offer: "v=0")
    #expect(answer == .init(sessionID: "live_9", sdp: "v=0 answer"))
  }

  @Test func aRefusalCarriesOpenAIsMessage() async throws {
    let signaling = StubHTTP.signaling(status: 403, body: #"{"error":{"message":"No access to gpt-live-1.2."}}"#)
    await #expect(throws: LiveConnectionError.http(status: 403, message: "No access to gpt-live-1.2.")) {
      try await signaling.createSession(configuration: .init(instructions: ""), offer: "v=0")
    }
  }
}

/// Answers every request with one canned response.
final class StubHTTP: URLProtocol, @unchecked Sendable {
  private static let responses = Mutex<[String: (Int, Data)]>([:])

  static func signaling(status: Int, body: String) -> LiveWebRTCSignaling {
    let host = "stub-\(UUID().uuidString.lowercased()).example"
    responses.withLock { $0[host] = (status, Data(body.utf8)) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubHTTP.self]
    return LiveWebRTCSignaling(
      url: URL(string: "https://\(host)/v1/live/sessions")!, apiKey: "sk-test",
      session: URLSession(configuration: configuration))
  }

  override class func canInit(with request: URLRequest) -> Bool {
    responses.withLock { $0[request.url?.host() ?? ""] != nil }
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let (status, body) = Self.responses.withLock({ $0[url.host() ?? ""] }) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
