import Engine
import Foundation
import Testing

@testable import Backends

/// Talks to a real server. Skipped unless `FREEFALL_LIVE_BASE_URL` and `FREEFALL_LIVE_MODEL` are set:
///
///     FREEFALL_LIVE_BASE_URL=http://localhost:11434/v1 FREEFALL_LIVE_MODEL=qwen2.5vl:7b \
///       swift test --filter LiveServerTests
///
/// For OpenAI, read the key from the Keychain so it never appears in the shell history:
///
///     FREEFALL_LIVE_API_KEY="$(security find-generic-password -s <item> -w)" \
///       FREEFALL_LIVE_BASE_URL=https://api.openai.com/v1 FREEFALL_LIVE_MODEL=gpt-6.1-terra \
///       swift test --filter LiveServerTests
///
/// `FREEFALL_LIVE_API_KEY` is optional and `FREEFALL_LIVE_REASONING_EFFORT` sets the effort. A
/// synthetic test image is the only screenshot sent. The command test runs two turns of one
/// conversation and prints first-text time, full-reply time and cached prompt tokens for each.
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
    let sessionID = UUID()
    var messages = [
      ModelMessage(role: .system, text: SystemPrompt.text(pictureSize: .init(width: 1280, height: 720))),
      ModelMessage(
        role: .user,
        parts: [
          .text("User: move the pointer to the middle of the screen, then say done."),
          .text("[freefall] Current screen:"),
          .frame(.solid(id: FrameID(1), width: 1280, height: 720, blue: 40, green: 40, red: 40)),
        ]),
    ]

    let first = try await Self.measure(
      ModelRequest(
        sessionID: sessionID, turn: TurnID(1), messages: messages,
        options: ModelOptions(maxOutputTokens: 1024)))
    print("live turn 1: \(first)")
    #expect(first.firstText != nil)

    // The same prefix again, as the engine sends it on the next turn, so a provider with prefix
    // caching should serve most of the prompt from its cache.
    messages.append(ModelMessage(role: .assistant, text: first.text))
    messages.append(
      ModelMessage(
        role: .user,
        parts: [
          .text("User: now click there, then say done."),
          .text("[freefall] The screen has not changed since your last screenshot."),
        ]))
    let second = try await Self.measure(
      ModelRequest(
        sessionID: sessionID, turn: TurnID(2), messages: messages,
        options: ModelOptions(maxOutputTokens: 1024)))
    print("live turn 2: \(second)")
    #expect(second.firstText != nil)
  }

  struct Measurement: CustomStringConvertible {
    var text = ""
    var firstText: TimeInterval?
    var total: TimeInterval = 0
    var usage: ModelUsage?

    var description: String {
      let first = firstText.map { String(format: "%.2f s", $0) } ?? "none"
      let tokens =
        usage.map {
          "prompt=\($0.inputTokens ?? -1) cached=\($0.cachedInputTokens ?? -1) output=\($0.outputTokens ?? -1)"
        } ?? "no usage"
      return
        "first text \(first), full reply \(String(format: "%.2f s", total)), \(tokens), reply:\n\(text)"
    }
  }

  static func measure(_ request: ModelRequest) async throws -> Measurement {
    let start = Date()
    var result = Measurement()
    for try await chunk in backend.respond(to: request) {
      switch chunk {
      case .text(let piece):
        if result.firstText == nil { result.firstText = Date().timeIntervalSince(start) }
        result.text += piece
      case .usage(let value):
        result.usage = value
      }
    }
    result.total = Date().timeIntervalSince(start)
    return result
  }
}
