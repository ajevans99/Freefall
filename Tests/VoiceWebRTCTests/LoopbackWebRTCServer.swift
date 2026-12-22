import Foundation
@preconcurrency import LiveKitWebRTC
import Synchronization
import Voice

/// Plays OpenAI's side of a WebRTC GPT-Live session on this Mac: it answers the offer posted to
/// `/v1/live/sessions` with a real WebRTC answer, then talks JSON over the `oai-events` channel.
/// Neither side has audio, so tests never touch the microphone or speakers.
final class LoopbackWebRTCServer: NSObject, LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate,
  @unchecked Sendable
{
  struct Received: Sendable {
    var requestBody: Data?
    var authorization: String?
    var offer: String?
    var events: [String] = []
  }

  static let sessionID = "live_loopback"

  private let factory: LKRTCPeerConnectionFactory
  private let state = Mutex(Received())
  private let lock = NSLock()
  private var peer: LKRTCPeerConnection?
  private var channel: LKRTCDataChannel?
  private let host = "rtc-\(UUID().uuidString.lowercased()).example"

  override init() {
    _ = LKRTCInitializeSSL()
    factory = LKRTCPeerConnectionFactory(
      audioDeviceModuleType: .audioEngine, bypassVoiceProcessing: true,
      encoderFactory: LKRTCDefaultVideoEncoderFactory(), decoderFactory: LKRTCDefaultVideoDecoderFactory(),
      audioProcessingModule: nil)
    _ = factory.audioDeviceModule.setEngineAvailability(
      LKRTCAudioEngineAvailability(isInputAvailable: false, isOutputAvailable: false))
    super.init()
    SignalingStub.register(host: host) { [weak self] request in
      guard let self else { return (500, Data()) }
      return await self.handle(request)
    }
  }

  var received: Received { state.withLock { $0 } }

  /// Signaling that posts the offer to this server.
  var signaling: LiveWebRTCSignaling {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SignalingStub.self]
    return LiveWebRTCSignaling(
      url: URL(string: "https://\(host)/v1/live/sessions")!, apiKey: "sk-test",
      session: URLSession(configuration: configuration))
  }

  /// Video frames this side decoded, from WebRTC's own receive statistics.
  func decodedVideoFrames() async -> Int {
    guard let peer = lock.withLock({ self.peer }) else { return 0 }
    return await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
      peer.statistics { report in
        let decoded = report.statistics.values
          .filter { $0.type == "inbound-rtp" && $0.values["kind"] as? String == "video" }
          .compactMap { ($0.values["framesDecoded"] as? NSNumber)?.intValue }
          .reduce(0, +)
        continuation.resume(returning: decoded)
      }
    }
  }

  func shutDown() {
    let (peer, channel) = lock.withLock { (self.peer, self.channel) }
    channel?.close()
    peer?.close()
    SignalingStub.unregister(host: host)
  }

  /// Sends one event to the client.
  func send(_ json: String) {
    let channel = lock.withLock { self.channel }
    _ = channel?.sendData(LKRTCDataBuffer(data: Data(json.utf8), isBinary: false))
  }

  // MARK: - Signaling

  private func handle(_ request: URLRequest) async -> (Int, Data) {
    struct Body: Decodable {
      struct Transport: Decodable { var sdp: String }
      var transport: Transport
    }
    let body = request.bodyData
    state.withLock {
      $0.requestBody = body
      $0.authorization = request.value(forHTTPHeaderField: "Authorization")
    }
    guard let body, let offer = try? JSONDecoder().decode(Body.self, from: body).transport.sdp else {
      return (400, Data(#"{"error":{"message":"no offer"}}"#.utf8))
    }
    state.withLock { $0.offer = offer }
    do {
      let answer = try await answer(offer)
      let reply: [String: Any] = [
        "session": ["id": Self.sessionID],
        "transport": ["type": "webrtc", "sdp": answer],
      ]
      return (201, try JSONSerialization.data(withJSONObject: reply))
    } catch {
      return (500, Data(#"{"error":{"message":"\#(error.localizedDescription)"}}"#.utf8))
    }
  }

  private func answer(_ offer: String) async throws -> String {
    let configuration = LKRTCConfiguration()
    configuration.sdpSemantics = .unifiedPlan
    let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
      throw URLError(.cannotConnectToHost)
    }
    lock.withLock { self.peer = peer }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      peer.setRemoteDescription(LKRTCSessionDescription(type: .offer, sdp: offer)) { error in
        if let error { return continuation.resume(throwing: error) }
        peer.answer(for: constraints) { description, error in
          guard let description else { return continuation.resume(throwing: error ?? URLError(.unknown)) }
          peer.setLocalDescription(description) { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          }
        }
      }
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while peer.iceGatheringState != .complete, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    guard let sdp = peer.localDescription?.sdp else { throw URLError(.unknown) }
    return sdp
  }

  // MARK: - Data channel

  func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
    lock.withLock { channel = dataChannel }
    dataChannel.delegate = self
    if dataChannel.readyState == .open { sendStarted() }
  }

  func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
    if dataChannel.readyState == .open { sendStarted() }
  }

  func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
    guard let object = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any],
      let type = object["type"] as? String
    else { return }
    state.withLock { $0.events.append(type) }
    if type == "session.close" {
      send(#"{"type":"session.closed","reason":"close_requested","usage":{"seconds":15}}"#)
    }
  }

  private func sendStarted() {
    send(#"{"type":"session.started","session":{"id":"\#(Self.sessionID)"}}"#)
  }

  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
}

/// Routes requests for a test host to an async handler.
final class SignalingStub: URLProtocol, @unchecked Sendable {
  typealias Handler = @Sendable (URLRequest) async -> (Int, Data)
  private static let handlers = Mutex<[String: Handler]>([:])

  static func register(host: String, handler: @escaping Handler) {
    handlers.withLock { $0[host] = handler }
  }

  static func unregister(host: String) {
    _ = handlers.withLock { $0.removeValue(forKey: host) }
  }

  /// Answers 401 the way OpenAI does for a bad key.
  static func refusing() -> LiveWebRTCSignaling {
    let host = "refuse-\(UUID().uuidString.lowercased()).example"
    register(host: host) { _ in
      (401, Data(#"{"error":{"message":"Incorrect API key provided."}}"#.utf8))
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SignalingStub.self]
    return LiveWebRTCSignaling(
      url: URL(string: "https://\(host)/v1/live/sessions")!, apiKey: "sk-test",
      session: URLSession(configuration: configuration))
  }

  override class func canInit(with request: URLRequest) -> Bool {
    handlers.withLock { $0[request.url?.host() ?? ""] != nil }
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let request = self.request
    guard let url = request.url, let handler = Self.handlers.withLock({ $0[url.host() ?? ""] }) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    Task {
      let (status, body) = await handler(request)
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

extension URLRequest {
  /// URLSession moves the body into a stream before a URLProtocol sees it.
  var bodyData: Data? {
    if let httpBody { return httpBody }
    guard let stream = httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { break }
      data.append(buffer, count: count)
    }
    return data
  }
}
