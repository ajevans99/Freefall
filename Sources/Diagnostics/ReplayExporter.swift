import Engine
import Foundation

/// Turns a recording into a replay script for `ScriptedBackend` (`ScriptedTurn.parseReplay`): the
/// model's side of the session, chunk by chunk with the delays it streamed at, so a session can be
/// re-run without a model and kept as a regression test.
public enum ReplayExporter {
  public static func replay(of recording: SessionRecording) -> String {
    var lines: [String] = []
    let info = recording.info
    lines.append("# Freefall replay of \(recording.folder.lastPathComponent)")
    if let title = info.title { lines.append("# Request: \(oneLine(title))") }
    lines.append("# Model: \(info.backend)\(info.model.map { " · \($0)" } ?? "")")

    let turns = recording.turns.filter { $0.requestAt != nil }
    for (index, turn) in turns.enumerated() {
      lines.append("# \(turn.id)")
      var previous = turn.requestAt!
      for chunk in turn.chunks {
        let delay = max(0, Int((chunk.at.timeIntervalSince(previous) * 1000).rounded()))
        previous = chunk.at
        lines.append(line(turn: index, text: chunk.text, delayMs: delay))
      }
      switch turn.modelEnd {
      case .failed(let message):
        lines.append(line(turn: index, error: message))
      case .cancelled:
        lines.append("# \(turn.id) was cancelled\(cancellationReason(turn).map { ": \($0)" } ?? "")")
        if turn.chunks.isEmpty { lines.append(line(turn: index, text: "", delayMs: nil)) }
      case .finished, nil:
        if turn.chunks.isEmpty { lines.append(line(turn: index, text: "", delayMs: nil)) }
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }

  private static func cancellationReason(_ turn: TurnRecord) -> String? {
    guard case .cancelled(let reason) = turn.outcome else { return nil }
    switch reason {
    case .userIntervened(let scope): return "the user took over (\(scope.rawValue))"
    case .newMessage: return "a new message"
    case .stopped: return "stopped"
    case .shutdown: return "the session ended"
    }
  }

  private static func line(turn: Int, text: String, delayMs: Int?) -> String {
    var line = "{\"turn\":\(turn),\"text\":\(quoted(text))"
    if let delayMs, delayMs > 0 { line += ",\"delayMs\":\(delayMs)" }
    return line + "}"
  }

  private static func line(turn: Int, error: String) -> String {
    "{\"turn\":\(turn),\"error\":\(quoted(error))}"
  }

  private static func quoted(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: (try? encoder.encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
  }

  private static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
}
