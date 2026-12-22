import CommandLanguage
import Dependencies
import Engine
import Foundation
import os

private let log = FreefallLog.logger(.runner)

/// Runs the engine's commands one at a time, in order, on this Mac.
///
/// It owns the pieces that must work even if the engine is slow or gone: the confirm countdown,
/// `wait`, holding pointer and keyboard actions while the user moves the mouse, and above all
/// `cancelAll`, which drops everything queued and lets go of held input immediately and locally when
/// the user takes over.
public actor CommandRunner {
  public typealias Report = @Sendable (CommandResult) -> Void

  @Dependency(\.continuousClock) private var clock
  @Dependency(\.date.now) private var now

  private enum ConfirmOutcome {
    case elapsed
    case proceed
    case cancelled
  }

  private struct ActiveConfirm {
    var continuation: CheckedContinuation<ConfirmOutcome, Never>
    var timer: Task<Void, Never>
  }

  private let executor: any InputExecuting
  private let overlay: any OverlayPresenting
  private let geometry: @Sendable () -> ScreenGeometry
  private let report: Report
  private let onConfirmChange: @Sendable (Command.Confirm?) -> Void
  private let stillness: Duration
  private let handoff: Duration
  private let onPointerBusy: @Sendable (Bool) -> Void
  private let onPointerWait: @Sendable (Bool) -> Void

  private var queue: [CommandEnvelope] = []
  private var worker: Task<Void, Never>?
  private var activeConfirm: ActiveConfirm?
  /// Bumped by `cancelAll`; work that started under an older generation stops reporting progress.
  private var generation = 0
  /// Runs while the user's pointer is moving or moved less than `stillness` ago.
  private var pointerTimer: Task<Void, Never>?
  private var pointerMoves = 0
  /// What `onPointerBusy` last said.
  private var isPointerBusy = false
  private var stillWaiters: [CheckedContinuation<Void, Never>] = []

  /// - Parameters:
  ///   - report: Called exactly once for every command that is enqueued.
  ///   - onConfirmChange: Called with the confirm when its countdown starts and `nil` when it ends, so
  ///     the input monitor knows to let Tab through and a voice front end can mention it.
  ///   - stillness: After the user moves the mouse, how long it must rest before the next pointer or
  ///     keyboard action runs.
  ///   - handoff: How long after `onPointerBusy(false)` waiting actions go ahead, so a front end that
  ///     takes clicks while the user is using the mouse can stop before Freefall clicks again.
  ///   - onPointerBusy: Called with `true` when the user starts moving the mouse and `false` once it
  ///     has been still for `stillness`. Freefall doesn't act in between.
  ///   - onPointerWait: Called with `true` when an action starts waiting for the mouse to be still and
  ///     `false` when it stops waiting.
  public init(
    executor: any InputExecuting,
    overlay: any OverlayPresenting,
    geometry: @escaping @Sendable () -> ScreenGeometry,
    report: @escaping Report,
    onConfirmChange: @escaping @Sendable (Command.Confirm?) -> Void = { _ in },
    stillness: Duration = .seconds(1),
    handoff: Duration = .milliseconds(150),
    onPointerBusy: @escaping @Sendable (Bool) -> Void = { _ in },
    onPointerWait: @escaping @Sendable (Bool) -> Void = { _ in }
  ) {
    self.executor = executor
    self.overlay = overlay
    self.geometry = geometry
    self.report = report
    self.onConfirmChange = onConfirmChange
    self.stillness = stillness
    self.handoff = handoff
    self.onPointerBusy = onPointerBusy
    self.onPointerWait = onPointerWait
  }

  public var isConfirmArmed: Bool { activeConfirm != nil }
  public var isBusy: Bool { worker != nil }

  public func enqueue(_ envelope: CommandEnvelope) {
    if case .cancelConfirm = envelope.command {
      // Out of band: the countdown it targets is holding up the queue.
      resolveConfirm(.cancelled)
      finish(envelope, .completed)
      return
    }
    queue.append(envelope)
    guard worker == nil else { return }
    let current = generation
    worker = Task { await self.drain(generation: current) }
  }

  /// Ends the countdown now and runs its action (the user pressed Tab).
  public func proceedConfirm() {
    resolveConfirm(.proceed)
  }

  /// The user moved the mouse. Pointer and keyboard actions wait until it has been still for
  /// `stillness`, so Freefall never takes the pointer out from under them.
  public func pointerMoved() {
    pointerMoves += 1
    let move = pointerMoves
    if !isPointerBusy {
      isPointerBusy = true
      onPointerBusy(true)
    }
    pointerTimer?.cancel()
    pointerTimer = Task { [clock, stillness, handoff] in
      do {
        try await clock.sleep(for: stillness)
        guard self.pointerStill(after: move) else { return }
        if handoff > .zero { try await clock.sleep(for: handoff) }
      } catch {
        return
      }
      self.pointerSettled(after: move)
    }
  }

  /// Drops everything: the running command, the queue and any countdown. Held input is released.
  public func cancelAll() async {
    generation += 1
    worker?.cancel()
    worker = nil
    resolveConfirm(.cancelled)
    resumeStillWaiters()
    flushQueue()
    await executor.releaseAll()
  }

  // MARK: - Running

  private func drain(generation g: Int) async {
    while g == generation, !queue.isEmpty {
      let envelope = queue.removeFirst()
      let startedAt = now
      let outcome = await execute(envelope, generation: g)
      finish(envelope, outcome, startedAt: startedAt)
    }
    if g == generation { worker = nil }
  }

  private func execute(_ envelope: CommandEnvelope, generation g: Int) async -> CommandResult.Outcome {
    switch envelope.command {
    case .wait(let milliseconds):
      do {
        try await clock.sleep(for: .milliseconds(milliseconds))
      } catch {
        return .cancelled
      }
      return .completed

    case .confirm(let confirm):
      switch await runConfirm(confirm, generation: g) {
      case .cancelled:
        // The action did not happen, so what was planned after it no longer makes sense.
        if g == generation { flushQueue() }
        return .cancelled
      case .elapsed, .proceed:
        guard g == generation else { return .cancelled }
        return await perform(confirm.action, generation: g)
      }

    case .label, .pen, .mark, .clear:
      await overlay.apply(envelope.command)
      return .completed

    case .zoom, .done, .cancelConfirm:
      return .completed

    case .move, .click, .drag, .scroll, .type, .key, .hold, .release:
      return await perform(envelope.command, generation: g)
    }
  }

  private func perform(_ command: Command, generation g: Int) async -> CommandResult.Outcome {
    guard command.isInputAction else {
      return .failed("A confirm can only wrap a pointer or keyboard command.")
    }
    // Letting go of held keys and buttons never gets in the user's way, so it doesn't wait.
    if case .release = command {
    } else {
      guard await waitForStillPointer(generation: g) else { return .cancelled }
    }
    do {
      try await executor.perform(command, geometry: geometry())
      return .completed
    } catch is CancellationError {
      return .cancelled
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  private func runConfirm(_ confirm: Command.Confirm, generation g: Int) async -> ConfirmOutcome {
    await overlay.beginConfirm(
      label: confirm.label, milliseconds: confirm.milliseconds, target: confirm.action.targetPoint)
    // The user may have taken over while the countdown was being drawn.
    guard g == generation else {
      await overlay.endConfirm()
      return .cancelled
    }
    onConfirmChange(confirm)
    let outcome = await withCheckedContinuation {
      (continuation: CheckedContinuation<ConfirmOutcome, Never>) in
      let timer = Task { [clock] in
        do {
          try await clock.sleep(for: .milliseconds(confirm.milliseconds))
        } catch {
          return
        }
        self.resolveConfirm(.elapsed)
      }
      activeConfirm = ActiveConfirm(continuation: continuation, timer: timer)
    }
    onConfirmChange(nil)
    await overlay.endConfirm()
    return outcome
  }

  // MARK: - The user's pointer

  /// Returns `false` if everything was cancelled while waiting.
  private func waitForStillPointer(generation g: Int) async -> Bool {
    guard pointerTimer != nil else { return true }
    log.info("Waiting for the mouse to be still")
    onPointerWait(true)
    await withCheckedContinuation { stillWaiters.append($0) }
    onPointerWait(false)
    return g == generation
  }

  /// Returns `false` if a newer movement restarted the timer while this one was finishing.
  private func pointerStill(after move: Int) -> Bool {
    guard move == pointerMoves else { return false }
    isPointerBusy = false
    onPointerBusy(false)
    return true
  }

  private func pointerSettled(after move: Int) {
    guard move == pointerMoves else { return }
    pointerTimer = nil
    resumeStillWaiters()
  }

  private func resumeStillWaiters() {
    let waiters = stillWaiters
    stillWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func resolveConfirm(_ outcome: ConfirmOutcome) {
    guard let active = activeConfirm else { return }
    activeConfirm = nil
    active.timer.cancel()
    active.continuation.resume(returning: outcome)
  }

  private func flushQueue() {
    let dropped = queue
    queue = []
    for envelope in dropped {
      finish(envelope, .cancelled)
    }
  }

  private func finish(_ envelope: CommandEnvelope, _ outcome: CommandResult.Outcome, startedAt: Date? = nil) {
    let result = CommandResult(id: envelope.id, outcome: outcome, startedAt: startedAt, executedAt: now)
    switch outcome {
    case .completed:
      let took = startedAt.map { Int(result.executedAt.timeIntervalSince($0) * 1000) } ?? 0
      log.debug("\(envelope.id, privacy: .public) \(envelope.command.redactedLine, privacy: .public): done in \(took, privacy: .public) ms")
    case .failed(let reason):
      log.error("\(envelope.id, privacy: .public) \(envelope.command.redactedLine, privacy: .public): failed: \(reason, privacy: .public)")
    case .cancelled:
      log.info("\(envelope.id, privacy: .public) \(envelope.command.kind, privacy: .public): cancelled")
    }
    report(result)
  }
}
