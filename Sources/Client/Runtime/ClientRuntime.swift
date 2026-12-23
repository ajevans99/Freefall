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
/// Between tasks a front end can `pauseCapture()`: the screen stops being captured and the
/// overlay goes away, but the conversation is kept. The next message turns capture back on and
/// waits for a fresh screenshot. The engine decides when to stop and start, so a message that
/// arrives while capture is pausing is never left without a screen.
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
  /// Forwards the frames of the capture that is running, if any.
  private var forwarding: Task<Void, Never>?
  /// Counts capture starts, so a stream that ends late can't stop a newer one.
  private var captureGeneration = 0
  /// The latest change to capture. Each change waits for the one before it.
  private var captureChange: Task<Void, Never>?
  public private(set) var isRunning = false
  public private(set) var isCapturing = false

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
      try await startCapture()
      startRunner(monitor: monitor)
      self.monitor = monitor
      isRunning = true

      let engine = self.engine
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

  /// Starts a task, or redirects the one that is running. If capture is paused it starts again.
  public nonisolated func send(_ utterance: String) {
    engine.send(.utterance(utterance))
  }

  /// Stops capturing the screen until the next message, keeping the conversation. Does nothing
  /// while a task is running.
  public nonisolated func pauseCapture() {
    engine.send(.pauseScreen)
  }

  /// Captures the screen again without starting a task, for example for a voice conversation.
  public nonisolated func resumeCapture() {
    engine.send(.resumeScreen)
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
    await captureChange?.value
    await stopCapture()
    engine.shutdown()
    sink.finish()
  }

  // MARK: - Capture

  private func startCapture() async throws {
    let geometry = try await screen.prepare()
    await overlay.show(on: geometry)
    let frames = try await screen.start()
    captureGeneration += 1
    let generation = captureGeneration
    let engine = self.engine
    let sink = self.sink
    forwarding = Task { [weak self] in
      for await frame in frames {
        engine.send(.frame(frame))
        sink.yield(.frame(frame))
      }
      // Not stopped by `stopCapture`, so macOS ended the stream.
      guard !Task.isCancelled else { return }
      await self?.changeCapture(.ended(generation: generation))
    }
    isCapturing = true
  }

  private func stopCapture() async {
    isCapturing = false
    forwarding?.cancel()
    forwarding = nil
    await screen.stop()
    await overlay.hide()
  }

  private enum CaptureChange {
    case start
    case stop
    /// The stream from this start finished without being stopped.
    case ended(generation: Int)
  }

  /// Applies changes to capture one at a time, in the order they were asked for.
  private func changeCapture(_ change: CaptureChange) {
    let previous = captureChange
    captureChange = Task {
      await previous?.value
      await apply(change)
    }
  }

  private func apply(_ change: CaptureChange) async {
    guard isRunning else { return }
    switch change {
    case .start:
      guard !isCapturing else { return }
      do {
        try await startCapture()
      } catch {
        await stopCapture()
        engine.send(.captureFailed("Could not capture the screen: \(error.localizedDescription)"))
      }
    case .stop:
      guard isCapturing else { return }
      await stopCapture()
    case .ended(let generation):
      guard isCapturing, generation == captureGeneration else { return }
      await stopCapture()
      engine.send(.captureFailed("Screen capture stopped"))
    }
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

    case .screenWanted(let wanted):
      changeCapture(wanted ? .start : .stop)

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
