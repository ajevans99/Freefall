import Backends
import Client
import Clocks
import CommandLanguage
import CoreGraphics
import Dependencies
import Engine
import Foundation
import Synchronization
import Testing

final class FakeMonitor: InputWatching, Sendable {
  private struct State {
    var handler: (@Sendable (InputMonitor.Signal) -> Void)?
    var active: [Bool] = []
    var armed: [Bool] = []
    var stopped = false
  }

  private let state = Mutex(State())

  var activeChanges: [Bool] { state.withLock { $0.active } }
  var armedChanges: [Bool] { state.withLock { $0.armed } }
  var isStopped: Bool { state.withLock { $0.stopped } }

  func install(_ handler: @escaping @Sendable (InputMonitor.Signal) -> Void) {
    state.withLock { $0.handler = handler }
  }

  func simulate(_ signal: InputMonitor.Signal) {
    let handler = state.withLock { $0.handler }
    handler?(signal)
  }

  func setActive(_ active: Bool) { state.withLock { $0.active.append(active) } }
  func setConfirmArmed(_ armed: Bool) { state.withLock { $0.armed.append(armed) } }
  func stop() { state.withLock { $0.stopped = true } }
}

struct MonitorDenied: Error {}

/// Collects what the runtime publishes so a test can look at it afterwards.
final class EventCollector: Sendable {
  private let state = Mutex<[ClientRuntime.Event]>([])
  private let finishedFlag = Mutex(false)

  init(_ stream: AsyncStream<ClientRuntime.Event>) {
    Task {
      for await event in stream { state.withLock { $0.append(event) } }
      finishedFlag.withLock { $0 = true }
    }
  }

  var events: [ClientRuntime.Event] { state.withLock { $0 } }
  var streamFinished: Bool { finishedFlag.withLock { $0 } }

  var engineEvents: [EngineEvent] {
    events.compactMap { if case .engine(let event) = $0 { return event } else { return nil } }
  }

  var statuses: [EngineStatus] {
    engineEvents.compactMap { if case .status(let status) = $0 { return status } else { return nil } }
  }

  var outcomes: [Int: CommandResult.Outcome] {
    var result: [Int: CommandResult.Outcome] = [:]
    for case .commandResult(let commandResult) in events {
      result[commandResult.id.rawValue] = commandResult.outcome
    }
    return result
  }
}

/// A complete headless Freefall: the real engine, runner and runtime, driven by a scripted model,
/// a synthetic screen, a recording executor and overlay, and a monitor the test can poke.
final class RuntimeRig: Sendable {
  let runtime: ClientRuntime
  let backend: ScriptedBackend
  let screen: SyntheticScreen
  let executor = RecordingExecutor()
  let overlay = RecordingOverlay()
  let monitor = FakeMonitor()
  let clock = TestClock<Duration>()
  let collector: EventCollector

  init(script: [ScriptedTurn], monitorFails: Bool = false) {
    let clock = clock
    let executor = executor
    let overlay = overlay
    let monitor = monitor
    let backend = ScriptedBackend(turns: script)
    self.backend = backend
    (screen, runtime) = withDependencies {
      $0.continuousClock = clock
      $0.date = .constant(Date(timeIntervalSince1970: 1_000))
      $0.uuid = .incrementing
      $0.modelBackend = backend
    } operation: {
      let screen = SyntheticScreen()
      let runtime = ClientRuntime(
        engine: Engine(),
        screen: screen,
        executor: executor,
        overlay: overlay,
        makeMonitor: { handler in
          if monitorFails { throw MonitorDenied() }
          monitor.install(handler)
          return monitor
        })
      return (screen, runtime)
    }
    collector = EventCollector(runtime.events)
  }

  func start() async throws {
    try await runtime.start()
  }

  /// Lets timers register, then moves the test clock.
  func advance(_ duration: Duration) async {
    await pause()
    await clock.advance(by: duration)
  }

  func waitUntil(
    _ condition: @autoclosure () -> Bool, _ message: Comment = "condition",
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    for _ in 0..<300 {
      if condition() { return }
      await pause()
    }
    Issue.record("Timed out waiting for \(message)", sourceLocation: sourceLocation)
  }
}
