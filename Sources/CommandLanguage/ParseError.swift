public struct ParseError: Error, Hashable, Sendable, Codable, CustomStringConvertible {
  /// The offending source line, trimmed.
  public var line: String
  public var message: String

  public init(line: String, message: String) {
    self.line = line
    self.message = message
  }

  public var description: String {
    "\(message): \(line)"
  }
}
