import AppKit
import Dependencies
import Foundation

public struct LatencyLogClient: Sendable {
  public var write: @Sendable (_ contents: String, _ fileName: String) throws -> URL
  public var reveal: @MainActor @Sendable () -> Void

  public init(
    write: @escaping @Sendable (_ contents: String, _ fileName: String) throws -> URL,
    reveal: @escaping @MainActor @Sendable () -> Void
  ) {
    self.write = write
    self.reveal = reveal
  }
}

extension LatencyLogClient {
  static var directory: URL {
    URL.libraryDirectory.appending(path: "Logs/Freefall/Latency", directoryHint: .isDirectory)
  }
}

extension LatencyLogClient: DependencyKey {
  public static var liveValue: LatencyLogClient {
    LatencyLogClient(
      write: { contents, fileName in
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: fileName)
        try Data(contents.utf8).write(to: url, options: .atomic)
        return url
      },
      reveal: {
        try? FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
      }
    )
  }

  public static var testValue: LatencyLogClient {
    LatencyLogClient(
      write: { _, fileName in URL(filePath: "/dev/null/\(fileName)") },
      reveal: {}
    )
  }
}

extension DependencyValues {
  public var latencyLog: LatencyLogClient {
    get { self[LatencyLogClient.self] }
    set { self[LatencyLogClient.self] = newValue }
  }
}
