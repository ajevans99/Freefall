import CommandLanguage

/// Where overlay commands and the confirm countdown are shown.
public protocol OverlayPresenting: Sendable {
  /// Puts the overlay window over the captured display.
  func show(on geometry: ScreenGeometry) async
  func hide() async
  /// Applies a `label`, `pen`, `mark` or `clear` command.
  func apply(_ command: Command) async
  func beginConfirm(label: String, milliseconds: Int, target: PicturePoint?) async
  func endConfirm() async
  /// Removes everything, including any countdown.
  func clear() async
}
