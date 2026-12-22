import Backends
import Clocks
import Dependencies
import Engine
import Foundation
import Testing

/// Every replay in `Replays/` runs through the engine to `done`, using exactly its own turns and
/// without a line the parser rejects. Add a session that went wrong by exporting its recording
/// (Details → Recordings → Export as Replay…) into that folder.
@Suite(.timeLimit(.minutes(1))) struct ReplayTests {
  static var replays: [URL] {
    let folder = Bundle.module.resourceURL!.appending(path: "Replays", directoryHint: .isDirectory)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    return names.filter { $0.hasSuffix(".jsonl") }.sorted().map { folder.appending(path: $0) }
  }

  @Test func thereIsAtLeastOneReplay() {
    #expect(!Self.replays.isEmpty)
  }

  @Test(arguments: replays)
  func replayRunsToTheEnd(_ url: URL) async throws {
    let turns = try ScriptedTurn.parseReplay(String(contentsOf: url, encoding: .utf8))
    // Replays keep the delays they streamed at; an immediate clock skips them.
    let backend = withDependencies { $0.continuousClock = ImmediateClock() } operation: {
      ScriptedBackend(turns: turns)
    }
    let harness = Harness(backend: backend)
    harness.sendScreen(1)
    harness.send(.utterance("Replay \(url.lastPathComponent)"))
    _ = await harness.runUntilTerminal()

    guard case .finished = harness.statuses.last else {
      Issue.record("\(url.lastPathComponent) ended with \(String(describing: harness.statuses.last))")
      return
    }
    #expect(backend.requests.count == turns.count)
    #expect(!harness.events.contains { if case .parseError = $0 { true } else { false } })
  }
}
