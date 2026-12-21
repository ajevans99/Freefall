import CommandLanguage
import CustomDump
import Engine
import Foundation
import Testing

@Suite struct FrameSelectorTests {
  static let base = Frame.solid(id: FrameID(1), blue: 10, green: 10, red: 10)

  /// One grid cell is 2x2 pixels on the default 192x108 test frame.
  static func white(_ rect: PictureRect) -> Frame {
    base.filling(rect, blue: 255, green: 255, red: 255, id: FrameID(2))
  }

  @Test func firstFrameCountsAsChangedAndIdenticalFramesDoNot() {
    var selector = FrameSelector()
    let first = selector.observe(Self.base)
    let second = selector.observe(Self.base)
    #expect(first)
    #expect(!second)
  }

  @Test func aSmallBlinkIsIgnoredButARealChangeIsNot() {
    var selector = FrameSelector()
    selector.observe(Self.base)
    let blink = selector.observe(Self.white(PictureRect(x: 40, y: 40, width: 2, height: 2)))
    #expect(!blink)
    let popup = selector.observe(Self.white(PictureRect(x: 40, y: 20, width: 60, height: 50)))
    #expect(popup)
  }

  @Test func sendTrackingIsIndependentOfObservation() {
    var selector = FrameSelector()
    #expect(selector.differsFromSent(Self.base), "nothing has been sent yet")
    selector.markSent(Self.base)
    #expect(!selector.differsFromSent(Self.base))

    let changed = Self.white(PictureRect(x: 0, y: 0, width: 96, height: 54))
    selector.observe(changed)
    #expect(selector.differsFromSent(changed))
    selector.markSent(changed)
    #expect(!selector.differsFromSent(changed))

    selector.reset()
    #expect(selector.differsFromSent(changed))
  }

  @Test func colorChangesWithTheSameBrightnessAreDetected() {
    var selector = FrameSelector()
    selector.observe(Frame.solid(id: FrameID(1), blue: 0, green: 120, red: 0))
    let changed = selector.observe(Frame.solid(id: FrameID(2), blue: 120, green: 0, red: 0))
    #expect(changed)
  }

  @Test func rowPaddingDoesNotChangeTheFingerprint() {
    let frame = Frame.solid(id: FrameID(1), width: 100, height: 60, blue: 30, green: 60, red: 90)
    var bytes: [UInt8] = []
    for row in 0..<60 {
      bytes.append(contentsOf: frame.bgra[(row * 400)..<(row * 400 + 400)])
      bytes.append(contentsOf: [UInt8](repeating: 7, count: 48))
    }
    let padded = Frame(
      id: FrameID(1), capturedAt: frame.capturedAt, width: 100, height: 60, bytesPerRow: 448,
      bgra: Data(bytes))
    #expect(padded.isValid)
    #expect(FrameFingerprint(padded) == FrameFingerprint(frame))
  }

  @Test func malformedFramesAreRejected() {
    let broken = Frame(
      id: FrameID(1), capturedAt: Date(), width: 10, height: 10, bgra: Data(count: 12))
    #expect(!broken.isValid)
    #expect(FrameFingerprint(broken) == nil)
    var selector = FrameSelector()
    let changed = selector.observe(broken)
    #expect(!changed)
  }

  @Test func jpegEncodingProducesAJPEG() throws {
    let data = try #require(Self.base.jpegData(quality: 0.5))
    #expect(Array(data.prefix(2)) == [0xFF, 0xD8])
    let empty = Frame(id: FrameID(1), capturedAt: Date(), width: 4, height: 4, bgra: Data())
    #expect(empty.jpegData() == nil)
  }
}
