import Engine
import Foundation

/// Where and how to reach an OpenAI-compatible `/chat/completions` endpoint: OpenAI itself,
/// OpenRouter, LM Studio, Ollama, vLLM, llama.cpp's server and similar.
public struct OpenAICompatibleConfiguration: Hashable, Sendable {
  /// The request field that caps the reply length. Newer OpenAI models reject `max_tokens`; most
  /// other servers still expect it.
  public enum TokenLimitField: String, Hashable, Sendable, Codable, CaseIterable {
    case maxCompletionTokens = "max_completion_tokens"
    case maxTokens = "max_tokens"
  }

  /// OpenAI's `detail` hint for images. `low` is cheaper and faster; `high` reads small text better.
  public enum ImageDetail: String, Hashable, Sendable, Codable, CaseIterable {
    case auto
    case low
    case high
  }

  /// Shown in the UI and in latency logs, e.g. "OpenAI" or "LM Studio".
  public var name: String
  /// Everything before `/chat/completions`, e.g. `https://api.openai.com/v1`.
  public var baseURL: URL
  public var model: String
  /// Optional for servers on this Mac, required for hosted providers.
  public var apiKey: String?
  /// Sent with every request, e.g. OpenRouter's `HTTP-Referer` and `X-Title`.
  public var extraHeaders: [String: String]
  public var tokenLimitField: TokenLimitField
  /// `none`, `minimal`, `low`, `medium` or `high`. Leave `nil` for models that don't take it.
  public var reasoningEffort: String?
  public var imageDetail: ImageDetail?
  public var jpegQuality: Double
  /// Asks the server to report token usage in the last stream chunk.
  public var includeUsage: Bool
  /// Sends the conversation ID as `prompt_cache_key` so OpenAI routes follow-up turns to the same cache.
  public var sendsPromptCacheKey: Bool
  /// Longest the connection may stay silent before the request fails.
  public var timeout: TimeInterval

  public init(
    name: String,
    baseURL: URL,
    model: String,
    apiKey: String? = nil,
    extraHeaders: [String: String] = [:],
    tokenLimitField: TokenLimitField = .maxTokens,
    reasoningEffort: String? = nil,
    imageDetail: ImageDetail? = nil,
    jpegQuality: Double = 0.7,
    includeUsage: Bool = true,
    sendsPromptCacheKey: Bool = false,
    timeout: TimeInterval = 120
  ) {
    self.name = name
    self.baseURL = baseURL
    self.model = model
    self.apiKey = apiKey
    self.extraHeaders = extraHeaders
    self.tokenLimitField = tokenLimitField
    self.reasoningEffort = reasoningEffort
    self.imageDetail = imageDetail
    self.jpegQuality = jpegQuality
    self.includeUsage = includeUsage
    self.sendsPromptCacheKey = sendsPromptCacheKey
    self.timeout = timeout
  }

  public var endpoint: URL {
    baseURL.appending(path: "chat/completions")
  }

  public var host: String? {
    baseURL.host(percentEncoded: false)
  }

  /// `true` when the server is not on this Mac, so screenshots leave the device. Only loopback
  /// addresses count as local: a server elsewhere on the network is still another machine.
  public var isRemote: Bool {
    Self.isRemote(host: host)
  }

  public static func isRemote(host: String?) -> Bool {
    guard let host = host?.lowercased() else { return true }
    if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "[::1]" {
      return false
    }
    let octets = host.split(separator: ".")
    if octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) {
      return octets[0] != "127"
    }
    return true
  }

  /// Hosts on this Mac or the user's own network, where plain `http` is acceptable: loopback,
  /// private and link-local addresses, `.local` names and single-label names.
  public static func isPrivateNetworkHost(_ host: String?) -> Bool {
    guard let host = host?.lowercased() else { return false }
    if !isRemote(host: host) || host.hasSuffix(".local") { return true }
    if host.contains(":") {
      return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
    }
    let octets = host.split(separator: ".").compactMap { UInt8($0) }
    if octets.count == 4, host.split(separator: ".").count == 4 {
      switch (octets[0], octets[1]) {
      case (10, _), (192, 168), (169, 254): return true
      case (172, 16...31): return true
      default: return false
      }
    }
    return !host.contains(".")
  }

  /// `https` always; plain `http` only for servers on this Mac or the user's own network, so an API
  /// key and screenshots are never sent unencrypted across the internet.
  public var allowsCleartext: Bool {
    baseURL.scheme?.lowercased() == "https" || Self.isPrivateNetworkHost(host)
  }

  public var hasAPIKey: Bool {
    !(apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
  }

  /// `true` for OpenAI's own API, whatever preset was used to reach it.
  public var isOpenAIPlatform: Bool {
    host?.lowercased() == "api.openai.com"
  }

  /// OpenAI rejects `max_tokens` for current models, so its own API always gets `max_completion_tokens`.
  public var effectiveTokenLimitField: TokenLimitField {
    isOpenAIPlatform ? .maxCompletionTokens : tokenLimitField
  }

  public var effectiveSendsPromptCacheKey: Bool {
    sendsPromptCacheKey || isOpenAIPlatform
  }

  public var descriptor: BackendDescriptor {
    BackendDescriptor(name: name, isRemote: isRemote, host: host)
  }
}
