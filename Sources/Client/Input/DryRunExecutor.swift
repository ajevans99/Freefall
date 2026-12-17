import CommandLanguage
import Dependencies
import Foundation

/// An executor that posts nothing. Instead it shows on the overlay what it *would* do, so a new
/// backend or prompt can be watched safely.
public struct DryRunExecutor: InputExecuting {
  private let overlay: any OverlayPresenting

  public init(overlay: any OverlayPresenting) {
    self.overlay = overlay
  }

  public func perform(_ command: Command, geometry: ScreenGeometry) async throws {
    @Dependency(\.continuousClock) var clock
    if let (point, text) = Self.preview(of: command) {
      await overlay.apply(.label(.init(at: point, text: text, color: .gray)))
    }
    try await clock.sleep(for: .milliseconds(30))
  }

  public func releaseAll() async {}

  static func preview(of command: Command) -> (PicturePoint, String)? {
    switch command {
    case .move(.absolute(let point)): return (point, "move")
    case .click(let click):
      return click.at.map { ($0, click.count > 1 ? "\(click.button.rawValue) ×\(click.count)" : "click") }
    case .drag(let drag): return (drag.to, "drag")
    case .scroll(let scroll): return scroll.at.map { ($0, "scroll") }
    default: return nil
    }
  }
}
