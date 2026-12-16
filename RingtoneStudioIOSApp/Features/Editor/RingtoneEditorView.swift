import RingtoneStudioAudio
import RingtoneStudioCore
import SwiftUI

struct RingtoneEditorView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        documentHeader
        WaveformSelectionView(model: model)
          .frame(height: 330)
          .accessibilityIdentifier("ios.editor.waveform")
        CaptureMixControlsView(model: model)
        TimelineSummaryView(model: model)
        TransportControlsView(model: model)
        FadeControlsView(model: model)
        ExportControlsView(model: model)
      }
      .frame(maxWidth: 760)
      .padding(.horizontal, 14)
      .padding(.top, 10)
      .padding(.bottom, 28)
      .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .navigationBarBackButtonHidden(true)
    .navigationTitle("Editor")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Button("Zum Start", systemImage: "chevron.left") {
          model.requestCloseProject()
        }
        .accessibilityIdentifier("ios.editor.back")
      }
    }
  }

  private var documentHeader: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "waveform")
        .foregroundStyle(Color.ringtoneCoral)
        .font(.title3.weight(.semibold))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(model.document?.displayName ?? "Audio")
          .font(.headline)
          .lineLimit(1)
        Text("Nicht-destruktive Bearbeitung · Original bleibt unverändert")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(IOSTimeText.format(model.document?.duration ?? 0, fractions: false))
        .font(.system(.body, design: .monospaced).weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityLabel(
          "Gesamtdauer \(IOSTimeText.accessible(model.document?.duration ?? 0))"
        )
    }
    .padding(.horizontal, 4)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("ios.editor.document-header")
  }
}

private struct CaptureMixControlsView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    if let session = model.captureMixSession {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Label("Aufnahmespuren", systemImage: "slider.horizontal.3")
            .font(.headline)
          Spacer()
          if model.isRemixingCapture {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel("Spuren werden neu gemischt")
          }
        }

        ForEach(session.sources) { source in
          CaptureMixSourceRow(
            model: model,
            source: source,
            isSolo: session.soloSource == source.source,
            allowsSolo: session.sources.filter(\.isAvailable).count > 1
          )
        }

        Text("Pegel, Stumm und Solo werden lokal aus den getrennten Originalspuren neu gemischt.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .ringtoneSurface()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ios.mix.controls")
    }
  }
}

private struct CaptureMixSourceRow: View {
  @Bindable var model: RingtoneEditorModel
  let source: DeviceAudioCaptureMixSource
  let isSolo: Bool
  let allowsSolo: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Label(title, systemImage: systemImage)
          .font(.subheadline.weight(.semibold))
        Spacer()
        Text(
          source.isAvailable
            ? source.gain.formatted(.percent.precision(.fractionLength(0))) : "Kein Signal"
        )
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
      }

      Slider(
        value: Binding(
          get: { Double(source.gain) },
          set: { model.setEditorCaptureGain(Float($0), for: source.source) }
        ),
        in: 0...1,
        step: 0.05
      )
      .tint(Color.ringtoneCoral)
      .disabled(!source.isAvailable || model.isRemixingCapture)
      .accessibilityLabel("\(title)-Pegel")
      .accessibilityIdentifier("ios.mix.\(source.source.rawValue).gain")

      HStack(spacing: 10) {
        Button {
          model.toggleEditorCaptureMute(source.source)
        } label: {
          Label(
            source.isMuted ? "Stumm aus" : "Stumm",
            systemImage: source.isMuted ? "speaker.wave.2" : "speaker.slash"
          )
          .frame(minHeight: 30)
        }
        .buttonStyle(.bordered)
        .tint(source.isMuted ? Color.ringtoneCoral : nil)
        .disabled(!source.isAvailable || model.isRemixingCapture)
        .accessibilityValue(source.isMuted ? "Ein" : "Aus")
        .accessibilityIdentifier("ios.mix.\(source.source.rawValue).mute")

        Button {
          model.toggleEditorCaptureSolo(source.source)
        } label: {
          Label("Solo", systemImage: isSolo ? "headphones.circle.fill" : "headphones.circle")
            .frame(minHeight: 30)
        }
        .buttonStyle(.bordered)
        .tint(isSolo ? Color.ringtoneCoral : nil)
        .disabled(!source.isAvailable || !allowsSolo || model.isRemixingCapture)
        .accessibilityValue(isSolo ? "Ein" : "Aus")
        .accessibilityIdentifier("ios.mix.\(source.source.rawValue).solo")
      }
    }
    .opacity(source.isAvailable ? 1 : 0.58)
  }

  private var title: String {
    source.source == .deviceAudio ? "Geräteaudio" : "Mikrofon"
  }

  private var systemImage: String {
    source.source == .deviceAudio ? "iphone" : "mic"
  }
}

private struct TimelineSummaryView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    if let selection = model.selection {
      HStack(spacing: 0) {
        TimeValue(label: "START", value: selection.start)
        Divider().frame(height: 54)
        TimeValue(label: "ENDE", value: selection.end)
        Divider().frame(height: 54)
        TimeValue(label: "DAUER", value: selection.duration)
      }
      .padding(.vertical, 15)
      .frame(maxWidth: .infinity)
      .ringtoneSurface()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ios.editor.timeline-summary")
    }
  }
}

private struct TimeValue: View {
  let label: String
  let value: TimeInterval

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
      Text(IOSTimeText.format(value))
        .font(.system(.body, design: .monospaced).weight(.semibold))
        .minimumScaleFactor(0.72)
        .lineLimit(1)
    }
    .padding(.horizontal, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label), \(IOSTimeText.accessible(value))")
  }
}

private struct TransportControlsView: View {
  @Bindable var model: RingtoneEditorModel
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    HStack(spacing: 8) {
      Button("Zum Auswahlstart", systemImage: "backward.end.fill") {
        model.jumpToSelectionStart()
      }
      .labelStyle(.iconOnly)
      .frame(minWidth: 44, minHeight: 44)
      .disabled(model.selection == nil)
      .accessibilityIdentifier("ios.transport.start")

      Button(
        model.isPlaying ? "Pause" : "Wiedergabe",
        systemImage: model.isPlaying ? "pause.fill" : "play.fill"
      ) {
        model.togglePlayback()
      }
      .labelStyle(.iconOnly)
      .font(.title3.weight(.bold))
      .frame(width: 52, height: 52)
      .background(Color.ringtoneCoral, in: Circle())
      .foregroundStyle(.white)
      .disabled(!model.canPreview)
      .accessibilityIdentifier("ios.transport.play")

      Button(model.loopEnabled ? "Loop ausschalten" : "Loop einschalten", systemImage: "repeat") {
        model.toggleLoop()
      }
      .labelStyle(.iconOnly)
      .frame(minWidth: 44, minHeight: 44)
      .foregroundStyle(model.loopEnabled ? Color.ringtoneCoral : .primary)
      .disabled(model.selection == nil)
      .accessibilityValue(model.loopEnabled ? "Ein" : "Aus")
      .accessibilityIdentifier("ios.transport.loop")

      Spacer(minLength: 4)

      Text(IOSTimeText.format(model.playhead))
        .font(.system(.body, design: .monospaced).weight(.medium))
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .accessibilityLabel("Abspielposition \(IOSTimeText.accessible(model.playhead))")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .modifier(TransportGlassSurface(reduceTransparency: reduceTransparency))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ios.transport")
  }
}

private struct TransportGlassSurface: ViewModifier {
  let reduceTransparency: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if !reduceTransparency {
      content.glassEffect(.regular.interactive(), in: Capsule())
    } else {
      content
        .background(Color(red: 0.13, green: 0.13, blue: 0.14), in: Capsule())
        .overlay { Capsule().stroke(Color.primary.opacity(0.2)) }
    }
  }
}

private struct FadeControlsView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    HStack(spacing: 12) {
      FadeToggle(
        title: "Fade-in",
        enabled: model.fadeInEnabled,
        action: { model.setFadeInEnabled(!model.fadeInEnabled) }
      )
      FadeToggle(
        title: "Fade-out",
        enabled: model.fadeOutEnabled,
        action: { model.setFadeOutEnabled(!model.fadeOutEnabled) }
      )
    }
    .frame(maxWidth: .infinity)
  }
}

private struct FadeToggle: View {
  let title: String
  let enabled: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: enabled ? "checkmark.square.fill" : "square")
          .foregroundStyle(enabled ? Color.ringtoneCoral : .secondary)
        Text(title)
          .foregroundStyle(.primary)
        Spacer(minLength: 4)
        Text(enabled ? "0,50 s" : "Aus")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 13)
      .frame(maxWidth: .infinity, minHeight: 50)
      .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15))
    }
    .buttonStyle(.plain)
    .accessibilityValue(enabled ? "Ein, 0,5 Sekunden" : "Aus")
  }
}

private struct ExportControlsView: View {
  @Bindable var model: RingtoneEditorModel

  var body: some View {
    VStack(spacing: 12) {
      if model.isExporting {
        VStack(spacing: 10) {
          ProgressView("AAC wird erstellt und geprüft …")
          Button("Abbrechen", role: .cancel) { model.cancelExport() }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .ringtoneSurface()
        .accessibilityIdentifier("ios.export.progress")
      } else {
        HStack(spacing: 10) {
          Button {
            model.export(.ringtone)
          } label: {
            Label("Klingelton erstellen", systemImage: "bell.badge")
              .font(.headline)
              .frame(maxWidth: .infinity, minHeight: 34)
          }
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.roundedRectangle(radius: 16))
          .tint(.ringtoneCoral)
          .disabled(!model.canExport)
          .accessibilityIdentifier("ios.export.ringtone")

          Menu {
            Button("M4A für Files oder GarageBand") { model.export(.garageBand) }
            Button("M4R-Klingeltondatei") { model.export(.ringtone) }
          } label: {
            Image(systemName: "ellipsis")
              .frame(width: 44, height: 44)
          }
          .buttonStyle(.bordered)
          .buttonBorderShape(.circle)
          .disabled(!model.canExport)
          .accessibilityLabel("Weitere Exportformate")
          .accessibilityIdentifier("ios.export.more")
        }
      }

      if let export = model.lastExport {
        exportResult(export)
      } else {
        Label(
          "AAC-LC · 44,1 kHz · Stereo · maximal 30 Sekunden",
          systemImage: "checkmark.shield"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }

  private func exportResult(_ exported: ExportedRingtone) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "checkmark.circle.fill")
          .font(.title2)
          .foregroundStyle(.green)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Klingelton ist bereit")
            .font(.headline)
          Text(
            "\(exported.verification.url.lastPathComponent) · \(IOSTimeText.format(exported.verification.duration))"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        }
      }

      Text(
        "Öffne das Teilen-Menü. Falls iOS „Als Klingelton verwenden“ anbietet, kannst du ihn direkt registrieren; sonst sichere die Datei in Files oder öffne sie in GarageBand."
      )
      .font(.footnote)
      .foregroundStyle(.secondary)

      ShareLink(item: exported.verification.url) {
        Label("Teilen und verwenden", systemImage: "square.and.arrow.up")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .tint(.ringtoneCoral)
      .accessibilityIdentifier("ios.export.share")
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .ringtoneSurface()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ios.export.result")
  }
}
