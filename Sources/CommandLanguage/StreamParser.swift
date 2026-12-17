/// Incrementally turns streamed model text into commands.
///
/// Feed chunks as they arrive, in any size and split anywhere (mid-line, mid-word, mid-escape).
/// A command is emitted the moment its line is complete, so execution can begin while the model is
/// still writing. Blank lines, `#` and `//` comments and Markdown code fences are skipped. A line
/// that fails to parse produces an `.error` event and never stops the stream.
public struct StreamParser: Sendable {
  public enum Event: Hashable, Sendable {
    case command(Command, source: String)
    case error(ParseError)
  }

  /// Longest line accepted before the parser gives up on it. Guards against runaway output with no newline.
  public static let maxLineLength = 16_384

  private var pending = ""
  private var isDiscardingLongLine = false

  public init() {}

  public mutating func feed(_ chunk: String) -> [Event] {
    var events: [Event] = []
    pending += chunk
    while let newline = pending.unicodeScalars.firstIndex(of: "\n") {
      let line = String(pending.unicodeScalars[..<newline])
      pending = String(pending.unicodeScalars[pending.unicodeScalars.index(after: newline)...])
      if isDiscardingLongLine {
        isDiscardingLongLine = false
        continue
      }
      events.append(contentsOf: process(line: line))
    }
    if pending.utf8.count > StreamParser.maxLineLength {
      if !isDiscardingLongLine {
        events.append(
          .error(
            ParseError(
              line: String(pending.prefix(80)) + "…",
              message: "Line is too long; end every command with a newline"
            )
          )
        )
      }
      isDiscardingLongLine = true
      pending = ""
    }
    return events
  }

  /// Call when the stream ends to flush a final line that has no trailing newline.
  public mutating func finish() -> [Event] {
    defer {
      pending = ""
      isDiscardingLongLine = false
    }
    guard !isDiscardingLongLine else { return [] }
    return process(line: pending)
  }

  private func process(line: String) -> [Event] {
    let trimmed = line.trimmingWhitespace()
    if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//")
      || trimmed.hasPrefix("```")
    {
      return []
    }
    do {
      return [.command(try Command(parsing: trimmed), source: trimmed)]
    } catch {
      return [.error(error)]
    }
  }
}

extension StreamParser {
  /// Parses a complete script in one call.
  public static func parse(_ text: String) -> [Event] {
    var parser = StreamParser()
    return parser.feed(text) + parser.finish()
  }
}
