import Backends
import Clocks
import CustomDump
import Dependencies
import DependenciesTestSupport
import Engine
import Foundation
import FreefallUI
import Synchronization
import Testing

final class SettingsStore: Sendable {
  private let storage: Mutex<AppSettings>

  init(_ initial: AppSettings = AppSettings()) {
    storage = Mutex(initial)
  }

  var current: AppSettings { storage.withLock { $0 } }

  var client: SettingsClient {
    SettingsClient(
      load: { self.storage.withLock { $0 } },
      save: { settings in self.storage.withLock { $0 = settings } })
  }
}

final class SetupRecorder: Sendable {
  private let storage = Mutex<[RuntimeSetup]>([])

  var setups: [RuntimeSetup] { storage.withLock { $0 } }

  func factory(backend: any ModelBackend) -> RuntimeFactory {
    let inner = fakeFactory(backend: backend)
    return RuntimeFactory { setup in
      self.storage.withLock { $0.append(setup) }
      return try inner.make(setup)
    }
  }
}

final class LogRecorder: Sendable {
  private let storage = Mutex<[(contents: String, fileName: String)]>([])
  private let reveals = Mutex(0)

  var writes: [(contents: String, fileName: String)] { storage.withLock { $0 } }
  var revealCount: Int { reveals.withLock { $0 } }

  var client: LatencyLogClient {
    LatencyLogClient(
      write: { contents, fileName in
        self.storage.withLock { $0.append((contents, fileName)) }
        return URL(filePath: "/tmp/freefall-tests/\(fileName)")
      },
      reveal: { self.reveals.withLock { $0 += 1 } })
  }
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
struct AppModelProviderTests {
  static let finishing = { ScriptedBackend(turns: [ScriptedTurn("done \"ok\"\n")]) }

  func makeModel(
    settings: AppSettings,
    keys: [String: String] = [:],
    setups: SetupRecorder = SetupRecorder(),
    logs: LogRecorder = LogRecorder(),
    store: SettingsStore? = nil,
    backend: (any ModelBackend)? = nil
  ) async -> AppModel {
    let store = store ?? SettingsStore(settings)
    let model = withDependencies {
      $0.settingsClient = store.client
      $0.keychain = .inMemory(keys)
      $0.runtimeFactory = setups.factory(backend: backend ?? Self.finishing())
      $0.latencyLog = logs.client
    } operation: {
      AppModel()
    }
    await model.settings.task()
    return model
  }

  @Test func aRemoteProviderWithoutAKeyIsRefusedBeforeAnythingStarts() async {
    let setups = SetupRecorder()
    let model = await makeModel(
      settings: AppSettings(backend: .openAICompatible, preset: .openAI), setups: setups)
    model.prompt = "go"
    await model.runButtonTapped()
    #expect(model.startError?.contains("API key") == true)
    #expect(model.pendingConsent == nil)
    #expect(setups.setups.isEmpty)
  }

  @Test func aRemoteProviderAsksBeforeTheFirstScreenshotAndRemembersAnAlways() async throws {
    let setups = SetupRecorder()
    let store = SettingsStore(AppSettings(backend: .openAICompatible, preset: .openAI))
    let model = await makeModel(
      settings: AppSettings(), keys: ["openAI": "sk-test"], setups: setups, store: store)
    model.prompt = "go"

    await model.runButtonTapped()
    let consent = try #require(model.pendingConsent)
    expectNoDifference(consent, AppModel.CloudConsent(host: "api.openai.com", providerName: "OpenAI"))
    #expect(setups.setups.isEmpty)
    #expect(model.prompt == "go")

    await model.consentButtonTapped(consent, remember: true)
    #expect(model.pendingConsent == nil)
    let setup = try #require(setups.setups.first)
    #expect(setup.backend == .openAICompatible)
    #expect(setup.provider?.host == "api.openai.com")
    #expect(setup.provider?.apiKey == "sk-test")
    expectNoDifference(store.current.consentedHosts, ["api.openai.com"])
    expectNoDifference(model.status, .finished(message: "ok"))

    model.prompt = "again"
    await model.runButtonTapped()
    #expect(model.pendingConsent == nil)
    #expect(setups.setups.count == 2)
  }

  @Test func consentGivenForOneSessionIsAskedForAgainNextTime() async throws {
    let setups = SetupRecorder()
    let store = SettingsStore(AppSettings(backend: .openAICompatible, preset: .openRouter))
    let model = await makeModel(
      settings: AppSettings(), keys: ["openRouter": "sk-or"], setups: setups, store: store)
    model.prompt = "go"
    await model.runButtonTapped()
    let consent = try #require(model.pendingConsent)

    await model.consentButtonTapped(consent, remember: false)
    #expect(setups.setups.count == 1)
    #expect(store.current.consentedHosts.isEmpty)

    model.prompt = "again"
    await model.runButtonTapped()
    #expect(model.pendingConsent == consent)
    #expect(setups.setups.count == 1)
  }

  @Test func decliningTheConsentStartsNothing() async throws {
    let setups = SetupRecorder()
    let model = await makeModel(
      settings: AppSettings(backend: .openAICompatible, preset: .openAI),
      keys: ["openAI": "sk-test"], setups: setups)
    model.prompt = "go"
    await model.runButtonTapped()
    #expect(model.pendingConsent != nil)

    model.consentDeclined()
    #expect(model.pendingConsent == nil)
    #expect(setups.setups.isEmpty)
    #expect(!model.isSessionActive)
    #expect(model.prompt == "go")
  }

  @Test func aServerOnThisMacRunsWithoutAskingAndWithoutAKey() async throws {
    let setups = SetupRecorder()
    let model = await makeModel(
      settings: AppSettings(backend: .openAICompatible, preset: .lmStudio, model: "qwen2.5-vl"),
      setups: setups)
    #expect(!model.sendsScreenshotsOffDevice)
    model.prompt = "go"
    await model.runButtonTapped()
    #expect(model.pendingConsent == nil)
    let provider = try #require(setups.setups.first?.provider)
    #expect(provider.model == "qwen2.5-vl")
    #expect(provider.apiKey == nil)
    #expect(!provider.isRemote)
  }

  @Test func theCloudIndicatorFollowsTheSelectedProviderBeforeARun() async {
    let cloud = await makeModel(settings: AppSettings(backend: .openAICompatible, preset: .openAI))
    #expect(cloud.sendsScreenshotsOffDevice)
    #expect(cloud.backendName == "OpenAI")

    let demo = await makeModel(settings: AppSettings(backend: .demo))
    #expect(!demo.sendsScreenshotsOffDevice)
    #expect(demo.backendName == "Scripted demo")
  }

  @Test func theLatencyOfASessionIsSummarizedAndSavedWhenItEnds() async throws {
    let logs = LogRecorder()
    let model = await makeModel(
      settings: AppSettings(backend: .demo), logs: logs,
      backend: ScriptedBackend(turns: [ScriptedTurn("move 5 5\n"), ScriptedTurn("done\n")]))
    model.prompt = "go"
    await model.runButtonTapped()

    let summary = model.latencySummary
    #expect(summary.turns == 2)
    #expect(summary.commands == 1)

    let write = try #require(logs.writes.first)
    #expect(logs.writes.count == 1)
    #expect(write.fileName.hasPrefix("latency-") && write.fileName.hasSuffix(".jsonl"))
    let types = write.contents.split(separator: "\n").compactMap { line -> String? in
      let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      return object?["type"] as? String
    }
    #expect(types.first == "session")
    #expect(types.filter { $0 == "turn" }.count == 2)
    #expect(types.filter { $0 == "command" }.count == 1)
    #expect(model.latencyLogURL?.lastPathComponent == write.fileName)
    #expect(model.log.contains { $0.kind == .timing && $0.text.hasPrefix("Latency log saved to") })

    model.showLatencyLogsButtonTapped()
    #expect(logs.revealCount == 1)
  }

  @Test func aNewSessionStartsWithFreshLatencyNumbers() async {
    let model = await makeModel(settings: AppSettings(backend: .demo))
    model.prompt = "go"
    await model.runButtonTapped()
    let first = model.latencySummary.turns
    #expect(first > 0)

    model.prompt = "again"
    await model.runButtonTapped()
    #expect(model.latencySummary.turns == first)
  }

  @Test func latencyIsFormattedInMillisecondsThenSeconds() {
    #expect(LatencyFormat.string(0.0304) == "30 ms")
    #expect(LatencyFormat.string(0.7254) == "725 ms")
    #expect(LatencyFormat.string(1.449) == "1.4 s")
  }
}
