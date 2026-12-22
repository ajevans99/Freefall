import Backends
import SwiftUI
import Voice

public struct SettingsView: View {
  @Bindable var settings: SettingsModel

  public init(settings: SettingsModel) {
    self.settings = settings
  }

  public var body: some View {
    Form {
      Section("Model provider") {
        Picker("Provider", selection: $settings.preset) {
          ForEach(ProviderPreset.allCases) { preset in
            Text(preset.title).tag(preset)
          }
        }
        .onChange(of: settings.preset) { settings.presetChanged() }
        Text(settings.preset.detail)
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField("Base URL", text: $settings.baseURL, prompt: Text("https://example.com/v1"))
          .autocorrectionDisabled()
        TextField("Model", text: $settings.model, prompt: Text(settings.preset.modelHint))
          .autocorrectionDisabled()
        SecureField(
          "API key", text: $settings.apiKey,
          prompt: Text(settings.needsAPIKey ? "Required" : "Optional")
        )
        .onSubmit { settings.persist() }
        Text("Kept in your Keychain. Freefall never writes it to a file or a log.")
          .font(.caption)
          .foregroundStyle(.secondary)
        if let problem = settings.keychainProblem {
          Label(problem, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
        }
      }

      Section("Advanced") {
        Picker("Reasoning effort", selection: $settings.reasoningEffort) {
          Text("Model default").tag(ReasoningEffort?.none)
          ForEach(ReasoningEffort.allCases) { effort in
            Text(effort.rawValue.capitalized).tag(ReasoningEffort?.some(effort))
          }
        }
        Picker("Image detail", selection: $settings.imageDetail) {
          Text("Server default").tag(OpenAICompatibleConfiguration.ImageDetail?.none)
          ForEach(OpenAICompatibleConfiguration.ImageDetail.allCases, id: \.self) { detail in
            Text(detail.rawValue.capitalized).tag(OpenAICompatibleConfiguration.ImageDetail?.some(detail))
          }
        }
        Text("Lower reasoning effort and image detail answer faster. Leave reasoning effort on the default unless the model supports it.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Connection") {
        HStack {
          Button("Test connection") { Task { await settings.testConnectionButtonTapped() } }
            .disabled(settings.connection == .testing)
          if settings.connection == .testing {
            ProgressView().controlSize(.small)
          }
        }
        connectionStatus
        if let message = settings.validationMessage {
          Label(message, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      voiceSection

      Section("Privacy") {
        if settings.consentedHosts.isEmpty {
          Text("Freefall asks before it first sends screenshots to a server that is not on this Mac.")
        } else {
          Text("Screenshots may be sent to: \(settings.consentedHosts.sorted().joined(separator: ", "))")
          Button("Ask again before sending screenshots") { settings.forgetConsentsButtonTapped() }
        }
        if settings.voice.consent != nil {
          Button("Ask again before starting voice") { settings.forgetVoiceConsentButtonTapped() }
        }
      }
      .font(.callout)
    }
    .formStyle(.grouped)
    .frame(width: 520)
    .fixedSize(horizontal: false, vertical: true)
    .task { await settings.task() }
    .onChange(of: settings.configuration) { settings.configurationChanged() }
    .onDisappear { settings.persist() }
  }

  private var voiceSection: some View {
    Section("Voice (GPT-Live)") {
      Text(
        "Press Talk to speak to Freefall. OpenAI's GPT-Live holds the conversation and hands the work to Freefall, which uses the provider above. About $0.05 a minute of conversation, $0.07 with screen video."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      if settings.voiceSharesProviderKey {
        Text("Uses the OpenAI API key above.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        SecureField("OpenAI API key", text: $settings.voiceAPIKey, prompt: Text("Required for voice"))
          .onSubmit { settings.persist() }
      }
      TextField("Voice", text: $settings.voice.voice, prompt: Text(LiveSessionConfiguration.defaultVoice))
        .autocorrectionDisabled()
      Picker("Speech detection", selection: $settings.voice.speechEagerness) {
        Text("Default").tag(LiveSessionConfiguration.SpeechEagerness?.none)
        Text("Patient").tag(LiveSessionConfiguration.SpeechEagerness?.some(.low))
        Text("Balanced").tag(LiveSessionConfiguration.SpeechEagerness?.some(.medium))
        Text("Quick").tag(LiveSessionConfiguration.SpeechEagerness?.some(.high))
      }
      Stepper(
        "End after \(settings.voice.idleMinutes) quiet minute\(settings.voice.idleMinutes == 1 ? "" : "s")",
        value: $settings.voice.idleMinutes, in: VoiceSettings.idleMinutesRange)
      Toggle("Share my screen with GPT-Live", isOn: $settings.voice.sharesScreen)
      Text(
        "Off: GPT-Live hears you and gets short summaries of what Freefall does. On: it also sees a live video of your screen, so it can talk about what's there. Anything visible is sent, including private windows."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      HStack {
        Button("Test voice") { Task { await settings.testVoiceButtonTapped() } }
          .disabled(settings.voiceCheck == .testing)
        if settings.voiceCheck == .testing {
          ProgressView().controlSize(.small)
        }
      }
      status(settings.voiceCheck)
    }
  }

  @ViewBuilder
  private var connectionStatus: some View {
    status(settings.connection)
  }

  @ViewBuilder
  private func status(_ status: SettingsModel.ConnectionStatus) -> some View {
    switch status {
    case .idle, .testing:
      EmptyView()
    case .succeeded(let message):
      Label(message, systemImage: "checkmark.circle.fill")
        .foregroundStyle(.green)
        .font(.callout)
    case .failed(let message):
      Label(message, systemImage: "xmark.octagon.fill")
        .foregroundStyle(.red)
        .font(.callout)
    }
  }
}
