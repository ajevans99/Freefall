import Engine
import SwiftUI

/// Everything behind the command bar: what Freefall sees, the full log with the commands it ran,
/// and latency.
struct DetailsView: View {
  @Bindable var model: AppModel

  var body: some View {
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
