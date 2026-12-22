import Engine
import Foundation
import Synchronization

/// Remembers JPEGs and their data URLs by frame, so the screenshots kept in the append-only
/// conversation are encoded once rather than on every turn, and are byte-identical each time
/// (which keeps providers' prefix caches hitting). Recordings read back the exact bytes sent.
final class FrameEncodingCache: Sendable {
  private struct Key: Hashable {
    var id: FrameID
    var kind: Frame.Kind
    var capturedAt: Date
    var width: Int
    var height: Int
  }

  private struct Encoded {
    var jpeg: Data
    var url: String
  }

  private struct Storage {
    var order: [Key] = []
    var entries: [Key: Encoded] = [:]
  }

  private let capacity: Int
  private let storage = Mutex(Storage())

  init(capacity: Int = 32) {
    self.capacity = capacity
  }

  func dataURL(for frame: Frame, quality: Double) -> String? {
    encoded(frame, quality: quality)?.url
  }

  func jpeg(for frame: Frame, quality: Double) -> Data? {
    encoded(frame, quality: quality)?.jpeg
  }

  private func encoded(_ frame: Frame, quality: Double) -> Encoded? {
    let key = Key(
      id: frame.id, kind: frame.kind, capturedAt: frame.capturedAt, width: frame.width,
      height: frame.height)
    if let cached = storage.withLock({ $0.entries[key] }) { return cached }
    guard let jpeg = frame.jpegData(quality: quality) else { return nil }
    let encoded = Encoded(jpeg: jpeg, url: "data:image/jpeg;base64," + jpeg.base64EncodedString())
    return storage.withLock { storage in
      if let existing = storage.entries[key] { return existing }
      storage.entries[key] = encoded
      storage.order.append(key)
      if storage.order.count > capacity {
        let evicted = storage.order.removeFirst()
        storage.entries[evicted] = nil
      }
      return encoded
    }
  }
}
