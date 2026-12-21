import ApplicationServices
import CoreGraphics
import Dependencies
import Foundation

/// The three macOS permissions Freefall needs, and how to ask for them.
public struct Permissions: Hashable, Sendable {
  /// See the screen (ScreenCaptureKit).
  public var screenRecording: Bool
  /// Post mouse and keyboard events, and swallow Tab/Esc during a confirm countdown.
  public var accessibility: Bool
  /// Notice when the user takes over with the mouse or keyboard.
  public var inputMonitoring: Bool

  public init(screenRecording: Bool, accessibility: Bool, inputMonitoring: Bool) {
    self.screenRecording = screenRecording
    self.accessibility = accessibility
    self.inputMonitoring = inputMonitoring
  }

  public var allGranted: Bool { screenRecording && accessibility && inputMonitoring }
  public static let allGrantedForTesting = Permissions(
    screenRecording: true, accessibility: true, inputMonitoring: true)
}

public enum PermissionKind: String, Hashable, Sendable, CaseIterable, Identifiable {
  case screenRecording
  case accessibility
  case inputMonitoring

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .screenRecording: return "Screen Recording"
    case .accessibility: return "Accessibility"
    case .inputMonitoring: return "Input Monitoring"
    }
  }

  public var reason: String {
    switch self {
    case .screenRecording: return "Lets Freefall see your screen."
    case .accessibility: return "Lets Freefall move the pointer and type for you."
    case .inputMonitoring: return "Lets Freefall notice when you take over, so it stops."
    }
  }

  var settingsAnchor: String {
    switch self {
    case .screenRecording: return "Privacy_ScreenCapture"
    case .accessibility: return "Privacy_Accessibility"
    case .inputMonitoring: return "Privacy_ListenEvent"
    }
  }

  public var settingsURL: URL {
    URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)")!
  }
}

/// Reads and requests permissions. A dependency so the UI can be previewed and tested without prompts.
public struct PermissionsClient: Sendable {
  public var current: @Sendable () -> Permissions
  /// Shows the system prompt (or opens the right System Settings pane) for one permission.
  public var request: @Sendable (PermissionKind) -> Void

  public init(
    current: @escaping @Sendable () -> Permissions,
    request: @escaping @Sendable (PermissionKind) -> Void
  ) {
    self.current = current
    self.request = request
  }
}

extension PermissionsClient: DependencyKey {
  public static var liveValue: PermissionsClient {
    PermissionsClient(
      current: {
        Permissions(
          screenRecording: CGPreflightScreenCaptureAccess(),
          accessibility: AXIsProcessTrusted(),
          inputMonitoring: CGPreflightListenEventAccess())
      },
      request: { kind in
        switch kind {
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .accessibility:
          let key = "AXTrustedCheckOptionPrompt" as CFString
          _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        }
      })
  }

  public static var testValue: PermissionsClient {
    PermissionsClient(current: { .allGrantedForTesting }, request: { _ in })
  }
}

extension DependencyValues {
  public var permissions: PermissionsClient {
    get { self[PermissionsClient.self] }
    set { self[PermissionsClient.self] = newValue }
  }
}
