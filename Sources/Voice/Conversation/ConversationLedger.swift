import Foundation

/// GPT-Live's transcript, kept by Freefall. With client delegation the delegation event carries no
/// task text, so the request handed to the engine is rebuilt from what was said since the last
/// handoff.
///
/// Fragments are grouped into phrases: one speaker, no pause longer than `phraseGap`. Phrases are
/// also what the app log shows, updated in place as fragments arrive.
public struct ConversationLedger: Sendable {
  public enum Speaker: String, Hashable, Sendable, Codable {
    case user
    case assistant
  }

  public struct Phrase: Hashable, Sendable, Identifiable {
    public var id: Int
    public var speaker: Speaker
    public var text: String
    public var startMilliseconds: Int
    public var endMilliseconds: Int
    /// Acted on by Freefall itself as "stop", "yes" or "no".
    public var handledAs: SpokenIntent?
    /// Already given to the engine (or deliberately left out of a handoff).
    public var handedOff = false

    public var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Still nothing but the spoken command it was handled as. A "stop" that went on to become
    /// "stop the music" is a request again.
    var isOnlyHandledCommand: Bool {
      switch handledAs {
      case .stop: return SpokenIntent.stop(in: text)
      case .affirm, .decline: return SpokenIntent.confirmAnswer(in: text) == handledAs
      case nil: return false
      }
    }
  }

  /// What was said since the last handoff.
  public struct Handoff: Hashable, Sendable {
    public var userText: String
    public var assistantText: String
    /// When the user last stopped speaking, in session milliseconds.
    public var lastUserSpeechEnd: Int?
  }

  public private(set) var phrases: [Phrase] = []
  /// A pause longer than this, in milliseconds, starts a new phrase.
  public var phraseGap: Int
  /// Old phrases beyond this many are forgotten (the engine keeps its own history).
  public var limit: Int
  private var nextID = 1

  public init(phraseGap: Int = 900, limit: Int = 200) {
    self.phraseGap = phraseGap
    self.limit = limit
  }

  /// Adds a fragment and returns the phrase it now belongs to.
  @discardableResult
  public mutating func append(_ speaker: Speaker, _ delta: LiveTranscriptDelta) -> Phrase {
    if let last = phrases.indices.last, phrases[last].speaker == speaker, !phrases[last].handedOff,
      delta.startMilliseconds - phrases[last].endMilliseconds <= phraseGap
    {
      phrases[last].text += delta.text
      phrases[last].endMilliseconds = max(phrases[last].endMilliseconds, delta.endMilliseconds)
      return phrases[last]
    }
    let phrase = Phrase(
      id: nextID, speaker: speaker, text: delta.text, startMilliseconds: delta.startMilliseconds,
      endMilliseconds: delta.endMilliseconds)
    nextID += 1
    phrases.append(phrase)
    if phrases.count > limit {
      phrases.removeFirst(phrases.count - limit)
    }
    return phrase
  }

  /// The user's latest phrase, if Freefall hasn't used it yet.
  public var openUserPhrase: Phrase? {
    guard let last = phrases.last(where: { $0.speaker == .user }), !last.handedOff, last.handledAs == nil
    else { return nil }
    return last
  }

  public var lastUserSpeechEnd: Int? {
    phrases.last(where: { $0.speaker == .user })?.endMilliseconds
  }

  /// Whether the user said anything new that a handoff would pass on.
  public var hasNewUserSpeech: Bool {
    phrases.contains {
      $0.speaker == .user && !$0.handedOff && !$0.trimmedText.isEmpty && !$0.isOnlyHandledCommand
    }
  }

  public mutating func markHandled(_ id: Phrase.ID, as intent: SpokenIntent) {
    guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
    phrases[index].handledAs = intent
  }

  /// Everything said since the last handoff, which then becomes history. Phrases that were only a
  /// spoken command Freefall already carried out are left out.
  public mutating func handoff() -> Handoff {
    var user: [String] = []
    var assistant: [String] = []
    var lastUserEnd: Int?
    for index in phrases.indices where !phrases[index].handedOff {
      phrases[index].handedOff = true
      let phrase = phrases[index]
      let text = phrase.trimmedText
      guard !text.isEmpty else { continue }
      switch phrase.speaker {
      case .assistant:
        assistant.append(text)
      case .user:
        lastUserEnd = phrase.endMilliseconds
        if !phrase.isOnlyHandledCommand { user.append(text) }
      }
    }
    return Handoff(
      userText: user.joined(separator: " "), assistantText: assistant.joined(separator: " "),
      lastUserSpeechEnd: lastUserEnd)
  }
}

/// GPT-Live accepts at most 500 tokens per append; like OpenAI's own sample, Freefall splits long
/// text into pieces of at most 400 UTF-8 bytes, at a space when there is one.
public enum AppendChunker {
  public static func chunks(_ text: String, maximumBytes: Int = 400) -> [String] {
    var result: [String] = []
    var remaining = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
    while !remaining.isEmpty {
      if remaining.utf8.count <= maximumBytes {
        result.append(String(remaining))
        break
      }
      var end = remaining.startIndex
      var lastSpace: Substring.Index?
      var bytes = 0
      for index in remaining.indices {
        let size = remaining[index].utf8.count
        if bytes + size > maximumBytes { break }
        bytes += size
        end = remaining.index(after: index)
        if remaining[index].isWhitespace { lastSpace = index }
      }
      let cut = lastSpace ?? end
      let piece = remaining[..<cut].trimmingCharacters(in: .whitespaces)
      if !piece.isEmpty { result.append(piece) }
      remaining = remaining[cut...].drop(while: \.isWhitespace)
    }
    return result
  }
}
