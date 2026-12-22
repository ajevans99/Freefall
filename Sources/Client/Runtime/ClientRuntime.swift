import CommandLanguage
import Dependencies
import Engine
import Foundation

/// What the runtime needs from the keyboard/mouse monitor. `InputMonitor` is the real one.
public protocol InputWatching: Sendable {
  /// Whether physical input should currently count as the user taking over.
  func setActive(_ active: Bool)
  /// A confirm countdown started or ended.
  func setConfirmArmed(_ armed: Bool)
  func stop()
}

extension InputMonitor: InputWatching {}

/// Wires the engine to this Mac: screenshots in, commands out, and the user's own input watched.
///
///     capture ──frames──▶ engine ──commands──▶ runner ──▶ input executor / overlay
///     monitor ──intervention──▶ runner (flush now) + engine (pause)
///     monitor ──pointer moved──▶ runner (hold actions until the mouse is still)
///
/// The runtime owns no UI. A front end sends utterances in and reads `events`.
public actor ClientRuntime {
  public enum Event: Sendable {
    case engine(EngineEvent)
    /// A screen frame (or zoom crop) that was passed to the engine.
    case frame(Frame)
    case commandResult(CommandResult)
    /// Something the user should know that is not part of the engine's story, such as a failed zoom.
    case notice(String)
    /// A confirm countdown started, or ended (`nil`) because it ran out, was answered or was cancelled.
    case confirm(Command.Confirm?)
    /// The user took over (or said "no" to a confirm), so the task paused.
    case intervention(InputScope)
    /// The user started moving the mouse (`true`), or it has been still long enough that Freefall
    /// will act again. Freefall doesn't act in between, so a front end can take clicks.
    case pointerBusy(Bool)
    /// An action is waiting for the user to stop moving the mouse (`true`), or has stopped waiting.
    case waitingForPointer(Bool)
  }

  /// Builds the monitor and starts it. Throws if input monitoring is not allowed.
  public typealias MonitorFactory =
    @Sendable (_ handler: @escaping @Sendable (InputMonitor.Signal) -> Void) throws -> any InputWatching

  public nonisolated let events: AsyncStream<Event>

  @Dependency(\.date.now) private var now

  private let dependencies = withEscapedDependencies { $0 }
  private let sink: AsyncStream<Event>.Continuation
  private let engine: Engine
  private let screen: any ScreenCapturing
  private let executor: any InputExecuting
  private let overlay: any OverlayPresenting
  private let makeMonitor: MonitorFactory?

  private var runner: CommandRunner?
  private var monitor: (any InputWatching)?
  private var tasks: [Task<Void, Never>] = []
  public private(set) var isRunning = false

  /// - Parameter makeMonitor: Pass `nil` only when nothing will be executed (a dry run).
  public init(
    engine: Engine,
    screen: any ScreenCapturing,
    executor: any InputExecuting,
    overlay: any OverlayPresenting,
    makeMonitor: MonitorFactory?
  ) {
    (events, sink) = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
    self.engine = engine
    self.screen = screen
    self.executor = executor
    self.overlay = overlay
    self.makeMonitor = makeMonitor
  }

  /// Starts watching input and capturing the screen. Nothing happens until `send`.
  public func start() async throws {
    guard !isRunning else { return }

    let signals: @Sendable (InputMonitor.Signal) -> Void = { [weak self] signal in
      Task { await self?.handle(signal) }
    }
    let monitor = try makeMonitor?(signals)
    do {
      let geometry = try await screen.prepare()
      await overlay.show(on: geometry)
      let frames = try await screen.start()
      startRunner(monitor: monitor)
      self.monitor = monitor
      isRunning = true

      let engine = self.engine
      let sink = self.sink
      tasks.append(
        Task {
          for await frame in frames {
            engine.send(.frame(frame))
            sink.yield(.frame(frame))
          }
        })
      tasks.append(
        Task { [weak self] in
          for await event in engine.events {
            guard let self else { return }
            await self.handle(event)
          }
        })
    } catch {
      monitor?.stop()
      await overlay.hide()
      throw error
    }
  }

  /// Starts a task, or redirects the one that is running.
  public nonisolated func send(_ utterance: String) {
    engine.send(.utterance(utterance))
  }

  /// Runs the action behind the confirm countdown now, as Tab does.
  public func proceedConfirm() async {
    await runner?.proceedConfirm()
  }

  /// Cancels the confirm countdown and pauses the task, as Esc does, for a "no" said out loud.
  /// Returns `false` if no countdown was running, because it had already run out.
  @discardableResult
  public func declineConfirm() async -> Bool {
    let armed = await runner?.isConfirmArmed ?? false
    engine.send(.userIntervened(.voice, at: now))
    sink.yield(.intervention(.voice))
    await runner?.cancelAll()
    return armed
  }

  /// Emergency stop: ends the task and cancels whatever is queued or in progress, right now.
  public func stop() async {
    engine.send(.stop)
    await runner?.cancelAll()
    await overlay.clear()
  }

  /// Tears everything down: capture, monitor, tasks and the engine. The runtime cannot be reused.
  public func shutdown() async {
    isRunning = false
    for task in tasks { task.cancel() }
    tasks = []
    monitor?.stop()
    monitor = nil
    await runner?.cancelAll()
    await screen.stop()
    await overlay.hide()
    engine.shutdown()
    sink.finish()
  }

  // MARK: - Engine events

  private func startRunner(monitor: (any InputWatching)?) {
    let engine = self.engine
    let sink = self.sink
    let screen = self.screen
    let executor = self.executor
    let overlay = self.overlay
    // The runner is built now, not when the runtime was, so it needs the runtime's dependencies back.
    runner = dependencies.yield {
      CommandRunner(
        executor: executor,
        overlay: overlay,
        geometry: { screen.geometry },
        report: { result in
          engine.send(.commandFinished(result))
          sink.yield(.commandResult(result))
        },
        onConfirmChange: { confirm in
          monitor?.setConfirmArmed(confirm != nil)
          sink.yield(.confirm(confirm))
        },
        onPointerBusy: { busy in sink.yield(.pointerBusy(busy)) },
        onPointerWait: { waiting in sink.yield(.waitingForPointer(waiting)) })
    }
  }

  private func handle(_ event: EngineEvent) async {
    sink.yield(.engine(event))
    switch event {
    case .command(let envelope):
      await runner?.enqueue(envelope)

    case .cancelPending:
      await runner?.cancelAll()

    case .captureZoom(let rect):
      let engine = self.engine
      let sink = self.sink
      let screen = self.screen
      Task {
        do {
          let frame = try await screen.captureZoom(rect)
          engine.send(.frame(frame))
          sink.yield(.frame(frame))
        } catch {
          sink.yield(.notice("Could not zoom: \(error.localizedDescription)"))
        }
      }

    case .status(let status):
      switch status {
      case .waitingForScreen, .thinking, .acting, .settling:
        monitor?.setActive(true)
      case .idle, .paused, .finished, .stopped, .failed:
        monitor?.setActive(false)
      }

    case .parseError, .backendActive, .turnLatency, .commandLatency, .finished, .trace:
      break
    }
  }

  // MARK: - The user

  private func handle(_ signal: InputMonitor.Signal) async {
    switch signal {
    case .intervention(let scope):
      // Tell the engine first so it pauses, then drop everything locally without waiting for it.
      engine.send(.userIntervened(scope, at: now))
      sink.yield(.intervention(scope))
      await runner?.cancelAll()
    case .pointerMoved:
      await runner?.pointerMoved()
    case .proceedConfirm:
      await runner?.proceedConfirm()
    case .declineConfirm:
      engine.send(.userIntervened(.keyboard, at: now))
      sink.yield(.intervention(.keyboard))
      await runner?.cancelAll()
    }
  }
}
