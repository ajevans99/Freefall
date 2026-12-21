import AppKit
import CommandLanguage
import Dependencies
import Observation
import SwiftUI

/// Owns the transparent, click-through window that shows the model's labels and ink and the confirm
/// countdown, and applies overlay commands to an `OverlayModel`.
@MainActor
@Observable
public final class OverlayController: OverlayPresenting {
  public private(set) var model = OverlayModel()
  public private(set) var picture = PictureSize(width: 1, height: 1)

  @ObservationIgnored @Dependency(\.date.now) private var now
  @ObservationIgnored private var panel: NSPanel?
  @ObservationIgnored private var pruneTask: Task<Void, Never>?

  public init() {}

  public var isVisible: Bool { panel?.isVisible ?? false }

  /// Puts the overlay over the display that `geometry` describes.
  public func show(on geometry: ScreenGeometry) {
    picture = geometry.picture
    let panel = self.panel ?? makePanel()
    self.panel = panel
    if let screen = NSScreen.screen(matching: geometry.display) {
      panel.setFrame(screen.frame, display: true)
    } else {
      panel.setFrame(NSScreen.main?.frame ?? .zero, display: true)
    }
    panel.orderFrontRegardless()
  }

  public func hide() {
    pruneTask?.cancel()
    pruneTask = nil
    model.clear()
    panel?.orderOut(nil)
  }

  // MARK: - OverlayPresenting

  public func apply(_ command: Command) {
    model.apply(command, now: now)
    schedulePrune()
  }

  public func beginConfirm(label: String, milliseconds: Int, target: PicturePoint?) {
    model.beginConfirm(label: label, milliseconds: milliseconds, target: target, now: now)
  }

  public func endConfirm() {
    model.endConfirm()
  }

  public func clear() {
    model.clear()
  }

  // MARK: - Window

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.level = .screenSaver
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    let host = NSHostingView(rootView: OverlayView(controller: self))
    host.sizingOptions = []
    panel.contentView = host
    return panel
  }

  private func schedulePrune() {
    guard pruneTask == nil else { return }
    pruneTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self else { return }
        self.model.prune(now: self.now)
        if self.model.labels.isEmpty && self.model.strokes.isEmpty && self.model.marks.isEmpty {
          self.pruneTask = nil
          return
        }
      }
    }
  }
}

extension NSScreen {
  /// The screen whose bounds, in global top-left-origin points, are `bounds`.
  static func screen(matching bounds: CGRect) -> NSScreen? {
    screens.first { screen in
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return false }
      return CGDisplayBounds(CGDirectDisplayID(number.uint32Value)) == bounds
    }
  }
}
