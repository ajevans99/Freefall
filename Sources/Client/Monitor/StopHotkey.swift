import Carbon.HIToolbox
import Foundation

/// A system-wide shortcut that stops everything. Registered with Carbon's hot key API, which needs
/// no permission and works even while another app is in front.
public final class StopHotkey: @unchecked Sendable {
  public struct Shortcut: Hashable, Sendable {
    public var keyCode: UInt32
    /// Carbon modifier flags (`controlKey`, `optionKey`, `cmdKey`, `shiftKey`).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
      self.keyCode = keyCode
      self.modifiers = modifiers
    }

    /// Control + Option + Escape.
    public static let standard = Shortcut(
      keyCode: UInt32(kVK_Escape), modifiers: UInt32(controlKey | optionKey))

    public var display: String {
      var text = ""
      if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
      if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
      if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
      if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
      return text + (keyCode == UInt32(kVK_Escape) ? "⎋" : "key \(keyCode)")
    }
  }

  private let shortcut: Shortcut
  private let handler: @Sendable () -> Void
  private var hotKey: EventHotKeyRef?
  private var eventHandler: EventHandlerRef?

  public init(shortcut: Shortcut = .standard, handler: @escaping @Sendable () -> Void) {
    self.shortcut = shortcut
    self.handler = handler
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
    let callback: EventHandlerUPP = { _, _, info in
      guard let info else { return OSStatus(eventNotHandledErr) }
      Unmanaged<StopHotkey>.fromOpaque(info).takeUnretainedValue().handler()
      return noErr
    }
    let info = Unmanaged.passUnretained(self).toOpaque()
    guard
      InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, info, &eventHandler) == noErr
    else { return false }
    let id = EventHotKeyID(signature: OSType(0x4646_414C), id: 1)
    let status = RegisterEventHotKey(
      shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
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
