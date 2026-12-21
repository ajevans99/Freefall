import Backends
import Clocks
import CommandLanguage
import Dependencies
import Engine
import Foundation
import Synchronization

/// A backend whose replies are pushed by the test, so tests can control exactly when text arrives
/// and observe cancellation.
final class GatedBackend: ModelBackend, Sendable {
  let descriptor = BackendDescriptor(name: "Gated", isRemote: false)

  private struct State {
    var requests: [ModelRequest] = []
    var continuations: [AsyncThrowingStream<ModelChunk, any Error>.Continuation] = []
    var cancelled: Set<Int> = []
  }

  private final class Box: Sendable {
    let state = Mutex(State())
  }

  private let box = Box()

  var requests: [ModelRequest] { box.state.withLock { $0.requests } }

  func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    let box = self.box
    return AsyncThrowingStream { continuation in
      let index = box.state.withLock { state -> Int in
        state.requests.append(request)
        state.continuations.append(continuation)
        return state.requests.count - 1
      }
      continuation.onTermination = { termination in
        if case .cancelled = termination {
          box.state.withLock { _ = $0.cancelled.insert(index) }
        }
      }
    }
  }

  func waitForRequest(_ count: Int) async {
    while box.state.withLock({ $0.requests.count }) < count {
      await pause()
    }
  }

  func push(_ text: String, request: Int) {
    let continuation = box.state.withLock { $0.continuations[request] }
    continuation.yield(.text(text))
  }

  func finish(request: Int) {
    let continuation = box.state.withLock { $0.continuations[request] }
    continuation.finish()
  }

  func wasCancelled(request: Int) -> Bool {
    box.state.withLock { $0.cancelled.contains(request) }
  }

  func waitUntilCancelled(request: Int) async {
    while !wasCancelled(request: request) {
      await pause()
    }
  }
}

final class MutableClockDate: Sendable {
  private let date: Mutex<Date>

  init(_ date: Date) {
    self.date = Mutex(date)
  }

  var value: Date {
    get { date.withLock { $0 } }
    set { date.withLock { $0 = newValue } }
  }
}

/// Plays the client: feeds the engine, reads its events, and (by default) reports every command as completed.
final class Harness {
  let engine: Engine
  private var iterator: AsyncStream<EngineEvent>.Iterator
  private(set) var events: [EngineEvent] = []

  var outcome: (CommandEnvelope) -> CommandResult.Outcome = { _ in .completed }
  var autoComplete = true
  /// Sent right before each command is reported complete, e.g. to simulate the screen changing.
  var beforeCompletion: ((CommandEnvelope) -> Void)?
  let now: MutableClockDate

  init(
    backend: any ModelBackend,
    clock: any Clock<Duration> = ImmediateClock(),
    configuration: EngineConfiguration = EngineConfiguration(),
    now: Date = Date(timeIntervalSince1970: 1_000)
  ) {
    let clockDate = MutableClockDate(now)
    self.now = clockDate
    engine = withDependencies {
      $0.modelBackend = backend
      $0.continuousClock = clock
      $0.date = DateGenerator { clockDate.value }
      $0.uuid = .incrementing
    } operation: {
      Engine(configuration: configuration)
    }
    iterator = engine.events.makeAsyncIterator()
  }

  deinit {
    engine.shutdown()
  }

  func send(_ event: ClientEvent) {
    engine.send(event)
  }

  @discardableResult
  func sendScreen(_ id: Int, capturedAt: Date = Date(timeIntervalSince1970: 1_000), shade: UInt8 = 0)
    -> Frame
  {
    let frame = Frame.solid(
      id: FrameID(id), capturedAt: capturedAt, blue: shade, green: shade, red: shade)
    engine.send(.frame(frame))
    return frame
  }

  @discardableResult
  func next() async -> EngineEvent? {
    guard let event = await iterator.next() else { return nil }
    events.append(event)
    if autoComplete, case .command(let envelope) = event {
      beforeCompletion?(envelope)
      engine.send(
        .commandFinished(
          CommandResult(id: envelope.id, outcome: outcome(envelope), executedAt: now.value)))
    }
    return event
  }

  /// Reads events until one matches. Returns every event read, ending with the match.
  @discardableResult
  func run(until predicate: (EngineEvent) -> Bool) async -> [EngineEvent] {
    var read: [EngineEvent] = []
    while let event = await next() {
      read.append(event)
      if predicate(event) { return read }
    }
    return read
  }

  func runUntilTerminal() async -> [EngineEvent] {
    await run { event in
      switch event {
      case .status(.finished), .status(.failed), .status(.stopped), .status(.paused): return true
      default: return false
      }
    }
  }

  var commands: [Command] {
    events.compactMap {
      if case .command(let envelope) = $0 { return envelope.command }
      return nil
    }
  }

  var statuses: [EngineStatus] {
    events.compactMap {
      if case .status(let status) = $0 { return status }
      return nil
    }
  }
}

extension ModelMessage {
  var hasFrame: Bool { !frames.isEmpty }
}

/// Lets spawned tasks (timers, backend calls) reach their next suspension point. Needed before
/// advancing a `TestClock`, because a timer only counts if it was registered before the advance.
func pause() async {
  try? await Task.sleep(for: .milliseconds(20))
}

func waitForRequests(_ backend: ScriptedBackend, _ count: Int) async {
  while backend.requests.count < count {
    await pause()
  }
}
