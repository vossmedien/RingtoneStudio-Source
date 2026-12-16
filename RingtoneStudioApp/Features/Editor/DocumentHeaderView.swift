import SwiftUI

struct DocumentHeaderView: View {
  @Bindable var model: EditorViewModel

  var body: some View {
    HStack(spacing: 12) {
      Button {
        model.clearProject()
      } label: {
        Label("Zum Start", systemImage: "chevron.backward")
      }
      .buttonStyle(.bordered)
      .disabled(!model.canClearProject)
      .help("Projekt schließen und eine neue Audioquelle wählen")
      .accessibilityIdentifier("navigation.start")

      Image(systemName: model.isRecording ? "record.circle" : "waveform")
        .foregroundStyle(model.isRecording ? Color.red : Color.accentColor)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(model.document?.displayName ?? recordingTitle)
          .font(.headline)
          .lineLimit(1)
        Text(statusText)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Label("Nur auf diesem Mac", systemImage: "lock.fill")
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.quaternary, in: Capsule())
        .help("Audio, Bearbeitung und Export bleiben auf diesem Mac.")
        .accessibilityIdentifier("privacy.local-only")
      if model.isAnalyzing {
        ProgressView(value: model.analysisProgress, total: 1)
          .frame(width: 88)
          .controlSize(.small)
          .accessibilityLabel("Wellenform wird analysiert")
          .accessibilityValue("\(Int(model.analysisProgress * 100)) Prozent")
        Button("Analyse abbrechen", systemImage: "xmark.circle") {
          model.cancelAnalysis()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Wellenformanalyse abbrechen")
        .accessibilityIdentifier("analysis.cancel")
      } else if let message = model.analysisErrorMessage {
        Button("Wellenform erneut analysieren", systemImage: "arrow.clockwise") {
          model.retryAnalysis()
        }
        .labelStyle(.iconOnly)
        .help("Analyse fehlgeschlagen: \(message). Erneut versuchen")
        .accessibilityIdentifier("analysis.retry")
      }
      if let duration = model.document?.duration {
        Text(TimeText.format(duration))
          .font(.system(.callout, design: .monospaced))
          .accessibilityLabel("Gesamtdauer \(TimeText.accessible(duration))")
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
  }

  private var recordingTitle: String {
    switch model.recordingState.activeSource?.kind {
    case .systemAudio: "Systemaudioaufnahme"
    case .inputDevice: model.selectedInputDevice?.name ?? "Audioaufnahme"
    case .file, nil: "Ringtone Studio"
    }
  }

  private var statusText: String {
    if model.isRecording { return "Aufnahme · \(TimeText.format(model.recordingElapsed)) / 15:00" }
    if model.isPreparingRecording { return "Quelle wird über macOS vorbereitet …" }
    if model.isAnalyzing { return "Wellenform wird vorbereitet …" }
    if model.analysisErrorMessage != nil {
      return "Wellenform nicht verfügbar · Erneut versuchen"
    }
    if model.document != nil { return "Nicht-destruktive Bearbeitung · Original bleibt unverändert" }
    return "Bereit"
  }
}

enum TimeText {
  static func format(_ time: TimeInterval, fractions: Bool = false) -> String {
    let safe = max(0, time)
    if fractions {
      let hundredths = roundedHundredths(safe)
      let minutes = hundredths / 6_000
      let seconds = (hundredths / 100) % 60
      let fraction = hundredths % 100
      return String(format: "%02d:%02d.%02d", minutes, seconds, fraction)
    }
    let minutes = Int(safe) / 60
    let seconds = safe - Double(minutes * 60)
    return String(format: "%02d:%02d", minutes, Int(seconds))
  }

  static func accessible(_ time: TimeInterval) -> String {
    let hundredths = roundedHundredths(time)
    let minutes = hundredths / 6_000
    let seconds = (hundredths / 100) % 60
    let fraction = hundredths % 100
    let minuteWord = minutes == 1 ? "Minute" : "Minuten"
    let secondWord = seconds == 1 ? "Sekunde" : "Sekunden"
    if fraction == 0 {
      return "\(minutes) \(minuteWord), \(seconds) \(secondWord)"
    }
    return "\(minutes) \(minuteWord), \(seconds) \(secondWord) und \(fraction) Hundertstel"
  }

  static func parse(_ text: String) -> TimeInterval? {
    let normalized = text
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ",", with: ".")
    guard !normalized.isEmpty else { return nil }
    let components = normalized.split(separator: ":", omittingEmptySubsequences: false)
    let result: TimeInterval?
    if components.count == 2,
      let minutes = Int(components[0]),
      let seconds = Double(components[1]),
      minutes >= 0,
      seconds >= 0,
      seconds < 60
    {
      result = Double(minutes * 60) + seconds
    } else if components.count == 1 {
      result = Double(normalized)
    } else {
      result = nil
    }
    guard let result, result.isFinite, result >= 0 else { return nil }
    return result
  }

  private static func roundedHundredths(_ time: TimeInterval) -> Int {
    Int((max(0, time) * 100).rounded(.toNearestOrAwayFromZero))
  }
}
