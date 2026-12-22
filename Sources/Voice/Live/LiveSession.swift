import Engine
import Foundation

/// How a GPT-Live session ended, with the final billable duration when OpenAI confirmed it.
public struct LiveSessionSummary: Hashable, Sendable {
  public var sessionID: String?
  public var reason: LiveServerEvent.CloseReason?
  /// Cumulative billable seconds. Final only when `confirmed`.
  public var usageSeconds: Int?
  /// `session.closed` arrived, so the usage is OpenAI's final figure.
  public var confirmed: Bool

  public init(
    sessionID: String?, reason: LiveServerEvent.CloseReason?, usageSeconds: Int?, confirmed: Bool
  ) {
    self.sessionID = sessionID
    self.reason = reason
    self.usageSeconds = usageSeconds
    self.confirmed = confirmed
  }
}

/// One GPT-Live session over any transport: start, wait for `session.started`, send commands, and
/// close gracefully so the final usage is known.
///
/// `events` carries every server event. If the connection drops, it ends with a synthesized
/// `.error` and `.closed(.connectionLost)` so consumers see one consistent ending.
public actor LiveSession {
  public nonisolated let events: AsyncStream<LiveServerEvent>

  public private(set) var sessionID: String?
  public private(set) var usageSeconds: Int?

  private let sink: AsyncStream<LiveServerEvent>.Continuation
  private let transport: any LiveTransport
  private let configuration: LiveSessionConfiguration
  private let clock: any Clock<Duration>

  private var pump: Task<Void, Never>?
  private var startWaiter: CheckedContinuation<String, any Error>?
  private var closeWaiters: [CheckedContinuation<Void, Never>] = []
  private var failure: (any Error)?
  private var closeReason: LiveServerEvent.CloseReason?
  private var serverConfirmedClose = false
  private var ended = false
  private var nextEventNumber = 0

  public init(
    transport: any LiveTransport,
    configuration: LiveSessionConfiguration,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    (events, sink) = AsyncStream<LiveServerEvent>.makeStream(bufferingPolicy: .unbounded)
    self.transport = transport
    self.configuration = configuration
    self.clock = clock
  }

  /// Connects and waits for `session.started`. Returns OpenAI's session ID.
  @discardableResult
  public func start(timeout: Duration = .seconds(20)) async throws -> String {
    let stream: AsyncThrowingStream<LiveServerEvent, any Error>
    do {
      stream = try await transport.connect(configuration)
    } catch {
      finish()
      throw error
    }
    pump = Task { [weak self] in
      do {
        for try await event in stream {
          await self?.receive(event)
        }
        await self?.transportEnded(nil)
      } catch {
        await self?.transportEnded(error)
      }
    }

    let clock = self.clock
    let timer = Task { [weak self] in
      do { try await clock.sleep(for: timeout) } catch { return }
      await self?.failStart(LiveConnectionError.timedOut("waiting for session.started"))
    }
    defer { timer.cancel() }
    do {
      return try await withCheckedThrowingContinuation { continuation in
        if let sessionID {
          continuation.resume(returning: sessionID)
        } else if let failure {
          continuation.resume(throwing: failure)
        } else if ended {
          continuation.resume(throwing: LiveConnectionError.closedBeforeStart)
        } else {
          startWaiter = continuation
        }
      }
    } catch {
      await transport.disconnect()
      pump?.cancel()
      finish()
      throw error
    }
  }

  /// Sends a command tagged with a fresh event ID, which is returned.
  @discardableResult
  public func send(_ event: LiveClientEvent) async throws -> String {
    nextEventNumber += 1
    let eventID = "freefall_\(nextEventNumber)"
    try await transport.send(event, eventID: eventID)
    return eventID
  }

  public func setMicrophoneMuted(_ muted: Bool) async {
    await transport.setMicrophoneMuted(muted)
  }

  public func shareFrame(_ frame: Frame) async {
    await transport.shareFrame(frame)
  }

  /// Asks the session to close and waits (up to `timeout`) for `session.closed` with the final usage,
  /// then drops the connection.
  public func close(timeout: Duration = .seconds(15)) async -> LiveSessionSummary {
    if !ended, sessionID != nil {
      let clock = self.clock
      let timer = Task { [weak self] in
        do { try await clock.sleep(for: timeout) } catch { return }
        await self?.stopWaitingForClose()
      }
      defer { timer.cancel() }
      _ = try? await send(.close)
      await withCheckedContinuation { continuation in
        if ended {
          continuation.resume()
        } else {
          closeWaiters.append(continuation)
        }
      }
    }
    await transport.disconnect()
    pump?.cancel()
    finish()
    return summary
  }

  public var summary: LiveSessionSummary {
    LiveSessionSummary(
      sessionID: sessionID, reason: closeReason, usageSeconds: usageSeconds,
      confirmed: serverConfirmedClose)
  }

  // MARK: - Server events

  private func receive(_ event: LiveServerEvent) {
    guard !ended else { return }
    switch event {
    case .started(let id, _):
      sessionID = id
      startWaiter?.resume(returning: id)
      startWaiter = nil
    case .usage(let seconds, _):
      usageSeconds = seconds
    case .closed(let reason, let seconds):
      closeReason = reason
      serverConfirmedClose = true
      if let seconds { usageSeconds = seconds }
    case .error(let info) where sessionID == nil:
      failStart(LiveConnectionError.server(info))
    default:
      break
    }
    sink.yield(event)
    if case .closed = event {
      finish()
    }
  }

  private func transportEnded(_ error: (any Error)?) {
    guard !ended else { return }
    if let error { failure = error }
    if sessionID == nil {
      failStart(error ?? LiveConnectionError.closedBeforeStart)
      return
    }
    if let error {
      sink.yield(
        .error(LiveErrorInfo(type: "transport", message: error.localizedDescription)))
    }
    closeReason = .connectionLost
    sink.yield(.closed(reason: .connectionLost, usageSeconds: usageSeconds))
    finish()
  }

  private func failStart(_ error: any Error) {
    guard let waiter = startWaiter else { return }
    startWaiter = nil
    failure = error
    waiter.resume(throwing: error)
  }

  private func stopWaitingForClose() {
    let waiters = closeWaiters
    closeWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func finish() {
    guard !ended else { return }
    ended = true
    sink.finish()
    if let waiter = startWaiter {
      startWaiter = nil
      waiter.resume(throwing: failure ?? LiveConnectionError.closedBeforeStart)
    }
    stopWaitingForClose()
  }
}
