import Client
import SwiftUI

struct PermissionsView: View {
  let model: AppModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Freefall needs a few permissions", systemImage: "lock.shield")
        .font(.headline)
      ForEach(model.requiredPermissions) { kind in
        row(for: kind)
      }
      Text("macOS may ask you to restart Freefall after granting Screen Recording.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
  }

  private func row(for kind: PermissionKind) -> some View {
    let granted = !model.missingPermissions.contains(kind)
    return HStack(spacing: 10) {
      Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
        .foregroundStyle(granted ? .green : .orange)
      VStack(alignment: .leading, spacing: 2) {
        Text(kind.title).fontWeight(.medium)
        Text(kind.reason).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if !granted {
        Button("Grant…") {
          model.grantButtonTapped(kind)
          openURL(kind.settingsURL)
        }
      }
    }
  }
}
