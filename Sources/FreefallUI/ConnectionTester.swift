import Backends
import Dependencies
import Foundation

public struct ConnectionTester: Sendable {
  public var check: @Sendable (OpenAICompatibleConfiguration) async throws -> ConnectionReport

  public init(
    check: @escaping @Sendable (OpenAICompatibleConfiguration) async throws -> ConnectionReport
  ) {
    self.check = check
  }
}

struct UnimplementedConnectionTester: Error {}

extension ConnectionTester: DependencyKey {
  public static var liveValue: ConnectionTester {
    ConnectionTester { configuration in
      try await OpenAICompatibleBackend(configuration: configuration).checkConnection()
    }
  }

  public static var testValue: ConnectionTester {
    ConnectionTester { _ in throw UnimplementedConnectionTester() }
  }
}

extension DependencyValues {
  public var connectionTester: ConnectionTester {
    get { self[ConnectionTester.self] }
    set { self[ConnectionTester.self] = newValue }
  }
}
