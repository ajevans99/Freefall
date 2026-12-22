import Foundation

public struct LogEntry: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case user
    case status
    case command
    case warning
    case error
    case timing
    /// What the user said in a voice conversation.
    case heard
    /// What GPT-Live said.
    case spoken
  }

  public var id: Int
  public var kind: Kind
  public var text: String

  public init(id: Int, kind: Kind, text: String) {
    self.id = id
    self.kind = kind
    self.text = text
  }
}
