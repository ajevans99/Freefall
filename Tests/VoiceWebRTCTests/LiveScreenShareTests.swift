import CoreGraphics
import CoreText
import Engine
import Foundation
import Synchronization
import Testing
import Voice
import VoiceWebRTC

/// Whether OpenAI's real GPT-Live can read a shared screen: a synthetic screen with text in several
/// sizes goes over the WebRTC video track (no microphone or speakers), then GPT-Live is asked to read
/// it aloud. Billable (about $0.05), so it is skipped unless `FREEFALL_LIVE_VOICE=1` and
/// `FREEFALL_LIVE_API_KEY` are set:
///
///     FREEFALL_LIVE_VOICE=1 FREEFALL_LIVE_API_KEY="$(security find-generic-password -s <item> -w)" \
///       swift test --filter LiveScreenShareTests
@Suite(
  .serialized,
  .timeLimit(.minutes(2)),
  .enabled(
    if: ProcessInfo.processInfo.environment["FREEFALL_LIVE_VOICE"] == "1"
      && ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] != nil,
    "Set FREEFALL_LIVE_VOICE=1 and FREEFALL_LIVE_API_KEY to talk to GPT-Live")
)
struct LiveScreenShareTests {
  /// What the screen shows, largest first, with the point size it is drawn at on a 1280×800 screen.
  static let lines: [(text: String, size: CGFloat)] = [
    ("Quarterly Report, Draft 7", 44),
    ("Total due: $4,382.19", 28),
    ("Meeting moved to 3:45 PM in room Juniper", 18),
    ("Reference code: KX-2291-B", 12),
  ]

  @Test func gptLiveReadsTextOnASharedScreen() async throws {
    let apiKey = ProcessInfo.processInfo.environment["FREEFALL_LIVE_API_KEY"] ?? ""
    let transport = WebRTCLiveTransport(
      signaling: LiveWebRTCSignaling(apiKey: apiKey), options: .init(usesAudio: false, sharesScreen: true))
    let session = LiveSession(
      transport: transport,
      configuration: LiveSessionConfiguration(
        instructions: """
          You can see the user's screen as video. When asked about it, read the text you can see exactly, \
          word for word, and say plainly when something is too small to read.
          """))

    let started = Date()
    try await session.start()
    let ready = Date().timeIntervalSince(started)
    let canShare = await transport.canShareScreen

    let transcript = Transcript()
    let collector = Task {
      for await event in session.events {
        if case .outputTranscript(let delta) = event { transcript.add(delta.text) }
      }
    }
    let image = try Self.screen()
    let pump = Task {
      var id = 1
      while !Task.isCancelled {
        await session.shareFrame(Self.frame(image, id: id))
        id += 1
        try? await Task.sleep(for: .milliseconds(250))
      }
    }

    var asked: Date?
    do {
      // Give GPT-Live a few frames before asking.
      try await Task.sleep(for: .seconds(3))
      asked = Date()
      try await session.send(
        .instructionsAppend(
          "Now read aloud, word for word, all the text you can see on the shared screen, from top to bottom.",
          delegationID: nil))
      // Wait for the reply to start, then for it to stop growing.
      let deadline = Date().addingTimeInterval(25)
      while Date() < deadline {
        try await Task.sleep(for: .milliseconds(200))
        if let last = transcript.lastChangeAt, Date().timeIntervalSince(last) > 3 { break }
      }
    } catch {
      pump.cancel()
      _ = await session.close()
      throw error
    }
    pump.cancel()
    let summary = await session.close()
    collector.cancel()

    let said = transcript.text
    let firstWords = asked.flatMap { asked in
      transcript.firstAt.map { String(format: "%.2f s", $0.timeIntervalSince(asked)) }
    }
    print("live screen: session.started after \(String(format: "%.2f", ready)) s; video accepted \(canShare)")
    print("live screen: asked → first words \(firstWords ?? "never")")
    print("live screen: GPT-Live said: \(said)")
    for line in Self.lines {
      let normalized = said.lowercased().filter { $0.isLetter || $0.isNumber }
      let wanted = line.text.lowercased().filter { $0.isLetter || $0.isNumber }
      print("live screen: \(Int(line.size)) pt “\(line.text)”: \(normalized.contains(wanted) ? "read exactly" : "not read exactly")")
    }
    print(
      "live screen: closed (\(summary.reason?.rawValue ?? "no reason")); usage \(summary.usageSeconds.map(String.init) ?? "unknown") s; confirmed \(summary.confirmed)"
    )

    #expect(canShare)
    #expect(!said.isEmpty)
    #expect(summary.confirmed)
  }

  private static func screen() throws -> CGImage {
    let width = 1280
    let height = 800
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw CocoaError(.featureUnsupported) }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    var y = CGFloat(height) - 120
    for line in lines {
      let font = CTFontCreateWithName("Helvetica" as CFString, line.size, nil)
      let attributes: [NSAttributedString.Key: Any] = [
        .init(kCTFontAttributeName as String): font,
        .init(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
      ]
      let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
      context.textPosition = CGPoint(x: 80, y: y)
      CTLineDraw(text, context)
      y -= line.size * 2.4
    }
    guard let image = context.makeImage() else { throw CocoaError(.featureUnsupported) }
    return image
  }

  private static func frame(_ image: CGImage, id: Int) -> Frame {
    let data = image.dataProvider?.data.map { $0 as Data } ?? Data()
    return Frame(
      id: FrameID(id), capturedAt: Date(), width: image.width, height: image.height,
      bytesPerRow: image.bytesPerRow, bgra: data)
  }
}

private final class Transcript: Sendable {
  private struct State {
    var text = ""
    var firstAt: Date?
    var lastChangeAt: Date?
  }

  private let state = Mutex(State())

  var text: String { state.withLock { $0.text } }
  var firstAt: Date? { state.withLock { $0.firstAt } }
  var lastChangeAt: Date? { state.withLock { $0.lastChangeAt } }

  func add(_ delta: String) {
    state.withLock {
      $0.text += delta
      if $0.firstAt == nil { $0.firstAt = Date() }
      $0.lastChangeAt = Date()
    }
  }
}
