import Carbon.HIToolbox
import Foundation

/// A system-wide shortcut, such as the one that stops everything. Registered with Carbon's hot key
/// API, which needs no permission and works even while another app is in front.
public final class GlobalHotkey: @unchecked Sendable {
  public struct Shortcut: Hashable, Sendable {
    public var keyCode: UInt32
    /// Carbon modifier flags (`controlKey`, `optionKey`, `cmdKey`, `shiftKey`).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
      self.keyCode = keyCode
      self.modifiers = modifiers
    }

    /// Control + Option + Escape: stop.
    public static let stop = Shortcut(
      keyCode: UInt32(kVK_Escape), modifiers: UInt32(controlKey | optionKey))

    /// Control + Option + Space: show or hide the command bar.
    public static let commandBar = Shortcut(
      keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))

    public var display: String {
      var text = ""
      if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
      if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
      if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
      if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
      switch Int(keyCode) {
      case kVK_Escape: return text + "⎋"
      case kVK_Space: return text + "Space"
      default: return text + "key \(keyCode)"
      }
    }
  }

  private static let signature = OSType(0x4646_414C)
  nonisolated(unsafe) private static var nextID: UInt32 = 1

  public let shortcut: Shortcut
  private let handler: @Sendable () -> Void
  private let id: UInt32
  private var hotKey: EventHotKeyRef?
  private var eventHandler: EventHandlerRef?

  public init(shortcut: Shortcut, handler: @escaping @Sendable () -> Void) {
    self.shortcut = shortcut
    self.handler = handler
    id = Self.nextID
    Self.nextID += 1
  }

  deinit {
    unregister()
  }

  /// Returns `false` if the shortcut is already taken by another app.
  @discardableResult
  public func register() -> Bool {
    guard hotKey == nil else { return true }
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    // Every registered hot key's handler sees every press, so each one checks the key's ID and passes
    // the others on.
    let callback: EventHandlerUPP = { _, event, info in
      guard let event, let info else { return OSStatus(eventNotHandledErr) }
      var pressed = EventHotKeyID()
      let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &pressed)
      let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(info).takeUnretainedValue()
      guard status == noErr, pressed.signature == GlobalHotkey.signature, pressed.id == hotkey.id
      else { return OSStatus(eventNotHandledErr) }
      hotkey.handler()
      return noErr
    }
    let info = Unmanaged.passUnretained(self).toOpaque()
    guard
      InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, info, &eventHandler) == noErr
    else { return false }
    let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
    let status = RegisterEventHotKey(
      shortcut.keyCode, shortcut.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKey)
    if status != noErr {
      if let eventHandler { RemoveEventHandler(eventHandler) }
      eventHandler = nil
      hotKey = nil
      return false
    }
    return true
  }

  public func unregister() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    if let eventHandler { RemoveEventHandler(eventHandler) }
    hotKey = nil
    eventHandler = nil
  }
}
