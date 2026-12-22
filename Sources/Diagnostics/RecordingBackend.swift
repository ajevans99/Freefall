import Engine
import Foundation
import Synchronization

/// Wraps the real backend and records each call: the system prompt once, the messages that are new
/// since the previous request, every frame as sent, and the reply as it streams in, with how it ended.
public struct RecordingBackend: ModelBackend {
  private struct MessageKey: Hashable {
    var role: ModelMessage.Role
    var parts: [PartKey]
  }

  private enum PartKey: Hashable {
    case text(String)
    case frame(FrameID, Frame.Kind)
  }

  private struct State {
    var systemPrompt: String?
    var conversation: UUID?
    var sent: [MessageKey] = []
    var framesRecorded: Set<FrameID> = []
  }

  private final class Box: Sendable {
    let state = Mutex(State())
  }

  public let inner: any ModelBackend
  private let recorder: SessionRecorder
  private let now: @Sendable () -> Date
  private let box = Box()

  public init(wrapping inner: any ModelBackend, recorder: SessionRecorder, now: @escaping @Sendable () -> Date = Date.init) {
    self.inner = inner
    self.recorder = recorder
    self.now = now
  }

  public var descriptor: BackendDescriptor { inner.descriptor }

  public func encodedImage(for frame: Frame) -> Data? {
    inner.encodedImage(for: frame)
  }

  public func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    let backend = self
    return AsyncThrowingStream { continuation in
      let task = Task {
        // Encoding here, before the request, costs nothing extra for backends that cache the
        // encoding (OpenAI-compatible ones do), and keeps JPEG work off the engine's actor.
        backend.recordRequest(request)
        let turn = request.turn
        do {
          for try await chunk in backend.inner.respond(to: request) {
            switch chunk {
            case .text(let text):
              backend.recorder.record(.model(record: .chunk(turn: turn, text: text)), at: backend.now())
            case .usage(let usage):
              backend.recorder.record(.model(record: .usage(turn: turn, usage: usage)), at: backend.now())
            }
            continuation.yield(chunk)
          }
          if Task.isCancelled {
            backend.recorder.record(.model(record: .cancelled(turn: turn)), at: backend.now())
          } else {
            backend.recorder.record(.model(record: .finished(turn: turn)), at: backend.now())
          }
          continuation.finish()
        } catch {
          if Task.isCancelled || error is CancellationError {
            backend.recorder.record(.model(record: .cancelled(turn: turn)), at: backend.now())
          } else {
            backend.recorder.record(
              .model(record: .failed(turn: turn, message: "\(error)")), at: backend.now())
          }
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func recordRequest(_ request: ModelRequest) {
    let keys = request.messages.map(Self.key)
    let (systemPrompt, newRange, compacted, newFrames) = box.state.withLock {
      state -> (String?, Range<Int>, Bool, [Frame]) in
      var systemPrompt: String?
      if let first = request.messages.first, first.role == .system, first.text != state.systemPrompt {
        state.systemPrompt = first.text
        systemPrompt = first.text
      }
      let start = request.messages.first?.role == .system ? 1 : 0
      var newRange = start..<request.messages.count
      var compacted = false
      if state.conversation == request.sessionID {
        if keys.starts(with: state.sent) {
          newRange = state.sent.count..<request.messages.count
        } else {
          compacted = true
        }
      }
      state.conversation = request.sessionID
      state.sent = keys
      let frames = request.messages[newRange].flatMap(\.frames).filter {
        state.framesRecorded.insert($0.id).inserted
      }
      return (systemPrompt, newRange, compacted, frames)
    }

    if let systemPrompt { recorder.recordSystemPrompt(systemPrompt) }
    var bytes: [FrameID: Int] = [:]
    for frame in newFrames {
      guard let jpeg = inner.encodedImage(for: frame) else { continue }
      bytes[frame.id] = jpeg.count
      recorder.recordFrame(frame.id, jpeg: jpeg)
    }
    let messages = request.messages[newRange].map { message in
      RecordedMessage(
        role: message.role,
        parts: message.parts.map { part in
          switch part {
          case .text(let text): .text(text)
          case .frame(let frame): .frame(FrameRef(frame, bytes: bytes[frame.id]))
          }
        })
    }
    recorder.record(
      .model(
        record: .request(
          turn: request.turn, conversation: request.sessionID, messageCount: request.messages.count,
          newMessages: messages, compacted: compacted, maxOutputTokens: request.options.maxOutputTokens)),
      at: now())
  }

  private static func key(_ message: ModelMessage) -> MessageKey {
    MessageKey(
      role: message.role,
      parts: message.parts.map { part in
        switch part {
        case .text(let text): .text(text)
        case .frame(let frame): .frame(frame.id, frame.kind)
        }
      })
  }
}
