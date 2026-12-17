import CommandLanguage
import CoreGraphics
import Foundation

/// One low-level input event. A command plans to a list of these; the executor posts them.
public enum InputStep: Hashable, Sendable {
  /// A pointer move. `dragging` names the button that is held, which makes it a drag event.
  case mouseMove(CGPoint, dragging: MouseButton?)
  case mouseButton(MouseButton, down: Bool, at: CGPoint, clickState: Int)
  /// Wheel lines in CGEvent convention: positive `dy` scrolls up, positive `dx` scrolls left.
  case scroll(dx: Int, dy: Int, at: CGPoint)
  /// `flags` are the modifiers that are down once this event has happened.
  case key(code: UInt16, down: Bool, flags: KeyModifiers)
  case text(String, flags: KeyModifiers)
  case delay(milliseconds: Int)
}

public enum InputPlanError: Error, Hashable, LocalizedError, Sendable {
  case notAnInputCommand
  case unsupportedKey(String)

  public var errorDescription: String? {
    switch self {
    case .notAnInputCommand: return "Not an input command."
    case .unsupportedKey(let name): return "No key code for “\(name)”."
    }
  }
}

/// Turns input commands into low-level steps and remembers what is currently held down, so that
/// `hold`/`release` work across commands and a cancellation can let go of everything.
public struct InputPlanner: Sendable {
  public struct Held: Hashable, Sendable {
    public var buttons: [MouseButton] = []
    public var keys: [UInt16] = []
    public var modifiers: KeyModifiers = []

    public var isEmpty: Bool { buttons.isEmpty && keys.isEmpty && modifiers.isEmpty }
  }

  public private(set) var held = Held()

  public init() {}

  /// - Parameter pointer: where the cursor is right now, in global screen points.
  public mutating func plan(
    _ command: Command, pointer: CGPoint, geometry: ScreenGeometry
  ) throws -> [InputStep] {
    switch command {
    case .move(let move):
      let target: CGPoint
      switch move {
      case .absolute(let point): target = geometry.screenPoint(for: point)
      case .relative(let dx, let dy): target = geometry.screenPoint(from: pointer, offsetDX: dx, dy: dy)
      }
      return [.mouseMove(target, dragging: held.buttons.first)]

    case .click(let click):
      return planClick(click, pointer: pointer, geometry: geometry)

    case .drag(let drag):
      return planDrag(drag, pointer: pointer, geometry: geometry)

    case .scroll(let scroll):
      return planScroll(scroll, pointer: pointer, geometry: geometry)

    case .type(let text):
      return planText(text)

    case .key(let chord):
      return try planKey(chord)

    case .hold(.key(let chord)):
      return try planHold(chord)

    case .release(.key(let chord)):
      return try planRelease(chord)

    case .hold(.mouse(let button)):
      guard !held.buttons.contains(button) else { return [] }
      held.buttons.append(button)
      return [.mouseButton(button, down: true, at: pointer, clickState: 1)]

    case .release(.mouse(let button)):
      guard let index = held.buttons.firstIndex(of: button) else { return [] }
      held.buttons.remove(at: index)
      return [.mouseButton(button, down: false, at: pointer, clickState: 1)]

    case .wait, .confirm, .cancelConfirm, .label, .pen, .mark, .clear, .zoom, .done:
      throw InputPlanError.notAnInputCommand
    }
  }

  /// Steps that let go of everything that is held, and forget it.
  public mutating func releaseAll(pointer: CGPoint) -> [InputStep] {
    var steps: [InputStep] = []
    for button in held.buttons {
      steps.append(.mouseButton(button, down: false, at: pointer, clickState: 1))
    }
    var flags = held.modifiers
    for code in held.keys {
      steps.append(.key(code: code, down: false, flags: flags))
    }
    for modifier in KeyCodes.modifierOrder.reversed() where flags.contains(modifier) {
      flags.remove(modifier)
      if let code = KeyCodes.code(for: modifier) {
        steps.append(.key(code: code, down: false, flags: flags))
      }
    }
    held = Held()
    return steps
  }

  // MARK: - Pointer

  private func planClick(
    _ click: Command.Click, pointer: CGPoint, geometry: ScreenGeometry
  ) -> [InputStep] {
    var steps: [InputStep] = []
    var location = pointer
    if let at = click.at {
      location = geometry.screenPoint(for: at)
      steps.append(.mouseMove(location, dragging: nil))
      steps.append(.delay(milliseconds: 40))
    }
    for count in 1...max(1, click.count) {
      steps.append(.mouseButton(click.button, down: true, at: location, clickState: count))
      steps.append(.delay(milliseconds: 10))
      steps.append(.mouseButton(click.button, down: false, at: location, clickState: count))
      if count < click.count { steps.append(.delay(milliseconds: 25)) }
    }
    return steps
  }

  private func planDrag(
    _ drag: Command.Drag, pointer: CGPoint, geometry: ScreenGeometry
  ) -> [InputStep] {
    let start = drag.from.map(geometry.screenPoint(for:)) ?? pointer
    let end = geometry.screenPoint(for: drag.to)
    var steps: [InputStep] = []
    if start != pointer {
      steps.append(.mouseMove(start, dragging: nil))
      steps.append(.delay(milliseconds: 40))
    }
    steps.append(.mouseButton(.left, down: true, at: start, clickState: 1))
    steps.append(.delay(milliseconds: 60))
    let distance = hypot(end.x - start.x, end.y - start.y)
    let segments = min(40, max(4, Int(distance / 20)))
    for index in 1...segments {
      let t = Double(index) / Double(segments)
      let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
      steps.append(.mouseMove(point, dragging: .left))
      steps.append(.delay(milliseconds: 12))
    }
    steps.append(.delay(milliseconds: 30))
    steps.append(.mouseButton(.left, down: false, at: end, clickState: 1))
    return steps
  }

  private func planScroll(
    _ scroll: Command.Scroll, pointer: CGPoint, geometry: ScreenGeometry
  ) -> [InputStep] {
    var steps: [InputStep] = []
    var location = pointer
    if let at = scroll.at {
      location = geometry.screenPoint(for: at)
      steps.append(.mouseMove(location, dragging: nil))
      steps.append(.delay(milliseconds: 40))
    }
    // The language says positive dy scrolls down and positive dx scrolls right; CGEvent wheels are the reverse.
    var remainingY = Self.wheelLines(-scroll.dy)
    var remainingX = Self.wheelLines(-scroll.dx)
    let chunk = 10
    while remainingX != 0 || remainingY != 0 {
      let x = max(-chunk, min(chunk, remainingX))
      let y = max(-chunk, min(chunk, remainingY))
      steps.append(.scroll(dx: x, dy: y, at: location))
      remainingX -= x
      remainingY -= y
      if remainingX != 0 || remainingY != 0 { steps.append(.delay(milliseconds: 8)) }
    }
    return steps
  }

  /// Rounds to whole lines, but never turns a tiny non-zero scroll into nothing.
  private static func wheelLines(_ value: Double) -> Int {
    guard value != 0 else { return 0 }
    let rounded = Int(value.rounded())
    return rounded == 0 ? (value > 0 ? 1 : -1) : rounded
  }

  // MARK: - Keyboard

  private func planText(_ text: String) -> [InputStep] {
    var steps: [InputStep] = []
    var buffer = ""
    func flush() {
      if !buffer.isEmpty {
        steps.append(.text(buffer, flags: held.modifiers))
        buffer = ""
      }
    }
    for character in text {
      switch character {
      case "\n", "\r", "\r\n":
        flush()
        steps.append(.key(code: KeyCodes.returnKey, down: true, flags: held.modifiers))
        steps.append(.key(code: KeyCodes.returnKey, down: false, flags: held.modifiers))
      case "\t":
        flush()
        steps.append(.key(code: KeyCodes.tabKey, down: true, flags: held.modifiers))
        steps.append(.key(code: KeyCodes.tabKey, down: false, flags: held.modifiers))
      default:
        buffer.append(character)
      }
    }
    flush()
    return steps
  }

  private func resolve(_ chord: KeyChord) throws -> (code: UInt16?, modifiers: KeyModifiers) {
    var modifiers = chord.modifiers
    guard let key = chord.key else { return (nil, modifiers) }
    guard let resolved = KeyCodes.resolve(key) else { throw InputPlanError.unsupportedKey(key.name) }
    modifiers.formUnion(resolved.implicitModifiers)
    return (resolved.code, modifiers)
  }

  private func planKey(_ chord: KeyChord) throws -> [InputStep] {
    let (code, modifiers) = try resolve(chord)
    var steps: [InputStep] = []
    var flags = held.modifiers
    var pressed: [KeyModifiers] = []
    for modifier in KeyCodes.modifierOrder where modifiers.contains(modifier) && !flags.contains(modifier) {
      guard let modifierCode = KeyCodes.code(for: modifier) else { continue }
      flags.insert(modifier)
      pressed.append(modifier)
      steps.append(.key(code: modifierCode, down: true, flags: flags))
    }
    if let code {
      steps.append(.key(code: code, down: true, flags: flags))
      steps.append(.delay(milliseconds: 10))
      steps.append(.key(code: code, down: false, flags: flags))
    } else {
      steps.append(.delay(milliseconds: 10))
    }
    for modifier in pressed.reversed() {
      guard let modifierCode = KeyCodes.code(for: modifier) else { continue }
      flags.remove(modifier)
      steps.append(.key(code: modifierCode, down: false, flags: flags))
    }
    return steps
  }

  private mutating func planHold(_ chord: KeyChord) throws -> [InputStep] {
    let (code, modifiers) = try resolve(chord)
    var steps: [InputStep] = []
    for modifier in KeyCodes.modifierOrder where modifiers.contains(modifier) && !held.modifiers.contains(modifier) {
      guard let modifierCode = KeyCodes.code(for: modifier) else { continue }
      held.modifiers.insert(modifier)
      steps.append(.key(code: modifierCode, down: true, flags: held.modifiers))
    }
    if let code, !held.keys.contains(code) {
      held.keys.append(code)
      steps.append(.key(code: code, down: true, flags: held.modifiers))
    }
    return steps
  }

  private mutating func planRelease(_ chord: KeyChord) throws -> [InputStep] {
    let (code, modifiers) = try resolve(chord)
    var steps: [InputStep] = []
    if let code, let index = held.keys.firstIndex(of: code) {
      held.keys.remove(at: index)
      steps.append(.key(code: code, down: false, flags: held.modifiers))
    }
    for modifier in KeyCodes.modifierOrder.reversed() where modifiers.contains(modifier) && held.modifiers.contains(modifier) {
      guard let modifierCode = KeyCodes.code(for: modifier) else { continue }
      held.modifiers.remove(modifier)
      steps.append(.key(code: modifierCode, down: false, flags: held.modifiers))
    }
    return steps
  }
}
