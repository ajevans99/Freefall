import ApplicationServices
import CommandLanguage
import CoreGraphics
import Dependencies
import Foundation

/// Posts synthetic input through Quartz Event Services. Requires the Accessibility permission.
/// Every event is stamped with `SystemInputExecutor.marker` so the input monitor can tell it from the user's.
public actor SystemInputExecutor: InputExecuting {
  /// Stamped into `eventSourceUserData` of every event this executor posts ("FFAL").
  public static let marker: Int64 = 0x4646_414C

  @Dependency(\.continuousClock) private var clock
  private var planner = InputPlanner()
  private let source: CGEventSource?

  public init() {
    let source = CGEventSource(stateID: .hidSystemState)
    source?.userData = Self.marker
    self.source = source
  }

  public func perform(_ command: Command, geometry: ScreenGeometry) async throws {
    let steps = try planner.plan(command, pointer: Self.currentPointer(), geometry: geometry)
    for step in steps {
      try Task.checkCancellation()
      try await run(step)
    }
  }

  public func releaseAll() async {
    let steps = planner.releaseAll(pointer: Self.currentPointer())
    for step in steps {
      try? await run(step)
    }
  }

  static func currentPointer() -> CGPoint {
    CGEvent(source: nil)?.location ?? .zero
  }

  private func run(_ step: InputStep) async throws {
    switch step {
    case .delay(let milliseconds):
      try await clock.sleep(for: .milliseconds(milliseconds))
    case .mouseMove(let point, let dragging):
      let type: CGEventType
      let button: CGMouseButton
      switch dragging {
      case nil: (type, button) = (.mouseMoved, .left)
      case .left?: (type, button) = (.leftMouseDragged, .left)
      case .right?: (type, button) = (.rightMouseDragged, .right)
      case .middle?: (type, button) = (.otherMouseDragged, .center)
      }
      post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button))
    case .mouseButton(let mouseButton, let down, let point, let clickState):
      let type: CGEventType
      let button: CGMouseButton
      switch (mouseButton, down) {
      case (.left, true): (type, button) = (.leftMouseDown, .left)
      case (.left, false): (type, button) = (.leftMouseUp, .left)
      case (.right, true): (type, button) = (.rightMouseDown, .right)
      case (.right, false): (type, button) = (.rightMouseUp, .right)
      case (.middle, true): (type, button) = (.otherMouseDown, .center)
      case (.middle, false): (type, button) = (.otherMouseUp, .center)
      }
      let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
      event?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
      post(event)
    case .scroll(let dx, let dy, let point):
      let event = CGEvent(
        scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
        wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
      event?.location = point
      post(event)
    case .key(let code, let down, let flags):
      let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
      event?.flags = Self.cgFlags(flags)
      post(event)
    case .text(let text, let flags):
      // Unicode strings go out in small chunks; a single event drops long strings in some apps.
      var units = Array(text.utf16)[...]
      while !units.isEmpty {
        var chunk = Array(units.prefix(16))
        units = units.dropFirst(chunk.count)
        // Never split a surrogate pair across events.
        if let last = chunk.last, UTF16.isLeadSurrogate(last), let next = units.first {
          chunk.append(next)
          units = units.dropFirst()
        }
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
          event?.flags = Self.cgFlags(flags)
          chunk.withUnsafeBufferPointer { buffer in
            event?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
          }
          post(event)
        }
        try await clock.sleep(for: .milliseconds(4))
      }
    }
  }

  private func post(_ event: CGEvent?) {
    guard let event else { return }
    event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
    event.post(tap: .cghidEventTap)
  }

  static func cgFlags(_ modifiers: KeyModifiers) -> CGEventFlags {
    var flags: CGEventFlags = []
    if modifiers.contains(.command) { flags.insert(.maskCommand) }
    if modifiers.contains(.control) { flags.insert(.maskControl) }
    if modifiers.contains(.option) { flags.insert(.maskAlternate) }
    if modifiers.contains(.shift) { flags.insert(.maskShift) }
    if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
    return flags
  }
}
