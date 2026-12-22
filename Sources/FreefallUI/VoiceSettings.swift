import Foundation
import Voice

/// How the user set up talking to Freefall through GPT-Live.
public struct VoiceSettings: Hashable, Sendable, Codable {
  /// What the user agreed to send to OpenAI while voice is on.
  public enum Consent: String, Hashable, Sendable, Codable {
    /// Microphone audio, typed prompts and summaries of what Freefall does.
    case audio
    /// All of that, plus live video of the screen.
    case audioAndScreen
  }

  /// A built-in GPT-Live voice, such as `marin` or `cedar`.
  public var voice: String
  /// How readily GPT-Live decides the user has finished speaking. `nil` is OpenAI's default.
  public var speechEagerness: LiveSessionConfiguration.SpeechEagerness?
  /// Voice ends after this long with no speech and no task running.
  public var idleMinutes: Int
  /// Also stream the screen to GPT-Live as video, so it can talk about what is on it.
  public var sharesScreen: Bool
  public var consent: Consent?

  public static let idleMinutesRange = 1...30

  public init(
    voice: String = LiveSessionConfiguration.defaultVoice,
    speechEagerness: LiveSessionConfiguration.SpeechEagerness? = nil,
    idleMinutes: Int = 2,
    sharesScreen: Bool = false,
    consent: Consent? = nil
  ) {
    self.voice = voice
    self.speechEagerness = speechEagerness
    self.idleMinutes = idleMinutes
    self.sharesScreen = sharesScreen
    self.consent = consent
  }

  /// Whether the user already agreed to what a conversation with these settings sends.
  public var hasConsent: Bool {
    switch consent {
    case .audioAndScreen: return true
    case .audio: return !sharesScreen
    case nil: return false
    }
  }

  /// Every field is optional on disk, so settings saved by another version still load.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = VoiceSettings()
    let voice = try container.decodeIfPresent(String.self, forKey: .voice)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    self.voice = voice?.isEmpty == false ? voice! : defaults.voice
    speechEagerness = try? container.decodeIfPresent(
      LiveSessionConfiguration.SpeechEagerness.self, forKey: .speechEagerness)
    let minutes = (try? container.decodeIfPresent(Int.self, forKey: .idleMinutes)) ?? defaults.idleMinutes
    idleMinutes = min(max(minutes, Self.idleMinutesRange.lowerBound), Self.idleMinutesRange.upperBound)
    sharesScreen = (try? container.decodeIfPresent(Bool.self, forKey: .sharesScreen)) ?? defaults.sharesScreen
    consent = try? container.decodeIfPresent(Consent.self, forKey: .consent)
  }
}
