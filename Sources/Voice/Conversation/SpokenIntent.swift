import Foundation

/// The few things Freefall acts on by itself the moment it hears them, without waiting for GPT-Live:
/// a short "stop" while a task runs, and "yes" or "no" while a confirm countdown is showing.
///
/// Deliberately narrow: only short phrases made entirely of these words count, and any negation
/// ("don't stop", "not yet") makes the phrase mean nothing. Everything else goes to GPT-Live.
public enum SpokenIntent: String, Hashable, Sendable, Codable {
  case stop
  case affirm
  case decline

  /// Longest phrase, in words, that can still be a command.
  static let maximumWords = 5

  private static let stopCores: Set<String> = ["stop", "cancel", "wait", "abort", "freeze", "halt"]
  private static let stopFillers: Set<String> = [
    "it", "that", "please", "now", "no", "okay", "ok", "hey", "freefall", "right", "hold", "hang", "on", "just",
    "a", "second", "sec", "moment", "minute",
  ]
  private static let affirmCores: Set<String> = [
    "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go", "do", "send", "confirm", "proceed", "submit",
    "continue", "absolutely", "correct", "affirmative",
  ]
  private static let affirmFillers: Set<String> = [
    "ahead", "it", "now", "please", "that's", "thats", "fine", "right", "that", "for", "sure", "the", "on",
    "freefall",
  ]
  private static let declineCores: Set<String> = [
    "no", "nope", "don't", "dont", "cancel", "stop", "wait", "abort", "nah",
  ]
  private static let declineFillers: Set<String> = [
    "it", "that", "do", "please", "thanks", "thank", "you", "not", "now", "never", "mind", "hold", "on",
    "freefall", "send", "yet",
  ]
  private static let negations: Set<String> = ["don't", "dont", "not", "never", "keep", "no"]

  /// Words the phrase is made of: lowercase, punctuation stripped (apostrophes kept).
  static func words(_ phrase: String) -> [String] {
    let lowered = phrase.lowercased().replacingOccurrences(of: "’", with: "'")
    let cleaned = lowered.unicodeScalars.map { scalar -> Character in
      CharacterSet.letters.contains(scalar) || scalar == "'" ? Character(scalar) : " "
    }
    return String(cleaned).split(separator: " ").map(String.init)
  }

  /// A spoken "stop" while a task is running.
  public static func stop(in phrase: String) -> Bool {
    let words = words(phrase)
    guard !words.isEmpty, words.count <= maximumWords else { return false }
    if words.contains(where: { ["don't", "dont", "not", "never", "keep"].contains($0) }) { return false }
    let hasCore =
      words.contains(where: stopCores.contains) || joined(words).contains("hold on")
      || joined(words).contains("hang on")
    return hasCore && words.allSatisfy { stopCores.contains($0) || stopFillers.contains($0) }
  }

  /// "Yes" or "no" while a confirm countdown is showing. `nil` when the phrase is anything else.
  public static func confirmAnswer(in phrase: String) -> SpokenIntent? {
    let words = words(phrase)
    guard !words.isEmpty, words.count <= maximumWords else { return nil }
    let text = joined(words)
    if text.contains("don't stop") || text.contains("dont stop") || text.contains("do not stop") { return nil }

    let declines =
      words.contains(where: declineCores.contains) || text.contains("never mind") || text.contains("not now")
      || text.contains("not yet")
    if declines && words.allSatisfy({ declineCores.contains($0) || declineFillers.contains($0) }) {
      return .decline
    }
    let affirms = words.contains(where: affirmCores.contains)
    if affirms && words.allSatisfy({ affirmCores.contains($0) || affirmFillers.contains($0) })
      && !words.contains(where: negations.contains)
    {
      return .affirm
    }
    return nil
  }

  private static func joined(_ words: [String]) -> String {
    words.joined(separator: " ")
  }
}
