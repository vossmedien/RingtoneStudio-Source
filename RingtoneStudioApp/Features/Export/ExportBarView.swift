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
  @State private var showsIPhoneHandoff = false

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
          compact: layout == .inspector,
          showIPhoneHandoff: { showsIPhoneHandoff = true }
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
    .onChange(of: model.lastExport?.url, initial: false) { _, url in
      showsIPhoneHandoff = url?.pathExtension.lowercased() == "m4a"
    }
    .sheet(isPresented: $showsIPhoneHandoff) {
      if let export = model.lastExport,
        export.url.pathExtension.lowercased() == "m4a"
      {
        IPhoneHandoffSheet(url: export.url)
      }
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
      chooseDestination(.garageBand)
    } label: {
      Label("Für iPhone vorbereiten", systemImage: "iphone")
        .frame(maxWidth: layout == .inspector ? .infinity : nil)
    }
    .buttonStyle(.borderedProminent)
    .tint(RingtoneStudioPalette.coral)
    .disabled(!model.canExport)
    .help(
      "Erstellt die fertige Audiodatei für AirDrop und zeigt danach die GarageBand-Schritte."
    )
    .accessibilityIdentifier("export.iphone")
  }

  private var secondaryExportMenu: some View {
    Menu("Datei exportieren", systemImage: "square.and.arrow.down") {
      Button("Klingeltondatei (.m4r)") { chooseDestination(.ringtone) }
      Button("iPhone über GarageBand (.m4a)") { chooseDestination(.garageBand) }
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
  let showIPhoneHandoff: () -> Void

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
        Text(isIPhoneHandoff ? "Für dein iPhone vorbereitet" : "Klingeltondatei gespeichert")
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
        Button(action: showIPhoneHandoff) {
          Label("Nächste Schritte", systemImage: "arrow.right.circle.fill")
        }
        .buttonStyle(.borderedProminent)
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

private struct IPhoneHandoffSheet: View {
  @Environment(\.dismiss) private var dismiss
  let url: URL

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top, spacing: 14) {
        Image(systemName: "iphone")
          .font(.system(size: 28, weight: .semibold))
          .foregroundStyle(.tint)
          .frame(width: 48, height: 48)
          .background(Color.accentColor.opacity(0.12), in: Circle())
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Fast fertig – jetzt aufs iPhone")
            .font(.title2)
            .fontWeight(.semibold)
          Text(url.lastPathComponent)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer()
        Button("Schließen", systemImage: "xmark") { dismiss() }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Anleitung schließen")
          .keyboardShortcut(.cancelAction)
      }

      IPhoneHandoffGuide(url: url)

      Label(
        "AirDrop überträgt den fertigen Ton. Als Klingelton installiert wird er erst in GarageBand.",
        systemImage: "info.circle"
      )
      .font(.callout)
      .foregroundStyle(.secondary)

      HStack {
        Spacer()
        Button("Später") { dismiss() }
        ShareLink(item: url) {
          Label("Jetzt per AirDrop senden", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("export.share")
      }
    }
    .padding(22)
    .frame(width: 700)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("export.iphone-sheet")
  }
}

private struct IPhoneHandoffGuide: View {
  let url: URL

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Label("So wird daraus ein Klingelton", systemImage: "iphone")
          .font(.headline)
        Spacer()
        Text("Noch 3 Schritte")
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundStyle(.tint)
      }

      Text(
        "Die .m4a ist die Übergabedatei: Sie enthält deinen fertigen Schnitt. GarageBand registriert ihn anschließend als Klingelton auf dem iPhone."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 8) {
        IPhoneHandoffStep(
          number: 1,
          title: "Per AirDrop senden",
          detail: "Dein iPhone auswählen",
          isAction: true
        )
        .accessibilityIdentifier("export.iphone.step.airdrop")

        Image(systemName: "chevron.right")
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)

        IPhoneHandoffStep(
          number: 2,
          title: "In GarageBand öffnen",
          detail: "Auf dem iPhone",
          isAction: false
        )
        .accessibilityIdentifier("export.iphone.step.garageband")

        Image(systemName: "chevron.right")
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)

        IPhoneHandoffStep(
          number: 3,
          title: "Als Klingelton exportieren",
          detail: "Teilen → Klingelton",
          isAction: false
        )
        .accessibilityIdentifier("export.iphone.step.ringtone")
      }
    }
    .padding(12)
    .background(
      Color.accentColor.opacity(0.07),
      in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.accentColor.opacity(0.22))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("export.iphone-guide")
  }
}

private struct IPhoneHandoffStep: View {
  let number: Int
  let title: String
  let detail: String
  let isAction: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Text("\(number)")
        .font(.caption)
        .fontWeight(.bold)
        .foregroundStyle(isAction ? Color.white : Color.accentColor)
        .frame(width: 22, height: 22)
        .background(isAction ? Color.accentColor : Color.accentColor.opacity(0.14), in: Circle())
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .fontWeight(.semibold)
          .foregroundStyle(.primary)
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(9)
    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
    .background(
      isAction ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045),
      in: RoundedRectangle(cornerRadius: 9, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .stroke(isAction ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.08))
    }
    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Schritt \(number): \(title). \(detail)")
  }
}
