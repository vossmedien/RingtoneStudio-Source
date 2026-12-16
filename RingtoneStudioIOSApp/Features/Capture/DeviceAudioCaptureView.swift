import ReplayKit
import RingtoneStudioAudio
import SwiftUI
import UIKit

struct DeviceAudioCaptureView: View {
  @Bindable var model: RingtoneEditorModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          header
          captureMode
          captureControl
          if model.showsQAReferenceTone {
            qaReferenceTone
          }
          status
          instructions
          limitation
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 30)
        .frame(maxWidth: .infinity)
      }
      .background(Color.ringtoneCanvas.ignoresSafeArea())
      .navigationTitle("Audio aufnehmen")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Schließen") { dismiss() }
        }
      }
    }
    .task {
      await model.prepareQAReferenceTone()
      while !Task.isCancelled {
        await model.refreshDeviceCapture()
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
    .onDisappear {
      model.releaseQAReferenceTone()
    }
  }

  private var header: some View {
    VStack(spacing: 12) {
      Image(systemName: headerIcon)
        .font(.system(size: 44, weight: .semibold))
        .foregroundStyle(Color.ringtoneCoral)
        .accessibilityHidden(true)
      Text(headerTitle)
        .font(.title.bold())
        .multilineTextAlignment(.center)
      Text(headerDetail)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
  }

  private var captureMode: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Aufnahmemodus")
          .font(.headline)
        Spacer()
        if model.isUpdatingCaptureConfiguration {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel("Aufnahmemodus wird vorbereitet")
        }
      }

      Picker(
        "Aufnahmemodus",
        selection: Binding(
          get: { model.captureRequest.mode },
          set: { newMode in model.selectCaptureMode(newMode) }
        )
      ) {
        Text("Gerät").tag(DeviceAudioCaptureMode.deviceAudio)
        Text("Mikrofon").tag(DeviceAudioCaptureMode.microphone)
        Text("Beides").tag(DeviceAudioCaptureMode.combined)
      }
      .pickerStyle(.segmented)
      .disabled(model.captureIsActive || model.isUpdatingCaptureConfiguration)
      .accessibilityIdentifier("ios.capture.mode")

      Text(modeExplanation)
        .font(.footnote)
        .foregroundStyle(.secondary)

      if model.captureRequest.mode == .combined {
        VStack(spacing: 12) {
          CaptureGainSlider(
            title: "Geräteaudio",
            systemImage: "iphone",
            value: model.captureRequest.deviceAudioGain,
            accessibilityIdentifier: "ios.capture.gain.device"
          ) { model.setCaptureGain($0, for: .deviceAudio) }
          CaptureGainSlider(
            title: "Mikrofon",
            systemImage: "mic",
            value: model.captureRequest.microphoneGain,
            accessibilityIdentifier: "ios.capture.gain.microphone"
          ) { model.setCaptureGain($0, for: .microphone) }
        }
        .disabled(model.captureIsActive || model.isUpdatingCaptureConfiguration)

        Text(
          "Die beiden Pegel sind zusammen auf 100 % begrenzt, damit der lokale Mix nicht übersteuert."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .ringtoneSurface()
  }

  private var captureControl: some View {
    VStack(spacing: 12) {
      ZStack {
        BroadcastPickerButton(
          preferredExtension: model.broadcastExtensionIdentifier,
          showsMicrophoneButton: model.captureRequest.mode.includesMicrophone
        )
        .frame(width: 68, height: 68)

        CaptureRecordButtonArtwork()
          .allowsHitTesting(false)
      }
      .frame(width: 68, height: 68)
      .accessibilityIdentifier("ios.capture.system-picker")
      .allowsHitTesting(!model.isUpdatingCaptureConfiguration)

      Text(model.captureIsActive ? "Systemaufnahme stoppen" : "Systemaufnahme starten")
        .font(.headline)
      Text(
        model.captureIsActive
          ? "Tippe erneut auf die Aufnahmetaste und wähle „Broadcast stoppen“."
          : startInstruction
      )
      .font(.footnote)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
    }
    .padding(22)
    .frame(maxWidth: .infinity)
    .ringtoneSurface()
  }

  private var qaReferenceTone: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Hardware-QA: ungeschützter Referenzton", systemImage: "waveform")
        .font(.headline)
      Text(
        "Dieser lokal gebündelte Sinuston prüft den ReplayKit-Geräteaudio-Pfad ohne Streamingdienst, DRM oder Netzwerk."
      )
      .font(.footnote)
      .foregroundStyle(.secondary)

      Button {
        model.toggleQAReferenceTone()
      } label: {
        Label(
          model.isQAReferenceTonePlaying ? "Referenzton stoppen" : "Referenzton starten",
          systemImage: model.isQAReferenceTonePlaying ? "stop.fill" : "play.fill"
        )
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .tint(Color.ringtoneCoral)
      .disabled(!model.isQAReferenceTonePrepared && !model.isQAReferenceTonePlaying)
      .accessibilityIdentifier("ios.capture.qa-reference-tone")

      Text(model.qaReferenceToneStatus)
        .font(.caption.monospaced())
        .foregroundStyle(model.isQAReferenceTonePlaying ? Color.ringtoneCoral : .secondary)
        .accessibilityIdentifier("ios.capture.qa-reference-tone-status")
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .ringtoneSurface()
  }

  @ViewBuilder
  private var status: some View {
    if let manifest = model.captureManifest {
      HStack(spacing: 12) {
        statusIcon(for: manifest.phase)
        VStack(alignment: .leading, spacing: 3) {
          Text(statusTitle(for: manifest.phase))
            .font(.headline)
          Text(manifest.message ?? "Der Systemstatus wird aktualisiert …")
            .font(.caption)
            .foregroundStyle(.secondary)
          if manifest.elapsed > 0 {
            Text(IOSTimeText.format(manifest.elapsed, fractions: true))
              .font(.system(.body, design: .monospaced).weight(.semibold))
              .foregroundStyle(Color.ringtoneCoral)
              .accessibilityLabel(IOSTimeText.accessible(manifest.elapsed))
          }
        }
        Spacer(minLength: 0)
      }
      .padding(16)
      .frame(maxWidth: .infinity)
      .background(Color.ringtoneCoral.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("ios.capture.status")
    }
  }

  private var instructions: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("So funktioniert es")
        .font(.headline)
      CaptureInstruction(
        number: 1,
        title: "Aufnahme starten",
        detail: model.captureRequest.mode.includesMicrophone
          ? "Bestätige den systemeigenen Countdown und schalte dort das Mikrofon sichtbar ein."
          : "Bestätige den systemeigenen Countdown. Das Mikrofon bleibt aus."
      )
      CaptureInstruction(
        number: 2,
        title: "Audio abspielen",
        detail: playbackInstruction
      )
      CaptureInstruction(
        number: 3,
        title: "Stoppen und zurückkehren",
        detail: "Beende den Broadcast. Ringtone Studio übernimmt das Audio automatisch."
      )
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .ringtoneSurface()
  }

  private var limitation: some View {
    Label(
      "ReplayKit kann geschützte Musik, Anrufe und bestimmte Systeminhalte aus Datenschutzgründen stumm lassen.",
      systemImage: "lock.shield"
    )
    .font(.footnote)
    .foregroundStyle(.secondary)
    .multilineTextAlignment(.leading)
  }

  private var headerIcon: String {
    switch model.captureRequest.mode {
    case .deviceAudio: "iphone.radiowaves.left.and.right"
    case .microphone: "mic.fill"
    case .combined: "waveform.badge.mic"
    }
  }

  private var headerTitle: String {
    switch model.captureRequest.mode {
    case .deviceAudio: "Was dein iPhone abspielt"
    case .microphone: "Was dein Mikrofon hört"
    case .combined: "Innen und außen gleichzeitig"
    }
  }

  private var headerDetail: String {
    switch model.captureRequest.mode {
    case .deviceAudio:
      "iOS startet eine sichtbare Systemaufnahme. Das Mikrofon bleibt ausgeschaltet."
    case .microphone:
      "iOS nimmt nur den hörbaren Außenklang auf. Geräteaudio bleibt ausgeschaltet."
    case .combined:
      "iOS liefert Geräteaudio und Mikrofon getrennt; Ringtone Studio richtet beide Spuren zeitlich aus und mischt sie lokal."
    }
  }

  private var modeExplanation: String {
    switch model.captureRequest.mode {
    case .deviceAudio:
      "Nimmt unterstütztes Audio aus anderen Apps auf, aber keine Gespräche im Raum."
    case .microphone:
      "Nimmt Sprache und Umgebungsgeräusche auf, aber kein internes App-Audio."
    case .combined:
      "Nimmt unterstütztes App-Audio und gleichzeitig Sprache beziehungsweise Umgebungsgeräusche auf."
    }
  }

  private var startInstruction: String {
    if model.captureRequest.mode.includesMicrophone {
      return
        "Tippe auf die Aufnahmetaste, aktiviere im Apple-Dialog das Mikrofon und bestätige „Broadcast starten“."
    }
    return "Tippe auf die Aufnahmetaste und bestätige „Broadcast starten“."
  }

  private var playbackInstruction: String {
    switch model.captureRequest.mode {
    case .deviceAudio:
      "Wechsle zur gewünschten App und spiele den erlaubten Inhalt ab."
    case .microphone:
      "Sprich oder spiele den erlaubten Außenklang vor dem iPhone ab."
    case .combined:
      "Spiele den erlaubten Inhalt ab und sprich gleichzeitig in das iPhone-Mikrofon."
    }
  }

  @ViewBuilder
  private func statusIcon(for phase: DeviceAudioCapturePhase) -> some View {
    switch phase {
    case .recording:
      Circle()
        .fill(.red)
        .frame(width: 13, height: 13)
        .overlay { Circle().stroke(Color.primary.opacity(0.8), lineWidth: 1) }
        .accessibilityHidden(true)
    case .paused:
      Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
    case .finished, .consumed:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case .failed:
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
    case .idle:
      Image(systemName: "circle.dotted").foregroundStyle(.secondary)
    }
  }

  private func statusTitle(for phase: DeviceAudioCapturePhase) -> String {
    switch phase {
    case .idle: "Bereit"
    case .recording: "Aufnahme läuft"
    case .paused: "Aufnahme pausiert"
    case .finished: "Aufnahme abgeschlossen"
    case .failed: "Aufnahme fehlgeschlagen"
    case .consumed: "In den Editor übernommen"
    }
  }
}

private struct CaptureRecordButtonArtwork: View {
  var body: some View {
    ZStack {
      // The opaque surface masks ReplayKit's private, optically offset icon.
      // The native picker remains underneath as the complete tap target.
      Circle()
        .fill(Color.ringtoneSurface)
      Circle()
        .fill(Color.ringtoneCoral.opacity(0.16))
      Circle()
        .stroke(Color.ringtoneCoral.opacity(0.38))

      Circle()
        .stroke(Color.ringtoneCoral, lineWidth: 2.5)
        .frame(width: 30, height: 30)
      Circle()
        .fill(Color.ringtoneCoral)
        .frame(width: 14, height: 14)
    }
    .frame(width: 68, height: 68)
    .accessibilityHidden(true)
  }
}

private struct CaptureGainSlider: View {
  let title: String
  let systemImage: String
  let value: Float
  let accessibilityIdentifier: String
  let onChange: (Float) -> Void

  var body: some View {
    VStack(spacing: 6) {
      HStack {
        Label(title, systemImage: systemImage)
        Spacer()
        Text(value, format: .percent.precision(.fractionLength(0)))
          .font(.system(.subheadline, design: .monospaced).weight(.semibold))
      }
      Slider(
        value: Binding(
          get: { Double(value) },
          set: { onChange(Float($0)) }
        ),
        in: 0...1,
        step: 0.05
      )
      .tint(Color.ringtoneCoral)
      .accessibilityIdentifier(accessibilityIdentifier)
    }
  }
}

private struct CaptureInstruction: View {
  let number: Int
  let title: String
  let detail: String

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Text("\(number)")
        .font(.headline)
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(Color.ringtoneCoral, in: Circle())
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.body.weight(.semibold))
        Text(detail).font(.subheadline).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Schritt \(number): \(title). \(detail)")
  }
}

private struct BroadcastPickerButton: UIViewRepresentable {
  let preferredExtension: String
  let showsMicrophoneButton: Bool

  func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
    // ReplayKit creates its private button from the initial frame. Starting at
    // `.zero` can leave that button at zero size even after SwiftUI lays out
    // the representable, producing a visible decoration with no tappable
    // system control on a physical iPhone.
    let view = RPSystemBroadcastPickerView(
      frame: CGRect(x: 0, y: 0, width: 68, height: 68)
    )
    view.preferredExtension = preferredExtension
    view.showsMicrophoneButton = showsMicrophoneButton
    view.tintColor = UIColor(Color.ringtoneCoral)
    view.backgroundColor = .clear
    view.isUserInteractionEnabled = true
    view.accessibilityLabel = "iOS-Systemaufnahme starten oder stoppen"
    view.accessibilityHint = "Öffnet den von iOS bereitgestellten Broadcast-Dialog"
    return view
  }

  func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
    uiView.preferredExtension = preferredExtension
    uiView.showsMicrophoneButton = showsMicrophoneButton
  }
}
