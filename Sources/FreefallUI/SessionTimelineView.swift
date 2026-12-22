import AppKit
import CommandLanguage
import Diagnostics
import Engine
import SwiftUI

/// A recorded session, turn by turn: what the model saw (with where its pointer commands landed),
/// what it wrote, what ran and how long each step took.
struct SessionTimelineView: View {
  let recording: SessionRecording
  @State private var markers: [TurnID: [PointerMarker]] = [:]
  @State private var inspected: InspectedScreenshot?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        header
        ForEach(recording.timeline) { item in
          row(item)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(.background)
    .task(id: recording.folder) { markers = Self.markers(for: recording) }
    .sheet(item: $inspected) { shot in
      ScreenshotInspector(shot: shot)
    }
  }

  // MARK: Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        Text(recording.info.title ?? "Untitled session")
          .font(.title2.weight(.semibold))
          .textSelection(.enabled)
          .lineLimit(2)
        Spacer()
        OutcomeBadge(outcome: recording.info.outcome)
      }
      Text(Self.sessionLine(recording.info))
        .font(.callout)
        .foregroundStyle(.secondary)
      if let message = recording.info.outcomeMessage {
        Text(message)
          .font(.callout)
          .textSelection(.enabled)
      }
      HStack(spacing: 14) {
        stat("\(recording.info.turns)", recording.info.turns == 1 ? "turn" : "turns")
        stat("\(recording.info.commands)", recording.info.commands == 1 ? "command" : "commands")
        if recording.info.failedTurns > 0 { stat("\(recording.info.failedTurns)", "failed", .red) }
        if recording.info.cancelledTurns > 0 { stat("\(recording.info.cancelledTurns)", "cancelled", .orange) }
        stat("\(recording.info.screenshots)", recording.info.screenshots == 1 ? "screenshot" : "screenshots")
      }
      .font(.callout)
      if !recording.info.keepsScreenshots {
        Label("Screenshots weren't kept for this session.", systemImage: "eye.slash")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if recording.unreadableLines > 0 {
        Label(
          "\(recording.unreadableLines) line\(recording.unreadableLines == 1 ? "" : "s") of this recording couldn't be read.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
      }
    }
    .padding(.bottom, 6)
  }

  private func stat(_ value: String, _ label: String, _ color: Color = .primary) -> some View {
    HStack(spacing: 3) {
      Text(value).monospacedDigit().fontWeight(.semibold).foregroundStyle(color)
      Text(label).foregroundStyle(.secondary)
    }
  }

  // MARK: Rows

  @ViewBuilder
  private func row(_ item: TimelineItem) -> some View {
    switch item {
    case .request(let at, let text, let source):
      bubble(
        source == .voice ? "You said" : "You asked", text, symbol: source == .voice ? "mic" : "text.cursor",
        at: at, tint: .accentColor)
    case .conversationStarted(let at, let size):
      marker(
        "New conversation with the model · pictures \(Int(size.width))×\(Int(size.height))",
        symbol: "bubble.left.and.bubble.right", at: at)
    case .turn(let turn):
      TurnCard(
        turn: turn, recording: recording, markers: markers[turn.id] ?? [], offset: offset(turn.startedAt),
        inspect: { inspected = $0 })
    case .intervention(let at, let scope):
      marker(Self.describe(scope), symbol: "hand.raised.fill", at: at, tint: .orange)
    case .confirm(let at, let label, let milliseconds):
      marker(
        "Asked to confirm “\(label)” (\(Self.duration(Double(milliseconds) / 1000)) to cancel)",
        symbol: "checkmark.shield", at: at, tint: .purple)
    case .status(let at, let status):
      let (text, symbol, tint) = Self.describe(status)
      marker(text, symbol: symbol, at: at, tint: tint, bold: true)
    case .notice(let at, let text):
      marker(text, symbol: "exclamationmark.triangle", at: at, tint: .orange)
    case .voice(let at, let record):
      voiceRow(record, at: at)
    }
  }

  @ViewBuilder
  private func voiceRow(_ record: VoiceRecord, at: Date) -> some View {
    switch record {
    case .listening:
      marker("Voice on: GPT-Live is listening", symbol: "waveform", at: at)
    case .phrase(_, let speaker, let text):
      bubble(
        speaker == .user ? "Heard" : "GPT-Live said", text, symbol: speaker == .user ? "ear" : "speaker.wave.2",
        at: at, tint: speaker == .user ? .accentColor : .teal)
    case .delegated(let request):
      marker("GPT-Live handed over: “\(request)”", symbol: "arrow.turn.down.right", at: at, tint: .teal)
    case .heard(let intent):
      marker("Heard “\(intent)” and acted on it", symbol: "ear", at: at, tint: .teal)
    case .latency(let latency):
      marker(Self.describe(latency), symbol: "stopwatch", at: at)
    case .problem(let message):
      marker("GPT-Live: \(message)", symbol: "exclamationmark.triangle", at: at, tint: .orange)
    case .ended(let reason, let seconds, let confirmed):
      marker(
        "Voice ended (\(reason))" + (seconds.map { " · \($0) s billed" + (confirmed ? "" : " (not final)") } ?? ""),
        symbol: "waveform.slash", at: at)
    }
  }

  private func bubble(_ title: String, _ text: String, symbol: String, at: Date, tint: Color) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol)
        .foregroundStyle(tint)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint)
          Text(offset(at)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
        }
        Text(text)
          .textSelection(.enabled)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.08), in: .rect(cornerRadius: 10))
  }

  private func marker(_ text: String, symbol: String, at: Date, tint: Color = .secondary, bold: Bool = false)
    -> some View
  {
    HStack(spacing: 8) {
      Image(systemName: symbol)
        .foregroundStyle(tint)
        .frame(width: 18)
      Text(text)
        .fontWeight(bold ? .semibold : .regular)
        .foregroundStyle(bold ? .primary : .secondary)
        .textSelection(.enabled)
      Spacer()
      Text(offset(at)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
    }
    .font(.callout)
    .padding(.horizontal, 10)
  }

  private func offset(_ date: Date) -> String {
    "+" + Self.duration(max(0, date.timeIntervalSince(recording.info.startedAt)))
  }

  // MARK: Formatting

  static func duration(_ seconds: TimeInterval) -> String {
    if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
    if seconds < 60 { return String(format: "%.1f s", seconds) }
    let whole = Int(seconds.rounded())
    return "\(whole / 60) min \(whole % 60) s"
  }

  static func sessionLine(_ info: SessionInfo) -> String {
    var parts = [info.startedAt.formatted(date: .abbreviated, time: .standard)]
    if let duration = info.duration { parts.append(Self.duration(duration)) }
    parts.append([info.backend, info.model].compactMap { $0 }.joined(separator: " · "))
    if let host = info.host { parts.append(host) }
    if let effort = info.reasoningEffort { parts.append("reasoning \(effort)") }
    if let detail = info.imageDetail { parts.append("image detail \(detail)") }
    if info.dryRun { parts.append("dry run") }
    if info.voice { parts.append("voice") }
    return parts.joined(separator: " · ")
  }

  static func describe(_ scope: InputScope) -> String {
    switch scope {
    case .pointer: "You clicked or scrolled: Freefall paused"
    case .keyboard: "You typed: Freefall paused"
    case .all: "You used the mouse and keyboard: Freefall paused"
    case .voice: "You said no: the confirm was cancelled"
    }
  }

  static func describe(_ status: EngineStatus) -> (String, String, Color) {
    switch status {
    case .finished(let message): (message.map { "Done: \($0)" } ?? "Done", "checkmark.circle.fill", .green)
    case .stopped: ("Stopped", "stop.circle.fill", .secondary)
    case .failed(let message): ("Failed: \(message)", "xmark.octagon.fill", .red)
    case .paused: ("Paused", "pause.circle.fill", .orange)
    case .idle, .waitingForScreen, .thinking, .acting, .settling: ("\(status)", "circle", .secondary)
    }
  }

  static func describe(_ latency: VoiceLatency) -> String {
    var parts = ["Delegation"]
    if let ms = latency.speechEndToDelegationMilliseconds { parts.append("\(ms) ms after you stopped talking") }
    if let first = latency.firstCommandAt {
      parts.append("first command after \(duration(first.timeIntervalSince(latency.delegatedAt)))")
    }
    if let sent = latency.resultSentAt {
      parts.append("result sent after \(duration(sent.timeIntervalSince(latency.delegatedAt)))")
    }
    if let outcome = latency.outcome { parts.append("\(outcome.rawValue)") }
    return parts.joined(separator: " · ")
  }

  /// Pointer markers for every turn, following the pointer from one turn into the next.
  static func markers(for recording: SessionRecording) -> [TurnID: [PointerMarker]] {
    var result: [TurnID: [PointerMarker]] = [:]
    var position: PicturePoint?
    for turn in recording.turns {
      let (markers, end) = PointerMarkers.markers(
        for: turn.commands.map { (id: $0.id, command: $0.command) }, startingAt: position)
      result[turn.id] = markers
      position = end
    }
    return result
  }
}

// MARK: - Turn card

private struct TurnCard: View {
  let turn: TurnRecord
  let recording: SessionRecording
  let markers: [PointerMarker]
  let offset: String
  let inspect: (InspectedScreenshot) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      HStack(alignment: .top, spacing: 14) {
        screenshot
          .frame(width: 300)
        VStack(alignment: .leading, spacing: 10) {
          modelText
          commands
          problems
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      footer
    }
    .padding(12)
    .background(.background.secondary, in: .rect(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12).strokeBorder(borderColor.opacity(0.5), lineWidth: borderColor == .clear ? 0 : 1)
    }
  }

  private var borderColor: Color {
    switch turn.outcome {
    case .failed: .red
    case .cancelled: .orange
    case .finished, nil: .clear
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text("Turn \(turn.id.rawValue)")
        .font(.headline)
      Text(offset)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.tertiary)
      switch turn.outcome {
      case .failed: Tag(text: "failed", color: .red)
      case .cancelled(let reason): Tag(text: "cancelled: \(Self.describe(reason))", color: .orange)
      case .finished, nil: EmptyView()
      }
      if turn.compacted { Tag(text: "history compacted", color: .purple) }
      Spacer()
      Text(timings)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
  }

  private var timings: String {
    var parts: [String] = []
    if let latency = turn.latency {
      if let captured = latency.frameCapturedAt {
        // How old the picture the model was looking at was when the request went out.
        parts.append("screenshot age \(SessionTimelineView.duration(latency.requestSentAt.timeIntervalSince(captured)))")
      }
      if let first = latency.firstChunkAt {
        parts.append("first text \(SessionTimelineView.duration(first.timeIntervalSince(latency.requestSentAt)))")
      }
      parts.append("reply \(SessionTimelineView.duration(latency.finishedAt.timeIntervalSince(latency.requestSentAt)))")
    }
    if let usage = turn.usage {
      var tokens = "\(usage.inputTokens.map(String.init) ?? "?") in / \(usage.outputTokens.map(String.init) ?? "?") out"
      if let cached = usage.cachedInputTokens { tokens += " (\(cached) cached)" }
      parts.append(tokens)
    }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder
  private var screenshot: some View {
    let shot = recording.screenshot(for: turn)
    VStack(alignment: .leading, spacing: 4) {
      if let shot, let url = recording.url(for: shot.frame) {
        let item = InspectedScreenshot(
          url: url, frame: shot.frame, markers: markers, title: "Turn \(turn.id.rawValue)")
        AnnotatedScreenshot(url: url, frame: shot.frame, markers: markers)
          .onTapGesture { inspect(item) }
          .help("Click to enlarge")
        Text(caption(sentThisTurn: shot.sentThisTurn, frame: shot.frame))
          .font(.caption2)
          .foregroundStyle(.secondary)
      } else {
        RoundedRectangle(cornerRadius: 8)
          .fill(.quaternary)
          .aspectRatio(16 / 10, contentMode: .fit)
          .overlay {
            Text(shot == nil ? "No screenshot" : "Screenshot not kept")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
      }
      let zooms = turn.zoomFrames
      if !zooms.isEmpty {
        HStack(spacing: 4) {
          ForEach(zooms, id: \.id) { zoom in
            if let url = recording.url(for: zoom) {
              RecordedImage(url: url)
                .frame(height: 50)
                .clipShape(.rect(cornerRadius: 4))
                .onTapGesture {
                  inspect(InspectedScreenshot(url: url, frame: zoom, markers: [], title: "Zoom in turn \(turn.id.rawValue)"))
                }
            }
          }
          Text("zoom\(zooms.count == 1 ? "" : "s")")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func caption(sentThisTurn: Bool, frame: FrameRef) -> String {
    if sentThisTurn {
      return "Sent this turn · \(frame.width)×\(frame.height)" + (frame.bytes.map { " · \(max(1, $0 / 1024)) KB" } ?? "")
    }
    var text = "Not sent again: the screen looked the same as the last screenshot, shown here"
    if let changed = turn.screen?.changedCells {
      text += " (\(changed) grid cell\(changed == 1 ? "" : "s") changed)"
    }
    return text
  }

  @ViewBuilder
  private var modelText: some View {
    let text = turn.text.trimmingCharacters(in: .newlines)
    if !text.isEmpty {
      Text(text)
        .font(.system(.callout, design: .monospaced))
        .textSelection(.enabled)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 8))
    } else if turn.modelEnd != nil {
      Text("The model wrote nothing.")
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private var commands: some View {
    if !turn.commands.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(turn.commands) { record in
          CommandRow(record: record, marker: markers.first { $0.command == record.id })
        }
      }
    }
  }

  @ViewBuilder
  private var problems: some View {
    ForEach(Array(turn.parseErrors.enumerated()), id: \.offset) { _, error in
      Label("Couldn't run “\(error.line)”: \(error.message)", systemImage: "exclamationmark.triangle")
        .font(.callout)
        .foregroundStyle(.orange)
        .textSelection(.enabled)
    }
    if case .failed(let message) = turn.modelEnd {
      Label("The model call failed: \(message)", systemImage: "xmark.octagon")
        .font(.callout)
        .foregroundStyle(.red)
        .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private var footer: some View {
    if let settle = turn.settle {
      HStack(spacing: 6) {
        Image(systemName: "hourglass")
        Text(Self.describe(settle))
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  static func describe(_ settle: TurnRecord.Settle) -> String {
    var text = "Waited for the screen"
    if let duration = settle.duration { text += " \(SessionTimelineView.duration(duration))" }
    switch settle.reason {
    case .quiet: text += ", until it stopped changing"
    case .maxWait: text += ", then gave up waiting for it to stop changing"
    case .cancelled: text += ", interrupted"
    case nil: break
    }
    if let changes = settle.screenChanges { text += " · \(changes) screen change\(changes == 1 ? "" : "s")" }
    if settle.zooms > 0 { text += " · \(settle.zooms) zoom\(settle.zooms == 1 ? "" : "s") pending" }
    return text
  }

  static func describe(_ reason: TurnCancellation) -> String {
    switch reason {
    case .userIntervened: "you took over"
    case .newMessage: "new request"
    case .stopped: "stopped"
    case .shutdown: "session ended"
    }
  }
}

private struct CommandRow: View {
  let record: TurnRecord.CommandRecord
  let marker: PointerMarker?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      outcomeIcon
        .frame(width: 14)
      if let marker {
        MarkerBadge(label: "\(marker.number)", inferred: marker.inferred, kind: marker.kind)
      }
      Text(record.command.line)
        .font(.system(.callout, design: .monospaced))
        .textSelection(.enabled)
        .lineLimit(3)
      Spacer(minLength: 8)
      if let timing {
        Text(timing)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    if case .failed(let reason)? = record.result?.outcome {
      Text(reason)
        .font(.caption)
        .foregroundStyle(.red)
        .padding(.leading, 20)
        .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private var outcomeIcon: some View {
    switch record.result?.outcome {
    case .completed: Image(systemName: "checkmark").foregroundStyle(.green)
    case .failed: Image(systemName: "xmark").foregroundStyle(.red)
    case .cancelled: Image(systemName: "slash.circle").foregroundStyle(.orange)
    case nil: Image(systemName: "questionmark").foregroundStyle(.secondary).help("No result was recorded")
    }
  }

  private var timing: String? {
    guard let result = record.result else { return nil }
    let total = result.executedAt.timeIntervalSince(record.envelope.readyAt)
    var text = SessionTimelineView.duration(max(0, total))
    if let started = result.startedAt {
      let queued = started.timeIntervalSince(record.envelope.readyAt)
      if queued >= 0.05 { text += " (queued \(SessionTimelineView.duration(queued)))" }
    }
    return text
  }
}

// MARK: - Screenshots

struct InspectedScreenshot: Identifiable {
  var url: URL
  var frame: FrameRef
  var markers: [PointerMarker]
  var title: String
  var id: URL { url }
}

/// A recorded screenshot with numbered markers where pointer commands acted.
private struct AnnotatedScreenshot: View {
  let url: URL
  let frame: FrameRef
  let markers: [PointerMarker]

  var body: some View {
    RecordedImage(url: url)
      .overlay {
        GeometryReader { proxy in
          let scale = proxy.size.width / CGFloat(max(frame.width, 1))
          ForEach(markers, id: \.number) { marker in
            if case .drag(let from) = marker.kind {
              Path { path in
                path.move(to: CGPoint(x: from.x * scale, y: from.y * scale))
                path.addLine(to: CGPoint(x: marker.point.x * scale, y: marker.point.y * scale))
              }
              .stroke(.purple, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
            }
          }
          ForEach(Self.stacks(markers), id: \.first!.number) { stack in
            let top = stack.last!
            MarkerBadge(
              label: stack.map { "\($0.number)" }.joined(separator: "·"), inferred: top.inferred, kind: top.kind
            )
            .position(x: top.point.x * scale, y: top.point.y * scale)
          }
        }
      }
      .clipShape(.rect(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
  }

  /// Markers at the same spot (a move, then a click there) share one badge.
  static func stacks(_ markers: [PointerMarker]) -> [[PointerMarker]] {
    var stacks: [[PointerMarker]] = []
    for marker in markers {
      if let index = stacks.firstIndex(where: {
        abs($0[0].point.x - marker.point.x) < 2 && abs($0[0].point.y - marker.point.y) < 2
      }) {
        stacks[index].append(marker)
      } else {
        stacks.append([marker])
      }
    }
    return stacks
  }
}

private struct ScreenshotInspector: View {
  let shot: InspectedScreenshot
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Text(shot.title).font(.headline)
        Text("\(shot.frame.width)×\(shot.frame.height)")
          .foregroundStyle(.secondary)
        Spacer()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shot.url]) }
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      ScrollView([.horizontal, .vertical]) {
        AnnotatedScreenshot(url: shot.url, frame: shot.frame, markers: shot.markers)
          .frame(width: CGFloat(shot.frame.width), height: CGFloat(shot.frame.height))
      }
    }
    .padding(14)
    .frame(minWidth: 640, idealWidth: CGFloat(min(shot.frame.width + 40, 1400)), minHeight: 420,
      idealHeight: CGFloat(min(shot.frame.height + 90, 950)))
  }
}

private struct MarkerBadge: View {
  let label: String
  var inferred = false
  var kind: PointerMarker.Kind?

  var body: some View {
    Text(label)
      .font(.system(size: 10, weight: .bold).monospacedDigit())
      .foregroundStyle(.white)
      .frame(minWidth: 16, minHeight: 16)
      .padding(.horizontal, 2)
      .background(color, in: .capsule)
      .overlay { Capsule().strokeBorder(.white, lineWidth: 1.5) }
      .opacity(inferred ? 0.75 : 1)
      .shadow(radius: 1)
  }

  private var color: Color {
    switch kind {
    case .click: .pink
    case .drag: .purple
    case .scroll: .teal
    case .move, nil: .blue
    }
  }
}

/// Loads a recorded JPEG off the main thread.
struct RecordedImage: View {
  let url: URL
  @State private var image: CGImage?

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else {
        Rectangle().fill(.quaternary).aspectRatio(16 / 10, contentMode: .fit)
      }
    }
    .task(id: url) {
      image = await Task.detached(priority: .userInitiated) {
        NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
      }.value
    }
  }
}

// MARK: - Badges

struct OutcomeBadge: View {
  let outcome: SessionOutcome?

  var body: some View {
    if let outcome {
      Tag(text: Self.title(outcome), color: Self.color(outcome))
    } else {
      Tag(text: "recording", color: .red)
    }
  }

  static func title(_ outcome: SessionOutcome) -> String {
    switch outcome {
    case .finished: "finished"
    case .stopped: "stopped"
    case .failed: "failed"
    case .paused: "paused"
    case .interrupted: "interrupted"
    case .empty: "nothing ran"
    }
  }

  static func color(_ outcome: SessionOutcome) -> Color {
    switch outcome {
    case .finished: .green
    case .stopped, .empty: .secondary
    case .failed: .red
    case .paused, .interrupted: .orange
    }
  }
}

struct Tag: View {
  let text: String
  let color: Color

  var body: some View {
    Text(text)
      .font(.caption.weight(.medium))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(color.opacity(0.12), in: .capsule)
  }
}
