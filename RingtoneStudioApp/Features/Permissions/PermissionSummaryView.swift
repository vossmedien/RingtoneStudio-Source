import RingtoneStudioCore
import SwiftUI

struct PermissionSummaryView: View {
  @Bindable var model: EditorViewModel

  var body: some View {
    VStack(spacing: 8) {
      if model.permissionStates[.microphone] == .denied {
        PermissionRow(
          text: "Der Zugriff auf Audioeingänge ist nicht erlaubt.",
          action: { model.openPermissionSettings(.microphone) }
        )
      }
      Label(
        "Systemaudio wird nur nach deiner Auswahl im macOS-Freigabedialog aufgenommen.",
        systemImage: "checkmark.shield"
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}

private struct PermissionRow: View {
  let text: String
  let action: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "exclamationmark.shield")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(text)
      Button("Systemeinstellungen öffnen", action: action)
    }
    .font(.callout)
  }
}
