import Foundation
import Testing

@testable import Voice

/// Talks to OpenAI's real GPT-Live. Billable (about $0.05 a minute), so it is skipped unless
/// `FREEFALL_LIVE_VOICE=1` and `FREEFALL_LIVE_API_KEY` are set. Read the key from the Keychain so
/// it never appears in shell history or logs:
///
///     FREEFALL_LIVE_VOICE=1 FREEFALL_LIVE_API_KEY="$(security find-generic-password -s <item> -w)" \
///       swift test --filter LiveVoiceTests
@Suite(
  .serialized,
  .timeLimit(.minutes(2)),
  .enabled(
    if: ProcessInfo.processInfo.environment["FREEFALL_LIVE_VOICE"] == "1"
      && ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] != nil,
    "Set FREEFALL_LIVE_VOICE=1 and FREEFALL_LIVE_API_KEY to talk to GPT-Live")
)
struct LiveVoiceTests {
  static var apiKey: String { ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] ?? "" }

  @Test func aSessionStartsAndClosesWithItsFinalUsage() async throws {
    let session = LiveSession(
      transport: WebSocketLiveTransport(apiKey: Self.apiKey),
      configuration: LiveSessionConfiguration(instructions: "Say nothing."))
    let started = Date()
    try await session.start()
    let ready = Date().timeIntervalSince(started)
    let closing = Date()
    let summary = await session.close()
    print(
      "live voice: session.started after \(String(format: "%.2f", ready)) s; "
        + "closed (\(summary.reason?.rawValue ?? "no reason")) after \(String(format: "%.2f", Date().timeIntervalSince(closing))) s; "
        + "usage \(summary.usageSeconds.map(String.init) ?? "unknown") s; confirmed \(summary.confirmed)")
    #expect(summary.confirmed)
  }
}
