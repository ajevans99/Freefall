import SwiftUI

struct BackendPickerView: View {
  @Bindable var settings: SettingsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Model", selection: $settings.backend) {
        ForEach(BackendKind.allCases) { kind in
          Text(kind.title).tag(kind)
        }
      }
      .pickerStyle(.menu)
      .frame(maxWidth: 360)
      .onChange(of: settings.backend) { settings.persist() }
      Text(settings.backend.detail)
        .font(.caption)
        .foregroundStyle(.secondary)
      if settings.backend == .openAICompatible {
        HStack {
          Label(settings.providerSummary, systemImage: "server.rack")
            .font(.callout)
          SettingsLink { Text("Provider settings…") }
            .buttonStyle(.link)
        }
        if let message = settings.validationMessage {
          Label(message, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.orange)
        }
      }
    }
  }
}
