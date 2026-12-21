import Engine
import Foundation

/// One `data:` payload of a streaming reply (or the whole body of a non-streaming one).
struct ChatCompletionChunk: Decodable {
  struct Choice: Decodable {
    var delta: Delta?
    var message: Delta?
    var finishReason: String?
  }

  struct Delta: Decodable {
    var content: TextContent?
  }

  /// `content` is a string for nearly every server, but some send an array of `{type, text}` parts.
  struct TextContent: Decodable {
    var text: String

    init(from decoder: any Decoder) throws {
      struct Piece: Decodable {
        var text: String?
      }
      let container = try decoder.singleValueContainer()
      if let string = try? container.decode(String.self) {
        text = string
      } else {
        text = try container.decode([Piece].self).compactMap(\.text).joined()
      }
    }
  }

  struct Usage: Decodable {
    struct PromptDetails: Decodable {
      var cachedTokens: Int?
    }

    var promptTokens: Int?
    var completionTokens: Int?
    var promptTokensDetails: PromptDetails?

    var modelUsage: ModelUsage {
      ModelUsage(
        inputTokens: promptTokens,
        outputTokens: completionTokens,
        cachedInputTokens: promptTokensDetails?.cachedTokens)
    }
  }

  var choices: [Choice]?
  var usage: Usage?
  var error: ErrorPayload?

  static func decode(_ json: String) throws -> ChatCompletionChunk {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(ChatCompletionChunk.self, from: Data(json.utf8))
  }
}

struct ChatCompletionStreamParser {
  enum Output: Equatable {
    case chunks([ModelChunk])
    case done
  }

  let provider: String

  func interpret(_ event: ServerSentEventDecoder.Event) throws -> Output {
    let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
    if payload == "[DONE]" { return .done }
    return .chunks(try chunks(in: payload))
  }

  func chunks(in json: String) throws -> [ModelChunk] {
    let decoded: ChatCompletionChunk
    do {
      decoded = try ChatCompletionChunk.decode(json)
    } catch {
      throw OpenAIBackendError.stream(
        provider: provider, message: "unreadable data “\(json.prefix(120))”")
    }
    if let error = decoded.error {
      throw OpenAIBackendError.stream(provider: provider, message: error.message)
    }
    var result: [ModelChunk] = []
    for choice in decoded.choices ?? [] {
      if let text = (choice.delta ?? choice.message)?.content?.text, !text.isEmpty {
        result.append(.text(text))
      }
    }
    if let usage = decoded.usage {
      result.append(.usage(usage.modelUsage))
    }
    return result
  }
}
