import Dependencies
import Foundation

public struct BackendDescriptor: Hashable, Sendable, Codable {
  public var name: String
  /// `true` when screenshots leave this Mac, i.e. the endpoint is not on this machine.
  public var isRemote: Bool
  public var host: String?

  public init(name: String, isRemote: Bool, host: String? = nil) {
    self.name = name
    self.isRemote = isRemote
    self.host = host
  }
}

public struct ModelUsage: Hashable, Sendable, Codable {
  public var inputTokens: Int?
  public var outputTokens: Int?
  /// Prompt tokens served from the provider's prefix cache, when reported.
  public var cachedInputTokens: Int?

  public init(inputTokens: Int? = nil, outputTokens: Int? = nil, cachedInputTokens: Int? = nil) {
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.cachedInputTokens = cachedInputTokens
  }
}

public enum ModelChunk: Hashable, Sendable {
  case text(String)
  case usage(ModelUsage)
}

public struct ModelMessage: Hashable, Sendable {
  public enum Role: String, Hashable, Sendable, Codable {
    case system
    case user
    case assistant
  }

  public enum Part: Hashable, Sendable {
    case text(String)
    case frame(Frame)
  }

  public var role: Role
  public var parts: [Part]

  public init(role: Role, parts: [Part]) {
    self.role = role
    self.parts = parts
  }

  public init(role: Role, text: String) {
    self.init(role: role, parts: [.text(text)])
  }

  public var frames: [Frame] {
    parts.compactMap {
      if case .frame(let frame) = $0 { return frame }
      return nil
    }
  }

  public var text: String {
    parts.compactMap {
      if case .text(let text) = $0 { return text }
      return nil
    }.joined(separator: "\n")
  }
}

public struct ModelOptions: Hashable, Sendable {
  public var maxOutputTokens: Int
  public var temperature: Double?

  public init(maxOutputTokens: Int = 1024, temperature: Double? = nil) {
    self.maxOutputTokens = maxOutputTokens
    self.temperature = temperature
  }
}

/// One model call. `messages` is the whole append-only conversation, always starting with the same
/// system message, so providers with prefix caching can reuse earlier work.
public struct ModelRequest: Sendable {
  /// Stable for the life of a conversation; usable as a provider cache key.
  public var sessionID: UUID
  public var turn: TurnID
  public var messages: [ModelMessage]
  public var options: ModelOptions

  public init(sessionID: UUID, turn: TurnID, messages: [ModelMessage], options: ModelOptions) {
    self.sessionID = sessionID
    self.turn = turn
    self.messages = messages
    self.options = options
  }
}

/// A source of command-language text for a conversation.
///
/// Conformers stream text deltas; the engine parses them line by line as they arrive. A failed
/// request finishes the stream with an error. Cancelling the consuming task must cancel the request.
public protocol ModelBackend: Sendable {
  var descriptor: BackendDescriptor { get }
  func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error>
  /// The image bytes this backend sends (or would send) for `frame`, for session recordings.
  func encodedImage(for frame: Frame) -> Data?
}

extension ModelBackend {
  public func encodedImage(for frame: Frame) -> Data? {
    frame.jpegData(quality: 0.7)
  }
}

public struct BackendUnavailable: Error, CustomStringConvertible, Sendable {
  public var description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// The default backend: fails every request with a clear message.
public struct UnconfiguredBackend: ModelBackend {
  public init() {}

  public var descriptor: BackendDescriptor {
    BackendDescriptor(name: "Not configured", isRemote: false)
  }

  public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    AsyncThrowingStream { $0.finish(throwing: BackendUnavailable("No model backend is configured")) }
  }
}

private enum ModelBackendKey: DependencyKey {
  static var liveValue: any ModelBackend { UnconfiguredBackend() }
}

extension DependencyValues {
  public var modelBackend: any ModelBackend {
    get { self[ModelBackendKey.self] }
    set { self[ModelBackendKey.self] = newValue }
  }
}
