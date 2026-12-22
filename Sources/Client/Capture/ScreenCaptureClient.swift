import CommandLanguage
import CoreGraphics
import CoreMedia
import CoreVideo
import Dependencies
import Engine
import Foundation
import ScreenCaptureKit
import os

private let log = FreefallLog.logger(.capture)

/// Captures the main display with ScreenCaptureKit, scaled to picture size, and hands out raw BGRA frames.
///
/// Freefall's own windows (overlay, main window) are excluded so the model never sees its own ink.
/// Requires the Screen Recording permission.
public final class ScreenCaptureClient: NSObject, ScreenCapturing, SCStreamOutput, SCStreamDelegate,
  @unchecked Sendable
{
  public struct Options: Hashable, Sendable {
    /// The longer edge of the picture the model sees, in pixels.
    public var maxLongEdge: Int
    public var framesPerSecond: Int
    /// The longer edge of a `zoom` crop, in pixels.
    public var maxZoomLongEdge: Int

    public init(maxLongEdge: Int = 1280, framesPerSecond: Int = 10, maxZoomLongEdge: Int = 1280) {
      self.maxLongEdge = maxLongEdge
      self.framesPerSecond = framesPerSecond
      self.maxZoomLongEdge = maxZoomLongEdge
    }
  }

  private struct State {
    var stream: SCStream?
    var filter: SCContentFilter?
    var geometry = ScreenGeometry(
      picture: PictureSize(width: 1, height: 1), display: CGRect(x: 0, y: 0, width: 1, height: 1))
    var continuation: AsyncStream<Frame>.Continuation?
    var nextFrameID = 1
  }

  @Dependency(\.date.now) private var now

  /// ScreenCaptureKit objects are not `Sendable`, so the state lives behind a plain lock.
  private final class Storage: @unchecked Sendable {
    private let lock = NSLock()
    private var value = State()

    func withState<Result>(_ body: (inout State) -> Result) -> Result {
      lock.lock()
      defer { lock.unlock() }
      return body(&value)
    }
  }

  private let options: Options
  private let state = Storage()
  private let queue = DispatchQueue(label: "Freefall.ScreenCapture", qos: .userInteractive)

  public init(options: Options = Options()) {
    self.options = options
    super.init()
  }

  public var geometry: ScreenGeometry { state.withState { $0.geometry } }

  public func prepare() async throws -> ScreenGeometry {
    guard CGPreflightScreenCaptureAccess() else {
      log.error("Screen Recording is not allowed")
      _ = CGRequestScreenCaptureAccess()
      throw CaptureError.permissionDenied
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let display = try Self.mainDisplay(in: content)
    let bounds = CGDisplayBounds(display.displayID)
    let scale = Self.pointPixelScale(of: display)
    let picture = ScreenGeometry.pictureSize(
      displayPoints: bounds.size, nativeScale: scale, maxLongEdge: options.maxLongEdge)
    let geometry = ScreenGeometry(picture: picture, display: bounds, nativeScale: scale)
    state.withState { $0.geometry = geometry }
    return geometry
  }

  public func start() async throws -> AsyncStream<Frame> {
    await stop()
    let geometry = try await prepare()

    // Queried again, now that the overlay window exists, so our own windows can be excluded.
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let display = try Self.mainDisplay(in: content)
    let ownProcess = ProcessInfo.processInfo.processIdentifier
    let ownApps = content.applications.filter { $0.processID == ownProcess }
    let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

    let configuration = SCStreamConfiguration()
    configuration.width = Int(geometry.picture.width)
    configuration.height = Int(geometry.picture.height)
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = true
    configuration.capturesAudio = false
    configuration.queueDepth = 3
    configuration.minimumFrameInterval = CMTime(
      value: 1, timescale: CMTimeScale(max(1, options.framesPerSecond)))

    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

    let (frames, continuation) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingNewest(2))
    state.withState { state in
      state.stream = stream
      state.filter = filter
      state.continuation = continuation
    }
    try await stream.startCapture()
    log.info(
      "capturing display \(display.displayID, privacy: .public) at \(Int(geometry.picture.width), privacy: .public)×\(Int(geometry.picture.height), privacy: .public) (scale \(geometry.nativeScale, privacy: .public)), up to \(self.options.framesPerSecond, privacy: .public) fps, excluding \(ownApps.count, privacy: .public) Freefall app(s)"
    )
    return frames
  }

  private static func mainDisplay(in content: SCShareableContent) throws -> SCDisplay {
    let mainID = CGMainDisplayID()
    guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first
    else { throw CaptureError.noDisplay }
    return display
  }

  /// Native pixels per point of a display.
  private static func pointPixelScale(of display: SCDisplay) -> Double {
    guard let mode = CGDisplayCopyDisplayMode(display.displayID), mode.width > 0 else { return 1 }
    return max(1, Double(mode.pixelWidth) / Double(mode.width))
  }

  public func stop() async {
    let (stream, continuation) = state.withState { state -> (SCStream?, AsyncStream<Frame>.Continuation?) in
      defer {
        state.stream = nil
        state.continuation = nil
      }
      return (state.stream, state.continuation)
    }
    continuation?.finish()
    if stream != nil { log.info("capture stopped") }
    try? await stream?.stopCapture()
  }

  public func captureZoom(_ rect: PictureRect) async throws -> Frame {
    let (filter, geometry) = state.withState { ($0.filter, $0.geometry) }
    guard let filter else { throw CaptureError.notRunning }
    let region = geometry.displayRelativeRect(for: rect)
    guard region.width >= 1, region.height >= 1 else { throw CaptureError.invalidRegion }

    let nativeWidth = region.width * geometry.nativeScale
    let nativeHeight = region.height * geometry.nativeScale
    let factor = min(1, Double(options.maxZoomLongEdge) / max(nativeWidth, nativeHeight))
    let width = max(1, Int((nativeWidth * factor).rounded()))
    let height = max(1, Int((nativeHeight * factor).rounded()))

    let configuration = SCStreamConfiguration()
    configuration.sourceRect = region
    configuration.width = width
    configuration.height = height
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = true

    log.debug("zoom of \(rect.x, privacy: .public) \(rect.y, privacy: .public) \(rect.width, privacy: .public) \(rect.height, privacy: .public) at \(width, privacy: .public)×\(height, privacy: .public)")
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: configuration)
    let capturedAt = now
    guard let bytes = Self.bgraBytes(of: image, width: width, height: height) else {
      throw CaptureError.imageConversionFailed
    }
    let id = state.withState { state -> FrameID in
      defer { state.nextFrameID += 1 }
      return FrameID(state.nextFrameID)
    }
    return Frame(
      id: id, kind: .zoom(rect), capturedAt: capturedAt, width: width, height: height, bgra: bytes)
  }

  // MARK: - SCStreamOutput

  public func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sampleBuffer.isValid else { return }
    // Only frames with new pixels carry a status of `.complete`; idle and blank frames are skipped.
    guard
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let rawStatus = attachments.first?[.status] as? Int,
      SCFrameStatus(rawValue: rawStatus) == .complete,
      let pixelBuffer = sampleBuffer.imageBuffer
    else { return }

    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    let bytes = Data(bytes: base, count: bytesPerRow * height)

    // The sample's timestamp is on the host clock; its age tells us when the pixels were really captured.
    let age = CMTimeGetSeconds(
      CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), sampleBuffer.presentationTimeStamp))
    let capturedAt = now.addingTimeInterval(-min(max(age.isFinite ? age : 0, 0), 2))

    let (continuation, id) = state.withState { state -> (AsyncStream<Frame>.Continuation?, FrameID) in
      defer { state.nextFrameID += 1 }
      return (state.continuation, FrameID(state.nextFrameID))
    }
    continuation?.yield(
      Frame(
        id: id, kind: .screen, capturedAt: capturedAt, width: width, height: height,
        bytesPerRow: bytesPerRow, bgra: bytes))
  }

  // MARK: - SCStreamDelegate

  public func stream(_ stream: SCStream, didStopWithError error: any Error) {
    log.error("capture stopped with an error: \(error.localizedDescription, privacy: .public)")
    let continuation = state.withState { state -> AsyncStream<Frame>.Continuation? in
      defer { state.continuation = nil }
      return state.continuation
    }
    continuation?.finish()
  }

  // MARK: - Pixels

  private static func bgraBytes(of image: CGImage, width: Int, height: Int) -> Data? {
    let bytesPerRow = width * 4
    var bytes = Data(count: bytesPerRow * height)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return false }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn ? bytes : nil
  }
}
