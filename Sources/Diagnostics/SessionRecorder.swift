import Engine
import Foundation
import os

private let log = FreefallLog.logger(.recorder)

/// Writes one session to its folder:
///
///     session.json        what it was and how it ended (rewritten at the end)
///     system-prompt.txt   the system prompt, once
///     events.jsonl        every `SessionEvent`, timestamped, in order
///     frames/frame-N.jpg  each screenshot exactly as sent, when screenshots are kept
///
/// `record` never blocks: events go through a stream to a background writer, so the main thread
/// and the engine never wait for the disk. It is only ever given what the user and the model saw,
/// never the provider's configuration, so API keys can't end up in a recording.
public final class SessionRecorder: SessionObserver {
  static let infoFile = "session.json"
  static let eventsFile = "events.jsonl"
  static let systemPromptFile = "system-prompt.txt"
  static let framesFolder = "frames"

  public let folder: URL

  private enum Input: Sendable {
    case event(RecordedEvent)
    case systemPrompt(String)
    case frame(FrameID, Data)
    case finish(at: Date, done: CheckedContinuation<Void, Never>)
  }

  private let inputs: AsyncStream<Input>.Continuation
  private let writer: Task<Void, Never>

  /// Creates `folder` (which must not exist yet or be empty) and writes `session.json`.
  public init(folder: URL, info: SessionInfo) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    if info.keepsScreenshots {
      try fileManager.createDirectory(
        at: folder.appending(path: Self.framesFolder, directoryHint: .isDirectory),
        withIntermediateDirectories: true)
    }
    var writer = try Writer(folder: folder, info: info)
    try writer.writeInfo()
    self.folder = folder
    let (stream, continuation) = AsyncStream<Input>.makeStream(bufferingPolicy: .unbounded)
    inputs = continuation
    self.writer = Task.detached(priority: .utility) {
      for await input in stream {
        switch input {
        case .event(let event): writer.write(event)
        case .systemPrompt(let text): writer.writeSystemPrompt(text)
        case .frame(let id, let data): writer.writeFrame(id, data)
        case .finish(let at, let done):
          writer.finish(at: at)
          done.resume()
          return
        }
      }
    }
    log.info("recording to \(folder.lastPathComponent, privacy: .public)")
  }

  /// Makes a new folder in `store`, deletes the oldest recordings beyond the retention, and starts.
  public static func start(in store: RecordingStore, info: SessionInfo) throws -> SessionRecorder {
    let folder = try store.makeFolder(for: info.startedAt)
    let recorder = try SessionRecorder(folder: folder, info: info)
    let deleted = store.prune(except: folder)
    if !deleted.isEmpty { log.info("deleted \(deleted.count, privacy: .public) old recordings") }
    return recorder
  }

  public func record(_ event: SessionEvent, at date: Date) {
    inputs.yield(.event(RecordedEvent(at: date, event: event)))
  }

  func recordSystemPrompt(_ text: String) {
    inputs.yield(.systemPrompt(text))
  }

  /// Keeps the image for a frame that is about to be sent. Written to disk only when screenshots
  /// are kept; its size is noted either way.
  func recordFrame(_ id: FrameID, jpeg: Data) {
    inputs.yield(.frame(id, jpeg))
  }

  public func finish() async {
    await finish(at: Date())
  }

  public func finish(at date: Date) async {
    await withCheckedContinuation { done in
      // Already finished: nothing is listening.
      if case .terminated = inputs.yield(.finish(at: date, done: done)) { done.resume() }
      inputs.finish()
    }
    await writer.value
  }
}

/// Owned by the recorder's background task; nothing else touches it.
private struct Writer: Sendable {
  let folder: URL
  var info: SessionInfo
  let events: FileHandle
  let encoder = JSONEncoder.diagnostics
  /// Frame → its file, or `nil` if only its size was kept.
  var frames: [FrameID: (bytes: Int, file: String?)] = [:]
  /// Transcript phrases are written when something else happens, so a phrase that grows word by
  /// word is written once or twice rather than once per word.
  var pendingPhrases: [Int: RecordedEvent] = [:]
  var systemPrompts = 0
  var lastStatus: EngineStatus?
  var finished = false

  init(folder: URL, info: SessionInfo) throws {
    self.folder = folder
    self.info = info
    let url = folder.appending(path: SessionRecorder.eventsFile)
    FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
    events = try FileHandle(forWritingTo: url)
  }

  func writeInfo() throws {
    let encoder = JSONEncoder.diagnostics
    encoder.outputFormatting.insert(.prettyPrinted)
    try encoder.encode(info).write(to: folder.appending(path: SessionRecorder.infoFile), options: .atomic)
  }

  mutating func writeSystemPrompt(_ text: String) {
    systemPrompts += 1
    let name =
      systemPrompts == 1 ? SessionRecorder.systemPromptFile : "system-prompt-\(systemPrompts).txt"
    do {
      try Data(text.utf8).write(to: folder.appending(path: name), options: .atomic)
    } catch {
      log.error("could not write the system prompt: \(error.localizedDescription, privacy: .public)")
    }
  }

  mutating func writeFrame(_ id: FrameID, _ data: Data) {
    guard frames[id] == nil else { return }
    guard info.keepsScreenshots else {
      frames[id] = (data.count, nil)
      return
    }
    let name = FrameRef.fileName(for: id)
    do {
      try data.write(
        to: folder.appending(path: SessionRecorder.framesFolder).appending(path: name), options: .atomic)
      frames[id] = (data.count, "\(SessionRecorder.framesFolder)/\(name)")
      info.screenshots += 1
    } catch {
      frames[id] = (data.count, nil)
      log.error("could not save a screenshot: \(error.localizedDescription, privacy: .public)")
    }
  }

  mutating func write(_ recorded: RecordedEvent) {
    guard !finished else { return }
    if case .voice(.phrase(let id, _, _)) = recorded.event {
      let first = pendingPhrases[id]?.at ?? recorded.at
      pendingPhrases[id] = RecordedEvent(at: first, event: recorded.event)
      return
    }
    flushPhrases()
    var recorded = recorded
    note(&recorded)
    append(recorded)
  }

  /// Keeps the summary up to date and points frame references at their files.
  private mutating func note(_ recorded: inout RecordedEvent) {
    switch recorded.event {
    case .request(let text, _):
      if info.title == nil { setTitle(text) }
    case .voice(let voice):
      info.voice = true
      if case .delegated(let request) = voice, info.title == nil { setTitle(request) }
    case .engine(.command):
      info.commands += 1
    case .engine(.turnLatency(let latency)):
      switch latency.outcome {
      case .finished: break
      case .failed: info.failedTurns += 1
      case .cancelled: info.cancelledTurns += 1
      }
    case .engine(.status(let status)):
      lastStatus = status
    case .model(.request(let turn, let conversation, let count, let messages, let compacted, let tokens)):
      info.turns += 1
      let linked = messages.map { message in
        RecordedMessage(
          role: message.role,
          parts: message.parts.map { part in
            guard case .frame(var ref) = part, let saved = frames[ref.id] else { return part }
            ref.bytes = saved.bytes
            ref.file = saved.file
            return .frame(ref)
          })
      }
      recorded.event = .model(
        record: .request(
          turn: turn, conversation: conversation, messageCount: count, newMessages: linked,
          compacted: compacted, maxOutputTokens: tokens))
    default:
      break
    }
  }

  private mutating func setTitle(_ text: String) {
    let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    info.title = String(firstLine.prefix(200))
    try? writeInfo()
  }

  private mutating func flushPhrases() {
    guard !pendingPhrases.isEmpty else { return }
    for event in pendingPhrases.values.sorted(by: { $0.at < $1.at }) {
      append(event)
    }
    pendingPhrases = [:]
  }

  private func append(_ recorded: RecordedEvent) {
    do {
      var line = try encoder.encode(recorded)
      line.append(0x0A)
      try events.write(contentsOf: line)
    } catch {
      log.error("could not write an event: \(error.localizedDescription, privacy: .public)")
    }
  }

  mutating func finish(at date: Date) {
    guard !finished else { return }
    flushPhrases()
    finished = true
    try? events.close()
    info.endedAt = date
    switch lastStatus {
    case .finished(let message)?:
      info.outcome = .finished
      info.outcomeMessage = message
    case .stopped?:
      info.outcome = .stopped
    case .failed(let message)?:
      info.outcome = .failed
      info.outcomeMessage = message
    case .paused?:
      info.outcome = .paused
    case .waitingForScreen?, .thinking?, .acting?, .settling?:
      info.outcome = .interrupted
    case .idle?, nil:
      info.outcome = info.turns == 0 ? .empty : .interrupted
    }
    do {
      try writeInfo()
    } catch {
      log.error("could not finish the recording: \(error.localizedDescription, privacy: .public)")
    }
    let (name, turns, commands, screenshots) = (folder.lastPathComponent, info.turns, info.commands, info.screenshots)
    log.info(
      "recording \(name, privacy: .public) ended: \(turns, privacy: .public) turns, \(commands, privacy: .public) commands, \(screenshots, privacy: .public) screenshots"
    )
  }
}
