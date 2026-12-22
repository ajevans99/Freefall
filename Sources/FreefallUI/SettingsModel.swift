import Backends
import Dependencies
import Foundation
import Observation
import Voice

@MainActor
@Observable
public final class SettingsModel {
  public enum ConnectionStatus: Equatable, Sendable {
    case idle
    case testing
    case succeeded(String)
    case failed(String)
  }

  public var backend: BackendKind
  public var preset: ProviderPreset
  public var baseURL: String
  public var model: String
  public var apiKey = ""
  public var reasoningEffort: ReasoningEffort?
  public var imageDetail: OpenAICompatibleConfiguration.ImageDetail?
  public private(set) var consentedHosts: Set<String>
  public private(set) var connection = ConnectionStatus.idle
  public private(set) var keychainProblem: String?
  public var voice: VoiceSettings
  public private(set) var voiceCheck = ConnectionStatus.idle
  public var setupCompleted: Bool
  public var diagnostics: DiagnosticsSettings
  public private(set) var traceCheck = ConnectionStatus.idle
  /// The OpenAI key while another provider is selected above (then `apiKey` belongs to that one).
  private var otherOpenAIKey = ""

  @ObservationIgnored @Dependency(\.settingsClient) private var settingsClient
  @ObservationIgnored @Dependency(\.keychain) private var keychain
  @ObservationIgnored @Dependency(\.connectionTester) private var connectionTester
  @ObservationIgnored @Dependency(\.voiceClient) private var voiceClient
  @ObservationIgnored @Dependency(\.telemetry) private var telemetry

  @ObservationIgnored private var keyOwner: ProviderPreset
  @ObservationIgnored private var storedKey = ""
  @ObservationIgnored private var storedOpenAIKey = ""
  @ObservationIgnored private var keyLoaded = false

  public init() {
    @Dependency(\.settingsClient) var client
    let settings = client.load()
    backend = settings.backend
    preset = settings.preset
    baseURL = settings.baseURL
    model = settings.model
    reasoningEffort = settings.reasoningEffort
    imageDetail = settings.imageDetail
    consentedHosts = settings.consentedHosts
    voice = settings.voice
    setupCompleted = settings.setupCompleted
    diagnostics = settings.diagnostics
    keyOwner = settings.preset
  }

  public func task() async {
    guard !keyLoaded else { return }
    keyLoaded = true
    loadAPIKey()
    loadOpenAIKey()
  }

  public var snapshot: AppSettings {
    AppSettings(
      backend: backend, preset: preset, baseURL: baseURL, model: model,
      reasoningEffort: reasoningEffort, imageDetail: imageDetail, consentedHosts: consentedHosts,
      voice: voice, setupCompleted: setupCompleted, diagnostics: diagnostics)
  }

  /// GPT-Live always uses the OpenAI provider's key, whichever provider does the tasks.
  public var voiceAPIKey: String {
    get { keyOwner == .openAI ? apiKey : otherOpenAIKey }
    set {
      if keyOwner == .openAI { apiKey = newValue } else { otherOpenAIKey = newValue }
      switch voiceCheck {
      case .succeeded, .failed: voiceCheck = .idle
      case .idle, .testing: break
      }
    }
  }

  /// Whether the OpenAI key is the one in the provider section, so the voice section needn't ask.
  public var voiceSharesProviderKey: Bool { keyOwner == .openAI }

  var trimmedVoiceAPIKey: String? {
    let key = voiceAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? nil : key
  }

  public func recordVoiceConsent() {
    voice.consent = voice.sharesScreen ? .audioAndScreen : .audio
    persist()
  }

  public func forgetVoiceConsentButtonTapped() {
    voice.consent = nil
    persist()
  }

  public func testVoiceButtonTapped() async {
    persist()
    guard let key = trimmedVoiceAPIKey else {
      voiceCheck = .failed("Add your OpenAI API key first.")
      return
    }
    voiceCheck = .testing
    do {
      let seconds = try await voiceClient.check(key)
      voiceCheck = .succeeded(
        "GPT-Live answered in \(String(format: "%.1f s", seconds)). This key can use \(LiveSessionConfiguration.defaultModel).")
    } catch is CancellationError {
      voiceCheck = .idle
    } catch {
      voiceCheck = .failed(error.localizedDescription)
    }
  }

  public var configuration: OpenAICompatibleConfiguration? {
    if case .valid(let configuration) = resolution { return configuration }
    return nil
  }

  public var validationMessage: String? {
    if case .invalid(let message) = resolution { return message }
    return nil
  }

  public var providerTitle: String {
    preset == .custom ? (parsedBaseURL?.host() ?? "Custom server") : preset.title
  }

  public var sendsScreenshotsOffDevice: Bool {
    switch backend {
    case .demo: return false
    case .openAICompatible: return OpenAICompatibleConfiguration.isRemote(host: parsedBaseURL?.host())
    }
  }

  public var providerSummary: String {
    let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? providerTitle : "\(providerTitle) · \(name)"
  }

  public var needsAPIKey: Bool {
    OpenAICompatibleConfiguration.isRemote(host: parsedBaseURL?.host()) || preset.requiresAPIKey
  }

  public func hasConsent(for host: String) -> Bool {
    consentedHosts.contains(host.lowercased())
  }

  public func recordConsent(for host: String) {
    consentedHosts.insert(host.lowercased())
    persist()
  }

  public func presetChanged() {
    let providerKeyProblem = saveAPIKey()
    let openAIKeyProblem = saveOpenAIKey()
    let saveProblem = providerKeyProblem ?? openAIKeyProblem
    keyOwner = preset
    baseURL = preset.defaultBaseURL
    model = preset.defaultModel
    reasoningEffort = nil
    connection = .idle
    loadAPIKey()
    loadOpenAIKey()
    if let saveProblem { keychainProblem = saveProblem }
    persist()
  }

  public func persist() {
    settingsClient.save(snapshot)
    saveAPIKey()
    saveOpenAIKey()
  }

  public func forgetConsentsButtonTapped() {
    consentedHosts = []
    persist()
  }

  /// Saves recording and tracing choices as they change; they apply from the next session.
  public func diagnosticsChanged(endpointChanged: Bool) {
    settingsClient.save(snapshot)
    if endpointChanged { traceCheck = .idle }
  }

  public func sendTestTraceButtonTapped() async {
    switch diagnostics.tracesURL {
    case .failure(let problem):
      traceCheck = .failed(problem.description)
    case .success(let url):
      traceCheck = .testing
      let accepted = await telemetry.sendTestTrace(url)
      guard diagnostics.tracesURL == .success(url) else {
        traceCheck = .idle
        return
      }
      traceCheck =
        accepted
        ? .succeeded("The collector accepted a span named “freefall.test”.")
        : .failed("Nothing accepted traces at \(url.absoluteString). Is the collector running?")
    }
  }

  public func configurationChanged() {
    switch connection {
    case .succeeded, .failed: connection = .idle
    case .idle, .testing: break
    }
  }

  public func testConnectionButtonTapped() async {
    persist()
    guard let configuration else {
      connection = .failed(validationMessage ?? "The provider is not set up.")
      return
    }
    connection = .testing
    let result: ConnectionStatus
    do {
      let report = try await connectionTester.check(configuration)
      result = .succeeded(Self.describe(report))
    } catch is CancellationError {
      result = .idle
    } catch {
      result = .failed(error.localizedDescription)
    }
    connection = self.configuration == configuration ? result : .idle
  }

  private enum Resolution {
    case valid(OpenAICompatibleConfiguration)
    case invalid(String)
  }

  private var trimmedBaseURL: String {
    baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var trimmedKey: String {
    apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var parsedBaseURL: URL? {
    guard
      let url = URL(string: trimmedBaseURL),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.host() != nil
    else { return nil }
    return url
  }

  private var resolution: Resolution {
    guard let url = parsedBaseURL else {
      return .invalid("Enter the server's base URL, for example \(ProviderPreset.openAI.defaultBaseURL).")
    }
    guard url.user() == nil, url.password() == nil else {
      return .invalid("Remove the user name and password from the URL and use the API key field instead.")
    }
    let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !modelName.isEmpty else {
      return .invalid("Enter the model to use. \(preset.modelHint).")
    }
    let configuration = OpenAICompatibleConfiguration(
      name: providerTitle,
      baseURL: url,
      model: modelName,
      apiKey: trimmedKey.isEmpty ? nil : trimmedKey,
      extraHeaders: preset.extraHeaders,
      tokenLimitField: preset.tokenLimitField,
      reasoningEffort: reasoningEffort?.rawValue,
      imageDetail: imageDetail,
      sendsPromptCacheKey: preset.sendsPromptCacheKey
    )
    guard configuration.allowsCleartext else {
      return .invalid(
        "Use an https:// address. Plain http is only allowed for servers on this Mac or your own network.")
    }
    if configuration.isRemote, !configuration.hasAPIKey {
      return .invalid("Add your \(providerTitle) API key in Settings.")
    }
    return .valid(configuration)
  }

  private func loadAPIKey() {
    do {
      storedKey = try keychain.read(keyOwner.rawValue) ?? ""
      apiKey = storedKey
      keychainProblem = nil
    } catch {
      storedKey = ""
      apiKey = ""
      keychainProblem = error.localizedDescription
    }
  }

  @discardableResult
  private func saveAPIKey() -> String? {
    let key = trimmedKey
    guard key != storedKey else { return nil }
    do {
      if key.isEmpty {
        try keychain.delete(keyOwner.rawValue)
      } else {
        try keychain.write(keyOwner.rawValue, key)
      }
      storedKey = key
      keychainProblem = nil
      return nil
    } catch {
      keychainProblem = error.localizedDescription
      return error.localizedDescription
    }
  }

  private func loadOpenAIKey() {
    guard keyOwner != .openAI else { return }
    do {
      storedOpenAIKey = try keychain.read(ProviderPreset.openAI.rawValue) ?? ""
      otherOpenAIKey = storedOpenAIKey
    } catch {
      storedOpenAIKey = ""
      otherOpenAIKey = ""
      keychainProblem = error.localizedDescription
    }
  }

  @discardableResult
  private func saveOpenAIKey() -> String? {
    guard keyOwner != .openAI else { return nil }
    let key = otherOpenAIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard key != storedOpenAIKey else { return nil }
    do {
      if key.isEmpty {
        try keychain.delete(ProviderPreset.openAI.rawValue)
      } else {
        try keychain.write(ProviderPreset.openAI.rawValue, key)
      }
      storedOpenAIKey = key
      return nil
    } catch {
      keychainProblem = error.localizedDescription
      return error.localizedDescription
    }
  }

  private static func describe(_ report: ConnectionReport) -> String {
    let total = String(format: "%.1f s", report.total)
    guard !report.reply.isEmpty else {
      return "Connected in \(total). The model returned no text for the test image."
    }
    let first = report.timeToFirstText.map { String(format: "%.1f s", $0) } ?? "–"
    return
      "Connected. Shown a red test image, the model said “\(report.reply.prefix(60))” (first words after \(first), \(total) in all)."
  }
}
