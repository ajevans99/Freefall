import Dependencies
import Foundation
import Voice

/// How the app reaches GPT-Live. The Freefall executable plugs in WebRTC, which owns the microphone and
/// speakers; this target stays free of it so its tests never load WebRTC.
public struct VoiceClient: Sendable {
  /// The connection one conversation runs on.
  public var makeTransport: @Sendable (_ apiKey: String, _ sharesScreen: Bool) -> any LiveTransport
  /// Starts a GPT-Live session and closes it straight away, to check the key can use GPT-Live.
  /// Returns the seconds until the session started.
  public var check: @Sendable (_ apiKey: String) async throws -> TimeInterval

  public init(
    makeTransport: @escaping @Sendable (_ apiKey: String, _ sharesScreen: Bool) -> any LiveTransport,
    check: @escaping @Sendable (_ apiKey: String) async throws -> TimeInterval
  ) {
    self.makeTransport = makeTransport
    self.check = check
  }
}

/// Stands in when the app was built without WebRTC.
struct UnavailableVoiceTransport: LiveTransport {
  func connect(_ configuration: LiveSessionConfiguration) async throws -> AsyncThrowingStream<
    LiveServerEvent, any Error
  > {
    throw LiveConnectionError.unsupported("Voice isn't available in this build of Freefall.")
  }

  func send(_ event: LiveClientEvent, eventID: String?) async throws {}
  func disconnect() async {}
}

struct UnimplementedVoiceClient: Error {}

extension VoiceClient: DependencyKey {
  public static var liveValue: VoiceClient {
    VoiceClient(
      makeTransport: { _, _ in UnavailableVoiceTransport() },
      check: { apiKey in
        // WebSocket needs no microphone. Starting and closing at once bills next to nothing.
        let session = LiveSession(
          transport: WebSocketLiveTransport(apiKey: apiKey),
          configuration: LiveSessionConfiguration(instructions: "This is a connection check. Say nothing."))
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await session.start()
        let elapsed = started.duration(to: clock.now)
        _ = await session.close(timeout: .seconds(5))
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      })
  }

  public static var testValue: VoiceClient {
    VoiceClient(
      makeTransport: { _, _ in UnavailableVoiceTransport() },
      check: { _ in throw UnimplementedVoiceClient() })
  }
}

extension DependencyValues {
  public var voiceClient: VoiceClient {
    get { self[VoiceClient.self] }
    set { self[VoiceClient.self] = newValue }
  }
}
