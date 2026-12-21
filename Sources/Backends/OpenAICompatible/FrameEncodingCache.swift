import Engine
import Foundation
import Synchronization

/// Remembers JPEG data URLs by frame, so the screenshots kept in the append-only conversation are
/// encoded once rather than on every turn, and are byte-identical each time (which keeps
/// providers' prefix caches hitting).
final class FrameEncodingCache: Sendable {
  private struct Key: Hashable {
    var id: FrameID
    var kind: Frame.Kind
    var capturedAt: Date
    var width: Int
    var height: Int
  }

  private struct Storage {
    var order: [Key] = []
    var urls: [Key: String] = [:]
  }

  private let capacity: Int
  private let storage = Mutex(Storage())

  init(capacity: Int = 32) {
    self.capacity = capacity
  }

  func dataURL(for frame: Frame, quality: Double) -> String? {
    let key = Key(
      id: frame.id, kind: frame.kind, capturedAt: frame.capturedAt, width: frame.width,
      height: frame.height)
    if let cached = storage.withLock({ $0.urls[key] }) { return cached }
    guard let jpeg = frame.jpegData(quality: quality) else { return nil }
    let url = "data:image/jpeg;base64," + jpeg.base64EncodedString()
    storage.withLock { storage in
      guard storage.urls[key] == nil else { return }
      storage.urls[key] = url
      storage.order.append(key)
      if storage.order.count > capacity {
        let evicted = storage.order.removeFirst()
        storage.urls[evicted] = nil
      }
    }
    return url
  }
}
