import AVFoundation
import ApplicationServices
import CoreGraphics
import Dependencies
import Foundation

/// The macOS permissions Freefall needs, and how to ask for them. Every task needs the first three;
/// the microphone is only for talking to Freefall.
public struct Permissions: Hashable, Sendable {
  /// See the screen (ScreenCaptureKit).
  public var screenRecording: Bool
  /// Post mouse and keyboard events, and swallow Tab/Esc during a confirm countdown.
  public var accessibility: Bool
  /// Notice when the user takes over with the mouse or keyboard.
  public var inputMonitoring: Bool
  /// Hear the user in a voice conversation.
  public var microphone: Bool
  /// macOS hasn't asked about the microphone yet, so asking shows its prompt. After a "no" the only
  /// way back is System Settings.
  public var canPromptForMicrophone: Bool

  public init(
    screenRecording: Bool, accessibility: Bool, inputMonitoring: Bool, microphone: Bool = false,
    canPromptForMicrophone: Bool = false
  ) {
    self.screenRecording = screenRecording
    self.accessibility = accessibility
    self.inputMonitoring = inputMonitoring
    self.microphone = microphone
    self.canPromptForMicrophone = canPromptForMicrophone
  }

  public var allGranted: Bool { screenRecording && accessibility && inputMonitoring }
  public static let allGrantedForTesting = Permissions(
    screenRecording: true, accessibility: true, inputMonitoring: true, microphone: true)

  public func isGranted(_ kind: PermissionKind) -> Bool {
    switch kind {
    case .screenRecording: return screenRecording
    case .accessibility: return accessibility
    case .inputMonitoring: return inputMonitoring
    case .microphone: return microphone
    }
  }
}

public enum PermissionKind: String, Hashable, Sendable, CaseIterable, Identifiable {
  case screenRecording
  case accessibility
  case inputMonitoring
  case microphone

  /// What any task needs. The microphone is asked for only when the user starts talking.
  public static let forTasks: [PermissionKind] = [.screenRecording, .accessibility, .inputMonitoring]

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .screenRecording: return "Screen Recording"
    case .accessibility: return "Accessibility"
    case .inputMonitoring: return "Input Monitoring"
    case .microphone: return "Microphone"
    }
  }

  public var reason: String {
    switch self {
    case .screenRecording: return "Lets Freefall see your screen."
    case .accessibility: return "Lets Freefall move the pointer and type for you."
    case .inputMonitoring: return "Lets Freefall notice when you take over, so it stops."
    case .microphone: return "Lets you talk to Freefall. Only used while a voice conversation is on."
    }
  }

  /// The System Settings list takes an app dragged into it. The microphone list has no add button;
  /// apps get there only by asking.
  public var acceptsDraggedApp: Bool {
    self != .microphone
  }

  var settingsAnchor: String {
    switch self {
    case .screenRecording: return "Privacy_ScreenCapture"
    case .accessibility: return "Privacy_Accessibility"
    case .inputMonitoring: return "Privacy_ListenEvent"
    case .microphone: return "Privacy_Microphone"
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
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        return Permissions(
          screenRecording: CGPreflightScreenCaptureAccess(),
          accessibility: AXIsProcessTrusted(),
          inputMonitoring: CGPreflightListenEventAccess(),
          microphone: microphone == .authorized,
          canPromptForMicrophone: microphone == .notDetermined)
      },
      request: { kind in
        switch kind {
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .accessibility:
          let key = "AXTrustedCheckOptionPrompt" as CFString
          _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        case .microphone:
          // Prompts only the first time; after a "no" the System Settings pane is the way back.
          if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
          }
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
