import CommandLanguage
import Engine
import Foundation

/// A recording read back from disk and arranged as a timeline for the viewer and the exporter.
public struct SessionRecording: Sendable {
  public var folder: URL
  public var info: SessionInfo
  public var systemPrompt: String?
  public var events: [RecordedEvent]
  /// Lines of `events.jsonl` that could not be read, such as a half-written last line.
  public var unreadableLines: Int
  public var timeline: [TimelineItem]

  public init(folder: URL, info: SessionInfo, systemPrompt: String?, events: [RecordedEvent], unreadableLines: Int = 0) {
    self.folder = folder
    self.info = info
    self.systemPrompt = systemPrompt
    self.events = events
    self.unreadableLines = unreadableLines
    timeline = TimelineBuilder.build(events)
  }

  public static func load(from folder: URL) throws -> SessionRecording {
    let decoder = JSONDecoder.diagnostics
    let info = try decoder.decode(
      SessionInfo.self, from: Data(contentsOf: folder.appending(path: SessionRecorder.infoFile)))
    let systemPrompt = try? String(
      contentsOf: folder.appending(path: SessionRecorder.systemPromptFile), encoding: .utf8)
    let text = (try? String(contentsOf: folder.appending(path: SessionRecorder.eventsFile), encoding: .utf8)) ?? ""
    var events: [RecordedEvent] = []
    var unreadable = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
      if let event = try? decoder.decode(RecordedEvent.self, from: Data(line.utf8)) {
        events.append(event)
      } else {
        unreadable += 1
      }
    }
    return SessionRecording(
      folder: folder, info: info, systemPrompt: systemPrompt, events: events, unreadableLines: unreadable)
  }

  public var turns: [TurnRecord] {
    timeline.compactMap { if case .turn(let turn) = $0 { turn } else { nil } }
  }

  /// Where a recorded frame's JPEG is, if it was kept.
  public func url(for frame: FrameRef) -> URL? {
    guard let file = frame.file else { return nil }
    let url = folder.appending(path: file)
    return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
  }

  /// The whole-screen picture the model had in front of it on `turn`: the one sent with it, or the
  /// last one sent before when the screen hadn't changed.
  public func screenshot(for turn: TurnRecord) -> (frame: FrameRef, sentThisTurn: Bool)? {
    if let sent = turn.sentScreen { return (sent, true) }
    for earlier in turns.reversed() where earlier.id < turn.id {
      if let sent = earlier.sentScreen { return (sent, false) }
    }
    return nil
  }
}

public enum TimelineItem: Hashable, Sendable, Identifiable {
  case request(at: Date, text: String, source: RequestSource)
  case conversationStarted(at: Date, pictureSize: PictureSize)
  case turn(TurnRecord)
  case intervention(at: Date, scope: InputScope)
  case confirm(at: Date, label: String, milliseconds: Int)
  /// A task ended (or paused).
  case status(at: Date, status: EngineStatus)
  case notice(at: Date, text: String)
  case voice(at: Date, record: VoiceRecord)

  public var id: String {
    switch self {
    case .turn(let turn): "turn-\(turn.id.rawValue)"
    case .voice(let at, .phrase(let id, _, _)): "phrase-\(id)-\(at.timeIntervalSince1970)"
    default: "\(at.timeIntervalSince1970)-\(kind)"
    }
  }

  public var at: Date {
    switch self {
    case .request(let at, _, _), .conversationStarted(let at, _), .intervention(let at, _),
      .confirm(let at, _, _), .status(let at, _), .notice(let at, _), .voice(let at, _):
      at
    case .turn(let turn): turn.startedAt
    }
  }

  private var kind: String {
    switch self {
    case .request: "request"
    case .conversationStarted: "conversation"
    case .turn: "turn"
    case .intervention: "intervention"
    case .confirm: "confirm"
    case .status: "status"
    case .notice: "notice"
    case .voice: "voice"
    }
  }
}

/// One model call and everything it led to.
public struct TurnRecord: Hashable, Sendable, Identifiable {
  public struct Chunk: Hashable, Sendable {
    public var at: Date
    public var text: String
  }

  public struct CommandRecord: Hashable, Sendable, Identifiable {
    public var envelope: CommandEnvelope
    public var result: CommandResult?
    public var latency: CommandLatency?
    public var id: CommandID { envelope.id }
    public var command: Command { envelope.command }
  }

  public struct Screen: Hashable, Sendable {
    public var frame: FrameID
    public var capturedAt: Date
    public var sent: Bool
    public var changedCells: Int?
  }

  /// Waiting for the screen to settle after this turn's commands, before the next turn.
  public struct Settle: Hashable, Sendable {
    public var startedAt: Date
    public var endedAt: Date?
    public var zooms: Int
    public var reason: SettleEnd?
    public var screenChanges: Int?

    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
  }

  public enum ModelEnd: Hashable, Sendable {
    case finished
    case failed(String)
    case cancelled
  }

  public var id: TurnID
  /// The first thing recorded about this turn.
  public var startedAt: Date
  public var screen: Screen?
  public var requestAt: Date?
  public var conversation: UUID?
  public var messageCount: Int?
  public var newMessages: [RecordedMessage] = []
  public var compacted = false
  public var chunks: [Chunk] = []
  public var usage: ModelUsage?
  public var modelEnd: ModelEnd?
  public var latency: TurnLatency?
  public var commands: [CommandRecord] = []
  public var zooms: [PictureRect] = []
  public var parseErrors: [ParseError] = []
  public var settle: Settle?

  public init(id: TurnID, startedAt: Date) {
    self.id = id
    self.startedAt = startedAt
  }

  public var text: String { chunks.map(\.text).joined() }

  /// The whole-screen frame sent with this turn's request.
  public var sentScreen: FrameRef? {
    newMessages.last(where: { $0.role == .user })?.frames.last(where: { $0.zoom == nil })
  }

  public var zoomFrames: [FrameRef] {
    newMessages.flatMap(\.frames).filter { $0.zoom != nil }
  }

  /// What the engine told the model this turn, without the screenshot: the request, notes on the
  /// last commands, zoom captions.
  public var promptText: String {
    newMessages.filter { $0.role == .user }.map(\.text).joined(separator: "\n")
  }

  public var outcome: TurnOutcome? { latency?.outcome }
}

enum TimelineBuilder {
  static func build(_ events: [RecordedEvent]) -> [TimelineItem] {
    var items: [TimelineItem] = []
    var turns: [TurnID: TurnRecord] = [:]
    var turnOfCommand: [CommandID: TurnID] = [:]
    var phraseIndex: [Int: Int] = [:]
    var lastTurn: TurnID?

    func touch(_ id: TurnID, at: Date) {
      if turns[id] == nil {
        turns[id] = TurnRecord(id: id, startedAt: at)
        items.append(.turn(TurnRecord(id: id, startedAt: at)))
      }
      lastTurn = max(lastTurn ?? id, id)
    }

    for recorded in events {
      let at = recorded.at
      switch recorded.event {
      case .request(let text, let source):
        items.append(.request(at: at, text: text, source: source))
      case .intervention(let scope):
        items.append(.intervention(at: at, scope: scope))
      case .confirmArmed(let label, let milliseconds):
        items.append(.confirm(at: at, label: label, milliseconds: milliseconds))
      case .confirmEnded:
        break
      case .notice(let text):
        items.append(.notice(at: at, text: text))
      case .voice(let record):
        if case .phrase(let id, _, _) = record, let index = phraseIndex[id] {
          items[index] = .voice(at: items[index].at, record: record)
        } else {
          if case .phrase(let id, _, _) = record { phraseIndex[id] = items.count }
          items.append(.voice(at: at, record: record))
        }
      case .commandResult(let result):
        guard let turn = turnOfCommand[result.id],
          let index = turns[turn]?.commands.firstIndex(where: { $0.id == result.id })
        else { continue }
        turns[turn]!.commands[index].result = result

      case .model(let record):
        let id = record.turn
        touch(id, at: at)
        switch record {
        case .request(_, let conversation, let count, let messages, let compacted, _):
          turns[id]!.requestAt = at
          turns[id]!.conversation = conversation
          turns[id]!.messageCount = count
          turns[id]!.newMessages = messages
          turns[id]!.compacted = compacted
        case .chunk(_, let text):
          turns[id]!.chunks.append(TurnRecord.Chunk(at: at, text: text))
        case .usage(_, let usage):
          turns[id]!.usage = usage
        case .finished:
          turns[id]!.modelEnd = .finished
        case .failed(_, let message):
          turns[id]!.modelEnd = .failed(message)
        case .cancelled:
          turns[id]!.modelEnd = .cancelled
        }

      case .engine(let event):
        switch event {
        case .command(let envelope):
          touch(envelope.turn, at: at)
          turns[envelope.turn]!.commands.append(TurnRecord.CommandRecord(envelope: envelope))
          turnOfCommand[envelope.id] = envelope.turn
        case .commandLatency(let latency):
          guard let index = turns[latency.turn]?.commands.firstIndex(where: { $0.id == latency.command })
          else { continue }
          turns[latency.turn]!.commands[index].latency = latency
        case .turnLatency(let latency):
          touch(latency.turn, at: at)
          turns[latency.turn]!.latency = latency
        case .captureZoom(let rect):
          if let lastTurn { turns[lastTurn]!.zooms.append(rect) }
        case .parseError(let error):
          if let lastTurn { turns[lastTurn]!.parseErrors.append(error) }
        case .status(let status):
          switch status {
          case .finished, .stopped, .failed, .paused:
            items.append(.status(at: at, status: status))
          case .idle, .waitingForScreen, .thinking, .acting, .settling:
            break
          }
        case .trace(let trace):
          switch trace {
          case .conversationStarted(_, let size):
            items.append(.conversationStarted(at: at, pictureSize: size))
          case .screenChosen(let turn, let frame, let capturedAt, let sent, let cells):
            touch(turn, at: at)
            turns[turn]!.screen = TurnRecord.Screen(
              frame: frame, capturedAt: capturedAt, sent: sent, changedCells: cells)
          case .settleStarted(let turn, let zooms, let startedAt):
            touch(turn, at: at)
            turns[turn]!.settle = TurnRecord.Settle(startedAt: startedAt, zooms: zooms)
          case .settleEnded(let turn, let reason, let changes, let endedAt):
            touch(turn, at: at)
            if turns[turn]!.settle == nil {
              turns[turn]!.settle = TurnRecord.Settle(startedAt: endedAt, zooms: 0)
            }
            turns[turn]!.settle!.endedAt = endedAt
            turns[turn]!.settle!.reason = reason
            turns[turn]!.settle!.screenChanges = changes
          }
        case .cancelPending, .backendActive, .finished, .screenWanted:
          break
        }
      }
    }

    return items.map { item in
      if case .turn(let placeholder) = item, let turn = turns[placeholder.id] { return .turn(turn) }
      return item
    }
  }
}
