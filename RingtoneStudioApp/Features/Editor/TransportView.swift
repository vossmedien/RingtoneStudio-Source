import SwiftUI

struct TransportView: View {
  @Bindable var model: EditorViewModel
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  var body: some View {
    HStack(spacing: 12) {
      if model.isRecording {
        Circle()
          .fill(.red)
          .frame(width: 9, height: 9)
          .accessibilityHidden(true)
        Text(TimeText.format(model.recordingElapsed, fractions: true))
          .font(.system(.body, design: .monospaced))
        Button("Stoppen", systemImage: "stop.fill") { model.stopRecording() }
          .buttonStyle(.borderedProminent)
          .tint(.red)
          .accessibilityIdentifier("transport.stop-recording")
        Button("Abbrechen", role: .cancel) { model.cancelRecording() }
          .accessibilityIdentifier("transport.cancel-recording")
      } else if model.isPreparingRecording {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Audioquelle wird vorbereitet")
        Text("Audioquelle wird vorbereitet …")
          .foregroundStyle(.secondary)
        Button("Abbrechen", role: .cancel) { model.cancelRecording() }
          .accessibilityIdentifier("transport.cancel-preparation")
      } else {
        Button("Zum Auswahlstart", systemImage: "backward.end.fill") {
          if let selection = model.selection { model.seek(to: selection.start) }
        }
        .labelStyle(.iconOnly)
        .help("Zum Auswahlstart")
        .disabled(model.selection == nil || model.isAnalyzing)
        .accessibilityIdentifier("transport.selection-start")
        Button(
          model.playbackButtonTitle,
          systemImage: model.playbackButtonSystemImage
        ) {
          model.togglePlayback()
        }
        .buttonStyle(.borderedProminent)
        .tint(RingtoneStudioPalette.coral)
        .disabled(!model.canTogglePlayback)
        .accessibilityIdentifier("transport.play")
        Toggle(
          "Loop", systemImage: "repeat",
          isOn: Binding(
            get: { model.loopEnabled },
            set: { _ in model.toggleLoop() }
          )
        )
        .toggleStyle(.button)
        .accessibilityIdentifier("transport.loop")
        Text(TimeText.format(model.playhead, fractions: true))
          .font(.system(.body, design: .monospaced))
          .monospacedDigit()
          .frame(minWidth: 76)
          .foregroundStyle(.secondary)
          .accessibilityLabel("Abspielposition \(TimeText.accessible(model.playhead))")
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .modifier(
      TransportSurface(
        reduceTransparency: UITestEnvironmentFlags.usesReducedTransparency(
          systemValue: reduceTransparency
        ),
        increasedContrast: UITestEnvironmentFlags.usesIncreasedContrast(
          systemValue: colorSchemeContrast
        )
      )
    )
    .frame(maxWidth: .infinity)
  }
}

private struct TransportSurface: ViewModifier {
  let reduceTransparency: Bool
  let increasedContrast: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *), !reduceTransparency {
      content
        .glassEffect(.regular.interactive(), in: Capsule())
        .overlay {
          if increasedContrast {
            Capsule().stroke(Color.primary.opacity(0.62), lineWidth: 2)
          }
        }
    } else if reduceTransparency {
      content
        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        .overlay {
          Capsule().stroke(
            Color.primary.opacity(increasedContrast ? 0.62 : 0.24),
            lineWidth: increasedContrast ? 2 : 1
          )
        }
    } else {
      content
        .background(.regularMaterial, in: Capsule())
        .overlay {
          if increasedContrast {
            Capsule().stroke(Color.primary.opacity(0.62), lineWidth: 2)
          }
        }
    }
  }
}
