import CommandLanguage
import CoreGraphics
import Foundation

/// Maps between "picture space" (the downscaled screenshot the model sees) and global screen
/// points (the coordinate space of `CGEvent`: origin at the top-left of the main display, y down).
public struct ScreenGeometry: Hashable, Sendable {
  public var picture: PictureSize
  /// The captured display's bounds in global screen points.
  public var display: CGRect
  /// Native pixels per point (2 on a Retina display).
  public var nativeScale: Double

  public init(picture: PictureSize, display: CGRect, nativeScale: Double = 1) {
    self.picture = picture
    self.display = display
    self.nativeScale = nativeScale
  }

  /// The screen point for a picture point, clamped to stay inside the display.
  public func screenPoint(for point: PicturePoint) -> CGPoint {
    guard picture.width > 0, picture.height > 0 else { return display.origin }
    let fx = min(max(point.x / picture.width, 0), 1)
    let fy = min(max(point.y / picture.height, 0), 1)
    return CGPoint(
      x: min(display.minX + fx * display.width, display.maxX - 1),
      y: min(display.minY + fy * display.height, display.maxY - 1)
    )
  }

  /// A screen point moved by an offset expressed in picture pixels, clamped to the display.
  public func screenPoint(from origin: CGPoint, offsetDX dx: Double, dy: Double) -> CGPoint {
    guard picture.width > 0, picture.height > 0 else { return origin }
    let moved = CGPoint(
      x: origin.x + dx * display.width / picture.width,
      y: origin.y + dy * display.height / picture.height
    )
    return clamped(moved)
  }

  public func clamped(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(max(point.x, display.minX), display.maxX - 1),
      y: min(max(point.y, display.minY), display.maxY - 1)
    )
  }

  public func picturePoint(for point: CGPoint) -> PicturePoint {
    guard display.width > 0, display.height > 0 else { return PicturePoint(x: 0, y: 0) }
    return PicturePoint(
      x: (point.x - display.minX) * picture.width / display.width,
      y: (point.y - display.minY) * picture.height / display.height
    )
  }

  /// A picture-space rectangle as a rectangle in display-relative points (origin at the display's top-left).
  public func displayRelativeRect(for rect: PictureRect) -> CGRect {
    guard picture.width > 0, picture.height > 0 else { return .zero }
    let sx = display.width / picture.width
    let sy = display.height / picture.height
    let clamped = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
      .intersection(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
    guard !clamped.isNull else { return .zero }
    return CGRect(
      x: clamped.minX * sx, y: clamped.minY * sy, width: clamped.width * sx, height: clamped.height * sy)
  }

  /// The picture size for a display: native pixels, scaled down so the longer edge is at most `maxLongEdge`.
  public static func pictureSize(
    displayPoints: CGSize, nativeScale: Double, maxLongEdge: Int
  ) -> PictureSize {
    let nativeWidth = displayPoints.width * nativeScale
    let nativeHeight = displayPoints.height * nativeScale
    let longEdge = max(nativeWidth, nativeHeight)
    guard longEdge > 0 else { return PictureSize(width: 1, height: 1) }
    let factor = min(1, Double(maxLongEdge) / longEdge)
    return PictureSize(
      width: max(1, (nativeWidth * factor).rounded()),
      height: max(1, (nativeHeight * factor).rounded())
    )
  }
}
