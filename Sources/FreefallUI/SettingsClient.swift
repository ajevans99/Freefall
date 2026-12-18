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

  public init(
    backend: BackendKind = .demo,
    preset: ProviderPreset = .openAI,
    baseURL: String? = nil,
    model: String? = nil,
    reasoningEffort: ReasoningEffort? = nil,
    imageDetail: OpenAICompatibleConfiguration.ImageDetail? = nil,
    consentedHosts: Set<String> = []
  ) {
    self.backend = backend
    self.preset = preset
    self.baseURL = baseURL ?? preset.defaultBaseURL
    self.model = model ?? preset.defaultModel
    self.reasoningEffort = reasoningEffort
    self.imageDetail = imageDetail
    self.consentedHosts = consentedHosts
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
