import AppKit
import Dependencies
import Diagnostics
import Foundation
import Observation

/// The recorded sessions the Details window lists, and the one it shows.
@MainActor
@Observable
public final class RecordingsModel {
  public private(set) var summaries: [RecordingSummary] = []
  public private(set) var selection: URL?
  public private(set) var selected: SessionRecording?
  public private(set) var problem: String?
  /// The recording being written right now, which isn't finished enough to show.
  public private(set) var liveFolder: URL?

  @ObservationIgnored @Dependency(\.recordingStore) private var store
  @ObservationIgnored private var loading: Task<Void, Never>?

  public init() {}

  public var folder: URL { store.root }

  public func reload() {
    summaries = store.list()
    if let selection, !summaries.contains(where: { $0.url == selection }) {
      select(nil)
    }
  }

  func sessionStarted(_ folder: URL?) {
    liveFolder = folder
    reload()
  }

  func sessionEnded() {
    let finished = liveFolder
    liveFolder = nil
    reload()
    if let finished, finished == selection { select(finished) }
  }

  public func select(_ url: URL?) {
    loading?.cancel()
    selection = url
    selected = nil
    problem = nil
    guard let url else { return }
    loading = Task {
      let result = await Task.detached(priority: .userInitiated) {
        Result { try SessionRecording.load(from: url) }
      }.value
      guard !Task.isCancelled, selection == url else { return }
      switch result {
      case .success(let recording): selected = recording
      case .failure(let error): problem = "Could not read this recording: \(error.localizedDescription)"
      }
    }
  }

  public func revealButtonTapped(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  public func showFolderButtonTapped() {
    try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    NSWorkspace.shared.open(store.root)
  }

  public func deleteButtonTapped(_ url: URL) {
    guard url != liveFolder else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      problem = "Could not delete the recording: \(error.localizedDescription)"
    }
    reload()
  }

  /// The selected recording as a ScriptedBackend replay (`.jsonl`) for a regression test.
  public func replayText() -> String? {
    selected.map(ReplayExporter.replay(of:))
  }

  public func exportReplay(to destination: URL) {
    guard let text = replayText() else { return }
    do {
      try Data(text.utf8).write(to: destination, options: .atomic)
    } catch {
      problem = "Could not save the replay: \(error.localizedDescription)"
    }
  }
}
