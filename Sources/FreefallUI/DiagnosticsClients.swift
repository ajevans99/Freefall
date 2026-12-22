import Dependencies
import Diagnostics
import Foundation
import Telemetry

extension RecordingStore: DependencyKey {
  public static var liveValue: RecordingStore { .standard }

  /// Tests that run sessions record them into a throwaway folder, removed when the test process exits.
  public static var testValue: RecordingStore { RecordingStore(root: testRoot) }

  private static let testRoot: URL = {
    atexit { try? FileManager.default.removeItem(at: RecordingStore.testRootPath) }
    return testRootPath
  }()

  private static var testRootPath: URL {
    FileManager.default.temporaryDirectory.appending(
      path: "FreefallTestRecordings-\(getpid())", directoryHint: .isDirectory)
  }
}

/// Builds the OpenTelemetry pipeline for a session and sends Settings' test trace.
public struct TelemetryClient: Sendable {
  public var makePipeline: @Sendable (_ tracesURL: URL) -> TracePipeline
  public var sendTestTrace: @Sendable (_ tracesURL: URL) async -> Bool

  public init(
    makePipeline: @escaping @Sendable (URL) -> TracePipeline,
    sendTestTrace: @escaping @Sendable (URL) async -> Bool
  ) {
    self.makePipeline = makePipeline
    self.sendTestTrace = sendTestTrace
  }
}

extension TelemetryClient: DependencyKey {
  public static var liveValue: TelemetryClient {
    TelemetryClient(
      makePipeline: { TracePipeline.otlp(endpoint: $0, appVersion: Bundle.main.shortVersion) },
      sendTestTrace: { await TracePipeline.sendTestTrace(to: $0, appVersion: Bundle.main.shortVersion) })
  }

  public static var testValue: TelemetryClient {
    TelemetryClient(
      makePipeline: { _ in
        reportIssue("TelemetryClient.makePipeline is unimplemented")
        return .discarding()
      },
      sendTestTrace: { _ in
        reportIssue("TelemetryClient.sendTestTrace is unimplemented")
        return false
      })
  }
}

extension DependencyValues {
  public var recordingStore: RecordingStore {
    get { self[RecordingStore.self] }
    set { self[RecordingStore.self] = newValue }
  }

  public var telemetry: TelemetryClient {
    get { self[TelemetryClient.self] }
    set { self[TelemetryClient.self] = newValue }
  }
}

extension Bundle {
  var shortVersion: String? {
    infoDictionary?["CFBundleShortVersionString"] as? String
  }
}
