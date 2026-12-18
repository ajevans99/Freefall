import Foundation

public enum BackendKind: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
  case demo
  case openAICompatible

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .demo: return "Scripted demo"
    case .openAICompatible: return "OpenAI-compatible model"
    }
  }

  public var detail: String {
    switch self {
    case .demo:
      return "A built-in script that draws on the overlay and moves the pointer. No model, nothing leaves this Mac."
    case .openAICompatible:
      return "OpenAI, OpenRouter, LM Studio, Ollama or any server with the same API. Bring your own key."
    }
  }
}
