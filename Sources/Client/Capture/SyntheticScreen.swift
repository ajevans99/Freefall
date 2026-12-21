import CommandLanguage
import CoreGraphics
import Dependencies
import Engine
import Foundation
import Synchronization

/// A fake screen for tests, previews and dry runs without permissions. Frames are flat colors that
/// the caller pushes with `emit`, so a test controls exactly when "the screen changes".
public final class SyntheticScreen: ScreenCapturing, Sendable {
  private struct State {
    var continuation: AsyncStream<Frame>.Continuation?
    var nextFrameID = 1
    var zoomRequests: [PictureRect] = []
  }

  public let geometry: ScreenGeometry
  private let date: DateGenerator
  private let state = Mutex(State())

  public init(
    picture: PictureSize = PictureSize(width: 192, height: 108),
    display: CGRect = CGRect(x: 0, y: 0, width: 1536, height: 864)
  ) {
    self.geometry = ScreenGeometry(picture: picture, display: display)
    @Dependency(\.date) var date
    self.date = date
  }

  public var zoomRequests: [PictureRect] { state.withLock { $0.zoomRequests } }

  public func prepare() async throws -> ScreenGeometry { geometry }

  public func start() async throws -> AsyncStream<Frame> {
    let (frames, continuation) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingNewest(2))
    state.withLock { $0.continuation = continuation }
    emit(shade: 0)
    return frames
  }

  public func stop() async {
    let continuation = state.withLock { state -> AsyncStream<Frame>.Continuation? in
      defer { state.continuation = nil }
      return state.continuation
    }
    continuation?.finish()
  }

  /// Pushes a flat-color screen frame. A different `shade` counts as the screen changing.
  public func emit(shade: UInt8) {
    let (continuation, id) = state.withLock { state -> (AsyncStream<Frame>.Continuation?, FrameID) in
      defer { state.nextFrameID += 1 }
      return (state.continuation, FrameID(state.nextFrameID))
    }
    continuation?.yield(
      .solid(
        id: id, capturedAt: date.now, width: Int(geometry.picture.width), height: Int(geometry.picture.height),
        blue: shade, green: shade, red: shade))
  }

  public func captureZoom(_ rect: PictureRect) async throws -> Frame {
    let id = state.withLock { state -> FrameID in
      state.zoomRequests.append(rect)
      defer { state.nextFrameID += 1 }
      return FrameID(state.nextFrameID)
    }
    return .solid(id: id, kind: .zoom(rect), capturedAt: date.now, width: 64, height: 64, blue: 200)
  }
}
