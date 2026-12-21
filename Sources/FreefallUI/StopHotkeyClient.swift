import Client
import Dependencies
import Foundation

public struct StopHotkeyClient: Sendable {
  public var register: @MainActor @Sendable (_ handler: @escaping @Sendable () -> Void) -> String?

  public init(
    register: @escaping @MainActor @Sendable (_ handler: @escaping @Sendable () -> Void) -> String?
  ) {
    self.register = register
  }
}

@MainActor
private enum LiveStopHotkey {
  static var hotkey: StopHotkey?
}

extension StopHotkeyClient: DependencyKey {
  public static var liveValue: StopHotkeyClient {
    StopHotkeyClient { handler in
      LiveStopHotkey.hotkey?.unregister()
      let hotkey = StopHotkey(handler: handler)
      guard hotkey.register() else { return nil }
      LiveStopHotkey.hotkey = hotkey
      return StopHotkey.Shortcut.standard.display
    }
  }

  public static var testValue: StopHotkeyClient {
    StopHotkeyClient { _ in "⌃⌥⎋" }
  }
}

extension DependencyValues {
  public var stopHotkey: StopHotkeyClient {
    get { self[StopHotkeyClient.self] }
    set { self[StopHotkeyClient.self] = newValue }
  }
}
