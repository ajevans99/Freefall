import Engine
import SwiftUI

public enum LatencyFormat {
  public static func string(_ seconds: TimeInterval) -> String {
    let milliseconds = Int((seconds * 1000).rounded())
    if milliseconds < 1000 { return "\(milliseconds) ms" }
    return String(format: "%.1f s", seconds)
  }
}

struct LatencyView: View {
  let summary: LatencySummary
  let logURL: URL?
  let showLogs: () -> Void

  var body: some View {
    DisclosureGroup(title) {
      VStack(alignment: .leading, spacing: 8) {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
          GridRow {
            Text("").gridColumnAlignment(.leading)
            header("median")
            header("p90")
            header("worst")
          }
          row("Screen → first command", summary.captureToFirstCommand)
          row("Screen → every command", summary.captureToReady)
          row("Command ready → executed", summary.readyToExecuted)
          row("Model: first words", summary.timeToFirstText)
          row("Model: full reply", summary.replyDuration)
          if summary.delegations > 0 {
            row("Voice: speech end → handed over", summary.speechEndToDelegation)
            row("Voice: handed over → first command", summary.delegationToFirstCommand)
            row("Voice: handed over → result back", summary.delegationToResult)
          }
        }
        .font(.callout.monospacedDigit())
        HStack {
          if let fraction = summary.cachedInputFraction {
            Text("Prompt cache hit: \(Int((fraction * 100).rounded()))%")
          }
          if let seconds = summary.voiceSeconds {
            Text("GPT-Live billed: \(seconds) s")
          }
          Spacer()
          Button(logURL == nil ? "Show latency logs" : "Show latest log", action: showLogs)
            .buttonStyle(.link)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(.top, 4)
    }
    .font(.callout)
  }

  private var title: String {
    var text = "Latency (\(summary.turns) model calls, \(summary.commands) commands"
    if summary.failedTurns > 0 { text += ", \(summary.failedTurns) failed" }
    if summary.cancelledTurns > 0 { text += ", \(summary.cancelledTurns) cancelled" }
    if summary.delegations > 0 { text += ", \(summary.delegations) spoken requests" }
    return text + ")"
  }

  private func header(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary)
  }

  private func row(_ title: String, _ distribution: LatencyDistribution?) -> some View {
    GridRow {
      Text(title)
      if let distribution {
        Text(LatencyFormat.string(distribution.p50))
        Text(LatencyFormat.string(distribution.p90))
        Text(LatencyFormat.string(distribution.max))
      } else {
        Text("–")
        Text("–")
        Text("–")
      }
    }
  }
}
