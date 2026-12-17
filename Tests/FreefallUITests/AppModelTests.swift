import Backends
import Client
import Clocks
import CommandLanguage
import CoreGraphics
import CustomDump
import Dependencies
import DependenciesTestSupport
import Engine
import Foundation
import FreefallUI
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
  RuntimeFactory { _ in
    let engine = withDependencies {
      $0.modelBackend = backend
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
