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

/// Answers every request with one streamed Chat Completions reply and remembers the headers.
final class StubChatServer: URLProtocol, @unchecked Sendable {
  static let authorizations = Mutex<[String]>([])
  static let reply = Mutex("")

  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubChatServer.self]
    return URLSession(configuration: configuration)
  }

  static func sse(_ text: String) -> String {
    let content = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    return """
      data: {"choices":[{"delta":{"content":\(content)}}]}

      data: {"choices":[],"usage":{"prompt_tokens":900,"completion_tokens":12,"prompt_tokens_details":{"cached_tokens":0}}}

      data: [DONE]


      """
  }

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "keys.stub.example" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.authorizations.withLock { $0.append(request.value(forHTTPHeaderField: "Authorization") ?? "") }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/event-stream"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(Self.sse(Self.reply.withLock { $0 }).utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct RecordingPrivacyTests {
  @Test func theAPIKeyNeverReachesARecording() async throws {
    let key = "sk-proj-FAKEKEY-\(UUID().uuidString)-do-not-record"
    StubChatServer.reply.withLock { $0 = "move 10 20\nclick\ndone \"ok\"\n" }
    let backend = OpenAICompatibleBackend(
      configuration: OpenAICompatibleConfiguration(
        name: "Stub", baseURL: URL(string: "https://keys.stub.example/v1")!, model: "vision-1", apiKey: key),
      session: StubChatServer.session())

    let folder = TemporaryFolder()
    let recording = try await RecordedRun().run(backend, in: folder.url)

    // The key was really used…
    #expect(StubChatServer.authorizations.withLock { $0 }.contains("Bearer \(key)"))
    #expect(recording.info.outcome == .finished)
    #expect(recording.turns.first?.usage?.inputTokens == 900)
    // …and is in none of the files.
    let written = files(in: folder.url)
    #expect(written.count >= 4)
    for file in written {
      let data = try Data(contentsOf: file)
      #expect(data.range(of: Data(key.utf8)) == nil, "\(file.lastPathComponent) contains the key")
      #expect(data.range(of: Data("FAKEKEY".utf8)) == nil, "\(file.lastPathComponent) contains part of the key")
    }
  }
}

@Suite(.timeLimit(.minutes(1))) struct ReplayExportTests {
  @Test func anExportedRecordingReplaysTheSameCommands() async throws {
    let folder = TemporaryFolder()
    let original = ScriptedBackend(turns: [
      ScriptedTurn("move 10 20\nclick\n", pieceLength: 5),
      ScriptedTurn(#"type "hello""# + "\nkey enter\n"),
      ScriptedTurn("done \"Sent\"\n"),
    ])
    let recording = try await RecordedRun().run(original, in: folder.url)
    let replay = ReplayExporter.replay(of: recording)
    #expect(replay.hasPrefix("# Freefall replay of "))
    #expect(replay.contains("# Request: Open Notes"))

    let turns = try ScriptedTurn.parseReplay(replay)
    #expect(turns.count == 3)
    #expect(turns[0].chunks.count == 4)
    let again = TemporaryFolder()
    // A replay keeps the recorded gaps between chunks; on a slow machine those are real sleeps.
    let replayBackend = withDependencies {
      $0.continuousClock = ImmediateClock()
    } operation: {
      ScriptedBackend(turns: turns)
    }
    let replayed = try await RecordedRun().run(replayBackend, in: again.url)
    expectNoDifference(
      replayed.turns.flatMap(\.commands).map(\.command.line),
      recording.turns.flatMap(\.commands).map(\.command.line))
    #expect(replayed.info.outcomeMessage == "Sent")
  }

  @Test func failuresBecomeErrorLines() async throws {
    let folder = TemporaryFolder()
    let recording = try await RecordedRun().run(
      ScriptedBackend(turns: [.failing("HTTP 429: slow down", after: "move 1 1\n")]), in: folder.url)
    let turns = try ScriptedTurn.parseReplay(ReplayExporter.replay(of: recording))
    #expect(turns.count == 1)
    #expect(turns[0].failure == "HTTP 429: slow down")
    #expect(turns[0].chunks.map(\.text) == ["move 1 1\n"])
  }
}
