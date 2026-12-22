import Client
import CommandLanguage
import Engine
import Foundation
import Synchronization

/// Real-time pause that lets already-scheduled tasks (such as `TestClock` timers) register.
func pause() async {
  try? await Task.sleep(for: .milliseconds(20))
}

func parse(_ line: String) throws -> Command {
  try Command(parsing: line)
}

func envelope(_ id: Int, _ line: String) throws -> CommandEnvelope {
  CommandEnvelope(
    id: CommandID(id), turn: TurnID(1), command: try parse(line), basisFrame: nil,
    basisCapturedAt: nil, readyAt: Date(timeIntervalSince1970: 0))
}

enum TestFailure: Error, LocalizedError {
  case boom
  var errorDescription: String? { "boom" }
}

/// An executor that records what it was asked to do and can be told to fail or hang on one command.
final class RecordingExecutor: InputExecuting, Sendable {
  private struct State {
    var started: [Command] = []
    var performed: [Command] = []
    var releaseCount = 0
    var failOn: Command?
    var hangOn: Command?
  }

  private let state = Mutex(State())

  var started: [Command] { state.withLock { $0.started } }
  var performed: [Command] { state.withLock { $0.performed } }
  var releaseCount: Int { state.withLock { $0.releaseCount } }

  func failOn(_ command: Command) { state.withLock { $0.failOn = command } }
  func hangOn(_ command: Command) { state.withLock { $0.hangOn = command } }

  func perform(_ command: Command, geometry: ScreenGeometry) async throws {
    let (shouldFail, shouldHang) = state.withLock { state -> (Bool, Bool) in
      state.started.append(command)
      return (state.failOn == command, state.hangOn == command)
    }
    if shouldFail { throw TestFailure.boom }
    if shouldHang { try await Task.sleep(for: .seconds(60)) }
    state.withLock { $0.performed.append(command) }
  }

  func releaseAll() async {
    state.withLock { $0.releaseCount += 1 }
  }

  func waitUntilStarted(_ count: Int) async {
    while state.withLock({ $0.started.count }) < count { await pause() }
  }
}

final class RecordingOverlay: OverlayPresenting, Sendable {
  enum Event: Hashable, Sendable {
    case show
    case hide
    case apply(Command)
    case beginConfirm(label: String, milliseconds: Int, target: PicturePoint?)
    case endConfirm
    case clear
  }

  private let state = Mutex<[Event]>([])

  var events: [Event] { state.withLock { $0 } }

  func show(on geometry: ScreenGeometry) async { state.withLock { $0.append(.show) } }
  func hide() async { state.withLock { $0.append(.hide) } }

  func apply(_ command: Command) async { state.withLock { $0.append(.apply(command)) } }

  func beginConfirm(label: String, milliseconds: Int, target: PicturePoint?) async {
    state.withLock { $0.append(.beginConfirm(label: label, milliseconds: milliseconds, target: target)) }
  }

  func endConfirm() async { state.withLock { $0.append(.endConfirm) } }
  func clear() async { state.withLock { $0.append(.clear) } }
}

final class ResultLog: Sendable {
  private let state = Mutex<[CommandResult]>([])
  private let confirmChanges = Mutex<[Bool]>([])
  private let pointerWaitChanges = Mutex<[Bool]>([])
  private let pointerBusyChanges = Mutex<[Bool]>([])

  var results: [CommandResult] { state.withLock { $0 } }
  var outcomes: [Int: CommandResult.Outcome] {
    Dictionary(uniqueKeysWithValues: results.map { ($0.id.rawValue, $0.outcome) })
  }
  var armedChanges: [Bool] { confirmChanges.withLock { $0 } }
  var pointerWaits: [Bool] { pointerWaitChanges.withLock { $0 } }
  var pointerBusy: [Bool] { pointerBusyChanges.withLock { $0 } }

  func record(_ result: CommandResult) { state.withLock { $0.append(result) } }
  func recordArmed(_ armed: Bool) { confirmChanges.withLock { $0.append(armed) } }
  func recordPointerWait(_ waiting: Bool) { pointerWaitChanges.withLock { $0.append(waiting) } }
  func recordPointerBusy(_ busy: Bool) { pointerBusyChanges.withLock { $0.append(busy) } }

  func waitForResults(_ count: Int) async {
    while state.withLock({ $0.count }) < count { await pause() }
  }
}
