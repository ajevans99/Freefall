import AppKit
import Client
import Clocks
import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Synchronization
import Testing

@testable import FreefallUI

/// Permissions that tests can change, recording what was asked for.
final class PermissionsBox: Sendable {
  private let state: Mutex<(permissions: Permissions, requests: [PermissionKind])>
  /// Asking grants the permission, as if the user said yes to macOS's prompt.
  let grantsOnRequest: Bool

  init(_ permissions: Permissions, grantsOnRequest: Bool = false) {
    state = Mutex((permissions, []))
    self.grantsOnRequest = grantsOnRequest
  }

  var requests: [PermissionKind] { state.withLock { $0.requests } }

  func set(_ kind: PermissionKind, _ granted: Bool) {
    state.withLock {
      switch kind {
      case .screenRecording: $0.permissions.screenRecording = granted
      case .accessibility: $0.permissions.accessibility = granted
      case .inputMonitoring: $0.permissions.inputMonitoring = granted
      case .microphone: $0.permissions.microphone = granted
      }
    }
  }

  var client: PermissionsClient {
    PermissionsClient(
      current: { self.state.withLock { $0.permissions } },
      request: { kind in
        self.state.withLock { $0.requests.append(kind) }
        if self.grantsOnRequest { self.set(kind, true) }
      })
  }
}

final class GuideRecorder: Sendable {
  private let state = Mutex<(opened: [PermissionKind], relaunches: Int)>(([], 0))

  var opened: [PermissionKind] { state.withLock { $0.opened } }
  var relaunches: Int { state.withLock { $0.relaunches } }

  var client: PermissionGuideClient {
    PermissionGuideClient(
      open: { kind in self.state.withLock { $0.opened.append(kind) } },
      relaunch: { self.state.withLock { $0.relaunches += 1 } })
  }
}

private let nothingGranted = Permissions(
  screenRecording: false, accessibility: false, inputMonitoring: false, microphone: false,
  canPromptForMicrophone: true)

struct SetupStepTests {
  @Test func movingOnPassesOverPermissionsAlreadyGranted() {
    let some = Permissions(screenRecording: true, accessibility: false, inputMonitoring: true)
    #expect(SetupStep.welcome.next(some) == .accessibility)
    #expect(SetupStep.accessibility.next(some) == .microphone)
    #expect(SetupStep.microphone.previous(some) == .accessibility)
    #expect(SetupStep.accessibility.previous(some) == .welcome)
    #expect(SetupStep.welcome.next(.allGrantedForTesting) == .model)
    #expect(SetupStep.ready.next(nothingGranted) == .ready)
  }
}

@MainActor
@Suite(
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.continuousClock = ImmediateClock()
    $0.date = .constant(Date(timeIntervalSince1970: 1_000))
  }
)
struct SetupFlowTests {
  @Test func theFirstRunStartsWithTheWelcomeAndLaterRunsWithWhatIsMissing() {
    let setup = SetupModel(permissions: Permissions(screenRecording: true, accessibility: false, inputMonitoring: false))
    setup.start(firstRun: true)
    #expect(setup.step == .welcome)
    setup.start(firstRun: false)
    #expect(setup.step == .accessibility)
  }

  @Test func grantingThePermissionOnScreenMovesOnByItself() async {
    let setup = SetupModel(permissions: nothingGranted)
    setup.start(firstRun: true)
    setup.continueButtonTapped()
    #expect(setup.step == .screenRecording)

    setup.permissionsChanged(Permissions(screenRecording: false, accessibility: true, inputMonitoring: false))
    #expect(setup.step == .screenRecording, "a permission that isn't on screen doesn't move it")

    setup.permissionsChanged(Permissions(screenRecording: true, accessibility: true, inputMonitoring: false))
    #expect(setup.isStepGranted)
    await waitUntil(setup.step == .inputMonitoring, "the step after the granted ones")
  }

  @Test func theMicrophoneCanBeSkipped() {
    let setup = SetupModel(permissions: Permissions(screenRecording: true, accessibility: true, inputMonitoring: true))
    setup.start(firstRun: false)
    #expect(setup.step == .microphone)
    #expect(setup.step.isOptional)
    setup.continueButtonTapped()
    #expect(setup.step == .model)
    setup.continueButtonTapped()
    #expect(setup.step == .ready)
  }

  @Test func grantingOpensSystemSettingsWithFreefallToDragIn() {
    let box = PermissionsBox(nothingGranted)
    let guide = GuideRecorder()
    let model = withDependencies {
      $0.permissions = box.client
      $0.permissionGuide = guide.client
    } operation: {
      AppModel()
    }
    model.grantButtonTapped(.screenRecording)
    model.grantButtonTapped(.inputMonitoring)
    #expect(box.requests == [.screenRecording, .inputMonitoring])
    #expect(guide.opened == [.screenRecording, .inputMonitoring])
  }

  @Test func aPermissionTheSystemPromptGrantedNeedsNoSettings() {
    let box = PermissionsBox(nothingGranted, grantsOnRequest: true)
    let guide = GuideRecorder()
    let model = withDependencies {
      $0.permissions = box.client
      $0.permissionGuide = guide.client
    } operation: {
      AppModel()
    }
    model.grantButtonTapped(.accessibility)
    #expect(box.requests == [.accessibility])
    #expect(guide.opened.isEmpty)
    #expect(model.permissions.accessibility)
  }

  @Test func theMicrophoneUsesMacOSPromptFirstAndSystemSettingsAfterANo() {
    let box = PermissionsBox(nothingGranted)
    let guide = GuideRecorder()
    let model = withDependencies {
      $0.permissions = box.client
      $0.permissionGuide = guide.client
    } operation: {
      AppModel()
    }
    model.grantButtonTapped(.microphone)
    #expect(box.requests == [.microphone])
    #expect(guide.opened.isEmpty, "macOS shows its own prompt")

    var denied = nothingGranted
    denied.canPromptForMicrophone = false
    let deniedBox = PermissionsBox(denied)
    let deniedModel = withDependencies {
      $0.permissions = deniedBox.client
      $0.permissionGuide = guide.client
    } operation: {
      AppModel()
    }
    deniedModel.grantButtonTapped(.microphone)
    #expect(guide.opened == [.microphone])
  }

  @Test func setupIsNeededUntilFinishedAndAgainWhenAPermissionIsTurnedOff() async {
    let box = PermissionsBox(.allGrantedForTesting)
    let store = SettingsStore()
    let model = withDependencies {
      $0.permissions = box.client
      $0.settingsClient = store.client
    } operation: {
      AppModel()
    }
    #expect(model.needsSetup, "never set up")

    model.setupFinishedButtonTapped()
    #expect(!model.needsSetup)
    #expect(store.current.setupCompleted)
    #expect(model.isCommandBarShown)

    box.set(.accessibility, false)
    model.refreshPermissions()
    #expect(model.needsSetup)
  }
}

struct HelperPanelPlacementTests {
  let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
  let size = CGSize(width: 320, height: 200)

  @Test func itSitsBesideSystemSettingsLevelWithTheList() {
    let window = CGRect(x: 300, y: 200, width: 700, height: 600)
    let frame = HelperPanelPlacement.frame(size: size, beside: window, screens: [screen])
    expectNoDifference(frame, CGRect(x: 1016, y: 540, width: 320, height: 200))
  }

  @Test func withNoRoomOnTheRightItGoesLeftThenBelowThenInside() {
    let rightEdge = CGRect(x: 600, y: 200, width: 780, height: 600)
    #expect(HelperPanelPlacement.frame(size: size, beside: rightEdge, screens: [screen]).maxX == 584)

    let wide = CGRect(x: 100, y: 300, width: 1240, height: 500)
    expectNoDifference(
      HelperPanelPlacement.frame(size: size, beside: wide, screens: [screen]),
      CGRect(x: 560, y: 84, width: 320, height: 200))

    let full = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let inside = HelperPanelPlacement.frame(size: size, beside: full, screens: [screen])
    expectNoDifference(inside, CGRect(x: 1104, y: 16, width: 320, height: 200))
  }

  @Test func itStaysOnTheScreenSystemSettingsIsOn() {
    let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let window = CGRect(x: 1600, y: 200, width: 700, height: 600)
    let frame = HelperPanelPlacement.frame(size: size, beside: window, screens: [screen, second])
    #expect(second.contains(frame))
    #expect(frame.minX == window.maxX + 16)
  }

  @Test func withoutSystemSettingsItWaitsMidScreen() {
    let frame = HelperPanelPlacement.frame(size: size, beside: nil, screens: [screen])
    expectNoDifference(frame, CGRect(x: 560, y: 262.5, width: 320, height: 200))
  }

  @Test func windowServerRectsAreFlippedToCocoa() {
    let rect = HelperPanelPlacement.cocoaRect(
      fromWindowServer: CGRect(x: 10, y: 25, width: 100, height: 50), mainScreenHeight: 900)
    expectNoDifference(rect, CGRect(x: 10, y: 825, width: 100, height: 50))
  }
}

@MainActor
struct AppBundleDragItemTests {
  @Test func theDragLooksLikeAFinderFileDragOfTheRunningApp() throws {
    #expect(AppBundleDragItem.runningApp().url == Bundle.main.bundleURL)

    let url = URL(fileURLWithPath: "/Applications/Freefall.app", isDirectory: true)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("freefall-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    #expect(pasteboard.writeObjects([AppBundleDragItem(url: url)]))

    let item = try #require(pasteboard.pasteboardItems?.first)
    #expect(item.string(forType: .fileURL) == "file:///Applications/Freefall.app/")
    #expect(item.string(forType: AppBundleDragItem.promisedFileURLType) == "file:///Applications/Freefall.app/")
    #expect(item.string(forType: .string) == "/Applications/Freefall.app")
    let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    #expect((fileURLs as? [URL])?.first?.path == "/Applications/Freefall.app")
  }
}
