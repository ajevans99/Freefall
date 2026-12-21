import CommandLanguage
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One screenshot as raw 8-bit BGRA pixels, already scaled to the size the model sees ("picture space").
///
/// Frames cross the client/engine boundary as plain bytes: no `CVPixelBuffer`, `CGImage` or video
/// codec, so the engine can live in another process later. JPEG encoding only happens when a
/// backend actually needs it (see `jpegData(quality:)`).
public struct Frame: Hashable, Sendable, Codable {
  public enum Kind: Hashable, Sendable, Codable {
    /// The whole captured display, scaled to picture size.
    case screen
    /// A native-resolution crop requested with `zoom`; `rect` is in picture coordinates.
    case zoom(PictureRect)
  }

  public var id: FrameID
  public var kind: Kind
  /// When the pixels were captured, on the wall clock (see `Dependencies.date`).
  public var capturedAt: Date
  public var width: Int
  public var height: Int
  public var bytesPerRow: Int
  public var bgra: Data

  public init(
    id: FrameID,
    kind: Kind = .screen,
    capturedAt: Date,
    width: Int,
    height: Int,
    bytesPerRow: Int? = nil,
    bgra: Data
  ) {
    self.id = id
    self.kind = kind
    self.capturedAt = capturedAt
    self.width = width
    self.height = height
    self.bytesPerRow = bytesPerRow ?? width * 4
    self.bgra = bgra
  }

  public var size: PictureSize {
    PictureSize(width: Double(width), height: Double(height))
  }

  public var isValid: Bool {
    width > 0 && height > 0 && bytesPerRow >= width * 4 && bgra.count >= bytesPerRow * height
  }
}

extension Frame {
  /// A flat-color frame. Useful for tests, demos and placeholders.
  public static func solid(
    id: FrameID,
    kind: Kind = .screen,
    capturedAt: Date = Date(timeIntervalSince1970: 0),
    width: Int = 192,
    height: Int = 108,
    blue: UInt8 = 0,
    green: UInt8 = 0,
    red: UInt8 = 0
  ) -> Frame {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for pixel in 0..<(width * height) {
      bytes[pixel * 4] = blue
      bytes[pixel * 4 + 1] = green
      bytes[pixel * 4 + 2] = red
    }
    return Frame(
      id: id, kind: kind, capturedAt: capturedAt, width: width, height: height, bgra: Data(bytes))
  }

  /// A copy with a filled rectangle drawn in picture pixels.
  public func filling(
    _ rect: PictureRect, blue: UInt8, green: UInt8, red: UInt8, id: FrameID? = nil
  ) -> Frame {
    var copy = self
    if let id { copy.id = id }
    var bytes = [UInt8](bgra)
    let x0 = max(0, Int(rect.x))
    let y0 = max(0, Int(rect.y))
    let x1 = min(width, Int(rect.x + rect.width))
    let y1 = min(height, Int(rect.y + rect.height))
    if x0 < x1, y0 < y1 {
      for y in y0..<y1 {
        for x in x0..<x1 {
          let offset = y * bytesPerRow + x * 4
          bytes[offset] = blue
          bytes[offset + 1] = green
          bytes[offset + 2] = red
          bytes[offset + 3] = 255
        }
      }
    }
    copy.bgra = Data(bytes)
    return copy
  }

  /// The pixels as an image, for previews and for JPEG encoding. Returns `nil` if the buffer is malformed.
  public var cgImage: CGImage? {
    guard isValid, let provider = CGDataProvider(data: bgra as CFData) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: bytesPerRow,
      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    )
  }

  /// JPEG bytes for cloud backends. Returns `nil` if the pixel buffer is malformed.
  public func jpegData(quality: Double = 0.7) -> Data? {
    guard let image = cgImage else { return nil }
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }
}
