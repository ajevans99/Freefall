import Foundation

/// The folder of session recordings: `~/Library/Logs/Freefall/Sessions/<yyyyMMdd-HHmmss>/`.
public struct RecordingStore: Sendable {
  /// How many recordings are kept. Older ones are deleted when a new one starts.
  public static let retention = 20

  public var root: URL

  public init(root: URL) {
    self.root = root
  }

  public static var standard: RecordingStore {
    RecordingStore(
      root: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/Freefall/Sessions", directoryHint: .isDirectory))
  }

  /// A new, empty folder named for `date` in local time, with `-2`, `-3`… if that name is taken.
  public func makeFolder(for date: Date, calendar: Calendar = .current) throws -> URL {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let stamp = String(
      format: "%04d%02d%02d-%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    var name = stamp
    var attempt = 1
    while true {
      let url = root.appending(path: name, directoryHint: .isDirectory)
      do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
      } catch CocoaError.fileWriteFileExists {
        attempt += 1
        name = "\(stamp)-\(attempt)"
      }
    }
  }

  /// Recordings, newest first. Folders that aren't recordings are left out.
  public func list() -> [RecordingSummary] {
    recordingFolders().compactMap { url in
      guard
        let data = try? Data(contentsOf: url.appending(path: SessionRecorder.infoFile)),
        let info = try? JSONDecoder.diagnostics.decode(SessionInfo.self, from: data)
      else { return nil }
      return RecordingSummary(url: url, info: info)
    }
  }

  /// Deletes all but the newest `keeping` recordings, never `except`. Only folders Freefall made
  /// (a stamp name and a `session.json`) are touched. Returns what was deleted.
  @discardableResult
  public func prune(keeping: Int = RecordingStore.retention, except live: URL? = nil) -> [URL] {
    let live = live?.standardizedFileURL
    var deleted: [URL] = []
    for url in recordingFolders().dropFirst(max(0, keeping)) where url.standardizedFileURL != live {
      if (try? FileManager.default.removeItem(at: url)) != nil { deleted.append(url) }
    }
    return deleted
  }

  /// Stamp-named folders with a `session.json`, newest first.
  func recordingFolders() -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
    return names.filter(Self.isStamp).sorted(by: Self.newerFirst).map {
      root.appending(path: $0, directoryHint: .isDirectory)
    }.filter {
      FileManager.default.fileExists(atPath: $0.appending(path: SessionRecorder.infoFile).path(percentEncoded: false))
    }
  }

  static func isStamp(_ name: String) -> Bool {
    name.wholeMatch(of: /\d{8}-\d{6}(-\d+)?/) != nil
  }

  private static func newerFirst(_ a: String, _ b: String) -> Bool {
    let (stampA, suffixA) = split(a)
    let (stampB, suffixB) = split(b)
    return stampA != stampB ? stampA > stampB : suffixA > suffixB
  }

  private static func split(_ name: String) -> (String, Int) {
    let stamp = String(name.prefix(15))
    let suffix = name.count > 16 ? Int(name.dropFirst(16)) ?? 1 : 1
    return (stamp, suffix)
  }
}

public struct RecordingSummary: Hashable, Sendable, Identifiable {
  public var url: URL
  public var info: SessionInfo
  public var id: URL { url }

  public var name: String { url.lastPathComponent }
}
