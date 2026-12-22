import Foundation

/// The `session` object GPT-Live is started with. Everything here is fixed for the session's life.
///
/// Freefall always uses **client delegation**: when GPT-Live decides work is needed it tells the app,
/// and Freefall's own engine does it. See `docs/ARCHITECTURE.md`.
public struct LiveSessionConfiguration: Hashable, Sendable {
  public enum SpeechEagerness: String, Hashable, Sendable, Codable, CaseIterable {
    case low
    case medium
    case high
  }

  /// Raw mono PCM16 little-endian. Only the WebSocket transport sends `audio.format`; WebRTC
  /// negotiates its codec in SDP and must not send it.
  public struct PCMFormat: Hashable, Sendable {
    public var sampleRate: Int

    public init(sampleRate: Int = 24_000) {
      self.sampleRate = sampleRate
    }
  }

  public static let defaultModel = "gpt-live-1.2"
  public static let defaultVoice = "marin"

  public var model: String
  public var instructions: String
  /// A built-in voice such as `marin` or `cedar`. `nil` leaves OpenAI's default.
  public var voice: String?
  public var speechEagerness: SpeechEagerness?
  /// How long GPT-Live waits before saying a stock "on it" after delegating, 0...800 ms. Any
  /// thinking or commentary Freefall appends first cancels it.
  public var acknowledgementDelayMilliseconds: Int?
  /// Set only for the WebSocket transport.
  public var audioFormat: PCMFormat?
  /// OpenAI keeps no recording of the session when `false` (its default for new sessions).
  public var store: Bool

  public init(
    model: String = Self.defaultModel,
    instructions: String,
    voice: String? = Self.defaultVoice,
    speechEagerness: SpeechEagerness? = nil,
    acknowledgementDelayMilliseconds: Int? = nil,
    audioFormat: PCMFormat? = nil,
    store: Bool = false
  ) {
    self.model = model
    self.instructions = instructions
    self.voice = voice
    self.speechEagerness = speechEagerness
    self.acknowledgementDelayMilliseconds = acknowledgementDelayMilliseconds
    self.audioFormat = audioFormat
    self.store = store
  }
}

extension LiveSessionConfiguration: Encodable {
  private enum CodingKeys: String, CodingKey {
    case model, instructions, audio, delegation, store
    case speechEagerness = "speech_eagerness"
  }

  private struct Audio: Encodable {
    struct Format: Encodable {
      var type = "audio/pcm"
      var rate: Int
    }
    struct Output: Encodable {
      var voice: String
    }
    var format: Format?
    var output: Output?
  }

  private struct Delegation: Encodable {
    var type = "client"
    var acknowledgementDelayMilliseconds: Int?

    enum CodingKeys: String, CodingKey {
      case type
      case acknowledgementDelayMilliseconds = "acknowledgement_delay_ms"
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(model, forKey: .model)
    try container.encode(instructions, forKey: .instructions)
    let audio = Audio(
      format: audioFormat.map { Audio.Format(rate: $0.sampleRate) },
      output: voice.map { Audio.Output(voice: $0) })
    if audio.format != nil || audio.output != nil {
      try container.encode(audio, forKey: .audio)
    }
    try container.encode(
      Delegation(
        acknowledgementDelayMilliseconds: acknowledgementDelayMilliseconds.map { min(max($0, 0), 800) }),
      forKey: .delegation)
    try container.encodeIfPresent(speechEagerness, forKey: .speechEagerness)
    try container.encode(store, forKey: .store)
  }
}
