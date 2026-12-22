import Backends
import Dependencies
import Foundation

public struct AppSettings: Hashable, Sendable, Codable {
  public var backend: BackendKind
  public var preset: ProviderPreset
  public var baseURL: String
  public var model: String
  public var reasoningEffort: ReasoningEffort?
  public var imageDetail: OpenAICompatibleConfiguration.ImageDetail?
  public var consentedHosts: Set<String>
  public var voice: VoiceSettings
  /// The user went through first-run setup (or chose to skip the rest of it).
  public var setupCompleted: Bool
  public var diagnostics: DiagnosticsSettings

  public init(
    backend: BackendKind = .demo,
    preset: ProviderPreset = .openAI,
    baseURL: String? = nil,
    model: String? = nil,
    reasoningEffort: ReasoningEffort? = nil,
    imageDetail: OpenAICompatibleConfiguration.ImageDetail? = nil,
    consentedHosts: Set<String> = [],
    voice: VoiceSettings = VoiceSettings(),
    setupCompleted: Bool = false,
    diagnostics: DiagnosticsSettings = DiagnosticsSettings()
  ) {
    self.backend = backend
    self.preset = preset
    self.baseURL = baseURL ?? preset.defaultBaseURL
    self.model = model ?? preset.defaultModel
    self.reasoningEffort = reasoningEffort
    self.imageDetail = imageDetail
    self.consentedHosts = consentedHosts
    self.voice = voice
    self.setupCompleted = setupCompleted
    self.diagnostics = diagnostics
  }

  /// `voice`, `setupCompleted` and `diagnostics` arrived in later versions, so settings saved before
  /// them still load.
  /// A model that was the preset's default when it was saved becomes today's default.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    backend = try container.decode(BackendKind.self, forKey: .backend)
    preset = try container.decode(ProviderPreset.self, forKey: .preset)
    baseURL = try container.decode(String.self, forKey: .baseURL)
    let savedModel = try container.decode(String.self, forKey: .model)
    let keptTheDefault =
      baseURL == preset.defaultBaseURL && preset.formerDefaultModels.contains(savedModel)
    model = keptTheDefault ? preset.defaultModel : savedModel
    reasoningEffort = try container.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)
    imageDetail = try container.decodeIfPresent(
      OpenAICompatibleConfiguration.ImageDetail.self, forKey: .imageDetail)
    consentedHosts = try container.decode(Set<String>.self, forKey: .consentedHosts)
    voice = (try? container.decodeIfPresent(VoiceSettings.self, forKey: .voice)) ?? VoiceSettings()
    setupCompleted = (try? container.decodeIfPresent(Bool.self, forKey: .setupCompleted)) ?? false
    diagnostics =
      (try? container.decodeIfPresent(DiagnosticsSettings.self, forKey: .diagnostics)) ?? DiagnosticsSettings()
  }
}

public struct SettingsClient: Sendable {
  public var load: @Sendable () -> AppSettings
  public var save: @Sendable (AppSettings) -> Void

  public init(
    load: @escaping @Sendable () -> AppSettings,
    save: @escaping @Sendable (AppSettings) -> Void
  ) {
    self.load = load
    self.save = save
  }
}

extension SettingsClient: DependencyKey {
  static let defaultsKey = "io.github.ajevans99.Freefall.settings.v1"

  public static var liveValue: SettingsClient {
    SettingsClient(
      load: {
        guard
          let data = UserDefaults.standard.data(forKey: defaultsKey),
          let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
      },
      save: { settings in
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
      }
    )
  }

  public static var testValue: SettingsClient {
    SettingsClient(load: { AppSettings() }, save: { _ in })
  }
}

extension DependencyValues {
  public var settingsClient: SettingsClient {
    get { self[SettingsClient.self] }
    set { self[SettingsClient.self] = newValue }
  }
}
