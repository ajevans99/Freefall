import Backends
import Clocks
import CustomDump
import Dependencies
import Engine
import Foundation
import Testing

@Suite struct ScriptedTurnTests {
  @Test func textIsSplitIntoPiecesThatIgnoreLineBoundaries() {
    let turn = ScriptedTurn("move 1 2\nclick\n", pieceLength: 4)
    expectNoDifference(turn.chunks.map(\.text), ["move", " 1 2", "\ncli", "ck\n"])
  }

  @Test func replayLinesBecomeTurnsWithDelaysAndFailures() throws {
    let replay = """
      # a comment
      {"turn":0,"text":"move 10 10\\n","delayMs":120}
      {"turn":0,"text":"click\\n"}

      {"turn":1,"text":"done\\n"}
      {"turn":1,"error":"boom"}
      """
    let turns = try ScriptedTurn.parseReplay(replay)
    #expect(turns.count == 2)
    expectNoDifference(
      turns[0].chunks,
      [
        .init("move 10 10\n", delay: .milliseconds(120)),
        .init("click\n", delay: .zero),
      ])
    #expect(turns[0].failure == nil)
    expectNoDifference(turns[1].failure, "boom")
  }

  @Test func replayWithAGapInTurnNumbersIsRejected() {
    #expect(throws: ScriptedTurn.ReplayError.self) {
      try ScriptedTurn.parseReplay(#"{"turn":0,"text":"a"}"# + "\n" + #"{"turn":2,"text":"b"}"#)
    }
  }

  @Test func replayReportsTheLineThatDidNotParse() {
    do {
      _ = try ScriptedTurn.parseReplay("{\"turn\":0,\"text\":\"ok\"}\nnot json")
      Issue.record("Expected a ReplayError")
    } catch let error as ScriptedTurn.ReplayError {
      #expect(error.line == 2)
    } catch {
      Issue.record("Unexpected error \(error)")
    }
  }

  @Test func anEmptyReplayHasNoTurns() throws {
    #expect(try ScriptedTurn.parseReplay("").isEmpty)
    #expect(try ScriptedTurn.parseReplay("# nothing\n\n").isEmpty)
  }
}

@Suite(.timeLimit(.minutes(1))) struct ScriptedBackendTests {
  static func request(index: Int = 0, frameSize: (Int, Int)? = nil) -> ModelRequest {
    var parts: [ModelMessage.Part] = [.text("User: hi")]
    if let frameSize {
      parts.append(
        .frame(.solid(id: FrameID(1), width: frameSize.0, height: frameSize.1)))
    }
    return ModelRequest(
      sessionID: UUID(), turn: TurnID(index + 1),
      messages: [ModelMessage(role: .user, parts: parts)], options: ModelOptions())
  }

  static func text(of stream: AsyncThrowingStream<ModelChunk, any Error>) async throws -> String {
    var text = ""
    for try await chunk in stream {
      if case .text(let piece) = chunk { text += piece }
    }
    return text
  }

  @Test func repliesWithEachTurnInOrderAndRecordsTheRequests() async throws {
    let backend = ScriptedBackend(turns: [ScriptedTurn("one\n"), ScriptedTurn("two\n")])
    let first = try await Self.text(of: backend.respond(to: Self.request(index: 0)))
    let second = try await Self.text(of: backend.respond(to: Self.request(index: 1)))
    expectNoDifference([first, second], ["one\n", "two\n"])
    expectNoDifference(backend.requests.map(\.turn), [TurnID(1), TurnID(2)])
  }

  @Test func onceTheScriptIsUsedUpItFinishesTheTask() async throws {
    let backend = ScriptedBackend(turns: [])
    let reply = try await Self.text(of: backend.respond(to: Self.request()))
    expectNoDifference(reply, "done \"End of script.\"\n")
  }

  @Test func aFailingTurnDeliversItsTextThenThrows() async throws {
    let backend = ScriptedBackend(turns: [.failing("rate limited", after: "move 1 1\n")])
    var received = ""
    do {
      for try await chunk in backend.respond(to: Self.request()) {
        if case .text(let piece) = chunk { received += piece }
      }
      Issue.record("Expected the stream to fail")
    } catch let error as ScriptedFailure {
      #expect(error.message == "rate limited")
    }
    expectNoDifference(received, "move 1 1\n")
  }

  @Test func chunkDelaysFollowTheInjectedClock() async throws {
    let clock = TestClock<Duration>()
    let backend = withDependencies {
      $0.continuousClock = clock
    } operation: {
      ScriptedBackend(turns: [
        ScriptedTurn(chunks: [.init("a", delay: .seconds(1)), .init("b", delay: .seconds(1))])
      ])
    }
    let reply = Task { try await Self.text(of: backend.respond(to: Self.request())) }
    try await Task.sleep(for: .milliseconds(20))
    await clock.advance(by: .seconds(1))
    try await Task.sleep(for: .milliseconds(20))
    await clock.advance(by: .seconds(1))
    let text = try await reply.value
    expectNoDifference(text, "ab")
  }

  static func demo() -> ScriptedBackend {
    withDependencies {
      $0.continuousClock = ImmediateClock()
    } operation: {
      ScriptedBackend.demo()
    }
  }

  @Test func theDemoPositionsItselfFromTheScreenshotItWasSent() async throws {
    let small = try await Self.text(of: Self.demo().respond(to: Self.request(frameSize: (200, 100))))
    let large = try await Self.text(of: Self.demo().respond(to: Self.request(frameSize: (2000, 1000))))
    #expect(small.contains("label 100 12 "))
    #expect(large.contains("label 1000 120 "))
  }

  @Test func theDemoEndsWithDone() async throws {
    let backend = Self.demo()
    var last = ""
    for index in 0..<2 {
      last = try await Self.text(of: backend.respond(to: Self.request(index: index, frameSize: (192, 108))))
    }
    #expect(last.contains("done \"Demo finished.\""))
  }
}
