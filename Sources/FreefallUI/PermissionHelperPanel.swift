import AppKit
import Client
import Dependencies
import Observation
import SwiftUI

/// Where to put the helper panel: beside the System Settings window if there's room, otherwise below
/// it or inside its lower corner, and always on screen. Cocoa coordinates (origin at the bottom left).
enum HelperPanelPlacement {
  static func frame(
    size: CGSize, beside window: CGRect?, screens: [CGRect], gap: CGFloat = 16
  ) -> CGRect {
    guard let window else {
      let screen = screens.first ?? CGRect(origin: .zero, size: size)
      return clamp(
        CGRect(
          x: screen.midX - size.width / 2, y: screen.minY + screen.height * 0.3, width: size.width,
          height: size.height),
        to: screen)
    }
    let screen =
      screens.max { window.intersection($0).area < window.intersection($1).area }
      .flatMap { window.intersects($0) ? $0 : nil }
      ?? screens.first ?? window
    // Level with the top of the privacy list, below the window's toolbar.
    let top = window.maxY - 60 - size.height
    let candidates = [
      CGRect(x: window.maxX + gap, y: top, width: size.width, height: size.height),
      CGRect(x: window.minX - gap - size.width, y: top, width: size.width, height: size.height),
      CGRect(
        x: window.midX - size.width / 2, y: window.minY - gap - size.height, width: size.width,
        height: size.height),
    ]
    if let fitting = candidates.first(where: { screen.contains($0) }) {
      return fitting
    }
    let inside = CGRect(
      x: window.maxX - gap - size.width, y: window.minY + gap, width: size.width, height: size.height)
    return clamp(inside, to: screen)
  }

  static func clamp(_ rect: CGRect, to screen: CGRect) -> CGRect {
    var rect = rect
    rect.origin.x = min(max(rect.minX, screen.minX), screen.maxX - rect.width)
    rect.origin.y = min(max(rect.minY, screen.minY), screen.maxY - rect.height)
    return rect
  }

  /// The window server measures from the top left of the main display; Cocoa from the bottom left.
  static func cocoaRect(fromWindowServer rect: CGRect, mainScreenHeight: CGFloat) -> CGRect {
    CGRect(
      x: rect.minX, y: mainScreenHeight - rect.maxY, width: rect.width, height: rect.height)
  }
}

extension CGRect {
  fileprivate var area: CGFloat { isNull ? 0 : width * height }
}

/// Finds the System Settings window from the window server's list, which needs no permission.
enum SystemSettingsWindowLocator {
  static let bundleIdentifier = "com.apple.systempreferences"

  static var isRunning: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
  }

  /// The largest on-screen System Settings window, in Cocoa coordinates.
  static func frame() -> CGRect? {
    let pids = Set(
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        .map(\.processIdentifier))
    guard
      !pids.isEmpty,
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
      let mainHeight = NSScreen.screens.first?.frame.height
    else { return nil }
    let frames = windows.compactMap { info -> CGRect? in
      guard
        let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
        (info[kCGWindowLayer as String] as? Int) == 0,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
        rect.width > 300, rect.height > 200
      else { return nil }
      return rect
    }
    guard let largest = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
      return nil
    }
    return HelperPanelPlacement.cocoaRect(fromWindowServer: largest, mainScreenHeight: mainHeight)
  }
}

@MainActor
@Observable
final class PermissionHelperState {
  var kind = PermissionKind.screenRecording
  var granted = false
  var isDragging = false
}

/// A small floating panel that sits beside System Settings with Freefall's icon to drag into the
/// privacy list. It follows the Settings window, and goes away once the permission is granted or
/// System Settings quits.
@MainActor
final class PermissionHelperController {
  static let shared = PermissionHelperController()

  private let state = PermissionHelperState()
  private var panel: NSPanel?
  private var hosting: NSHostingView<PermissionHelperView>?
  private var poll: Task<Void, Never>?
  private var sawSettings = false
  @Dependency(\.permissions) private var permissions

  func show(_ kind: PermissionKind) {
    state.kind = kind
    state.granted = permissions.current().isGranted(kind)
    state.isDragging = false
    sawSettings = false
    let panel = self.panel ?? makePanel()
    self.panel = panel
    place(panel, animate: false)
    panel.orderFrontRegardless()
    poll?.cancel()
    poll = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        self?.tick()
      }
    }
  }

  func close() {
    poll?.cancel()
    poll = nil
    panel?.orderOut(nil)
  }

  private func tick() {
    guard let panel else { return }
    if !state.granted, permissions.current().isGranted(state.kind) {
      state.granted = true
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(1.5))
        guard let self, self.state.granted else { return }
        self.close()
      }
    }
    let running = SystemSettingsWindowLocator.isRunning
    if running { sawSettings = true }
    if sawSettings, !running {
      close()
      return
    }
    panel.ignoresMouseEvents = state.isDragging
    panel.alphaValue = state.isDragging ? 0.35 : 1
    place(panel, animate: true)
  }

  private func place(_ panel: NSPanel, animate: Bool) {
    guard let hosting else { return }
    let size = hosting.fittingSize
    let frame = HelperPanelPlacement.frame(
      size: size, beside: SystemSettingsWindowLocator.frame(),
      screens: NSScreen.screens.map(\.visibleFrame))
    guard frame.integral != panel.frame.integral else { return }
    panel.setFrame(frame, display: true, animate: animate && panel.isVisible)
  }

  private func makePanel() -> NSPanel {
    let panel = HelperPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    let hosting = NSHostingView(
      rootView: PermissionHelperView(state: state, close: { [weak self] in self?.close() }))
    panel.contentView = hosting
    self.hosting = hosting
    return panel
  }
}

private final class HelperPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

struct PermissionHelperView: View {
  let state: PermissionHelperState
  let close: () -> Void
  @Dependency(\.permissionGuide) private var guide

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: state.kind.symbol)
          .font(.title3)
          .foregroundStyle(.tint)
        Text("Allow Freefall in \(state.kind.title)")
          .font(.headline)
        Spacer(minLength: 8)
        Button(action: close) {
          Image(systemName: "xmark")
            .font(.caption.bold())
        }
        .buttonStyle(.borderless)
        .help("Close")
      }
      if state.granted {
        Label("Allowed. You can close System Settings.", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
      } else {
        Text(state.kind.settingsSteps)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        AppBundleTile(onDragChanged: { state.isDragging = $0 })
        if state.kind == .screenRecording {
          HStack {
            Text("Already on? It takes effect after a relaunch.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Relaunch") { guide.relaunch() }
              .controlSize(.small)
              .disabled(!AppRelauncher.canRelaunch)
          }
        }
      }
    }
    .padding(16)
    .frame(width: 320)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .padding(8)
  }
}
