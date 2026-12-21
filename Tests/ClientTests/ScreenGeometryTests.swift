import Client
import CommandLanguage
import CoreGraphics
import CustomDump
import Testing

@Suite struct ScreenGeometryTests {
  // A 1440x900 point display, offset like a secondary monitor, shown to the model at 1280x800.
  let geometry = ScreenGeometry(
    picture: PictureSize(width: 1280, height: 800),
    display: CGRect(x: 100, y: 50, width: 1440, height: 900),
    nativeScale: 2)

  @Test func mapsPicturePointsToGlobalScreenPoints() {
    expectNoDifference(geometry.screenPoint(for: PicturePoint(x: 0, y: 0)), CGPoint(x: 100, y: 50))
    expectNoDifference(geometry.screenPoint(for: PicturePoint(x: 640, y: 400)), CGPoint(x: 820, y: 500))
  }

  @Test func clampsToTheLastPixelInsideTheDisplay() {
    expectNoDifference(
      geometry.screenPoint(for: PicturePoint(x: 5000, y: 5000)), CGPoint(x: 1539, y: 949))
    expectNoDifference(geometry.screenPoint(for: PicturePoint(x: -20, y: -20)), CGPoint(x: 100, y: 50))
  }

  @Test func roundTripsThroughPictureSpace() {
    let point = PicturePoint(x: 321, y: 123)
    let back = geometry.picturePoint(for: geometry.screenPoint(for: point))
    #expect(abs(back.x - point.x) < 0.001)
    #expect(abs(back.y - point.y) < 0.001)
  }

  @Test func relativeOffsetsScaleWithTheDisplayAndStayInside() {
    let moved = geometry.screenPoint(from: CGPoint(x: 200, y: 200), offsetDX: 80, dy: -40)
    expectNoDifference(moved, CGPoint(x: 290, y: 155))
    let clamped = geometry.screenPoint(from: CGPoint(x: 200, y: 200), offsetDX: -5000, dy: 5000)
    expectNoDifference(clamped, CGPoint(x: 100, y: 949))
  }

  @Test func rectsBecomeDisplayRelativeAndAreClipped() {
    expectNoDifference(
      geometry.displayRelativeRect(for: PictureRect(x: 128, y: 80, width: 128, height: 80)),
      CGRect(x: 144, y: 90, width: 144, height: 90))
    expectNoDifference(
      geometry.displayRelativeRect(for: PictureRect(x: 1200, y: 760, width: 400, height: 400)),
      CGRect(x: 1350, y: 855, width: 90, height: 45))
    expectNoDifference(
      geometry.displayRelativeRect(for: PictureRect(x: 2000, y: 2000, width: 10, height: 10)), .zero)
  }

  @Test func picturesAreScaledDownToTheLongEdgeButNeverUp() {
    expectNoDifference(
      ScreenGeometry.pictureSize(
        displayPoints: CGSize(width: 1512, height: 982), nativeScale: 2, maxLongEdge: 1280),
      PictureSize(width: 1280, height: 831))
    expectNoDifference(
      ScreenGeometry.pictureSize(
        displayPoints: CGSize(width: 800, height: 600), nativeScale: 1, maxLongEdge: 1280),
      PictureSize(width: 800, height: 600))
  }
}
