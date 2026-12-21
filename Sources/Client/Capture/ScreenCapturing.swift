import CommandLanguage
import Engine
import Foundation

/// Something that can see the screen. The real one is `ScreenCaptureClient`; tests use `SyntheticScreen`.
public protocol ScreenCapturing: Sendable {
  /// How picture coordinates map to the screen. Valid once `prepare()` or `start()` has returned.
  var geometry: ScreenGeometry { get }
  /// Resolves the display and its geometry without capturing yet, so the overlay can be placed first.
  func prepare() async throws -> ScreenGeometry
  /// Begins capturing. Frames arrive newest-first-wins: a slow consumer drops old frames, never blocks capture.
  func start() async throws -> AsyncStream<Frame>
  func stop() async
  /// A native-resolution crop of `rect` (picture coordinates), for the `zoom` command.
  func captureZoom(_ rect: PictureRect) async throws -> Frame
}

public enum CaptureError: Error, Hashable, LocalizedError, Sendable {
  case permissionDenied
  case noDisplay
  case invalidRegion
  case notRunning
  case imageConversionFailed

  public var errorDescription: String? {
    switch self {
    case .permissionDenied: return "Screen Recording permission is needed to see the screen."
    case .noDisplay: return "No display is available to capture."
    case .invalidRegion: return "The zoom region is outside the screen."
    case .notRunning: return "Screen capture is not running."
    case .imageConversionFailed: return "Could not read the captured image."
    }
  }
}
