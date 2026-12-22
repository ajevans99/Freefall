import AppKit
import Client
import Observation
import SwiftUI

/// Shows the command bar in a floating panel that doesn't take focus from other apps unless you type
/// in it. While a task runs the panel lets clicks through and gives up the keyboard, because the
/// model can't see Freefall's own windows and would otherwise click or type into it. While you move
/// the mouse Freefall holds its actions, so then the bar takes clicks again.
@MainActor
public final class CommandBarController: NSObject, NSWindowDelegate {
  private let model: AppModel
  private var actions = WindowActions()
  private var panel: CommandBarPanel?
  private var hosting: NSHostingView<CommandBarView>?
  private var hotkey: GlobalHotkey?
  private var focusRequests = 0
  private var isPlacing = false
  /// Where the middle of the bar's bottom edge sits, in screen coordinates.
  private var anchor: CGPoint?

  private static let anchorKey = "io.github.ajevans99.Freefall.commandBarAnchor"

  public init(model: AppModel) {
    self.model = model
    super.init()
  }

  /// Called once at launch.
  public func start() {
    let hotkey = GlobalHotkey(shortcut: .commandBar) { [weak self] in
      Task { @MainActor in self?.hotkeyPressed() }
    }
    model.commandBarShortcut = hotkey.register() ? hotkey.shortcut.display : nil
    self.hotkey = hotkey
    anchor = UserDefaults.standard.string(forKey: Self.anchorKey).map(NSPointFromString)
    Task { await model.task() }
    Task { [weak self, model] in
      for await state in Observations({ (model.isCommandBarShown, model.isTaskRunning, model.isPointerBusy) }) {
        self?.sync(shown: state.0, running: state.1, pointerBusy: state.2)
      }
    }
    if !model.needsSetup { show() }
  }

  func connect(_ actions: WindowActions) {
    self.actions = actions
    hosting?.rootView = rootView
  }

  /// Shows the bar and puts the cursor in it, unless a task is running.
  public func show() {
    if model.isCommandBarShown, let panel, panel.isVisible {
      if !model.isTaskRunning { focus(panel) }
    } else {
      model.isCommandBarShown = true
    }
  }

  private func hotkeyPressed() {
    guard model.isCommandBarShown, let panel, panel.isVisible else {
      show()
      return
    }
    if panel.isKeyWindow || model.isTaskRunning {
      model.isCommandBarShown = false
    } else {
      focus(panel)
    }
  }

  private func sync(shown: Bool, running: Bool, pointerBusy: Bool) {
    guard shown else {
      panel?.orderOut(nil)
      return
    }
    let panel = self.panel ?? makePanel()
    self.panel = panel
    let appearing = !panel.isVisible
    if appearing { model.refreshPermissions() }
    panel.ignoresMouseEvents = running && !pointerBusy
    panel.alphaValue = running ? 0.9 : 1
    if appearing { place(panel) }
    if running {
      // Give the keyboard back to the app the task is working in.
      if panel.isKeyWindow { panel.orderOut(nil) }
      panel.orderFrontRegardless()
      if NSApplication.shared.isActive { NSApplication.shared.deactivate() }
    } else if appearing {
      focus(panel)
    }
  }

  private func focus(_ panel: NSPanel) {
    panel.makeKeyAndOrderFront(nil)
    focusRequests += 1
    hosting?.rootView = rootView
  }

  private var rootView: CommandBarView {
    CommandBarView(
      model: model, actions: actions, focusRequests: focusRequests,
      onSizeChange: { [weak self] size in self?.resize(to: size) })
  }

  private func makePanel() -> CommandBarPanel {
    let panel = CommandBarPanel(
      contentRect: CGRect(x: 0, y: 0, width: 668, height: 80),
      styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered,
      defer: false)
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    let hosting = NSHostingView(rootView: rootView)
    hosting.sizingOptions = []
    panel.contentView = hosting
    self.hosting = hosting
    return panel
  }

  private func resize(to size: CGSize) {
    guard let panel, size.width > 0, size.height > 0 else { return }
    let anchor = currentAnchor()
    let frame = CGRect(
      x: anchor.x - size.width / 2, y: anchor.y, width: size.width, height: size.height)
    guard frame.integral != panel.frame.integral else { return }
    isPlacing = true
    panel.setFrame(frame, display: true)
    isPlacing = false
  }

  private func place(_ panel: NSPanel) {
    guard let hosting else { return }
    resize(to: hosting.fittingSize)
  }

  /// The saved spot if it's still on a screen, otherwise just above the Dock on the main screen.
  private func currentAnchor() -> CGPoint {
    if let anchor, NSScreen.screens.contains(where: { $0.frame.insetBy(dx: 0, dy: -1).contains(anchor) }) {
      return anchor
    }
    let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    return CGPoint(x: screen.midX, y: screen.minY + 24)
  }

  public func windowDidMove(_ notification: Notification) {
    guard !isPlacing, let panel else { return }
    let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY)
    self.anchor = anchor
    UserDefaults.standard.set(NSStringFromPoint(anchor), forKey: Self.anchorKey)
  }
}

private final class CommandBarPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}
