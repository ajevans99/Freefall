import CoreVideo
import CustomDump
import Engine
import Foundation
import Testing
import Voice

@testable import VoiceWebRTC

/// Real WebRTC between two peer connections on this Mac, with a stand-in for OpenAI's side. No audio
/// devices, microphone or network beyond loopback are used.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WebRTCLiveTransportTests {
  @Test func aSessionStartsAndClosesOverTheEventChannel() async throws {
    let server = LoopbackWebRTCServer()
    defer { server.shutDown() }
    let transport = WebRTCLiveTransport(signaling: server.signaling, options: .init(usesAudio: false))
    let session = LiveSession(
      transport: transport, configuration: LiveSessionConfiguration(instructions: "Be brief."))

    #expect(try await session.start(timeout: .seconds(10)) == LoopbackWebRTCServer.sessionID)
    let summary = await session.close(timeout: .seconds(5))
    expectNoDifference(
      summary,
      LiveSessionSummary(
        sessionID: LoopbackWebRTCServer.sessionID, reason: .closeRequested, usageSeconds: 15, confirmed: true))

    let received = server.received
    // The HTTP request starts the session, so `session.start` must never go over the channel.
    #expect(received.events == ["session.close"])
    #expect(received.authorization == "Bearer sk-test")
    let requestBody = try #require(received.requestBody)
    let body = try #require(try JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
    let sessionBody = try #require(body["session"] as? [String: Any])
    #expect(sessionBody["model"] as? String == "gpt-live-1.2")
    #expect((sessionBody["audio"] as? [String: Any])?["format"] == nil)
    #expect((body["transport"] as? [String: Any])?["type"] as? String == "webrtc")

    let offer = try #require(received.offer)
    #expect(offer.contains("m=application"))
    #expect(!offer.contains("m=video"))
    // GPT-Live refuses an offer without audio, even when this Mac sends none.
    #expect(offer.contains("m=audio"))
    #expect(offer.contains("a=recvonly"))
    #expect(await !transport.canShareScreen)
  }

  @Test func screenVideoIsSendOnlyH264AndFramesGetThrough() async throws {
    let server = LoopbackWebRTCServer()
    defer { server.shutDown() }
    let transport = WebRTCLiveTransport(
      signaling: server.signaling, options: .init(usesAudio: false, sharesScreen: true, maxFramesPerSecond: 30))
    let session = LiveSession(transport: transport, configuration: LiveSessionConfiguration(instructions: ""))
    _ = try await session.start(timeout: .seconds(10))

    let offer = try #require(server.received.offer)
    let video = try #require(offer.components(separatedBy: "m=video").last)
    #expect(video.contains("a=sendonly"))
    #expect(video.contains("H264/90000"))
    #expect(!video.contains("VP8/90000"))
    #expect(await transport.canShareScreen)

    // Solid frames compress to almost nothing, so this is quick; the receiver decodes them with VideoToolbox.
    var decoded = 0
    for index in 1...200 where decoded < 3 {
      await session.shareFrame(
        .solid(id: FrameID(index), width: 320, height: 180, blue: UInt8(index % 255), red: 200))
      try await Task.sleep(for: .milliseconds(40))
      if index.isMultiple(of: 10) { decoded = await server.decodedVideoFrames() }
    }
    #expect(decoded >= 3)
    _ = await session.close(timeout: .seconds(5))
  }

  @Test func aRefusedKeyFailsToConnectAndLeavesNothingOpen() async throws {
    let transport = WebRTCLiveTransport(signaling: SignalingStub.refusing(), options: .init(usesAudio: false))
    await #expect(throws: LiveConnectionError.http(status: 401, message: "Incorrect API key provided.")) {
      _ = try await transport.connect(LiveSessionConfiguration(instructions: ""))
    }
    #expect(transport.localDescription == nil)
  }

  @Test func screenFramesBecomeEvenSizedPixelBuffers() throws {
    var frame = Frame.solid(id: FrameID(1), width: 5, height: 3, blue: 10, green: 20, red: 30)
    frame.bgra[0] = 99
    let buffer = try #require(WebRTCLiveTransport.pixelBuffer(from: frame))
    #expect(CVPixelBufferGetWidth(buffer) == 4)
    #expect(CVPixelBufferGetHeight(buffer) == 2)
    #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    #expect([base[0], base[1], base[2]] == [99, 20, 30])
    #expect([base[stride], base[stride + 1], base[stride + 2]] == [10, 20, 30])
  }
}
