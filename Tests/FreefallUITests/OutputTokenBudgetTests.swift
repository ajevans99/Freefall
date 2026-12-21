import Backends
import Foundation
import Testing

@testable import FreefallUI

struct OutputTokenBudgetTests {
  static func provider(_ url: String, effort: String?) -> OpenAICompatibleConfiguration {
    OpenAICompatibleConfiguration(
      name: "Test", baseURL: URL(string: url)!, model: "m", reasoningEffort: effort)
  }

  @Test func aHostedModelOnItsDefaultEffortHasRoomToReason() {
    #expect(outputTokenBudget(for: Self.provider("https://api.openai.com/v1", effort: nil)) == 4096)
    #expect(outputTokenBudget(for: Self.provider("https://api.openai.com/v1", effort: "low")) == 4096)
  }

  @Test func noReasoningOrALocalModelKeepsTheTightCap() {
    #expect(outputTokenBudget(for: Self.provider("https://api.openai.com/v1", effort: "none")) == 1024)
    #expect(outputTokenBudget(for: Self.provider("http://localhost:11434/v1", effort: nil)) == 1024)
    #expect(outputTokenBudget(for: Self.provider("http://localhost:11434/v1", effort: "high")) == 4096)
  }
}
