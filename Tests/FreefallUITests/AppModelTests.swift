import Backends
import Client
import Clocks
import CommandLanguage
import CoreGraphics
import CustomDump
import Dependencies
import DependenciesTestSupport
import Diagnostics
import Engine
import Foundation
import FreefallUI
import Synchronization
import Telemetry
import Testing

struct StartFailure: Error {}

struct IdleExecutor: InputExecuting {
  func perform(_ command: Command, geometry: ScreenGeometry) async throws {}
  func releaseAll() async {}
}

struct SilentOverlay: OverlayPresenting {
  func show(on geometry: ScreenGeometry) async {}
  func hide() async {}
  func apply(_ command: Command) async {}
  func beginConfirm(label: String, milliseconds: Int, target: PicturePoint?) async {}
  func endConfirm() async {}
  func clear() async {}
}

struct HangingBackend: ModelBackend {
  let descriptor: BackendDescriptor

  init(isRemote: Bool = false) {
    descriptor = BackendDescriptor(name: "Hanging", isRemote: isRemote)
  }

  func respond(to request: ModelRequest) -> AsyncThrowingStream<ModelChunk, any Error> {
    AsyncThrowingStream { _ in }
  }
}

func fakeFactory(backend: any ModelBackend) -> RuntimeFactory {
  RuntimeFactory { setup in
    let engine = withDependencies {
      $0.modelBackend = setup.recorder.map { RecordingBackend(wrapping: backend, recorder: $0) } ?? backend
    } operation: {
      Engine()
    }
    return ClientRuntime(
      engine: engine,
      screen: SyntheticScreen(),
      executor: IdleExecutor(),
      overlay: SilentOverlay(),
      makeMonitor: nil)
  }
}

func permissions(
  screen: Bool = true, accessibility: Bool = true, input: Bool = true
) -> PermissionsClient {
  PermissionsClient(
    current: {
      Permissions(screenRecording: screen, accessibility: accessibility, inputMonitoring: input)
    },
    request: { _ in })
}

/// A recordings folder that removes itself.
final class TemporaryStore: Sendable {
  let store = RecordingStore(
    root: FileManager.default.temporaryDirectory.appending(
      path: "FreefallRecordings-\(UUID().uuidString)", directoryHint: .isDirectory))

  deinit {
    try? FileManager.default.removeItem(at: store.root)
  }
}

extension Collection {
  var only: Element? { count == 1 ? first : nil }
}

@MainActor
func waitUntil(
  _ condition: @autoclosure () -> Bool, _ message: Comment = "condition",
  sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<300 {
    if condition() { return }
    try? await Task.sleep(for: .milliseconds(20))
  }
  Issue.record("Timed out waiting for \(message)", sourceLocation: sourceLocation)
}

@MainActor
@Suite(
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = ImmediateClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    $0.uuid = .incrementing
    $0.permissions = permissions()
  }
)
struct AppModelTests {
  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [
          ScriptedTurn("label 10 10 \"hi\"\nmove 5 5\n"),
          ScriptedTurn("done \"All done\"\n"),
        ]))
    })
  func aScriptedTaskRunsToTheEndAndTheSessionCloses() async {
    let model = AppModel()
    model.prompt = "  say hi  "
    await model.runButtonTapped()

    expectNoDifference(model.status, .finished(message: "All done"))
    #expect(!model.isSessionActive)
    #expect(model.prompt.isEmpty)
    #expect(model.preview != nil)
    let lines = model.log.map(\.text)
    #expect(lines.first == "say hi")
    #expect(lines.contains(#"label 10 10 "hi""#))
    #expect(lines.contains("move 5 5"))
    #expect(lines.contains("Done: All done"))
    #expect(model.log.first?.kind == .user)
  }

  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [
          ScriptedTurn("frobnicate 1 2\nmove 5 5\n"),
          ScriptedTurn("done\n"),
        ]))
    })
  func linesTheModelGotWrongAreShownAsWarnings() async {
    let model = AppModel()
    model.prompt = "go"
    await model.runButtonTapped()
    let warnings = model.log.filter { $0.kind == .warning }
    #expect(warnings.count == 1)
    #expect(warnings.first?.text.contains("frobnicate 1 2") == true)
    #expect(model.log.contains { $0.text == "move 5 5" })
  }

  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [ScriptedTurn("move 5 5\n"), ScriptedTurn("done \"Recorded\"\n")]))
    })
  func eachSessionIsRecordedAndListed() async throws {
    let store = TemporaryStore()
    try await withDependencies {
      $0.recordingStore = store.store
    } operation: {
      let model = AppModel()
      model.prompt = "record me"
      await model.runButtonTapped()

      #expect(model.recordings.liveFolder == nil)
      let summary = try #require(model.recordings.summaries.only)
      #expect(summary.info.title == "record me")
      #expect(summary.info.outcome == .finished)
      let recording = try SessionRecording.load(from: summary.url)
      #expect(recording.turns.count == 2)
      #expect(recording.turns.first?.commands.map(\.command.line) == ["move 5 5"])
      #expect(recording.turns.first?.sentScreen != nil)
      #expect(FileManager.default.fileExists(atPath: summary.url.appending(path: "frames/frame-1.jpg").path))
    }
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: ScriptedBackend(turns: [ScriptedTurn("done\n")])) })
  func turningRecordingOffWritesNothing() async {
    let store = TemporaryStore()
    await withDependencies {
      $0.recordingStore = store.store
    } operation: {
      let model = AppModel()
      model.settings.diagnostics.recordsSessions = false
      model.prompt = "go"
      await model.runButtonTapped()
      #expect(model.status == .finished(message: nil))
      #expect(store.store.list().isEmpty)
    }
  }

  @Test(.dependencies { $0.runtimeFactory = RuntimeFactory { _ in throw StartFailure() } })
  func aSessionThatNeverStartedLeavesNoRecording() async {
    let store = TemporaryStore()
    await withDependencies {
      $0.recordingStore = store.store
    } operation: {
      let model = AppModel()
      model.prompt = "go"
      await model.runButtonTapped()
      #expect(model.startError != nil)
      #expect(store.store.list().isEmpty)
      #expect(model.recordings.liveFolder == nil)
    }
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: ScriptedBackend(turns: [ScriptedTurn("done\n")])) })
  func tracingSendsTheSessionToTheCollectorInSettings() async {
    let collectors = Mutex<[URL]>([])
    await withDependencies {
      $0.telemetry = TelemetryClient(
        makePipeline: { url in
          collectors.withLock { $0.append(url) }
          return .discarding()
        },
        sendTestTrace: { _ in false })
    } operation: {
      let model = AppModel()
      model.settings.diagnostics.tracingEnabled = true
      model.settings.diagnostics.tracingEndpoint = "http://localhost:4318/"
      model.prompt = "go"
      await model.runButtonTapped()
    }
    #expect(collectors.withLock { $0 } == [URL(string: "http://localhost:4318/v1/traces")!])
  }

  @Test(.dependencies { $0.runtimeFactory = RuntimeFactory { _ in throw StartFailure() } })
  func aFailedStartShowsTheErrorAndLeavesNoSession() async {
    let model = AppModel()
    model.prompt = "go"
    await model.runButtonTapped()
    #expect(model.startError != nil)
    #expect(!model.isSessionActive)
    #expect(model.log.isEmpty)
    #expect(model.prompt == "go")
  }

  @Test(.dependencies { $0.permissions = permissions(screen: false, accessibility: false) })
  func missingPermissionsBlockARunBeforeAnythingStarts() async {
    let model = AppModel()
    model.prompt = "go"
    expectNoDifference(model.missingPermissions, [.screenRecording, .accessibility])
    #expect(!model.canRun)

    await model.runButtonTapped()
    #expect(model.startError?.contains("Screen Recording") == true)
    #expect(!model.isSessionActive)
  }

  @Test func permissionsAreCheckedOnlyWhileSomethingWatchesThem() async {
    let clock = TestClock<Duration>()
    let checks = Mutex(0)
    let granted = Mutex(false)
    await withDependencies {
      $0.continuousClock = clock
      $0.permissions = PermissionsClient(
        current: {
          checks.withLock { $0 += 1 }
          return Permissions(
            screenRecording: granted.withLock { $0 }, accessibility: true, inputMonitoring: true)
        },
        request: { _ in })
    } operation: {
      let model = AppModel()
      #expect(model.missingPermissions == [.screenRecording])
      let before = checks.withLock { $0 }

      let watcher = Task { await model.watchPermissions() }
      await waitUntil(checks.withLock { $0 } == before + 1, "the first check")
      granted.withLock { $0 = true }
      await clock.advance(by: .seconds(1))
      await waitUntil(model.missingPermissions.isEmpty, "the grant to be noticed")

      watcher.cancel()
      await watcher.value
      let afterWatching = checks.withLock { $0 }
      await clock.advance(by: .seconds(10))
      #expect(checks.withLock { $0 } == afterWatching)
    }
  }

  @Test func runningReChecksPermissionsFirst() async {
    let granted = Mutex(false)
    await withDependencies {
      $0.permissions = PermissionsClient(
        current: {
          Permissions(screenRecording: granted.withLock { $0 }, accessibility: true, inputMonitoring: true)
        },
        request: { _ in })
      $0.runtimeFactory = fakeFactory(backend: ScriptedBackend(turns: [ScriptedTurn("done\n")]))
    } operation: {
      let model = AppModel()
      granted.withLock { $0 = true }
      model.prompt = "go"
      await model.runButtonTapped()
      #expect(model.startError == nil)
      expectNoDifference(model.status, .finished(message: nil))
    }
  }

  @Test(.dependencies { $0.permissions = permissions(accessibility: false, input: false) })
  func aDryRunOnlyNeedsToSeeTheScreen() {
    let model = AppModel()
    model.prompt = "go"
    expectNoDifference(model.missingPermissions, [.accessibility, .inputMonitoring])
    model.dryRun = true
    expectNoDifference(model.missingPermissions, [])
    #expect(model.canRun)
  }

  @Test func theRunButtonNeedsSomethingToDo() {
    let model = AppModel()
    #expect(!model.canRun)
    model.prompt = "   "
    #expect(!model.canRun)
    model.prompt = "open Notes"
    #expect(model.canRun)
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: HangingBackend()) })
  func stoppingEndsTheTaskAndTheSession() async {
    let model = AppModel()
    model.prompt = "go"
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.status == .thinking(TurnID(1)), "the model to be thinking")
    #expect(model.isSessionActive)
    #expect(model.isTaskRunning)

    await model.stopButtonTapped()
    await run.value
    expectNoDifference(model.status, .stopped)
    #expect(!model.isSessionActive)
    #expect(model.log.contains { $0.text == "Stopped" })
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: HangingBackend(isRemote: true)) })
  func aCloudBackendShowsTheIndicatorOnlyWhileTheSessionRuns() async {
    let model = AppModel()
    model.prompt = "go"
    #expect(!model.sendsScreenshotsOffDevice)
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.activeBackend != nil, "the backend to be announced")
    #expect(model.sendsScreenshotsOffDevice)

    await model.stopButtonTapped()
    await run.value
    #expect(model.activeBackend == nil)
    #expect(!model.sendsScreenshotsOffDevice)
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: HangingBackend()) })
  func aSecondMessageDuringASessionIsSentToTheSameRuntime() async {
    let model = AppModel()
    model.prompt = "first"
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.status == .thinking(TurnID(1)), "the model to be thinking")

    model.prompt = "second"
    await model.runButtonTapped()
    await waitUntil(model.status == .thinking(TurnID(2)), "the redirected turn")
    expectNoDifference(model.log.filter { $0.kind == .user }.map(\.text), ["first", "second"])

    await model.stopButtonTapped()
    await run.value
  }
}

/// Sessions that stay open between tasks, on a clock the tests move.
@MainActor
@Suite(
  .serialized,
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    $0.uuid = .incrementing
    $0.permissions = permissions()
  }
)
struct AppModelSessionTests {
  nonisolated static let backend = ScriptedBackend(turns: [
    ScriptedTurn("done \"one\"\n"), ScriptedTurn("done \"two\"\n"),
  ])

  var clock: TestClock<Duration> {
    get throws {
      @Dependency(\.continuousClock) var continuousClock
      return try #require(continuousClock as? TestClock<Duration>)
    }
  }

  @Test(.dependencies { $0.runtimeFactory = fakeFactory(backend: AppModelSessionTests.backend) })
  func aFollowUpContinuesTheConversationUntilTheSessionIdlesOut() async throws {
    let model = AppModel()
    model.prompt = "first"
    let run = Task { await model.runButtonTapped() }
    await waitUntil(model.status == .finished(message: "one"), "the first task")
    await waitUntil(model.isCapturePaused, "capture to pause between tasks")
    #expect(model.isSessionActive)
    #expect(!model.isSendingScreenshots)

    model.prompt = "second"
    await model.runButtonTapped()
    await waitUntil(model.status == .finished(message: "two"), "the follow-up")
    let requests = Self.backend.requests
    #expect(requests.count == 2)
    #expect(requests[1].sessionID == requests[0].sessionID)
    #expect(requests[1].messages.contains { $0.text.contains("User: first") })

    await waitUntil(model.isCapturePaused, "capture to pause again")
    try await Task.sleep(for: .milliseconds(20))
    try await clock.advance(by: AppModel.idleSessionTimeout - .seconds(1))
    #expect(model.isSessionActive)
    try await clock.advance(by: .seconds(1))
    await run.value
    #expect(!model.isSessionActive)
  }

  @Test func pressingReturnAgainWhileASessionStartsDoesNotStartAnother() async throws {
    let made = Mutex(0)
    let factory = fakeFactory(backend: ScriptedBackend(turns: [ScriptedTurn("done \"one\"\n")]))
    try await withDependencies {
      $0.runtimeFactory = RuntimeFactory { setup in
        made.withLock { $0 += 1 }
        return try factory.make(setup)
      }
    } operation: {
      let model = AppModel()
      model.prompt = "go"
      let first = Task { await model.runButtonTapped() }
      let second = Task { await model.runButtonTapped() }
      await waitUntil(model.status == .finished(message: "one"), "the task")
      try #require(made.withLock { $0 } == 1, "a second session would never end")
      await second.value
      #expect(model.log.filter { $0.kind == .user }.map(\.text) == ["go"])

      await model.endSessionButtonTapped()
      await first.value
    }
  }

  @Test(
    .dependencies {
      $0.runtimeFactory = fakeFactory(
        backend: ScriptedBackend(turns: [ScriptedTurn("done \"one\"\n"), ScriptedTurn("done \"two\"\n")]))
    })
  func changingSettingsBetweenTasksStartsANewSession() async throws {
    let model = AppModel()
    model.prompt = "first"
    let first = Task { await model.runButtonTapped() }
    await waitUntil(model.status == .finished(message: "one"), "the first task")

    model.dryRun = true
    model.prompt = "second"
    let second = Task { await model.runButtonTapped() }
    await first.value
    #expect(model.log.contains { $0.text == "Settings changed, so Freefall starts a new session" })
    await waitUntil(model.status == .finished(message: "two"), "the task in the new session")
    #expect(model.activity.first?.kind == .request("second"), "a new session starts a new feed")

    await model.endSessionButtonTapped()
    await second.value
    #expect(!model.isSessionActive)
  }
}
