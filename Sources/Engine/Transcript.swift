import CommandLanguage
import Foundation

/// What the model is shown of the screen on a given turn.
public enum ScreenUpdate: Sendable {
  case frame(Frame)
  case unchanged
}

/// The conversation sent to the model.
///
/// It is append-only: messages are never edited or reordered, so a provider's prefix cache (or a
/// local KV cache) keeps hitting. The single exception is `compactIfNeeded()`, which replaces old
/// screenshots with a text placeholder in one block when there are too many, so the prefix changes
/// rarely rather than on every turn.
public struct Transcript: Sendable {
  public struct CompactionPolicy: Hashable, Sendable {
    /// Compaction starts once more than this many screenshots are in the conversation.
    public var highWatermark: Int
    /// Compaction keeps this many of the newest screenshots.
    public var lowWatermark: Int

    public init(highWatermark: Int = 8, lowWatermark: Int = 3) {
      precondition(lowWatermark >= 1 && highWatermark >= lowWatermark)
      self.highWatermark = highWatermark
      self.lowWatermark = lowWatermark
    }
  }

  public static let appNotePrefix = "[freefall]"
  public static let omittedFramePlaceholder = "[freefall] An earlier screenshot was omitted to save space."

  public private(set) var messages: [ModelMessage]
  public let pictureSize: PictureSize
  public var policy: CompactionPolicy

  public init(pictureSize: PictureSize, policy: CompactionPolicy = CompactionPolicy()) {
    self.pictureSize = pictureSize
    self.policy = policy
    self.messages = [
      ModelMessage(role: .system, text: SystemPrompt.text(pictureSize: pictureSize))
    ]
  }

  public var frameCount: Int {
    messages.reduce(0) { $0 + $1.frames.count }
  }

  public mutating func appendUserTurn(
    userText: String?,
    notes: [String],
    screen: ScreenUpdate,
    zooms: [Frame] = []
  ) {
    var parts: [ModelMessage.Part] = []
    if let userText, !userText.isEmpty {
      parts.append(.text("User: \(userText)"))
    }
    for note in notes {
      parts.append(.text("\(Transcript.appNotePrefix) \(note)"))
    }
    switch screen {
    case .frame(let frame):
      parts.append(.text("\(Transcript.appNotePrefix) Current screen:"))
      parts.append(.frame(frame))
    case .unchanged:
      parts.append(
        .text("\(Transcript.appNotePrefix) The screen has not changed since your last screenshot."))
    }
    for zoom in zooms {
      if case .zoom(let rect) = zoom.kind {
        parts.append(
          .text(
            "\(Transcript.appNotePrefix) Zoom of x=\(Int(rect.x)) y=\(Int(rect.y)) w=\(Int(rect.width)) h=\(Int(rect.height)) at full resolution (\(zoom.width)x\(zoom.height) pixels):"
          ))
        parts.append(.frame(zoom))
      }
    }
    messages.append(ModelMessage(role: .user, parts: parts))
  }

  public mutating func appendAssistant(_ text: String) {
    messages.append(ModelMessage(role: .assistant, text: text))
  }

  /// Replaces the oldest screenshots with a placeholder when there are more than the high
  /// watermark, leaving the newest `lowWatermark`. Returns whether anything changed.
  @discardableResult
  public mutating func compactIfNeeded() -> Bool {
    var remaining = frameCount
    guard remaining > policy.highWatermark else { return false }
    for messageIndex in messages.indices {
      guard remaining > policy.lowWatermark else { break }
      for partIndex in messages[messageIndex].parts.indices {
        guard remaining > policy.lowWatermark else { break }
        if case .frame = messages[messageIndex].parts[partIndex] {
          messages[messageIndex].parts[partIndex] = .text(Transcript.omittedFramePlaceholder)
          remaining -= 1
        }
      }
    }
    return true
  }
}
