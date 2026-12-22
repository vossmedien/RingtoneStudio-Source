import RingtoneStudioCore
import SwiftUI

enum ExportBarLayout {
  case adaptive
  case inspector
}

struct ExportBarView: View {
  @Bindable var model: EditorViewModel
  var layout: ExportBarLayout = .adaptive
  var showsIdleDetails = true

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if layout == .inspector {
        VStack(alignment: .leading, spacing: 12) {
          Label(String(localized: "3. Vorschau & Export"), systemImage: "arrow.up.forward.app")
            .font(.headline)
          FadeControls(model: model)
          exportProgress
          exportActions
        }
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) {
            FadeControls(model: model)
            Spacer(minLength: 16)
            exportProgress
            exportActions
          }
          VStack(spacing: 9) {
            HStack {
              FadeControls(model: model)
              Spacer()
              exportProgress
            }
            exportActions.frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }

      if let export = model.lastExport {
        ExportResultView(
          model: model,
          export: export,
          compact: layout == .inspector
        )
      } else if model.lastExportIsStale {
        Label("Die Auswahl wurde geändert – für einen aktuellen Export erneut vorbereiten.", systemImage: "arrow.clockwise")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("export.stale")
      } else if showsIdleDetails {
        Label("AAC-LC · 44,1 kHz · Stereo · maximal 30 Sekunden", systemImage: "checkmark.shield")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("export.readiness")
      }
    }
    .sheet(isPresented: $model.showsIPhoneGuide) {
      IPhoneGuideSheet(
        fileName: model.lastExport?.url.lastPathComponent,
        sendAgain: {
          model.showsIPhoneGuide = false
          model.sendToIPhone()
        },
        done: { model.confirmIPhoneTransfer() }
      )
    }
  }

  @ViewBuilder
  private var exportProgress: some View {
    if model.isExporting {
      HStack(spacing: 7) {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("AAC wird erstellt und vollständig geprüft")
          .accessibilityIdentifier("export.progress")
        Button("Abbrechen") { model.cancelExport() }
          .controlSize(.small)
          .accessibilityIdentifier("export.cancel")
      }
    }
  }

  @ViewBuilder
  private var exportActions: some View {
    if layout == .inspector {
      VStack(spacing: 9) {
        primaryExportButton
          .frame(maxWidth: .infinity)
        secondaryExportMenu
          .frame(maxWidth: .infinity)
      }
      .controlSize(.large)
    } else {
      HStack(spacing: 10) {
        primaryExportButton
        secondaryExportMenu
      }
    }
  }

  private var primaryExportButton: some View {
    Button {
      model.sendToIPhone()
    } label: {
      Label("Aufs iPhone", systemImage: "iphone")
        .frame(maxWidth: layout == .inspector ? .infinity : nil)
    }
    .buttonStyle(.borderedProminent)
    .tint(RingtoneStudioPalette.coral)
    .disabled(!model.canExport || model.isSendingToIPhone)
    .help("Schneidet den Klingelton und öffnet AirDrop. Danach siehst du, was am iPhone zu tun ist. (⇧⌘I)")
    .accessibilityIdentifier("export.iphone")
  }

  private var secondaryExportMenu: some View {
    Menu("Datei exportieren", systemImage: "square.and.arrow.down") {
      Button("Klingeltondatei (.m4r)") { chooseDestination(.ringtone) }
      Button("Audiodatei fürs iPhone (.m4a)") { chooseDestination(.garageBand) }
    }
    .menuStyle(.button)
    .buttonStyle(.bordered)
    .disabled(!model.canExport)
    .accessibilityIdentifier("export.save")
  }

  private func chooseDestination(_ type: ExportFileType) {
    Task {
      guard
        let url = await SavePanelBridge.chooseDestination(
          fileType: type,
          suggestedName: model.suggestedExportName
        )
      else { return }
      model.export(to: url, as: type)
    }
  }
}

private struct FadeControls: View {
  @Bindable var model: EditorViewModel

  var body: some View {
    HStack(spacing: 10) {
      Text("Schnittschutz")
        .foregroundStyle(.secondary)
      Toggle(
        "Fade-in",
        isOn: Binding(
          get: { model.exportConfiguration.fadeInDuration > 0 },
          set: { enabled in model.setFadeInEnabled(enabled) }
        ))
      Toggle(
        "Fade-out",
        isOn: Binding(
          get: { model.exportConfiguration.fadeOutDuration > 0 },
          set: { enabled in model.setFadeOutEnabled(enabled) }
        ))
    }
    .toggleStyle(.checkbox)
    .font(.callout)
  }
}

private struct ExportResultView: View {
  @Bindable var model: EditorViewModel
  let export: ExportVerification
  let compact: Bool

  private var isIPhoneHandoff: Bool {
    export.url.pathExtension.lowercased() == "m4a"
  }

  var body: some View {
    if compact {
      VStack(alignment: .leading, spacing: 10) {
        resultSummary
        resultActions
      }
      .font(.callout)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("export.result")
    } else {
      HStack(spacing: 12) {
        resultSummary
        Spacer()
        resultActions
      }
      .font(.callout)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("export.result")
    }
  }

  private var resultSummary: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "checkmark.circle.fill")
        .font(.title2)
        .foregroundStyle(.green)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(isIPhoneHandoff ? "Bereit fürs iPhone" : "Klingeltondatei gespeichert")
          .font(.headline)
        Text(
          "\(export.url.lastPathComponent) · \(export.formatDescription) · \(export.bitRate / 1_000) kbit/s · \(TimeText.format(export.duration, fractions: true))"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(compact ? 2 : 1)
      }
    }
  }

  private var resultActions: some View {
    HStack(spacing: 8) {
      Button("Im Finder zeigen") { model.revealLastExport() }
        .accessibilityIdentifier("export.reveal")
      if isIPhoneHandoff {
        Button {
          model.showsIPhoneGuide = true
        } label: {
          Label("Anleitung", systemImage: "questionmark.circle")
        }
        .accessibilityIdentifier("export.iphone.show-guide")
      } else {
        ShareLink(item: export.url) {
          Label("Datei teilen", systemImage: "square.and.arrow.up")
        }
        .accessibilityIdentifier("export.share")
      }
    }
  }
}

/// Was nach AirDrop auf dem iPhone zu tun ist. Seit iOS 26 geht das ohne GarageBand.
private struct IPhoneGuideSheet: View {
  @Environment(\.dismiss) private var dismiss
  let fileName: String?
  let sendAgain: () -> Void
  let done: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Jetzt noch kurz am iPhone")
          .font(.title2)
          .fontWeight(.semibold)
          .accessibilityAddTraits(.isHeader)
        if let fileName {
          Text(fileName)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      HStack(alignment: .top, spacing: 10) {
        IPhoneGuideStep(
          number: 1,
          symbol: "folder",
          title: "In „Dateien“ öffnen",
          detail: "Der Ton liegt dort meist unter „Downloads“."
        )
        .accessibilityIdentifier("export.iphone.step.files")
        IPhoneGuideStep(
          number: 2,
          symbol: "square.and.arrow.up",
          title: "„Teilen“ antippen",
          detail: "Das Quadrat mit dem Pfeil nach oben."
        )
        .accessibilityIdentifier("export.iphone.step.share")
        IPhoneGuideStep(
          number: 3,
          symbol: "bell.badge",
          title: "„Als Klingelton verwenden“",
          detail: "Steht es nicht in der Liste, tippe auf „Mehr“."
        )
        .accessibilityIdentifier("export.iphone.step.ringtone")
      }
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("export.iphone-guide")

      Text("Danach wählst du, ob er für alle Anrufe oder nur für einen Kontakt klingelt.")
        .font(.callout)
        .foregroundStyle(.secondary)

      DisclosureGroup("iPhone mit iOS 18 oder älter?") {
        Text(
          "Öffne den Ton auf dem iPhone in GarageBand. Halte das Projekt gedrückt, tippe auf „Teilen“ und dann auf „Klingelton“."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
      }
      .font(.callout)
      .accessibilityIdentifier("export.iphone.older")

      HStack {
        Button(action: sendAgain) {
          Label("Noch mal senden", systemImage: "arrow.clockwise")
        }
        .accessibilityIdentifier("export.iphone.resend")
        Spacer()
        Button("Fertig", action: done)
          .buttonStyle(.borderedProminent)
          .tint(RingtoneStudioPalette.coral)
          .keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("export.iphone.done")
      }
    }
    .padding(24)
    .frame(width: 640)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("export.iphone-sheet")
  }
}

private struct IPhoneGuideStep: View {
  let number: Int
  let symbol: String
  let title: String
  let detail: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Image(systemName: symbol)
        .font(.system(size: 26, weight: .medium))
        .foregroundStyle(RingtoneStudioPalette.coral)
        .frame(height: 34)
        .accessibilityHidden(true)
      Text("\(number). \(title)")
        .font(.headline)
        .fixedSize(horizontal: false, vertical: true)
      Text(detail)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      Color.primary.opacity(0.05),
      in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Schritt \(number): \(title). \(detail)")
  }
}
