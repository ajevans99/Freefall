import AppKit
import Diagnostics
import Engine
import SwiftUI
import UniformTypeIdentifiers

/// Everything behind the command bar: the session that is running now (what Freefall sees, the full
/// log with the commands it ran, latency) and recordings of earlier sessions.
struct DetailsView: View {
  enum Selection: Hashable {
    case now
    case recording(URL)
  }

  @Bindable var model: AppModel
  @State private var selection: Selection? = .now

  var body: some View {
    NavigationSplitView {
      sidebar
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
    } detail: {
      switch selection {
      case .recording(let url):
        RecordingDetail(recordings: model.recordings, url: url) { selection = .now }
      case .now, nil:
        now
      }
    }
    .frame(minWidth: 900, minHeight: 480)
    .onChange(of: selection) { _, new in
      if case .recording(let url) = new {
        model.recordings.select(url)
      } else {
        model.recordings.select(nil)
      }
    }
    .task { model.recordings.reload() }
  }

  private var sidebar: some View {
    List(selection: $selection) {
      Section {
        HStack(spacing: 8) {
          StatusOrb(status: model.status, isRunning: model.isTaskRunning, voice: model.voice, size: 14)
          VStack(alignment: .leading, spacing: 1) {
            Text("Now")
            Text(model.statusText)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .tag(Selection.now)
      }
      Section("Recordings") {
        ForEach(model.recordings.summaries) { summary in
          RecordingRow(summary: summary, isLive: summary.url == model.recordings.liveFolder)
            .tag(Selection.recording(summary.url))
            .contextMenu {
              Button("Show in Finder") { model.recordings.revealButtonTapped(summary.url) }
              Button("Delete", role: .destructive) {
                if selection == .recording(summary.url) { selection = .now }
                model.recordings.deleteButtonTapped(summary.url)
              }
              .disabled(summary.url == model.recordings.liveFolder)
            }
        }
        if model.recordings.summaries.isEmpty {
          Text(
            model.settings.diagnostics.recordsSessions
              ? "Sessions appear here once they end." : "Recording is off in Settings › Diagnostics."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
    }
    .listStyle(.sidebar)
  }

  private var now: some View {
    VStack(spacing: 0) {
      HSplitView {
        previewPane
        logPane
      }
      if !model.latency.isEmpty {
        Divider()
        LatencyView(
          summary: model.latencySummary, logURL: model.latencyLogURL,
          showLogs: { model.showLatencyLogsButtonTapped() }
        )
        .padding(12)
      }
    }
    .frame(minWidth: 720, minHeight: 420)
    .toolbar {
      ToolbarItem(placement: .navigation) {
        HStack(spacing: 8) {
          StatusOrb(status: model.status, isRunning: model.isTaskRunning, voice: model.voice, size: 20)
          Text(model.statusText)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      ToolbarItem {
        Button("Clear Log", systemImage: "trash") { model.clearLogButtonTapped() }
          .disabled(model.log.isEmpty)
      }
    }
  }

  private var previewPane: some View {
    Group {
      if let image = model.preview {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .clipShape(.rect(cornerRadius: 8))
          .padding(12)
      } else {
        ContentUnavailableView(
          "No screen yet", systemImage: "display",
          description: Text("What Freefall sees appears here while a task runs."))
      }
    }
    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
    .background(.background.secondary)
  }

  private var logPane: some View {
    ScrollViewReader { proxy in
      List(model.log) { entry in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          if let symbol = entry.kind.symbol {
            Image(systemName: symbol)
              .foregroundStyle(entry.kind.color)
              .accessibilityLabel(entry.kind == .heard ? "You said" : "GPT-Live said")
          }
          Text(entry.text)
            .font(entry.kind.isSpeech ? .callout : .system(.callout, design: .monospaced))
            .foregroundStyle(entry.kind.color)
            .textSelection(.enabled)
        }
        .id(entry.id)
      }
      .onChange(of: model.log.last?.id) { _, id in
        if let id { proxy.scrollTo(id, anchor: .bottom) }
      }
      .overlay {
        if model.log.isEmpty {
          ContentUnavailableView(
            "Nothing yet", systemImage: "text.alignleft",
            description: Text("Every command Freefall runs, with timings, is listed here."))
        }
      }
    }
    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct RecordingRow: View {
  let summary: RecordingSummary
  let isLive: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(summary.info.title ?? "Untitled session")
          .lineLimit(1)
        Spacer(minLength: 4)
        if isLive {
          Tag(text: "recording", color: .red)
        } else if let outcome = summary.info.outcome, outcome != .finished {
          OutcomeBadge(outcome: outcome)
        }
      }
      Text(subtitle)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.vertical, 2)
  }

  private var subtitle: String {
    var parts = [summary.info.startedAt.formatted(.relative(presentation: .named))]
    if let duration = summary.info.duration { parts.append(SessionTimelineView.duration(duration)) }
    parts.append("\(summary.info.turns) turn\(summary.info.turns == 1 ? "" : "s")")
    return parts.joined(separator: " · ")
  }
}

/// One recording, with what can be done with it.
private struct RecordingDetail: View {
  let recordings: RecordingsModel
  let url: URL
  let deleted: () -> Void
  @State private var confirmsDelete = false

  var body: some View {
    Group {
      if let recording = recordings.selected, recording.folder == url {
        SessionTimelineView(recording: recording)
      } else if let problem = recordings.problem {
        ContentUnavailableView("Can't Show This Recording", systemImage: "exclamationmark.triangle", description: Text(problem))
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationTitle(recordings.selected?.info.title ?? url.lastPathComponent)
    .toolbar {
      ToolbarItemGroup {
        Button("Show in Finder", systemImage: "folder") { recordings.revealButtonTapped(url) }
        Button("Export as Replay…", systemImage: "square.and.arrow.up") { exportReplay() }
          .disabled(recordings.selected?.folder != url)
          .help("Save the model's replies as a ScriptedBackend replay for a regression test")
        Button("Delete", systemImage: "trash") { confirmsDelete = true }
          .disabled(url == recordings.liveFolder)
      }
    }
    .confirmationDialog("Delete this recording?", isPresented: $confirmsDelete) {
      Button("Delete", role: .destructive) {
        deleted()
        recordings.deleteButtonTapped(url)
      }
    } message: {
      Text("Its screenshots and log are removed from this Mac.")
    }
  }

  private func exportReplay() {
    let panel = NSSavePanel()
    panel.title = "Export as Replay"
    panel.message = "Replays go in Tests/EngineTests/Replays to become regression tests."
    panel.nameFieldStringValue = "\(url.lastPathComponent).jsonl"
    panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .json]
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    recordings.exportReplay(to: destination)
  }
}
