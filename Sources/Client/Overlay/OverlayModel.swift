import CommandLanguage
import Foundation

/// What the overlay should be drawing right now. Pure data, so it can be tested without a window.
public struct OverlayModel: Equatable, Sendable {
  public struct Label: Equatable, Identifiable, Sendable {
    public var id: Int
    public var at: PicturePoint
    public var text: String
    public var color: OverlayColor
    public var createdAt: Date
  }

  public struct Stroke: Equatable, Identifiable, Sendable {
    public var id: Int
    public var points: [PicturePoint]
    public var color: OverlayColor
    public var createdAt: Date
  }

  public struct Mark: Equatable, Identifiable, Sendable {
    public var id: Int
    public var rect: PictureRect
    public var color: OverlayColor
    public var createdAt: Date
  }

  /// A countdown shown before a consequential action runs.
  public struct Confirm: Equatable, Sendable {
    public var label: String
    public var milliseconds: Int
    public var target: PicturePoint?
    public var startedAt: Date

    /// How far through the countdown we are, from 0 to 1.
    public func progress(at now: Date) -> Double {
      guard milliseconds > 0 else { return 1 }
      return min(1, max(0, now.timeIntervalSince(startedAt) * 1000 / Double(milliseconds)))
    }
  }

  public var labels: [Label] = []
  public var strokes: [Stroke] = []
  public var marks: [Mark] = []
  public var confirm: Confirm?

  /// How long ink stays on screen before it fades away on its own.
  public var lifetime: TimeInterval = 20
  /// The most items of each kind kept; older ones are dropped first.
  public var limit = 40

  private var nextID = 1

  public init(lifetime: TimeInterval = 20, limit: Int = 40) {
    self.lifetime = lifetime
    self.limit = limit
  }

  public var isEmpty: Bool {
    labels.isEmpty && strokes.isEmpty && marks.isEmpty && confirm == nil
  }

  /// Applies an overlay command. Returns `false` (and changes nothing) for any other command.
  @discardableResult
  public mutating func apply(_ command: Command, now: Date) -> Bool {
    switch command {
    case .label(let label):
      labels.append(Label(id: takeID(), at: label.at, text: label.text, color: label.color, createdAt: now))
      labels = Array(labels.suffix(limit))
    case .pen(let pen):
      strokes.append(Stroke(id: takeID(), points: pen.points, color: pen.color, createdAt: now))
      strokes = Array(strokes.suffix(limit))
    case .mark(let mark):
      marks.append(Mark(id: takeID(), rect: mark.rect, color: mark.color, createdAt: now))
      marks = Array(marks.suffix(limit))
    case .clear:
      clearInk()
    default:
      return false
    }
    return true
  }

  public mutating func beginConfirm(label: String, milliseconds: Int, target: PicturePoint?, now: Date) {
    confirm = Confirm(label: label, milliseconds: milliseconds, target: target, startedAt: now)
  }

  public mutating func endConfirm() {
    confirm = nil
  }

  public mutating func clearInk() {
    labels = []
    strokes = []
    marks = []
  }

  public mutating func clear() {
    clearInk()
    confirm = nil
  }

  /// Drops ink older than `lifetime`.
  public mutating func prune(now: Date) {
    labels.removeAll { now.timeIntervalSince($0.createdAt) > lifetime }
    strokes.removeAll { now.timeIntervalSince($0.createdAt) > lifetime }
    marks.removeAll { now.timeIntervalSince($0.createdAt) > lifetime }
  }

  private mutating func takeID() -> Int {
    defer { nextID += 1 }
    return nextID
  }
}
