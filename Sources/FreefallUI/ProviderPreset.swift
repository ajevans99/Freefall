import Backends
import Foundation

public enum ProviderPreset: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
  case openAI
  case openRouter
  case lmStudio
  case ollama
  case custom

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .openAI: return "OpenAI"
    case .openRouter: return "OpenRouter"
    case .lmStudio: return "LM Studio"
    case .ollama: return "Ollama"
    case .custom: return "Custom"
    }
  }

  public var defaultBaseURL: String {
    switch self {
    case .openAI: return "https://api.openai.com/v1"
    case .openRouter: return "https://openrouter.ai/api/v1"
    case .lmStudio: return "http://localhost:1234/v1"
    case .ollama: return "http://localhost:11434/v1"
    case .custom: return ""
    }
  }

  public var defaultModel: String {
    switch self {
    case .openAI: return "gpt-6.1-terra"
    case .openRouter: return "openai/gpt-6.1-terra"
    case .lmStudio: return ""
    case .ollama: return "qwen2.5vl:7b"
    case .custom: return ""
    }
  }

  /// Earlier versions' `defaultModel`. Settings that still name one of these with the preset's own
  /// server were left on the default, so they follow it to the current one.
  public var formerDefaultModels: [String] {
    switch self {
    case .openAI: return ["gpt-4.1-mini", "gpt-6-luna"]
    case .openRouter: return ["openai/gpt-4.1-mini", "openai/gpt-6-luna"]
    case .lmStudio, .ollama, .custom: return []
    }
  }

  public var modelHint: String {
    switch self {
    case .openAI, .openRouter: return "A model that accepts images"
    case .lmStudio: return "The identifier of a vision model loaded in LM Studio"
    case .ollama: return "A vision model you have pulled"
    case .custom: return "The model name the server expects"
    }
  }

  public var tokenLimitField: OpenAICompatibleConfiguration.TokenLimitField {
    switch self {
    case .openAI: return .maxCompletionTokens
    case .openRouter, .lmStudio, .ollama, .custom: return .maxTokens
    }
  }

  public var requiresAPIKey: Bool {
    switch self {
    case .openAI, .openRouter: return true
    case .lmStudio, .ollama, .custom: return false
    }
  }

  public var sendsPromptCacheKey: Bool {
    self == .openAI
  }

  public var extraHeaders: [String: String] {
    switch self {
    case .openRouter:
      return ["HTTP-Referer": "https://github.com/ajevans99/Freefall", "X-Title": "Freefall"]
    case .openAI, .lmStudio, .ollama, .custom:
      return [:]
    }
  }

  public var detail: String {
    switch self {
    case .openAI:
      return "Screenshots are sent to OpenAI with your API key."
    case .openRouter:
      return "Screenshots are sent to OpenRouter, and from there to the model's provider."
    case .lmStudio:
      return "Runs on this Mac. Start LM Studio's local server and load a vision model."
    case .ollama:
      return "Runs on this Mac. Pull a vision model, for example `ollama pull qwen2.5vl:7b`."
    case .custom:
      return "Any server that implements the OpenAI Chat Completions API."
    }
  }
}

public enum ReasoningEffort: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
  case none
  case minimal
  case low
  case medium
  case high
  case xhigh

  public var id: String { rawValue }

  public var title: String {
    self == .xhigh ? "Extra high" : rawValue.capitalized
  }

  /// The efforts Settings offers. `gpt-6.1-terra` refuses `minimal`, so it is listed only while it
  /// is the saved choice.
  public static func offered(selected: ReasoningEffort?) -> [ReasoningEffort] {
    allCases.filter { $0 != .minimal || selected == .minimal }
  }
}
