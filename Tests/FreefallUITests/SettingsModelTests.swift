import Backends
import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import FreefallUI
import Synchronization
import Telemetry
import Testing

struct KeychainFailure: Error {}

final class KeychainSpy: Sendable {
  private let storage: Mutex<[String: String]>
  private let writeLog = Mutex<[String]>([])
  private let failsReads: Bool
  private let failsWrites: Bool

  init(_ initial: [String: String] = [:], failsReads: Bool = false, failsWrites: Bool = false) {
    storage = Mutex(initial)
    self.failsReads = failsReads
    self.failsWrites = failsWrites
  }

  var values: [String: String] { storage.withLock { $0 } }
  var writes: [String] { writeLog.withLock { $0 } }

  var client: KeychainClient {
    KeychainClient(
      read: { account in
        if self.failsReads { throw KeychainFailure() }
        return self.storage.withLock { $0[account] }
      },
      write: { account, value in
        if self.failsWrites { throw KeychainFailure() }
        self.writeLog.withLock { $0.append("\(account)=\(value)") }
        self.storage.withLock { $0[account] = value }
      },
      delete: { account in
        self.writeLog.withLock { $0.append("\(account) deleted") }
        self.storage.withLock { $0[account] = nil }
      })
  }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsModelTests {
  func makeModel(
    settings: AppSettings = AppSettings(),
    keychain: KeychainSpy = KeychainSpy(),
    store: SettingsStore? = nil,
    tester: ConnectionTester = ConnectionTester { _ in
      ConnectionReport(reply: "Red", timeToFirstText: 0.4, total: 1.2)
    }
  ) async -> SettingsModel {
    let store = store ?? SettingsStore(settings)
    let model = withDependencies {
      $0.settingsClient = store.client
      $0.keychain = keychain.client
      $0.connectionTester = tester
    } operation: {
      SettingsModel()
    }
    await model.task()
    return model
  }

  @Test func savedSettingsAndTheKeychainKeyAreLoaded() async {
    let model = await makeModel(
      settings: AppSettings(
        backend: .openAICompatible, preset: .openRouter, model: "anthropic/claude-sonnet",
        reasoningEffort: .low, imageDetail: .high, consentedHosts: ["openrouter.ai"]),
      keychain: KeychainSpy(["openRouter": "sk-or-1"]))
    #expect(model.backend == .openAICompatible)
    #expect(model.preset == .openRouter)
    #expect(model.model == "anthropic/claude-sonnet")
    #expect(model.baseURL == "https://openrouter.ai/api/v1")
    #expect(model.apiKey == "sk-or-1")
    #expect(model.reasoningEffort == .low)
    #expect(model.imageDetail == .high)
    #expect(model.hasConsent(for: "OpenRouter.ai"))
  }

  @Test func theConfigurationFollowsThePresetAndTrimsTheKey() throws {
    let model = withDependencies {
      $0.settingsClient = SettingsClient(load: { AppSettings() }, save: { _ in })
    } operation: {
      SettingsModel()
    }
    model.preset = .openAI
    model.apiKey = "  sk-1234 \n"
    model.reasoningEffort = .minimal
    let configuration = try #require(model.configuration)
    #expect(configuration.name == "OpenAI")
    #expect(configuration.endpoint.absoluteString == "https://api.openai.com/v1/chat/completions")
    #expect(configuration.model == "gpt-6.1-terra")
    #expect(configuration.apiKey == "sk-1234")
    #expect(configuration.tokenLimitField == .maxCompletionTokens)
    #expect(configuration.reasoningEffort == "minimal")
    #expect(configuration.sendsPromptCacheKey)
    #expect(model.validationMessage == nil)
  }

  @Test func openRouterGetsItsAttributionHeaders() throws {
    let model = withDependencies {
      $0.settingsClient = SettingsClient(
        load: { AppSettings(preset: .openRouter) }, save: { _ in })
    } operation: {
      SettingsModel()
    }
    model.apiKey = "sk-or"
    let configuration = try #require(model.configuration)
    #expect(configuration.extraHeaders["X-Title"] == "Freefall")
    #expect(configuration.tokenLimitField == .maxTokens)
    #expect(!configuration.sendsPromptCacheKey)
  }

  @Test func incompleteSettingsExplainWhatIsMissing() async {
    let model = await makeModel(settings: AppSettings(preset: .openAI))
    #expect(model.configuration == nil)
    #expect(model.validationMessage?.contains("API key") == true)

    model.apiKey = "sk-1"
    #expect(model.validationMessage == nil)

    model.model = "  "
    #expect(model.validationMessage?.contains("model") == true)

    model.model = "gpt-4.1"
    model.baseURL = "not a url"
    #expect(model.validationMessage?.contains("base URL") == true)

    model.baseURL = "ftp://example.com"
    #expect(model.configuration == nil)
  }

  @Test func aServerOnThisMacNeedsNoKeyButAModel() async {
    let model = await makeModel(settings: AppSettings(preset: .ollama))
    #expect(model.configuration != nil)
    model.backend = .openAICompatible
    #expect(!model.sendsScreenshotsOffDevice)
    #expect(!model.needsAPIKey)

    model.baseURL = "http://192.168.1.20:1234/v1"
    #expect(model.sendsScreenshotsOffDevice)
    #expect(model.needsAPIKey)
    #expect(model.configuration == nil)
  }

  @Test func switchingProviderKeepsEachProvidersKeyAndResetsTheDefaults() async {
    let keychain = KeychainSpy(["openAI": "sk-openai", "openRouter": "sk-or"])
    let store = SettingsStore(AppSettings(preset: .openAI))
    let model = await makeModel(keychain: keychain, store: store)
    #expect(model.apiKey == "sk-openai")

    model.apiKey = "sk-openai-new"
    model.model = "something-else"
    model.preset = .openRouter
    model.presetChanged()

    #expect(keychain.values["openAI"] == "sk-openai-new")
    #expect(model.apiKey == "sk-or")
    #expect(model.baseURL == "https://openrouter.ai/api/v1")
    #expect(model.model == "openai/gpt-6.1-terra")
    #expect(store.current.preset == .openRouter)
  }

  @Test func persistingWritesTheKeyOnlyWhenItChanged() async {
    let keychain = KeychainSpy(["openAI": "sk-old"])
    let store = SettingsStore()
    let model = await makeModel(keychain: keychain, store: store)

    model.persist()
    #expect(keychain.writes.isEmpty)

    model.apiKey = " sk-new "
    model.model = "gpt-4.1"
    model.persist()
    model.persist()
    expectNoDifference(keychain.writes, ["openAI=sk-new"])
    #expect(store.current.model == "gpt-4.1")

    model.apiKey = ""
    model.persist()
    expectNoDifference(keychain.writes, ["openAI=sk-new", "openAI deleted"])
    #expect(keychain.values["openAI"] == nil)
  }

  @Test func theKeyIsNeverStoredWithTheOtherSettings() async throws {
    let store = SettingsStore()
    let model = await makeModel(store: store)
    model.apiKey = "sk-super-secret"
    model.persist()
    let encoded = try JSONEncoder().encode(store.current)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("sk-super-secret"))
  }

  @Test func aKeychainThatCannotBeReadIsReportedAndNeverOverwritten() async {
    let keychain = KeychainSpy(["openAI": "sk-precious"], failsReads: true)
    let model = await makeModel(keychain: keychain)
    #expect(model.keychainProblem != nil)
    #expect(model.apiKey.isEmpty)

    model.persist()
    #expect(keychain.writes.isEmpty)
    #expect(keychain.values["openAI"] == "sk-precious")
  }

  @Test func consentIsRecordedPerHostAndCanBeForgotten() async {
    let store = SettingsStore()
    let model = await makeModel(store: store)
    #expect(!model.hasConsent(for: "api.openai.com"))
    model.recordConsent(for: "API.openai.com")
    #expect(model.hasConsent(for: "api.openai.com"))
    expectNoDifference(store.current.consentedHosts, ["api.openai.com"])

    model.forgetConsentsButtonTapped()
    #expect(!model.hasConsent(for: "api.openai.com"))
    #expect(store.current.consentedHosts.isEmpty)
  }

  @Test func aSuccessfulConnectionTestReportsWhatTheModelSaid() async {
    let model = await makeModel(keychain: KeychainSpy(["openAI": "sk-1"]))
    await model.testConnectionButtonTapped()
    guard case .succeeded(let message) = model.connection else {
      Issue.record("Expected success, got \(model.connection)")
      return
    }
    #expect(message.contains("“Red”"))
    #expect(message.contains("0.4 s"))
  }

  @Test func aFailedConnectionTestShowsTheProvidersComplaint() async {
    let model = await makeModel(
      keychain: KeychainSpy(["openAI": "sk-wrong"]),
      tester: ConnectionTester { _ in
        throw OpenAIBackendError.unauthorized(provider: "OpenAI", message: "Incorrect API key")
      })
    await model.testConnectionButtonTapped()
    expectNoDifference(
      model.connection, .failed("OpenAI rejected the API key: Incorrect API key"))
  }

  @Test func plainHTTPIsOnlyAcceptedOnThisMacOrYourOwnNetwork() async {
    let model = await makeModel(keychain: KeychainSpy(["custom": "sk-1"]))
    model.preset = .custom
    model.presetChanged()
    model.model = "m"
    model.apiKey = "sk-1"

    model.baseURL = "http://api.example.com/v1"
    #expect(model.configuration == nil)
    #expect(model.validationMessage?.contains("https://") == true)

    model.baseURL = "http://203.0.113.5:8080/v1"
    #expect(model.configuration == nil)

    model.baseURL = "https://api.example.com/v1"
    #expect(model.configuration != nil)

    model.baseURL = "http://192.168.1.20:1234/v1"
    #expect(model.configuration != nil)

    model.baseURL = "http://localhost:1234/v1"
    #expect(model.configuration != nil)
  }

  @Test func credentialsInTheURLAreRefused() async {
    let model = await makeModel(settings: AppSettings(preset: .ollama))
    model.baseURL = "http://user:pass@localhost:11434/v1"
    #expect(model.configuration == nil)
    #expect(model.validationMessage?.contains("API key field") == true)
  }

  @Test func theKeyIsReadFromTheKeychainOnceSoTypedTextIsNotOverwritten() async {
    let model = await makeModel(keychain: KeychainSpy(["openAI": "sk-stored"]))
    model.apiKey = "sk-typed-but-not-saved"
    await model.task()
    #expect(model.apiKey == "sk-typed-but-not-saved")
  }

  @Test func aKeyThatCouldNotBeSavedWhenSwitchingProviderStaysReported() async {
    let keychain = KeychainSpy(["openRouter": "sk-or"], failsWrites: true)
    let model = await makeModel(keychain: keychain)
    model.apiKey = "sk-typed"
    model.preset = .openRouter
    model.presetChanged()
    #expect(model.keychainProblem != nil)
    #expect(model.apiKey == "sk-or")
  }

  @Test func aConnectionResultThatArrivesAfterTheSettingsChangedIsDiscarded() async {
    let (gate, release) = AsyncStream<Void>.makeStream()
    let model = await makeModel(
      keychain: KeychainSpy(["openAI": "sk-1"]),
      tester: ConnectionTester { _ in
        for await _ in gate { break }
        return ConnectionReport(reply: "Red", timeToFirstText: 0.1, total: 0.2)
      })
    let test = Task { await model.testConnectionButtonTapped() }
    await waitUntil(model.connection == .testing, "the test to start")

    model.model = "another-model"
    release.yield()
    await test.value
    #expect(model.connection == .idle)
  }

  @Test func editingTheSettingsClearsAnOldConnectionResult() async {
    let model = await makeModel(keychain: KeychainSpy(["openAI": "sk-1"]))
    await model.testConnectionButtonTapped()
    #expect(model.connection != .idle)
    model.configurationChanged()
    #expect(model.connection == .idle)
  }

  @Test func theConnectionTestExplainsIncompleteSettingsInsteadOfSendingAnything() async {
    let model = await makeModel(
      tester: ConnectionTester { _ in
        Issue.record("The tester must not be called")
        return ConnectionReport(reply: "", timeToFirstText: nil, total: 0)
      })
    await model.testConnectionButtonTapped()
    guard case .failed(let message) = model.connection else {
      Issue.record("Expected a failure, got \(model.connection)")
      return
    }
    #expect(message.contains("API key"))
  }

  @Test func theTestPersistsWhatWasTypedFirst() async {
    let keychain = KeychainSpy()
    let model = await makeModel(keychain: keychain)
    model.apiKey = "sk-typed"
    await model.testConnectionButtonTapped()
    #expect(keychain.values["openAI"] == "sk-typed")
  }

  @Test func settingsSavedBeforeVoiceAndSetupExistedStillLoad() throws {
    let saved = """
      {"backend":"openAICompatible","preset":"openRouter","baseURL":"https://openrouter.ai/api/v1",\
      "model":"openai/gpt-6-luna","consentedHosts":["openrouter.ai"]}
      """
    let settings = try JSONDecoder().decode(AppSettings.self, from: Data(saved.utf8))
    #expect(settings.preset == .openRouter)
    #expect(settings.model == "openai/gpt-6.1-terra")
    #expect(settings.consentedHosts == ["openrouter.ai"])
    expectNoDifference(settings.voice, VoiceSettings())
    #expect(!settings.setupCompleted)
    expectNoDifference(settings.diagnostics, DiagnosticsSettings())
    let partial = try JSONDecoder().decode(DiagnosticsSettings.self, from: Data(#"{"keepsScreenshots":false}"#.utf8))
    expectNoDifference(partial, DiagnosticsSettings(keepsScreenshots: false))

    let odd = #"{"voice":"  ","idleMinutes":500,"speechEagerness":"frantic","consent":"everything"}"#
    let voice = try JSONDecoder().decode(VoiceSettings.self, from: Data(odd.utf8))
    expectNoDifference(voice, VoiceSettings(idleMinutes: 30))
  }

  @Test(arguments: [
    ("openAI", "https://api.openai.com/v1", "gpt-6-luna", "gpt-6.1-terra"),
    ("openAI", "https://api.openai.com/v1", "gpt-4.1-mini", "gpt-6.1-terra"),
    ("openAI", "https://api.openai.com/v1", "gpt-5.6-terra", "gpt-5.6-terra"),
    ("openAI", "https://example.azure.com/v1", "gpt-6-luna", "gpt-6-luna"),
    ("ollama", "http://localhost:11434/v1", "gpt-6-luna", "gpt-6-luna"),
  ])
  func aSavedFormerDefaultModelMovesToTheNewDefault(
    preset: String, baseURL: String, saved: String, loaded: String
  ) throws {
    let json = """
      {"backend":"openAICompatible","preset":"\(preset)","baseURL":"\(baseURL)",\
      "model":"\(saved)","consentedHosts":[]}
      """
    let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    #expect(settings.model == loaded)
  }

  @Test(arguments: [
    ("http://localhost:4318", "http://localhost:4318/v1/traces"),
    ("http://192.168.1.20:4318/", "http://192.168.1.20:4318/v1/traces"),
    ("https://otel.example.com/v1/traces", "https://otel.example.com/v1/traces"),
    ("http://otel.example.com", nil),
    ("localhost:4318", nil),
  ])
  func tracesGoOverHTTPSUnlessTheCollectorIsOnYourNetwork(endpoint: String, expected: String?) {
    let url = try? DiagnosticsSettings(tracingEndpoint: endpoint).tracesURL.get()
    #expect(url?.absoluteString == expected)
  }

  @Test func theTestTraceReportsWhetherTheCollectorAcceptedIt() async {
    let accepts = Mutex(false)
    let model = await withDependencies {
      $0.telemetry = TelemetryClient(makePipeline: { _ in .discarding() }, sendTestTrace: { _ in accepts.withLock { $0 } })
    } operation: {
      await makeModel()
    }
    await withDependencies {
      $0.telemetry = TelemetryClient(makePipeline: { _ in .discarding() }, sendTestTrace: { _ in accepts.withLock { $0 } })
    } operation: {
      model.diagnostics.tracingEndpoint = "http://otel.example.com"
      await model.sendTestTraceButtonTapped()
      #expect(model.traceCheck == .failed(DiagnosticsSettings.EndpointProblem.insecure(host: "otel.example.com").description))

      model.diagnostics.tracingEndpoint = "http://localhost:4318"
      await model.sendTestTraceButtonTapped()
      guard case .failed(let message) = model.traceCheck else {
        Issue.record("expected a failure, got \(model.traceCheck)")
        return
      }
      #expect(message.contains("http://localhost:4318/v1/traces"))

      accepts.withLock { $0 = true }
      await model.sendTestTraceButtonTapped()
      guard case .succeeded = model.traceCheck else {
        Issue.record("expected success, got \(model.traceCheck)")
        return
      }
      model.diagnosticsChanged(endpointChanged: true)
      #expect(model.traceCheck == .idle)
    }
  }

  @Test func voiceUsesTheOpenAIKeyWhicheverProviderDoesTheWork() async {
    let keychain = KeychainSpy(["openAI": "sk-openai", "openRouter": "sk-or"])
    let model = await makeModel(settings: AppSettings(preset: .openAI), keychain: keychain)
    #expect(model.voiceSharesProviderKey)
    #expect(model.voiceAPIKey == "sk-openai")

    model.preset = .openRouter
    model.presetChanged()
    #expect(!model.voiceSharesProviderKey)
    #expect(model.apiKey == "sk-or")
    #expect(model.voiceAPIKey == "sk-openai")

    model.voiceAPIKey = " sk-voice "
    model.persist()
    #expect(keychain.values["openAI"] == "sk-voice")
    #expect(keychain.values["openRouter"] == "sk-or")

    model.preset = .openAI
    model.presetChanged()
    #expect(model.apiKey == "sk-voice")
    #expect(model.voiceAPIKey == "sk-voice")
  }

  @Test func agreeingToVoiceWithoutTheScreenDoesNotCoverSharingIt() async {
    let store = SettingsStore()
    let model = await makeModel(store: store)
    #expect(!model.voice.hasConsent)

    model.recordVoiceConsent()
    #expect(store.current.voice.consent == .audio)
    #expect(model.voice.hasConsent)

    model.voice.sharesScreen = true
    #expect(!model.voice.hasConsent)
    model.recordVoiceConsent()
    #expect(store.current.voice.consent == .audioAndScreen)

    model.forgetVoiceConsentButtonTapped()
    #expect(store.current.voice.consent == nil)
  }

  @Test func theVoiceTestNeedsAKeyAndReportsHowFastGPTLiveAnswered() async {
    let checked = Mutex<[String]>([])
    let model = withDependencies {
      $0.settingsClient = SettingsStore().client
      $0.keychain = KeychainSpy().client
      $0.voiceClient = VoiceClient(
        makeTransport: { _, _ in fatalError("unused") },
        check: { key in
          checked.withLock { $0.append(key) }
          return 1.62
        })
    } operation: {
      SettingsModel()
    }
    await model.task()

    await model.testVoiceButtonTapped()
    expectNoDifference(model.voiceCheck, .failed("Add your OpenAI API key first."))

    model.voiceAPIKey = "sk-1"
    #expect(model.voiceCheck == .idle)
    await model.testVoiceButtonTapped()
    guard case .succeeded(let message) = model.voiceCheck else {
      Issue.record("Expected success, got \(model.voiceCheck)")
      return
    }
    #expect(message.contains("1.6 s"))
    #expect(checked.withLock { $0 } == ["sk-1"])
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "Uses the login keychain"))
  func theSystemKeychainRoundTrips() throws {
    let keychain = KeychainClient.system(service: "io.github.ajevans99.Freefall.tests.\(UUID().uuidString)")
    let account = "round-trip"
    defer { try? keychain.delete(account) }

    #expect(try keychain.read(account) == nil)
    try keychain.write(account, "first")
    #expect(try keychain.read(account) == "first")
    try keychain.write(account, "second ✓")
    #expect(try keychain.read(account) == "second ✓")
    try keychain.delete(account)
    #expect(try keychain.read(account) == nil)
    try keychain.delete(account)
  }
}
