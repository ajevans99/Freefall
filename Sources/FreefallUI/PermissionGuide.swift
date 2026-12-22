import AppKit
import Client
import Dependencies

/// Shows the user where to grant a permission: the right System Settings pane, with a floating
/// helper beside it holding Freefall's icon to drag into the list.
public struct PermissionGuideClient: Sendable {
  public var open: @MainActor @Sendable (PermissionKind) -> Void
  /// Quits Freefall and opens it again. Screen Recording takes effect only after a relaunch.
  public var relaunch: @MainActor @Sendable () -> Void

  public init(
    open: @escaping @MainActor @Sendable (PermissionKind) -> Void,
    relaunch: @escaping @MainActor @Sendable () -> Void
  ) {
    self.open = open
    self.relaunch = relaunch
  }
}

extension PermissionGuideClient: DependencyKey {
  public static var liveValue: PermissionGuideClient {
    PermissionGuideClient(
      open: { kind in
        NSWorkspace.shared.open(kind.settingsURL)
        if kind.acceptsDraggedApp {
          PermissionHelperController.shared.show(kind)
        }
      },
      relaunch: { AppRelauncher.relaunch() })
  }

  public static var testValue: PermissionGuideClient {
    PermissionGuideClient(open: { _ in }, relaunch: {})
  }
}

extension DependencyValues {
  public var permissionGuide: PermissionGuideClient {
    get { self[PermissionGuideClient.self] }
    set { self[PermissionGuideClient.self] = newValue }
  }
}

enum AppRelauncher {
  /// Whether Freefall runs from an app bundle, which is what macOS grants permissions to.
  static var canRelaunch: Bool {
    Bundle.main.bundleURL.pathExtension == "app"
  }

  /// Opens the bundle again once this process has exited, then quits.
  @MainActor
  static func relaunch() {
    guard canRelaunch else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
      "relaunch", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundleURL.path,
    ]
    do {
      try process.run()
    } catch {
      return
    }
    NSApplication.shared.terminate(nil)
  }
}

extension PermissionKind {
  var symbol: String {
    switch self {
    case .screenRecording: return "rectangle.dashed.badge.record"
    case .accessibility: return "accessibility"
    case .inputMonitoring: return "keyboard"
    case .microphone: return "mic"
    }
  }

  /// What to do in System Settings, once Freefall is in the list (or to get it there).
  var settingsSteps: String {
    if acceptsDraggedApp {
      return "Drag Freefall into the list, then turn its switch on."
    }
    return "Turn Freefall's switch on in the list."
  }
}
