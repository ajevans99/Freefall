import AppKit
import SwiftUI

/// Puts an app bundle on the drag pasteboard the way Finder does, so System Settings' privacy lists
/// accept the drop. Approach from PermissionFlow (github.com/jaywcjlove/PermissionFlow, MIT).
final class AppBundleDragItem: NSObject, NSPasteboardWriting {
  static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
  static let promisedFileURLType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")

  let url: URL

  init(url: URL) {
    self.url = url
  }

  /// The app that is running: the bundle macOS checks permissions against.
  static func runningApp() -> AppBundleDragItem {
    AppBundleDragItem(url: Bundle.main.bundleURL)
  }

  func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    [.fileURL, .URL, Self.promisedFileURLType, Self.filenamesType, .string]
  }

  func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    switch type {
    case .fileURL, .URL, Self.promisedFileURLType: return url.absoluteString
    case Self.filenamesType: return [url.path]
    case .string: return url.path
    default: return nil
    }
  }
}

/// A transparent area that starts dragging an app bundle once the mouse moves a few points.
final class AppBundleDragSourceView: NSView, NSDraggingSource {
  var url: URL
  var onDragChanged: (Bool) -> Void
  private var mouseDownAt: NSPoint?

  init(url: URL, onDragChanged: @escaping (Bool) -> Void) {
    self.url = url
    self.onDragChanged = onDragChanged
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .openHand)
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    mouseDownAt = convert(event.locationInWindow, from: nil)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = mouseDownAt else { return }
    let point = convert(event.locationInWindow, from: nil)
    guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
    mouseDownAt = nil

    let item = NSDraggingItem(pasteboardWriter: AppBundleDragItem(url: url))
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    let size = NSSize(width: 56, height: 56)
    item.setDraggingFrame(
      NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
      contents: icon)
    let session = beginDraggingSession(with: [item], event: event, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = true
    session.draggingFormation = .none
  }

  override func mouseUp(with event: NSEvent) {
    mouseDownAt = nil
  }

  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    .copy
  }

  func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
    onDragChanged(true)
  }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    onDragChanged(false)
  }
}

struct AppBundleDragSource: NSViewRepresentable {
  var url: URL
  var onDragChanged: (Bool) -> Void

  func makeNSView(context: Context) -> AppBundleDragSourceView {
    AppBundleDragSourceView(url: url, onDragChanged: onDragChanged)
  }

  func updateNSView(_ view: AppBundleDragSourceView, context: Context) {
    view.url = url
    view.onDragChanged = onDragChanged
    view.window?.invalidateCursorRects(for: view)
  }
}

/// Freefall's icon, ready to drag into a System Settings privacy list.
struct AppBundleTile: View {
  var url = Bundle.main.bundleURL
  var hint = "Drag into the list"
  var onDragChanged: (Bool) -> Void = { _ in }

  @State private var isDragging = false

  private var isAppBundle: Bool { url.pathExtension == "app" }

  var body: some View {
    HStack(spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
        .resizable()
        .frame(width: 44, height: 44)
        .opacity(isDragging ? 0.4 : 1)
      VStack(alignment: .leading, spacing: 2) {
        Text(isAppBundle ? url.deletingPathExtension().lastPathComponent : "Freefall")
          .font(.headline)
        Text(isAppBundle ? hint : "Open Freefall.app to drag it (see scripts/bundle.sh)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if isAppBundle {
        Image(systemName: "hand.draw")
          .foregroundStyle(.secondary)
      }
    }
    .padding(10)
    .background(.background.secondary, in: .rect(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12)
        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        .foregroundStyle(isDragging ? Color.accentColor : .secondary.opacity(0.5))
    }
    .overlay {
      if isAppBundle {
        AppBundleDragSource(url: url) { dragging in
          isDragging = dragging
          onDragChanged(dragging)
        }
      }
    }
    .help(isAppBundle ? "Drag Freefall into the list in System Settings" : "")
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Freefall app. Drag into the System Settings list.")
  }
}
