import Foundation

/// What a scripted model "says" in response to one request: text chunks with delays, optionally
/// ending in a failure.
public struct ScriptedTurn: Hashable, Sendable {
  public struct Chunk: Hashable, Sendable {
    public var text: String
    public var delay: Duration

    public init(_ text: String, delay: Duration = .zero) {
      self.text = text
      self.delay = delay
    }
  }

  public var chunks: [Chunk]
  /// If set, the stream fails with this message after the last chunk.
  public var failure: String?

  public init(chunks: [Chunk], failure: String? = nil) {
    self.chunks = chunks
    self.failure = failure
  }

  /// Splits `text` into pieces of `pieceLength` characters, each preceded by `delay`, the way a
  /// real model streams tokens. Pieces ignore line boundaries on purpose.
  public init(_ text: String, pieceLength: Int? = nil, delay: Duration = .zero) {
    guard let pieceLength, pieceLength > 0 else {
      self.init(chunks: [Chunk(text, delay: delay)])
      return
    }
    var chunks: [Chunk] = []
    var piece = ""
    for character in text {
      piece.append(character)
      if piece.count == pieceLength {
        chunks.append(Chunk(piece, delay: delay))
        piece = ""
      }
    }
    if !piece.isEmpty { chunks.append(Chunk(piece, delay: delay)) }
    self.init(chunks: chunks)
  }

  public static func failing(_ message: String, after text: String = "") -> ScriptedTurn {
    ScriptedTurn(chunks: text.isEmpty ? [] : [Chunk(text)], failure: message)
  }
}

extension ScriptedTurn {
  /// Parses a JSON Lines replay script.
  ///
  /// Each line is an object with a zero-based `turn` and either `text` (a chunk, with optional
  /// `delayMs` before it) or `error` (the stream fails after the chunks so far). Lines with the same
  /// `turn` are consecutive chunks of that turn's reply. Blank lines and lines starting with `#`
  /// are ignored.
  ///
  ///     {"turn":0,"text":"move 640 360\n","delayMs":120}
  ///     {"turn":0,"text":"click\n"}
  ///     {"turn":1,"text":"done \"ok\"\n"}
  public static func parseReplay(_ text: String) throws -> [ScriptedTurn] {
    struct Line: Decodable {
      var turn: Int
      var text: String?
      var delayMs: Int?
      var error: String?
    }
    var turns: [Int: ScriptedTurn] = [:]
    let decoder = JSONDecoder()
    for (offset, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty, !line.hasPrefix("#") else { continue }
      let decoded: Line
      do {
        decoded = try decoder.decode(Line.self, from: Data(line.utf8))
      } catch {
        throw ReplayError(line: offset + 1, message: "\(error)")
      }
      guard decoded.turn >= 0 else {
        throw ReplayError(line: offset + 1, message: "turn must be 0 or greater")
      }
      var turn = turns[decoded.turn] ?? ScriptedTurn(chunks: [])
      if let chunkText = decoded.text {
        turn.chunks.append(Chunk(chunkText, delay: .milliseconds(decoded.delayMs ?? 0)))
      }
      if let error = decoded.error { turn.failure = error }
      turns[decoded.turn] = turn
    }
    guard let last = turns.keys.max() else { return [] }
    guard (0...last).allSatisfy({ turns[$0] != nil }) else {
      throw ReplayError(line: 0, message: "turn numbers must be consecutive starting at 0")
    }
    return (0...last).map { turns[$0]! }
  }

  public struct ReplayError: Error, CustomStringConvertible {
    public var line: Int
    public var message: String
    public var description: String { line > 0 ? "Replay line \(line): \(message)" : message }
  }
}
