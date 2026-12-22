import Backends
import Client
import Diagnostics
import SwiftUI
import Voice

public struct SettingsView: View {
  @Bindable var model: AppModel
  @Environment(\.openWindow) private var openWindow

  private var settings: SettingsModel { model.settings }

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some View {
    @Bindable var settings = model.settings
    TabView {
      Tab("Model", systemImage: "cpu") {
        form {
          modelSection($settings)
          advancedSection($settings)
          connectionSection
        }
      }
      Tab("Voice", systemImage: "waveform") {
        form { voiceSection }
      }
      Tab("Permissions", systemImage: "lock.shield") {
        form { permissionsSection }
      }
      Tab("Privacy", systemImage: "hand.raised") {
        form { privacySection }
      }
      Tab("Diagnostics", systemImage: "stethoscope") {
        form {
          recordingsSection($settings)
          tracingSection($settings)
          logsSection
        }
      }
    }
    .frame(width: 560)
    .task { await settings.task() }
    .onChange(of: settings.configuration) { settings.configurationChanged() }
    .onChange(of: settings.diagnostics) { old, new in
      settings.diagnosticsChanged(endpointChanged: old.tracingEndpoint != new.tracingEndpoint)
    }
    .onDisappear { settings.persist() }
  }

  private func form<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    Form(content: content)
      .formStyle(.grouped)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func modelSection(_ settings: Bindable<SettingsModel>) -> some View {
    Section("Model provider") {
      Picker("Provider", selection: settings.preset) {
        ForEach(ProviderPreset.allCases) { preset in
          Text(preset.title).tag(preset)
        }
      }
      .onChange(of: self.settings.preset) { self.settings.presetChanged() }
      Text(self.settings.preset.detail)
        .font(.caption)
        .foregroundStyle(.secondary)
      TextField("Base URL", text: settings.baseURL, prompt: Text("https://example.com/v1"))
        .autocorrectionDisabled()
      TextField("Model", text: settings.model, prompt: Text(self.settings.preset.modelHint))
        .autocorrectionDisabled()
      SecureField(
        "API key", text: settings.apiKey,
        prompt: Text(self.settings.needsAPIKey ? "Required" : "Optional")
      )
      .onSubmit { self.settings.persist() }
      Text("Kept in your Keychain. Freefall never writes it to a file or a log.")
        .font(.caption)
        .foregroundStyle(.secondary)
      if let problem = self.settings.keychainProblem {
        Label(problem, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
      }
    }
  }

  private func advancedSection(_ settings: Bindable<SettingsModel>) -> some View {
    Section("Advanced") {
      Picker("Reasoning effort", selection: settings.reasoningEffort) {
        Text("Model default").tag(ReasoningEffort?.none)
        ForEach(ReasoningEffort.offered(selected: self.settings.reasoningEffort)) { effort in
          Text(effort.title).tag(ReasoningEffort?.some(effort))
        }
      }
      Picker("Image detail", selection: settings.imageDetail) {
        Text("Server default").tag(OpenAICompatibleConfiguration.ImageDetail?.none)
        ForEach(OpenAICompatibleConfiguration.ImageDetail.allCases, id: \.self) { detail in
          Text(detail.rawValue.capitalized).tag(OpenAICompatibleConfiguration.ImageDetail?.some(detail))
        }
      }
      Text("Lower reasoning effort and image detail answer faster. Leave reasoning effort on the default unless the model supports it.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private var connectionSection: some View {
    Section("Connection") {
      HStack {
        Button("Test connection") { Task { await settings.testConnectionButtonTapped() } }
          .disabled(settings.connection == .testing)
        if settings.connection == .testing {
          ProgressView().controlSize(.small)
        }
      }
      status(settings.connection)
      if let message = settings.validationMessage {
        Label(message, systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var permissionsSection: some View {
    Group {
      Section {
        ForEach(PermissionKind.allCases) { kind in
          HStack(spacing: 12) {
            Image(systemName: kind.symbol)
              .foregroundStyle(.tint)
              .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
              Text(kind.title)
              Text(kind.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if model.permissions.isGranted(kind) {
              Label("Allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout)
            } else {
              Button("Grant…") { model.grantButtonTapped(kind) }
            }
          }
        }
      } footer: {
        Text("The microphone is only needed to talk to Freefall.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Section("Drag into System Settings") {
        Text("If Freefall isn't in a list, drag it in, then turn its switch on.")
          .font(.callout)
          .foregroundStyle(.secondary)
        AppBundleTile()
        HStack {
          Button("Run Setup Again") { openWindow(id: "setup") }
          Spacer()
          Button("Relaunch Freefall") { model.relaunchButtonTapped() }
            .disabled(!AppRelauncher.canRelaunch)
            .help("Screen Recording takes effect after Freefall restarts")
        }
      }
    }
    // Settings can stay open while permissions change in System Settings.
    .task { await model.watchPermissions() }
  }

  private var privacySection: some View {
    Section("Privacy") {
      if settings.consentedHosts.isEmpty {
        Text("Freefall asks before it first sends screenshots to a server that is not on this Mac.")
      } else {
        Text("Screenshots may be sent to: \(settings.consentedHosts.sorted().joined(separator: ", "))")
        Button("Ask again before sending screenshots") { settings.forgetConsentsButtonTapped() }
      }
      if settings.voice.consent != nil {
        Button("Ask again before starting voice") { settings.forgetVoiceConsentButtonTapped() }
      } else {
        Text("Freefall asks before your first voice conversation.")
      }
    }
    .font(.callout)
  }

  private var voiceSection: some View {
    @Bindable var settings = model.settings
    return Section("Voice (GPT-Live)") {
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

  private func recordingsSection(_ settings: Bindable<SettingsModel>) -> some View {
    Section {
      Toggle("Record sessions", isOn: settings.diagnostics.recordsSessions)
      Toggle("Keep the screenshots the model saw", isOn: settings.diagnostics.keepsScreenshots)
        .disabled(!self.settings.diagnostics.recordsSessions)
      HStack {
        Button("Show Recordings") { openWindow(id: "details") }
        Button("Show in Finder") { model.recordings.showFolderButtonTapped() }
      }
    } header: {
      Text("Session recordings")
    } footer: {
      Text(
        "Each session is saved on this Mac in ~/Library/Logs/Freefall/Sessions: what the model was sent and wrote back, every command and how it went. The newest \(RecordingStore.retention) are kept. Recordings include what you asked and typed, but never API keys."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func tracingSection(_ settings: Bindable<SettingsModel>) -> some View {
    Section {
      Toggle("Send traces", isOn: settings.diagnostics.tracingEnabled)
      TextField(
        "Collector", text: settings.diagnostics.tracingEndpoint,
        prompt: Text(DiagnosticsSettings.defaultTracingEndpoint)
      )
      .autocorrectionDisabled()
      if case .failure(let problem) = self.settings.diagnostics.tracesURL {
        Label(problem.description, systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.orange)
      }
      HStack {
        Button("Send Test Trace") { Task { await self.settings.sendTestTraceButtonTapped() } }
          .disabled(self.settings.traceCheck == .testing)
        if self.settings.traceCheck == .testing {
          ProgressView().controlSize(.small)
        }
      }
      status(self.settings.traceCheck)
    } header: {
      Text("OpenTelemetry")
    } footer: {
      Text(
        "Sends each session's timings, token counts and outcomes to an OTLP/HTTP collector, such as Jaeger running on this Mac. Screenshots, prompts, model replies, typed text and transcripts are never sent. Takes effect from the next session."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private var logsSection: some View {
    Section {
      Text(verbatim: #"log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'"#)
        .font(.caption.monospaced())
        .textSelection(.enabled)
    } header: {
      Text("Live logs")
    } footer: {
      Text("Run this in Terminal to watch Freefall work, or filter Console.app by the same subsystem.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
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
