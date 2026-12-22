import Foundation

/// A tiny color thumbnail of a frame (mean color of each cell of a fixed grid), used to decide
/// whether the screen changed without comparing full-resolution pixels.
public struct FrameFingerprint: Hashable, Sendable {
  public static let columns = 96
  public static let rows = 54

  /// Blue, green, red per cell, row-major.
  public var cells: [UInt8]

  public init?(_ frame: Frame) {
    guard frame.isValid else { return nil }
    let columns = FrameFingerprint.columns
    let rows = FrameFingerprint.rows
    var cells = [UInt8](repeating: 0, count: columns * rows * 3)
    let samplesPerAxis = 4
    frame.bgra.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let bytes = raw.bindMemory(to: UInt8.self)
      for row in 0..<rows {
        let y0 = row * frame.height / rows
        let y1 = max(y0 + 1, (row + 1) * frame.height / rows)
        for column in 0..<columns {
          let x0 = column * frame.width / columns
          let x1 = max(x0 + 1, (column + 1) * frame.width / columns)
          let stepX = max(1, (x1 - x0) / samplesPerAxis)
          let stepY = max(1, (y1 - y0) / samplesPerAxis)
          var blue = 0
          var green = 0
          var red = 0
          var count = 0
          var y = y0
          while y < y1 {
            var x = x0
            while x < x1 {
              let offset = y * frame.bytesPerRow + x * 4
              blue += Int(bytes[offset])
              green += Int(bytes[offset + 1])
              red += Int(bytes[offset + 2])
              count += 1
              x += stepX
            }
            y += stepY
          }
          let index = (row * columns + column) * 3
          cells[index] = UInt8(blue / count)
          cells[index + 1] = UInt8(green / count)
          cells[index + 2] = UInt8(red / count)
        }
      }
    }
    self.cells = cells
  }

  /// Number of grid cells whose mean color moved by at least `minimumDelta` in any channel.
  public func changedCells(comparedTo other: FrameFingerprint, minimumDelta: Int) -> Int {
    var changed = 0
    for cell in 0..<(cells.count / 3) {
      let index = cell * 3
      for channel in 0..<3
      where abs(Int(cells[index + channel]) - Int(other.cells[index + channel])) >= minimumDelta {
        changed += 1
        break
      }
    }
    return changed
  }
}

/// Decides when the screen has changed enough to be worth showing to the model again.
///
/// It tracks two references: the previous frame it observed (to detect that the screen is still
/// moving, used to wait for it to settle) and the last frame it marked as sent to the model
/// (to avoid re-sending an unchanged screen).
public struct FrameSelector: Sendable {
  public struct Policy: Hashable, Sendable {
    /// A cell counts as changed when any color channel moves at least this much (0 to 255).
    public var cellDelta: Int
    /// Fewer changed cells than this is treated as "no change" (caret blink, anti-aliasing noise).
    public var minimumChangedCells: Int

    public init(cellDelta: Int = 10, minimumChangedCells: Int = 2) {
      self.cellDelta = cellDelta
      self.minimumChangedCells = minimumChangedCells
    }
  }

  public var policy: Policy
  private var lastObserved: FrameFingerprint?
  private var lastSent: FrameFingerprint?

  public init(policy: Policy = Policy()) {
    self.policy = policy
  }

  /// Records a captured frame. Returns `true` if it differs meaningfully from the previously observed one.
  @discardableResult
  public mutating func observe(_ frame: Frame) -> Bool {
    guard let fingerprint = FrameFingerprint(frame) else { return false }
    defer { lastObserved = fingerprint }
    guard let lastObserved else { return true }
    return isMeaningful(fingerprint.changedCells(comparedTo: lastObserved, minimumDelta: policy.cellDelta))
  }

  /// Whether `frame` differs meaningfully from the last frame sent to the model. `true` if none was sent yet.
  public func differsFromSent(_ frame: Frame) -> Bool {
    changedCellsSinceSent(frame).map(isMeaningful) ?? true
  }

  /// How many fingerprint cells of `frame` differ from the last frame sent, or `nil` if none was sent.
  public func changedCellsSinceSent(_ frame: Frame) -> Int? {
    guard let fingerprint = FrameFingerprint(frame), let lastSent else { return nil }
    return fingerprint.changedCells(comparedTo: lastSent, minimumDelta: policy.cellDelta)
  }

  public mutating func markSent(_ frame: Frame) {
    lastSent = FrameFingerprint(frame)
  }

  public mutating func reset() {
    lastObserved = nil
    lastSent = nil
  }

  private func isMeaningful(_ changedCells: Int) -> Bool {
    changedCells >= policy.minimumChangedCells
  }
}
