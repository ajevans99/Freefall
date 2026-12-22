import CoreVideo
import Engine
import Foundation
@preconcurrency import LiveKitWebRTC
import Voice

/// GPT-Live over WebRTC, as the app uses it: microphone audio and spoken replies on media tracks,
/// optional screen video, and JSON events on the `oai-events` data channel.
///
/// WebRTC's audio engine captures the microphone and plays replies, with the system's echo
/// cancellation on, so GPT-Live doesn't hear itself through the speakers. The session starts with the
/// HTTP offer (see `LiveWebRTCSignaling`); `session.started` then arrives on the data channel.
public final class WebRTCLiveTransport: LiveTransport, @unchecked Sendable {
  public struct Options: Hashable, Sendable {
    /// Capture the microphone and play replies. Off only in tests, which must not touch audio devices;
    /// the offer then still receives audio, which GPT-Live requires.
    public var usesAudio: Bool
    /// Negotiate a send-only H.264 video track for the screen. It has to be in the first offer.
    public var sharesScreen: Bool
    /// Most screen frames sent per second. GPT-Live samples video anyway.
    public var maxFramesPerSecond: Double
    /// Longest wait for ICE candidates before the offer goes out with those gathered so far.
    public var gatheringTimeout: Duration

    public init(
      usesAudio: Bool = true,
      sharesScreen: Bool = false,
      maxFramesPerSecond: Double = 2,
      gatheringTimeout: Duration = .seconds(3)
    ) {
      self.usesAudio = usesAudio
      self.sharesScreen = sharesScreen
      self.maxFramesPerSecond = maxFramesPerSecond
      self.gatheringTimeout = gatheringTimeout
    }
  }

  private struct Video {
    var source: LKRTCVideoSource
    var capturer: LKRTCVideoCapturer
    var transceiver: LKRTCRtpTransceiver
  }

  private static let sslReady = LKRTCInitializeSSL()

  private let signaling: LiveWebRTCSignaling
  private let options: Options

  // Everything below is guarded by `lock`. WebRTC calls back on its own threads.
  private let lock = NSLock()
  private var factory: LKRTCPeerConnectionFactory?
  private var peer: LKRTCPeerConnection?
  private var channel: LKRTCDataChannel?
  private var microphone: LKRTCAudioTrack?
  private var video: Video?
  private var observer: Observer?
  private var lastFrameAt: ContinuousClock.Instant?

  public init(signaling: LiveWebRTCSignaling, options: Options = Options()) {
    self.signaling = signaling
    self.options = options
  }

  /// The SDP offer that went to OpenAI, for diagnostics and tests.
  public var localDescription: String? {
    lock.withLock { peer?.localDescription?.sdp }
  }

  public func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<
    LiveServerEvent, any Error
  > {
    let (stream, continuation) = AsyncThrowingStream<LiveServerEvent, any Error>.makeStream()
    let peer = try setUp(continuation)
    do {
      let offer = try await Self.offer(from: peer, gatheringTimeout: options.gatheringTimeout)
      let answer = try await signaling.createSession(configuration: configuration, offer: offer)
      try await Self.accept(answer: answer.sdp, on: peer)
    } catch {
      await disconnect()
      throw error
    }
    return stream
  }

  public func send(_ event: LiveClientEvent, eventID: String?) async throws {
    guard let channel = lock.withLock({ channel }), channel.readyState == .open else {
      throw LiveConnectionError.transport("The event channel to GPT-Live isn't open.")
    }
    let data = try event.encoded(eventID: eventID)
    guard channel.sendData(LKRTCDataBuffer(data: data, isBinary: false)) else {
      throw LiveConnectionError.transport("Couldn't send an event to GPT-Live.")
    }
  }

  public func disconnect() async {
    let (peer, channel, observer) = lock.withLock {
      defer {
        self.peer = nil
        self.channel = nil
        self.microphone = nil
        self.video = nil
        self.observer = nil
        self.factory = nil
      }
      return (self.peer, self.channel, self.observer)
    }
    // Outside the lock: closing calls the delegates synchronously.
    channel?.close()
    peer?.close()
    observer?.continuation.finish()
  }

  public func setMicrophoneMuted(_ muted: Bool) async {
    let (track, factory) = lock.withLock { (self.microphone, self.factory) }
    track?.isEnabled = !muted
    // Also mutes at the audio engine, so no audio leaves the input at all while muted.
    _ = factory?.audioDeviceModule.setMicrophoneMuted(muted)
  }

  public func shareFrame(_ frame: Frame) async {
    guard case .screen = frame.kind, frame.isValid else { return }
    let now = ContinuousClock.now
    let interval = Duration.seconds(1 / max(options.maxFramesPerSecond, 0.1))
    let video: Video? = lock.withLock {
      guard let video = self.video else { return nil }
      if let last = lastFrameAt, now - last < interval { return nil }
      lastFrameAt = now
      return video
    }
    guard let video, let buffer = Self.pixelBuffer(from: frame) else { return }
    let videoFrame = LKRTCVideoFrame(
      buffer: LKRTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0,
      timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
    video.source.capturer(video.capturer, didCapture: videoFrame)
  }

  /// True once OpenAI accepted the video track in its answer.
  public var canShareScreen: Bool {
    get async {
      guard let transceiver = lock.withLock({ video?.transceiver }) else { return false }
      var direction = LKRTCRtpTransceiverDirection.inactive
      return transceiver.currentDirection(&direction) && direction == .sendOnly
    }
  }

  // MARK: - Setting up

  private func setUp(
    _ continuation: AsyncThrowingStream<LiveServerEvent, any Error>.Continuation
  ) throws -> LKRTCPeerConnection {
    _ = Self.sslReady
    let factory = LKRTCPeerConnectionFactory(
      audioDeviceModuleType: .audioEngine, bypassVoiceProcessing: false,
      encoderFactory: LKRTCDefaultVideoEncoderFactory(), decoderFactory: LKRTCDefaultVideoDecoderFactory(),
      audioProcessingModule: nil)
    if !options.usesAudio {
      _ = factory.audioDeviceModule.setEngineAvailability(
        LKRTCAudioEngineAvailability(isInputAvailable: false, isOutputAvailable: false))
    }

    let configuration = LKRTCConfiguration()
    configuration.sdpSemantics = .unifiedPlan
    let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    let observer = Observer(continuation: continuation)
    guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: observer)
    else {
      throw LiveConnectionError.transport("WebRTC couldn't create a connection.")
    }

    var microphone: LKRTCAudioTrack?
    if options.usesAudio {
      let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "freefall-microphone")
      peer.add(track, streamIds: ["freefall"])
      microphone = track
    } else {
      // GPT-Live refuses an offer without audio. Receive its replies; with no audio devices they
      // aren't played, and the transcripts still arrive on the event channel.
      let initial = LKRTCRtpTransceiverInit()
      initial.direction = .recvOnly
      _ = peer.addTransceiver(of: .audio, init: initial)
    }

    var video: Video?
    if options.sharesScreen {
      let source = factory.videoSource()
      let track = factory.videoTrack(with: source, trackId: "freefall-screen")
      let initial = LKRTCRtpTransceiverInit()
      initial.direction = .sendOnly
      initial.streamIds = ["freefall"]
      if let transceiver = peer.addTransceiver(with: track, init: initial) {
        // GPT-Live takes H.264 video only.
        let h264 = factory.rtpSenderCapabilities(forKind: kLKRTCMediaStreamTrackKindVideo).codecs
          .filter { $0.name.caseInsensitiveCompare("H264") == .orderedSame }
        try? transceiver.setCodecPreferences(h264, error: ())
        video = Video(source: source, capturer: LKRTCVideoCapturer(delegate: source), transceiver: transceiver)
      }
    }

    // The event channel has to exist before the offer is made.
    guard let channel = peer.dataChannel(forLabel: "oai-events", configuration: LKRTCDataChannelConfiguration())
    else {
      peer.close()
      throw LiveConnectionError.transport("WebRTC couldn't open the event channel.")
    }
    channel.delegate = observer

    lock.withLock {
      self.factory = factory
      self.peer = peer
      self.channel = channel
      self.microphone = microphone
      self.video = video
      self.observer = observer
      self.lastFrameAt = nil
    }
    return peer
  }

  private static func offer(from peer: LKRTCPeerConnection, gatheringTimeout: Duration) async throws -> String {
    let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      peer.offer(for: constraints) { description, error in
        guard let description else {
          continuation.resume(
            throwing: LiveConnectionError.transport(error?.localizedDescription ?? "WebRTC made no offer."))
          return
        }
        peer.setLocalDescription(description) { error in
          if let error {
            continuation.resume(throwing: LiveConnectionError.transport(error.localizedDescription))
          } else {
            continuation.resume()
          }
        }
      }
    }

    // Wait for this Mac's network candidates so OpenAI can reach it.
    let clock = ContinuousClock()
    let deadline = clock.now + gatheringTimeout
    while peer.iceGatheringState != .complete, clock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    guard let sdp = peer.localDescription?.sdp else {
      throw LiveConnectionError.transport("WebRTC has no offer to send.")
    }
    return sdp
  }

  private static func accept(answer: String, on peer: LKRTCPeerConnection) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      peer.setRemoteDescription(LKRTCSessionDescription(type: .answer, sdp: answer)) { error in
        if let error {
          continuation.resume(
            throwing: LiveConnectionError.transport("GPT-Live's answer was rejected: \(error.localizedDescription)"))
        } else {
          continuation.resume()
        }
      }
    }
  }

  /// BGRA pixels in a buffer the hardware encoder can take. H.264 wants even dimensions.
  static func pixelBuffer(from frame: Frame) -> CVPixelBuffer? {
    let width = frame.width & ~1
    let height = frame.height & ~1
    guard width > 0, height > 0 else { return nil }
    var buffer: CVPixelBuffer?
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    guard
      CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        == kCVReturnSuccess, let buffer
    else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let destinationStride = CVPixelBufferGetBytesPerRow(buffer)
    frame.bgra.withUnsafeBytes { source in
      guard let sourceBase = source.baseAddress else { return }
      for row in 0..<height {
        memcpy(base + row * destinationStride, sourceBase + row * frame.bytesPerRow, width * 4)
      }
    }
    return buffer
  }
}

/// Turns WebRTC's delegate callbacks into server events.
private final class Observer: NSObject, LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate, @unchecked Sendable {
  let continuation: AsyncThrowingStream<LiveServerEvent, any Error>.Continuation

  init(continuation: AsyncThrowingStream<LiveServerEvent, any Error>.Continuation) {
    self.continuation = continuation
  }

  // MARK: Data channel

  func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
    if dataChannel.readyState == .closed { continuation.finish() }
  }

  func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
    guard !buffer.isBinary else { return }
    // A known event missing a field is skipped rather than ending the conversation.
    if let event = try? LiveServerEvent.decode(buffer.data) { continuation.yield(event) }
  }

  // MARK: Peer connection

  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCPeerConnectionState) {
    switch newState {
    case .failed:
      continuation.finish(throwing: LiveConnectionError.transport("The network connection to GPT-Live failed."))
    case .closed:
      continuation.finish()
    default:
      break
    }
  }

  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
  func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {}
}
