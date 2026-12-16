import RingtoneStudioCore
import SwiftUI

struct SourceWelcomeView: View {
  @Bindable var model: EditorViewModel
  let requestSystemAudio: () -> Void
  let requestInputRecording: () -> Void

  var body: some View {
    VStack(spacing: 24) {
      hero

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 18) { sourceChoices }
        VStack(spacing: 12) { sourceChoices }
      }
      .frame(maxWidth: 840)

      workflow

      Label(
        model.isContentAuthorized
          ? "Aufnahmehinweis für diese App-Sitzung bestätigt"
          : "Vor der ersten Aufnahme bestätigst du einmal, dass du den Inhalt verwenden darfst.",
        systemImage: model.isContentAuthorized ? "checkmark.shield.fill" : "checkmark.shield"
      )
      .font(.callout)
      .foregroundStyle(model.isContentAuthorized ? Color.green : .secondary)
      .accessibilityIdentifier("content-authorization-status")

      if model.isLoadingInputDevices {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Audioeingänge werden geladen …")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("source.input-loading")
      } else if let message = model.inputDeviceErrorMessage {
        HStack(spacing: 8) {
          Label(message, systemImage: "exclamationmark.triangle")
          Button("Erneut versuchen") { model.startDeviceObservation() }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("source.input-error")
      }

      PermissionSummaryView(model: model)
    }
    .padding(24)
    .frame(maxWidth: 940, maxHeight: .infinity)
    .frame(maxWidth: .infinity)
  }

  private var hero: some View {
    VStack(spacing: 9) {
      Image(systemName: "waveform.path.ecg")
        .font(.system(size: 42, weight: .medium))
        .symbolRenderingMode(.palette)
        .foregroundStyle(.cyan, .indigo, .pink)
        .accessibilityHidden(true)
      Text("Dein Ton. Genau der richtige Moment.")
        .font(.title2.weight(.semibold))
      Text("Wähle eine lokale Quelle. Ringtone Studio führt dich danach in drei klaren Schritten zum Export.")
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 550)
    }
    .accessibilityIdentifier("welcome.hero")
  }

  private var workflow: some View {
    HStack(spacing: 12) {
      WorkflowStep(number: "1", title: "Quelle wählen")
      Image(systemName: "chevron.right")
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
      WorkflowStep(number: "2", title: "Moment auswählen")
      Image(systemName: "chevron.right")
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
      WorkflowStep(number: "3", title: "Vorschau & Export")
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Drei Schritte: Quelle wählen, Moment auswählen, Vorschau und Export")
  }

  @ViewBuilder
  private var sourceChoices: some View {
    SourceChoiceButton(
      title: "Datei",
      detail: "MP3, M4A, WAV, AIFF oder CAF",
      systemImage: "doc.badge.plus",
      identifier: "source.file"
    ) { model.requestImport() }
    .disabled(!model.canImport)

    SourceChoiceButton(
      title: "Systemaudio",
      detail: "Über die macOS-Auswahl aufnehmen",
      systemImage: "macbook",
      identifier: "source.system-audio"
    ) { requestSystemAudio() }
    .disabled(!model.canStartRecording)

    InputSourceChoice(model: model, requestRecording: requestInputRecording)
  }
}

private struct WorkflowStep: View {
  let number: String
  let title: String

  var body: some View {
    HStack(spacing: 7) {
      Text(number)
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .frame(width: 20, height: 20)
        .background(.tint, in: Circle())
      Text(title)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
  }
}

private struct InputSourceChoice: View {
  @Bindable var model: EditorViewModel
  let requestRecording: () -> Void

  var body: some View {
    ZStack(alignment: .topTrailing) {
      SourceChoiceButton(
        title: "Mikrofon",
        detail: sourceDetail,
        systemImage: "mic",
        identifier: "source.input-device"
      ) {
        requestRecording()
      }
      .disabled(!model.canStartRecording)

      if !model.inputDevices.isEmpty {
        Menu {
          ForEach(model.inputDevices) { device in
            Button(device.name) {
              model.chooseInputDevice(device.id)
            }
          }
        } label: {
          Image(systemName: "chevron.down.circle.fill")
            .font(.title3)
            .symbolRenderingMode(.hierarchical)
        }
        .menuStyle(.borderlessButton)
        .help("Audioeingang auswählen")
        .accessibilityLabel("Audioeingang auswählen")
        .accessibilityIdentifier("source.input-device-menu")
        .padding(12)
      } else {
        Image(systemName: "chevron.down.circle.fill")
          .font(.title3)
          .symbolRenderingMode(.hierarchical)
          .accessibilityHidden(true)
          .padding(12)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var sourceDetail: String {
    if model.isLoadingInputDevices { return "Audioeingänge werden geladen …" }
    if model.inputDeviceErrorMessage != nil { return "Audioeingänge nicht verfügbar" }
    return model.selectedInputDevice?.name ?? "Kein Audioeingang gefunden"
  }
}

private struct SourceChoiceButton: View {
  let title: String
  let detail: String
  let systemImage: String
  let identifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      SourceChoiceLabel(title: title, detail: detail, systemImage: systemImage)
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .accessibilityLabel("\(title), \(detail)")
    .accessibilityHint("Aktiviert die Audioquelle \(title)")
    .accessibilityIdentifier(identifier)
  }
}

struct SourceChoiceLabel: View {
  let title: String
  let detail: String
  let systemImage: String
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Image(systemName: systemImage)
        .font(.system(size: 28, weight: .medium))
        .foregroundStyle(.tint)
      Text(title)
        .font(.headline)
      Text(detail)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }
    .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
    .padding(18)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12)
        .stroke(
          .separator,
          lineWidth:
            UITestEnvironmentFlags.usesIncreasedContrast(systemValue: colorSchemeContrast) ? 2 : 1
        )
    }
    .contentShape(RoundedRectangle(cornerRadius: 12))
  }
}
