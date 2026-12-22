import Engine
import Foundation

/// Builds the JSON body of a streaming `/chat/completions` request.
struct ChatCompletionsBody: Encodable {
  struct StreamOptions: Encodable {
    var includeUsage: Bool

    enum CodingKeys: String, CodingKey {
      case includeUsage = "include_usage"
    }
  }

  struct Message: Encodable {
    var role: String
    var content: Content
  }

  enum Content: Encodable {
    case text(String)
    case parts([Part])

    func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .text(let text): try container.encode(text)
      case .parts(let parts): try container.encode(parts)
      }
    }
  }

  enum Part: Encodable {
    case text(String)
    case image(url: String, detail: OpenAICompatibleConfiguration.ImageDetail?)

    enum CodingKeys: String, CodingKey {
      case type
      case text
      case imageURL = "image_url"
    }

    struct ImageURL: Encodable {
      var url: String
      var detail: String?
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .text(let text):
        try container.encode("text", forKey: .type)
        try container.encode(text, forKey: .text)
      case .image(let url, let detail):
        try container.encode("image_url", forKey: .type)
        try container.encode(ImageURL(url: url, detail: detail?.rawValue), forKey: .imageURL)
      }
    }
  }

  var model: String
  var stream = true
  var messages: [Message]
  var maxTokens: Int?
  var maxCompletionTokens: Int?
  var temperature: Double?
  var streamOptions: StreamOptions?
  var reasoningEffort: String?
  var promptCacheKey: String?

  enum CodingKeys: String, CodingKey {
    case model
    case stream
    case messages
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
    case temperature
    case streamOptions = "stream_options"
    case reasoningEffort = "reasoning_effort"
    case promptCacheKey = "prompt_cache_key"
  }

  static let unavailableFrameText = "[freefall] A screenshot could not be encoded."

  /// - Parameter encodeFrame: returns a `data:image/jpeg;base64,…` URL, or `nil` if the frame is malformed.
  init(
    request: ModelRequest,
    configuration: OpenAICompatibleConfiguration,
    encodeFrame: (Frame) -> String?
  ) {
    model = configuration.model
    messages = request.messages.map { message in
      guard !message.frames.isEmpty else {
        return Message(role: message.role.rawValue, content: .text(message.text))
      }
      let parts = message.parts.map { part -> Part in
        switch part {
        case .text(let text):
          return .text(text)
        case .frame(let frame):
          guard let url = encodeFrame(frame) else { return .text(Self.unavailableFrameText) }
          return .image(url: url, detail: configuration.imageDetail)
        }
      }
      return Message(role: message.role.rawValue, content: .parts(parts))
    }
    switch configuration.effectiveTokenLimitField {
    case .maxTokens: maxTokens = request.options.maxOutputTokens
    case .maxCompletionTokens: maxCompletionTokens = request.options.maxOutputTokens
    }
    temperature = request.options.temperature
    streamOptions = configuration.includeUsage ? StreamOptions(includeUsage: true) : nil
    reasoningEffort = configuration.reasoningEffort
    promptCacheKey = configuration.effectiveSendsPromptCacheKey ? request.sessionID.uuidString : nil
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
}
