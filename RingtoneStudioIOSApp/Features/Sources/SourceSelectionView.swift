import SwiftUI

struct SourceSelectionView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    ScrollView {
      VStack(spacing: 28) {
        sourceHeader
        sourceChoices
        authorization
        privacyNote
      }
      .frame(maxWidth: 620)
      .padding(.horizontal, 20)
      .padding(.top, 34)
      .padding(.bottom, 28)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .navigationTitle("Ringtone Studio")
    .navigationBarTitleDisplayMode(.inline)
    .overlay {
      if model.isImporting {
        ZStack {
          Color.black.opacity(0.38).ignoresSafeArea()
          VStack(spacing: 12) {
            ProgressView()
              .controlSize(.large)
            Text("Audiodatei wird vorbereitet …")
              .font(.headline)
          }
          .padding(24)
          .ringtoneSurface()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Audiodatei wird vorbereitet")
      }
    }
  }

  private var sourceHeader: some View {
    VStack(spacing: 12) {
      Image(systemName: "waveform")
        .font(.system(size: 44, weight: .semibold))
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(Color.ringtoneCoral)
        .accessibilityHidden(true)
      Text("Audioquelle wählen")
        .font(.largeTitle.bold())
        .multilineTextAlignment(.center)
      Text("Öffne eine Datei oder nimm Geräte- und Mikrofon-Audio direkt auf.")
        .font(.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(.bottom, 2)
  }

  private var sourceChoices: some View {
    VStack(spacing: 16) {
      SourceCard(
        title: "Datei öffnen",
        detail: "MP3, M4A, WAV, AIFF oder CAF",
        systemImage: "doc.badge.plus",
        accessibilityIdentifier: "ios.source.file",
        action: model.requestFileImport
      )
      .disabled(model.isBusy)

      SourceCard(
        title: "Audio aufnehmen",
        detail: "Geräteaudio · Mikrofon · oder beides",
        systemImage: "waveform.badge.plus",
        accessibilityIdentifier: "ios.source.device-audio",
        action: model.presentDeviceCapture
      )
      .disabled(model.isBusy)
    }
  }

  private var authorization: some View {
    Button {
      model.isContentAuthorized.toggle()
    } label: {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: model.isContentAuthorized ? "checkmark.square.fill" : "square")
          .font(.title2)
          .foregroundStyle(model.isContentAuthorized ? Color.ringtoneCoral : .secondary)
        VStack(alignment: .leading, spacing: 3) {
          Text("Ich darf diesen Inhalt verwenden")
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
          Text("Nutze nur Inhalte, für die du die nötigen Rechte hast.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Ich darf diesen Inhalt verwenden")
    .accessibilityValue(model.isContentAuthorized ? "Bestätigt" : "Nicht bestätigt")
    .accessibilityAddTraits(model.isContentAuthorized ? .isSelected : [])
    .accessibilityIdentifier("ios.source.authorization")
  }

  private var privacyNote: some View {
    VStack(spacing: 8) {
      Label("Geschützte Inhalte können stumm bleiben.", systemImage: "checkmark.shield")
      Text("Aufnahmen und Exporte bleiben lokal auf deinem Gerät.")
      if let message = model.deviceCaptureAvailabilityMessage {
        Label(message, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .multilineTextAlignment(.center)
  }
}

private struct SourceCard: View {
  let title: String
  let detail: String
  let systemImage: String
  let accessibilityIdentifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 18) {
        Image(systemName: systemImage)
          .font(.system(size: 34, weight: .semibold))
          .frame(width: 48, height: 48)
          .foregroundStyle(Color.ringtoneCoral)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 5) {
          Text(title)
            .font(.title3.bold())
            .foregroundStyle(.primary)
          Text(detail)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
        }
        Spacer(minLength: 8)
        Image(systemName: "chevron.right")
          .font(.headline)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      .padding(20)
      .frame(maxWidth: .infinity, minHeight: 122, alignment: .leading)
      .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
      .ringtoneSurface()
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(title), \(detail)")
    .accessibilityHint("Öffnet die Audioquelle")
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}
