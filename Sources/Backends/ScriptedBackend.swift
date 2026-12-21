import Dependencies
import Engine
import Foundation
import Synchronization

/// A fake model that replies from a script. It drives the whole app (parser, engine loop, client
/// execution, overlay) without any real model, and records every request it receives so tests can
/// assert on what the engine sent.
public final class ScriptedBackend: ModelBackend, Sendable {
  public typealias Responder = @Sendable (_ request: ModelRequest, _ index: Int) -> ScriptedTurn

  public let descriptor: BackendDescriptor

  private let responder: Responder
  private let clock: any Clock<Duration>
  private let received = Mutex<[ModelRequest]>([])

  /// Replies with `turns` in order. After the script runs out it replies `done "End of script."`.
  public convenience init(
    descriptor: BackendDescriptor = BackendDescriptor(name: "Scripted", isRemote: false),
    turns: [ScriptedTurn]
  ) {
    self.init(descriptor: descriptor) { _, index in
      index < turns.count ? turns[index] : ScriptedTurn("done \"End of script.\"\n")
    }
  }

  /// Replies with whatever `responder` returns for each request (`index` counts from zero).
  public init(
    descriptor: BackendDescriptor = BackendDescriptor(name: "Scripted", isRemote: false),
    responder: @escaping Responder
  ) {
    @Dependency(\.continuousClock) var dependencyClock
    self.descriptor = descriptor
    self.responder = responder
    self.clock = dependencyClock
  }

  public var requests: [ModelRequest] {
    received.withLock { $0 }
  }

  public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    let index = received.withLock { requests in
      requests.append(request)
      return requests.count - 1
    }
    let turn = responder(request, index)
    let clock = self.clock
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for chunk in turn.chunks {
            if chunk.delay > .zero { try await clock.sleep(for: chunk.delay) }
            try Task.checkCancellation()
            continuation.yield(.text(chunk.text))
          }
          if let failure = turn.failure {
            throw ScriptedFailure(message: failure)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

public struct ScriptedFailure: Error, CustomStringConvertible, Sendable {
  public var message: String
  public var description: String { message }
}
