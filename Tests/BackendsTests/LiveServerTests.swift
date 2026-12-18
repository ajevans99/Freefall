import Engine
import Foundation
import Testing

@testable import Backends

/// Talks to a real server. Skipped unless `FREEFALL_LIVE_BASE_URL` and `FREEFALL_LIVE_MODEL` are set:
///
///     FREEFALL_LIVE_BASE_URL=http://localhost:11434/v1 FREEFALL_LIVE_MODEL=qwen2.5vl:7b \
///       swift test --filter LiveServerTests
///
/// `FREEFALL_LIVE_API_KEY` is optional. A synthetic test image is the only screenshot sent.
@Suite(
  .timeLimit(.minutes(5)),
  .enabled(
    if: ProcessInfo.processInfo.environment["FREEFALL_LIVE_BASE_URL"] != nil
      && ProcessInfo.processInfo.environment["FREEFALL_LIVE_MODEL"] != nil,
    "Set FREEFALL_LIVE_BASE_URL and FREEFALL_LIVE_MODEL to run against a real server")
)
struct LiveServerTests {
  static var backend: OpenAICompatibleBackend {
    let environment = ProcessInfo.processInfo.environment
    var configuration = OpenAICompatibleConfiguration(
      name: "Live",
      baseURL: URL(string: environment["FREEFALL_LIVE_BASE_URL"]!)!,
      model: environment["FREEFALL_LIVE_MODEL"]!,
      apiKey: environment["FREEFALL_LIVE_API_KEY"])
    if let effort = environment["FREEFALL_LIVE_REASONING_EFFORT"] {
      configuration.reasoningEffort = effort
    }
    return OpenAICompatibleBackend(configuration: configuration)
  }

  @Test func theConnectionCheckGetsAnAnswerAboutTheTestImage() async throws {
    let report = try await Self.backend.checkConnection()
    print("live check: reply=“\(report.reply)” first=\(report.timeToFirstText ?? -1) total=\(report.total)")
    #expect(report.total > 0)
  }

  @Test func aCommandReplyStreamsAndEndsCleanly() async throws {
    let request = ModelRequest(
      sessionID: UUID(), turn: TurnID(1),
      messages: [
        ModelMessage(role: .system, text: SystemPrompt.text(pictureSize: .init(width: 1280, height: 720))),
        ModelMessage(
          role: .user,
          parts: [
            .text("User: move the pointer to the middle of the screen, then say done."),
            .text("[freefall] Current screen:"),
            .frame(.solid(id: FrameID(1), width: 1280, height: 720, blue: 40, green: 40, red: 40)),
          ]),
      ],
      options: ModelOptions(maxOutputTokens: 1024))

    let start = Date()
    var text = ""
    var firstAt: TimeInterval?
    var usage: ModelUsage?
    for try await chunk in Self.backend.respond(to: request) {
      switch chunk {
      case .text(let piece):
        if firstAt == nil { firstAt = Date().timeIntervalSince(start) }
        text += piece
      case .usage(let value):
        usage = value
      }
    }
    print("live reply after \(Date().timeIntervalSince(start)) s (first text at \(firstAt ?? -1) s), usage=\(String(describing: usage)):\n\(text)")
    #expect(firstAt != nil)
  }
}
