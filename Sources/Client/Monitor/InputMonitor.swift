import ApplicationServices
import CommandLanguage
import CoreGraphics
import Engine
import Foundation
import Synchronization

/// Watches for the user physically using the mouse or keyboard while Freefall is acting.
///
/// A listen-only event tap on its own thread feeds `InterventionClassifier`: clicks, scrolls and keys
/// take over, while pointer motion only asks Freefall to wait until the mouse is still. While a confirm countdown
/// is showing, a second, short-lived tap swallows Tab (proceed) and Escape (decline) so they do not
/// reach the app underneath. Freefall's own events carry `SystemInputExecutor.marker` and are skipped.
public final class InputMonitor: Sendable {
  public enum Signal: Hashable, Sendable {
    case intervention(InputScope)
    /// The user moved the mouse. Hold the next action until it has been still for a moment.
    case pointerMoved
    case proceedConfirm
    case declineConfirm
  }

  public enum StartError: Error, Hashable, LocalizedError, Sendable {
    case inputMonitoringDenied
    case tapUnavailable

    public var errorDescription: String? {
      switch self {
      case .inputMonitoringDenied:
        return "Input Monitoring permission is needed to notice when you take over."
      case .tapUnavailable:
        return "macOS would not let Freefall watch keyboard and mouse input."
      }
    }
  }

  private struct State {
    var classifier = InterventionClassifier()
    var listenTap: EventTap?
    var gateTap: EventTap?
    var gateWanted = false
  }

  private let state = Mutex(State())
  private let handler: @Sendable (Signal) -> Void
  private let marker: Int64
  private let gateQueue = DispatchQueue(label: "Freefall.InputMonitor.gate")

  public init(marker: Int64 = SystemInputExecutor.marker, handler: @escaping @Sendable (Signal) -> Void) {
    self.marker = marker
    self.handler = handler
  }

  public static var hasPermission: Bool { CGPreflightListenEventAccess() }

  public func start() throws {
    guard Self.hasPermission else {
      _ = CGRequestListenEventAccess()
      throw StartError.inputMonitoringDenied
    }
    let alreadyRunning = state.withLock { $0.listenTap != nil }
    guard !alreadyRunning else { return }

    let tap = EventTap(options: .listenOnly, types: Self.watchedTypes) { [weak self] type, event in
      self?.handleListen(type, event)
      return false
    }
    guard tap.start() else { throw StartError.tapUnavailable }
    state.withLock { $0.listenTap = tap }
  }

  public func stop() {
    let (listen, gate) = state.withLock { state -> (EventTap?, EventTap?) in
      defer {
        state.listenTap = nil
        state.gateTap = nil
        state.gateWanted = false
        state.classifier.deactivate()
        state.classifier.setConfirmGate(installed: false)
      }
      return (state.listenTap, state.gateTap)
    }
    listen?.stop()
    gate?.stop()
  }

  /// Start (or stop) treating physical input as an intervention.
  public func setActive(_ active: Bool) {
    state.withLock { state in
      if active {
        state.classifier.activate(at: ProcessInfo.processInfo.systemUptime)
      } else {
        state.classifier.deactivate()
      }
    }
  }

  /// Tell the monitor a confirm countdown started or ended.
  public func setConfirmArmed(_ armed: Bool) {
    state.withLock { $0.gateWanted = armed }
    gateQueue.async { [self] in
      if armed { installGate() } else { removeGate() }
    }
  }

  // MARK: - Taps

  private static let watchedTypes: [CGEventType] = [
    .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
    .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown,
    .keyUp, .flagsChanged,
  ]

  private func installGate() {
    guard state.withLock({ $0.gateWanted && $0.gateTap == nil }) else { return }
    guard AXIsProcessTrusted() else { return }
    let tap = EventTap(options: .defaultTap, types: [.keyDown, .keyUp]) { [weak self] type, event in
      self?.handleGate(type, event) ?? false
    }
    guard tap.start() else { return }
    let keep = state.withLock { state -> Bool in
      guard state.gateWanted else { return false }
      state.gateTap = tap
      state.classifier.setConfirmGate(installed: true)
      return true
    }
    if !keep { tap.stop() }
  }

  private func removeGate() {
    let tap = state.withLock { state -> EventTap? in
      guard !state.gateWanted else { return nil }
      defer {
        state.gateTap = nil
        state.classifier.setConfirmGate(installed: false)
      }
      return state.gateTap
    }
    tap?.stop()
  }

  private func handleListen(_ type: CGEventType, _ event: CGEvent) {
    guard let input = physicalInput(type, event) else { return }
    switch state.withLock({ $0.classifier.classify(input) }) {
    case .intervention(let scope): handler(.intervention(scope))
    case .pointerActive: handler(.pointerMoved)
    case .ignore: break
    }
  }

  /// Returns `true` to swallow the event.
  private func handleGate(_ type: CGEventType, _ event: CGEvent) -> Bool {
    guard event.getIntegerValueField(.eventSourceUserData) != marker else { return false }
    let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
    let decision = ConfirmGate.decide(keyCode: code)
    guard decision != .passThrough else { return false }
    // The key-up is swallowed too, so the app underneath never sees half a key press.
    if type == .keyDown {
      handler(decision == .proceed ? .proceedConfirm : .declineConfirm)
    }
    return true
  }

  private func physicalInput(_ type: CGEventType, _ event: CGEvent) -> PhysicalInput? {
    let synthetic = event.getIntegerValueField(.eventSourceUserData) == marker
    let now = ProcessInfo.processInfo.systemUptime
    let kind: PhysicalInput.Kind
    switch type {
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      kind = .pointerMoved(
        dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      kind = .mouseDown
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      kind = .mouseUp
    case .scrollWheel:
      kind = .scroll
    case .keyDown:
      kind = .keyDown(
        code: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    case .keyUp:
      kind = .keyUp(code: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)))
    case .flagsChanged:
      kind = .flagsChanged(Self.modifiers(event.flags))
    default:
      return nil
    }
    return PhysicalInput(kind, isSynthetic: synthetic, at: now)
  }

  private static func modifiers(_ flags: CGEventFlags) -> KeyModifiers {
    var result: KeyModifiers = []
    if flags.contains(.maskCommand) { result.insert(.command) }
    if flags.contains(.maskControl) { result.insert(.control) }
    if flags.contains(.maskAlternate) { result.insert(.option) }
    if flags.contains(.maskShift) { result.insert(.shift) }
    if flags.contains(.maskSecondaryFn) { result.insert(.function) }
    return result
  }
}

/// A CGEventTap running on its own thread and run loop, so a busy main thread never delays it.
final class EventTap: @unchecked Sendable {
  typealias Callback = @Sendable (CGEventType, CGEvent) -> Bool

  private let options: CGEventTapOptions
  private let mask: CGEventMask
  private let callback: Callback
  private let ready = DispatchSemaphore(value: 0)
  private let finished = DispatchSemaphore(value: 0)
  private var port: CFMachPort?
  private var runLoop: CFRunLoop?

  init(options: CGEventTapOptions, types: [CGEventType], callback: @escaping Callback) {
    self.options = options
    self.mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    self.callback = callback
  }

  /// Returns `false` if macOS refused to create the tap (usually a missing permission).
  func start() -> Bool {
    let thread = Thread { [self] in run() }
    thread.name = "Freefall.EventTap"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return port != nil
  }

  func stop() {
    guard let runLoop else { return }
    if let port { CGEvent.tapEnable(tap: port, enable: false) }
    CFRunLoopStop(runLoop)
    finished.wait()
  }

  private func run() {
    let info = Unmanaged.passUnretained(self).toOpaque()
    let tapCallback: CGEventTapCallBack = { _, type, event, info in
      guard let info else { return Unmanaged.passUnretained(event) }
      return Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue().handle(type, event)
    }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
        eventsOfInterest: mask, callback: tapCallback, userInfo: info)
    else {
      ready.signal()
      finished.signal()
      return
    }
    self.port = port
    let loop = CFRunLoopGetCurrent()
    runLoop = loop
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
    CFRunLoopAddSource(loop, source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    ready.signal()
    CFRunLoopRun()
    CFRunLoopRemoveSource(loop, source, .commonModes)
    CFMachPortInvalidate(port)
    finished.signal()
  }

  fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      return Unmanaged.passUnretained(event)
    }
    return callback(type, event) ? nil : Unmanaged.passUnretained(event)
  }
}
