import CommandLanguage
import CustomDump
import Engine
import Foundation
import Testing

@Suite struct TranscriptTests {
  static func frame(_ id: Int) -> Frame {
    Frame.solid(id: FrameID(id), width: 8, height: 4, blue: UInt8(id))
  }

  @Test func systemPromptDescribesThePictureAndEveryCommand() {
    let prompt = SystemPrompt.text(pictureSize: PictureSize(width: 1280, height: 720))
    #expect(prompt.contains("1280x720"))
    for verb in Command.verbs {
      #expect(prompt.contains(verb), "prompt should mention \(verb)")
    }
    #expect(prompt.contains("confirm"))
  }

  @Test func startsWithOnlyTheSystemMessage() {
    let transcript = Transcript(pictureSize: PictureSize(width: 192, height: 108))
    #expect(transcript.messages.map(\.role) == [.system])
    #expect(transcript.frameCount == 0)
  }

  @Test func userTurnsCarryTextNotesAndTheScreen() {
    var transcript = Transcript(pictureSize: PictureSize(width: 8, height: 4))
    transcript.appendUserTurn(
      userText: "open mail", notes: ["Something happened"], screen: .frame(Self.frame(1)))
    transcript.appendAssistant("click 1 2\n")
    transcript.appendUserTurn(userText: nil, notes: [], screen: .unchanged)

    let first = transcript.messages[1]
    #expect(first.role == .user)
    #expect(first.text.contains("User: open mail"))
    #expect(first.text.contains("[freefall] Something happened"))
    #expect(first.frames.map(\.id) == [FrameID(1)])
    #expect(transcript.messages[3].text.contains("has not changed"))
    #expect(transcript.messages[3].frames.isEmpty)
  }

  @Test func zoomFramesAreLabelledWithTheirRegion() {
    var transcript = Transcript(pictureSize: PictureSize(width: 8, height: 4))
    let rect = PictureRect(x: 1, y: 2, width: 3, height: 4)
    transcript.appendUserTurn(
      userText: nil, notes: [], screen: .unchanged,
      zooms: [Frame.solid(id: FrameID(9), kind: .zoom(rect), width: 3, height: 4)])
    #expect(transcript.messages[1].text.contains("Zoom of x=1 y=2 w=3 h=4"))
    #expect(transcript.messages[1].frames.count == 1)
  }

  @Test func compactionReplacesOldestScreenshotsInOneBlock() {
    var transcript = Transcript(
      pictureSize: PictureSize(width: 8, height: 4),
      policy: .init(highWatermark: 4, lowWatermark: 2))
    var snapshots: [[ModelMessage]] = []
    var compactions: [Int] = []
    for id in 1...9 {
      transcript.appendUserTurn(userText: nil, notes: [], screen: .frame(Self.frame(id)))
      if transcript.compactIfNeeded() { compactions.append(id) }
      snapshots.append(transcript.messages)
      transcript.appendAssistant("click\n")
    }

    // Compaction happens in blocks (when a 5th screenshot arrives), not on every turn.
    #expect(compactions == [5, 8])
    #expect(transcript.frameCount == 3)
    #expect(transcript.messages.count == 1 + 9 * 2)

    // Between compactions the earlier conversation is untouched, byte for byte.
    #expect(Array(snapshots[6].prefix(snapshots[5].count)) == snapshots[5])
    #expect(Array(snapshots[3].prefix(snapshots[2].count)) == snapshots[2])
    // Frames that remain are the newest ones.
    let remaining = transcript.messages.flatMap(\.frames).map(\.id.rawValue)
    #expect(remaining == [7, 8, 9])
  }

  @Test func compactionLeavesPlaceholdersInPlace() {
    var transcript = Transcript(
      pictureSize: PictureSize(width: 8, height: 4),
      policy: .init(highWatermark: 2, lowWatermark: 1))
    for id in 1...3 {
      transcript.appendUserTurn(userText: nil, notes: [], screen: .frame(Self.frame(id)))
    }
    let compacted = transcript.compactIfNeeded()
    #expect(compacted)
    #expect(transcript.messages[1].text.contains(Transcript.omittedFramePlaceholder))
    #expect(transcript.messages[2].text.contains(Transcript.omittedFramePlaceholder))
    #expect(transcript.messages[3].frames.map(\.id) == [FrameID(3)])
    let compactedAgain = transcript.compactIfNeeded()
    #expect(!compactedAgain)
  }
}
