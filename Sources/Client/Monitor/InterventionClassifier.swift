import CommandLanguage
import Engine
import Foundation

/// One physical input event, reduced to what the classifier needs.
public struct PhysicalInput: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// Pointer motion; `dx`/`dy` are the hardware deltas in points.
    case pointerMoved(dx: Double, dy: Double)
    case mouseDown
    case mouseUp
    case scroll
    case keyDown(code: UInt16, isRepeat: Bool)
    case keyUp(code: UInt16)
    /// The modifier keys that are down after this event.
    case flagsChanged(KeyModifiers)
  }

  public var kind: Kind
  /// Posted by Freefall itself (carries our marker), so never an intervention.
  public var isSynthetic: Bool
  /// Seconds on any monotonic clock.
  public var timestamp: TimeInterval

  public init(_ kind: Kind, isSynthetic: Bool = false, at timestamp: TimeInterval) {
    self.kind = kind
    self.isSynthetic = isSynthetic
    self.timestamp = timestamp
  }
}

/// Decides when the user has physically taken over: a real click, key press or scroll. Moving the
/// mouse more than a few points doesn't take over; it reports that the user is using the pointer, so
/// Freefall waits for it to be still before acting. Freefall's own events are never either.
public struct InterventionClassifier: Sendable {
  public struct Policy: Hashable, Sendable {
    /// How far the pointer must travel (points) within `travelWindow` to count as the user moving it.
    public var pointerTravel: Double
    public var travelWindow: TimeInterval
    /// While the pointer keeps moving, report it at most this often.
    public var pointerReportInterval: TimeInterval
    /// Right after a task starts, stray pointer motion and key repeats from the action that started it are ignored.
    public var grace: TimeInterval

    public init(
      pointerTravel: Double = 12, travelWindow: TimeInterval = 0.3, pointerReportInterval: TimeInterval = 0.2,
      grace: TimeInterval = 0.35
    ) {
      self.pointerTravel = pointerTravel
      self.travelWindow = travelWindow
      self.pointerReportInterval = pointerReportInterval
      self.grace = grace
    }
  }

  public enum Verdict: Hashable, Sendable {
    case ignore
    /// The user is moving the pointer. Not a takeover: Freefall holds its next action until it is still.
    case pointerActive
    case intervention(InputScope)
  }

  public var policy: Policy
  public private(set) var isActive = false
  /// While a confirm countdown is armed and its key gate is installed, Tab and Esc are handled there.
  public private(set) var confirmGateInstalled = false

  private var activatedAt: TimeInterval = 0
  private var lastFlags: KeyModifiers = []
  private var travel: Double = 0
  private var lastPointerEvent: TimeInterval = -.infinity
  private var lastPointerReport: TimeInterval = -.infinity

  public init(policy: Policy = Policy()) {
    self.policy = policy
  }

  /// Start watching: a task is running.
  public mutating func activate(at time: TimeInterval) {
    isActive = true
    activatedAt = time
    travel = 0
    lastPointerEvent = -.infinity
    lastPointerReport = -.infinity
  }

  public mutating func deactivate() {
    isActive = false
    travel = 0
  }

  public mutating func setConfirmGate(installed: Bool) {
    confirmGateInstalled = installed
  }

  public mutating func classify(_ input: PhysicalInput) -> Verdict {
    // Keep the modifier baseline current even when nothing is being watched.
    var modifierPressed = false
    if case .flagsChanged(let flags) = input.kind {
      modifierPressed = !flags.subtracting(lastFlags).isEmpty
      lastFlags = flags
    }
    guard isActive, !input.isSynthetic else { return .ignore }
    let inGrace = input.timestamp - activatedAt < policy.grace

    switch input.kind {
    case .mouseUp, .keyUp:
      return .ignore

    case .mouseDown, .scroll:
      return .intervention(.pointer)

    case .pointerMoved(let dx, let dy):
      guard !inGrace else { return .ignore }
      if input.timestamp - lastPointerEvent > policy.travelWindow { travel = 0 }
      lastPointerEvent = input.timestamp
      travel += (dx * dx + dy * dy).squareRoot()
      guard travel >= policy.pointerTravel else { return .ignore }
      travel = 0
      guard input.timestamp - lastPointerReport >= policy.pointerReportInterval else { return .ignore }
      lastPointerReport = input.timestamp
      return .pointerActive

    case .keyDown(let code, let isRepeat):
      if isRepeat && inGrace { return .ignore }
      if confirmGateInstalled, code == ConfirmGate.tab || code == ConfirmGate.escape { return .ignore }
      return .intervention(.keyboard)

    case .flagsChanged:
      guard modifierPressed, !inGrace else { return .ignore }
      return .intervention(.keyboard)
    }
  }
}

/// What the key gate does with Tab and Escape while a confirm countdown is showing.
public enum ConfirmGate {
  public static let tab: UInt16 = 48
  public static let escape: UInt16 = 53

  public enum Decision: Hashable, Sendable {
    case proceed
    case decline
    case passThrough
  }

  public static func decide(keyCode: UInt16) -> Decision {
    switch keyCode {
    case tab: return .proceed
    case escape: return .decline
    default: return .passThrough
    }
  }
}
