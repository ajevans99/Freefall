import Backends
import Clocks
import CommandLanguage
import CustomDump
import Dependencies
import Diagnostics
import Engine
import Foundation
import Synchronization
import Testing

/// A temporary folder that removes itself.
final class TemporaryFolder {
  let url: URL

  init() {
    url = FileManager.default.temporaryDirectory.appending(
      path: "FreefallDiagnosticsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }
}

/// Runs one task through a real engine whose backend is wrapped in a `RecordingBackend`, feeding the
/// recorder what the app would: the request, engine events and command results.
struct RecordedRun {
  var frames: [Frame] = [
    Frame.solid(id: FrameID(1), capturedAt: Date(timeIntervalSince1970: 1_000), red: 200),
    Frame.solid(id: FrameID(2), capturedAt: Date(timeIntervalSince1970: 1_001), green: 200),
  ]
  var keepsScreenshots = true
  var request = "Open Notes"
  /// Called for each command; the default completes everything.
  var outcome: @Sendable (CommandEnvelope) -> CommandResult.Outcome = { _ in .completed }

  @discardableResult
  func run(_ backend: any ModelBackend, in folder: URL) async throws -> SessionRecording {
    let info = SessionInfo(
      startedAt: Date(timeIntervalSince1970: 1_000), backend: backend.descriptor.name, model: "test-model",
      keepsScreenshots: keepsScreenshots)
    let recorder = try SessionRecorder(folder: folder, info: info)
    let recording = RecordingBackend(wrapping: backend, recorder: recorder)
    let engine = withDependencies {
      $0.modelBackend = recording
      $0.continuousClock = ImmediateClock()
      $0.date = DateGenerator { Date() }
      $0.uuid = .incrementing
    } operation: {
      Engine()
    }

    recorder.record(.request(text: request, source: .typed), at: Date())
    var frames = self.frames.makeIterator()
    engine.send(.frame(frames.next()!))
    engine.send(.utterance(request))
    loop: for await event in engine.events {
      recorder.record(.engine(event: event), at: Date())
      switch event {
      case .command(let envelope):
        // Each command changes the screen, so the next turn gets a new screenshot.
        if let frame = frames.next() { engine.send(.frame(frame)) }
        let now = Date()
        let result = CommandResult(id: envelope.id, outcome: outcome(envelope), startedAt: now, executedAt: now)
        recorder.record(.commandResult(result: result), at: now)
        engine.send(.commandFinished(result))
      case .status(.finished), .status(.failed), .status(.stopped), .status(.paused):
        break loop
      default:
        break
      }
    }
    engine.shutdown()
    await recorder.finish()
    return try SessionRecording.load(from: folder)
  }
}

func files(in folder: URL) -> [URL] {
  let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
  return (enumerator?.allObjects as? [URL] ?? []).filter {
    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
  }
}

@Suite(.timeLimit(.minutes(1))) struct SessionRecorderTests {
  @Test func aRecordedSessionReadsBackTurnByTurn() async throws {
    let folder = TemporaryFolder()
    let backend = ScriptedBackend(turns: [
      ScriptedTurn("move 10 20\nclick\n", pieceLength: 4),
      ScriptedTurn("done \"Opened Notes\"\n"),
    ])
    let recording = try await RecordedRun().run(backend, in: folder.url)

    #expect(recording.info.title == "Open Notes")
    #expect(recording.info.outcome == .finished)
    #expect(recording.info.outcomeMessage == "Opened Notes")
    #expect(recording.info.turns == 2)
    #expect(recording.info.commands == 2)
    #expect(recording.info.screenshots == 2)
    #expect(recording.info.endedAt != nil)
    #expect(recording.systemPrompt?.contains("Freefall") == true)
    #expect(recording.unreadableLines == 0)

    let turns = recording.turns
    try #require(turns.count == 2)
    expectNoDifference(turns[0].text, "move 10 20\nclick\n")
    #expect(turns[0].chunks.count == 5)
    expectNoDifference(turns[0].commands.map(\.command.line), ["move 10 20", "click"])
    #expect(turns[0].commands.allSatisfy { $0.result?.outcome == .completed && $0.latency != nil })
    #expect(turns[0].promptText.contains("User: Open Notes"))
    #expect(turns[0].screen?.sent == true)
    #expect(turns[0].settle?.reason != nil)
    #expect(turns[0].outcome == .finished)
    #expect(turns[1].modelEnd == .finished)

    let first = try #require(turns[0].sentScreen)
    let jpeg = try Data(contentsOf: try #require(recording.url(for: first)))
    #expect(Array(jpeg.prefix(2)) == [0xFF, 0xD8])
    #expect(first.bytes == jpeg.count)
    #expect(first.width == 192)

    #expect(recording.timeline.first.map { if case .request = $0 { true } else { false } } == true)
    #expect(recording.timeline.contains { if case .status(_, .finished) = $0 { true } else { false } })
  }

  @Test func withoutScreenshotsOnlyTheirSizeIsKept() async throws {
    let folder = TemporaryFolder()
    var run = RecordedRun()
    run.keepsScreenshots = false
    let recording = try await run.run(
      ScriptedBackend(turns: [ScriptedTurn("click\n"), ScriptedTurn("done\n")]), in: folder.url)

    #expect(files(in: folder.url).allSatisfy { $0.pathExtension != "jpg" })
    let sent = try #require(recording.turns.first?.sentScreen)
    #expect(sent.file == nil)
    #expect((sent.bytes ?? 0) > 0)
    #expect(recording.info.screenshots == 0)
  }

  @Test func anUnchangedScreenPointsBackToTheLastScreenshotSent() async throws {
    let folder = TemporaryFolder()
    var run = RecordedRun()
    run.frames = [run.frames[0]]
    let recording = try await run.run(
      ScriptedBackend(turns: [ScriptedTurn("key cmd+n\n"), ScriptedTurn("done\n")]), in: folder.url)

    let turns = recording.turns
    try #require(turns.count == 2)
    #expect(turns[1].screen?.sent == false)
    #expect(turns[1].screen?.changedCells == 0)
    let shown = try #require(recording.screenshot(for: turns[1]))
    #expect(shown.frame.id == FrameID(1))
    #expect(!shown.sentThisTurn)
  }

  @Test func failedAndCancelledCallsAreRecorded() async throws {
    let folder = TemporaryFolder()
    let recording = try await RecordedRun().run(
      ScriptedBackend(turns: [.failing("HTTP 500: overloaded", after: "move 1 1\n")]), in: folder.url)
    #expect(recording.info.outcome == .failed)
    #expect(recording.info.failedTurns == 1)
    let turn = try #require(recording.turns.first)
    #expect(turn.modelEnd == .failed("HTTP 500: overloaded"))
    #expect(turn.outcome == .failed("HTTP 500: overloaded"))
  }

  @Test func growingPhrasesAreWrittenOnceTheyStopGrowing() async throws {
    let folder = TemporaryFolder()
    let recorder = try SessionRecorder(
      folder: folder.url, info: SessionInfo(startedAt: Date(timeIntervalSince1970: 1), backend: "x"))
    let at = Date(timeIntervalSince1970: 2)
    recorder.record(.voice(record: .phrase(id: 1, speaker: .user, text: "open")), at: at)
    recorder.record(.voice(record: .phrase(id: 1, speaker: .user, text: "open notes")), at: at.addingTimeInterval(1))
    recorder.record(.voice(record: .delegated(request: "open notes")), at: at.addingTimeInterval(2))
    recorder.record(.voice(record: .phrase(id: 1, speaker: .user, text: "open notes please")), at: at.addingTimeInterval(3))
    await recorder.finish()
    await recorder.finish()

    let text = try String(contentsOf: folder.url.appending(path: "events.jsonl"), encoding: .utf8)
    #expect(text.split(separator: "\n").count == 3)
    let recording = try SessionRecording.load(from: folder.url)
    #expect(recording.info.voice)
    #expect(recording.info.title == "open notes")
    expectNoDifference(
      recording.timeline,
      [
        .voice(at: at, record: .phrase(id: 1, speaker: .user, text: "open notes please")),
        .voice(at: at.addingTimeInterval(2), record: .delegated(request: "open notes")),
      ])
  }

  @Test func aHalfWrittenLastLineIsSkipped() async throws {
    let folder = TemporaryFolder()
    let recorder = try SessionRecorder(
      folder: folder.url, info: SessionInfo(startedAt: Date(timeIntervalSince1970: 1), backend: "x"))
    recorder.record(.notice(text: "hello"), at: Date(timeIntervalSince1970: 2))
    await recorder.finish()
    let events = folder.url.appending(path: "events.jsonl")
    let handle = try FileHandle(forWritingTo: events)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(#"{"at":3,"event":{"notice""#.utf8))
    try handle.close()

    let recording = try SessionRecording.load(from: folder.url)
    #expect(recording.events.count == 1)
    #expect(recording.unreadableLines == 1)
  }

  @Test func aSessionThatEndsMidTaskIsInterrupted() async throws {
    let folder = TemporaryFolder()
    let recorder = try SessionRecorder(
      folder: folder.url, info: SessionInfo(startedAt: Date(timeIntervalSince1970: 1), backend: "x"))
    recorder.record(.engine(event: .status(.thinking(TurnID(1)))), at: Date(timeIntervalSince1970: 2))
    await recorder.finish(at: Date(timeIntervalSince1970: 5))
    let info = try SessionRecording.load(from: folder.url).info
    #expect(info.outcome == .interrupted)
    #expect(info.duration == 4)
  }
}

@Suite struct RecordingBackendTests {
  @Test func compactionIsNoticedAndOnlyNewMessagesAreKept() async throws {
    let folder = TemporaryFolder()
    let recorder = try SessionRecorder(
      folder: folder.url, info: SessionInfo(startedAt: Date(timeIntervalSince1970: 1), backend: "x"))
    let backend = RecordingBackend(
      wrapping: ScriptedBackend { _, _ in ScriptedTurn("ok\n") }, recorder: recorder)
    let system = ModelMessage(role: .system, text: "You are Freefall.")
    let conversation = UUID(0)
    func send(_ turn: Int, _ messages: [ModelMessage]) async throws {
      let request = ModelRequest(
        sessionID: conversation, turn: TurnID(turn), messages: [system] + messages, options: ModelOptions())
      for try await _ in backend.respond(to: request) {}
    }
    let one = ModelMessage(role: .user, text: "one")
    let reply = ModelMessage(role: .assistant, text: "ok\n")
    try await send(1, [one])
    try await send(2, [one, reply, ModelMessage(role: .user, text: "two")])
    try await send(3, [ModelMessage(role: .user, text: "summary"), ModelMessage(role: .user, text: "three")])
    await recorder.finish()

    let turns = try SessionRecording.load(from: folder.url).turns
    expectNoDifference(turns.map(\.compacted), [false, false, true])
    expectNoDifference(turns.map { $0.newMessages.map(\.text) }, [["one"], ["ok\n", "two"], ["summary", "three"]])
    expectNoDifference(turns.map(\.messageCount), [2, 4, 3])
  }
}

@Suite struct RecordingStoreTests {
  @Test func foldersAreNamedForTheirStartAndNeverReused() throws {
    let root = TemporaryFolder()
    let store = RecordingStore(root: root.url)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let date = Date(timeIntervalSince1970: 1_766_430_000)
    let first = try store.makeFolder(for: date, calendar: calendar)
    let second = try store.makeFolder(for: date, calendar: calendar)
    #expect(first.lastPathComponent == "20251222-190000")
    #expect(second.lastPathComponent == "20251222-190000-2")
  }

  @Test func onlyTheNewestRecordingsAreKeptAndNothingElseIsTouched() throws {
    let root = TemporaryFolder()
    let store = RecordingStore(root: root.url)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    var folders: [URL] = []
    for minute in 0..<23 {
      let started = Date(timeIntervalSince1970: 1_766_430_000 + Double(minute * 60))
      let folder = try store.makeFolder(for: started, calendar: calendar)
      try JSONEncoder().encode(SessionInfo(startedAt: started, backend: "x"))
        .write(to: folder.appending(path: "session.json"))
      folders.append(folder)
    }
    let stranger = root.url.appending(path: "Notes", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: true)
    let unfinished = root.url.appending(path: "20200101-000000", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)

    let deleted = store.prune(keeping: 20, except: folders[0])
    // The newest 20 stay, and so does the live one even though it is older.
    expectNoDifference(Set(deleted.map(\.lastPathComponent)), Set(folders[1...2].map(\.lastPathComponent)))
    #expect(FileManager.default.fileExists(atPath: folders[0].path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: stranger.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: unfinished.path(percentEncoded: false)))
    #expect(store.list().first?.url.lastPathComponent == folders[22].lastPathComponent)
    #expect(store.list().count == 21)
  }
}

@Suite struct PointerMarkersTests {
  @Test func pointerCommandsAreNumberedWhereTheyLanded() throws {
    let commands = try [
      "move 100 100", "click", "move +10 -5", #"type "hi""#, "click right 40 50", "drag 60 70", "scroll 0 3",
      #"confirm "Send" 2000 : click double 5 6"#, "key enter",
    ].enumerated().map { (id: CommandID($0.offset + 1) as CommandID?, command: try Command(parsing: $0.element)) }

    let (markers, end) = PointerMarkers.markers(for: commands, startingAt: nil)
    expectNoDifference(
      markers.map { [$0.number, Int($0.point.x), Int($0.point.y), $0.command!.rawValue] },
      [[1, 100, 100, 1], [2, 100, 100, 2], [3, 110, 95, 3], [4, 40, 50, 5], [5, 60, 70, 6], [6, 60, 70, 7], [7, 5, 6, 8]])
    #expect(markers[1].inferred)
    #expect(markers[4].kind == .drag(from: PicturePoint(x: 40, y: 50)))
    #expect(markers[6].kind == .click(button: .left, count: 2))
    #expect(end == PicturePoint(x: 5, y: 6))
  }

  @Test func aClickWithNoKnownPositionHasNoMarker() throws {
    let (markers, end) = PointerMarkers.markers(for: [(nil, try Command(parsing: "click"))], startingAt: nil)
    #expect(markers.isEmpty)
    #expect(end == nil)
  }
}
