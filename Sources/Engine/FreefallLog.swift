import os

/// Freefall's unified-log channels. Everything logged is public but carries no content: no
/// prompts, model text, typed text, transcripts or keys. Watch it with
///
///     log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'
public enum FreefallLog {
  public static let subsystem = "io.github.ajevans99.Freefall"

  public enum Category: String, Sendable {
    case engine, backend, runner, capture, voice, ui, recorder, telemetry
  }

  public static func logger(_ category: Category) -> Logger {
    Logger(subsystem: subsystem, category: category.rawValue)
  }
}
