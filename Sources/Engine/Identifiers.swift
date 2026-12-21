import Foundation

public struct FrameID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
  public var rawValue: Int

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  public var description: String { "frame#\(rawValue)" }
}

public struct TurnID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
  public var rawValue: Int

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  public var description: String { "turn#\(rawValue)" }
}

public struct CommandID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
  public var rawValue: Int

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  public var description: String { "cmd#\(rawValue)" }
}
