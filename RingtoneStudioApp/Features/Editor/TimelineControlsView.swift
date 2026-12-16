import RingtoneStudioCore
import SwiftUI

enum TimelineControlsLayout {
  case adaptive
  case inspector
}

struct TimelineControlsView: View {
  @Bindable var model: EditorViewModel
  var layout: TimelineControlsLayout = .adaptive
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  private var usesReducedTransparency: Bool {
    UITestEnvironmentFlags.usesReducedTransparency(systemValue: reduceTransparency)
  }

  private var usesIncreasedContrast: Bool {
    UITestEnvironmentFlags.usesIncreasedContrast(systemValue: colorSchemeContrast)
  }

  var body: some View {
    if let selection = model.selection, !model.isRecording {
      Group {
        switch layout {
        case .adaptive:
          ViewThatFits(in: .horizontal) {
            wideLayout(selection)
            compactLayout(selection)
          }
        case .inspector:
          inspectorLayout(selection)
        }
      }
      .padding(12)
      .background(
        Color(nsColor: .controlBackgroundColor).opacity(usesReducedTransparency ? 1 : 0.72),
        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(
            Color.primary.opacity(usesIncreasedContrast ? 0.55 : 0.08),
            lineWidth: usesIncreasedContrast ? 2 : 1
          )
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Auswahl-Inspektor")
      .accessibilityIdentifier("selection.inspector")
    }
  }

  private func inspectorLayout(_ selection: TimeSelection) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 10) {
        TimeValueField(
          title: "Start",
          value: selection.start,
          identifier: "selection.start",
          validation: { value in
            value < 0
              ? "Der Start darf nicht negativ sein."
              : value > selection.end - TimeSelection.minimumDuration
                ? "Mindestens 1 Sekunde vor dem Ende."
                : nil
          },
          onChange: model.setSelectionStart
        )
        TimeValueField(
          title: "Ende",
          value: selection.end,
          identifier: "selection.end",
          validation: { value in
            value < selection.start + TimeSelection.minimumDuration
              ? "Mindestens 1 Sekunde nach dem Start."
              : value > selection.sourceDuration ? "Außerhalb der Audiodatei." : nil
          },
          onChange: model.setSelectionEnd
        )
      }
      TimeValueField(
        title: "Dauer",
        value: selection.duration,
        identifier: "selection.duration",
        validation: { value in durationError(value, selection: selection) },
        onChange: model.setSelectionDuration
      )
      DurationPresets(model: model, selection: selection, showsSelectionRing: true)
      Divider()
      BoundaryPicker(model: model)
      SelectionLimitBadge(duration: selection.duration)
    }
  }

  private func wideLayout(_ selection: TimeSelection) -> some View {
    HStack(alignment: .top, spacing: 16) {
      TimeValueField(
        title: "Start",
        value: selection.start,
        identifier: "selection.start",
        validation: { value in
          guard value >= 0 else { return "Der Start darf nicht negativ sein." }
          guard value <= selection.end - TimeSelection.minimumDuration else {
            return "Der Start muss mindestens 1 Sekunde vor dem Ende liegen."
          }
          return nil
        },
        onChange: model.setSelectionStart
      )
      TimeValueField(
        title: "Ende",
        value: selection.end,
        identifier: "selection.end",
        validation: { value in
          guard value >= selection.start + TimeSelection.minimumDuration else {
            return "Das Ende muss mindestens 1 Sekunde nach dem Start liegen."
          }
          guard value <= selection.sourceDuration else {
            return "Das Ende liegt hinter der Audiodatei."
          }
          return nil
        },
        onChange: model.setSelectionEnd
      )
      TimeValueField(
        title: "Dauer",
        value: selection.duration,
        identifier: "selection.duration",
        validation: { value in durationError(value, selection: selection) },
        onChange: model.setSelectionDuration
      )
      DurationPresets(model: model, selection: selection)
      Divider().frame(height: 52)
      BoundaryPicker(model: model)
      Spacer(minLength: 0)
      SelectionLimitBadge(duration: selection.duration)
    }
  }

  private func compactLayout(_ selection: TimeSelection) -> some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        TimeValueField(
          title: "Start",
          value: selection.start,
          identifier: "selection.start",
          validation: { value in
            value < 0
              ? "Der Start darf nicht negativ sein."
              : value > selection.end - TimeSelection.minimumDuration
                ? "Mindestens 1 Sekunde vor dem Ende."
                : nil
          },
          onChange: model.setSelectionStart
        )
        TimeValueField(
          title: "Ende",
          value: selection.end,
          identifier: "selection.end",
          validation: { value in
            value < selection.start + TimeSelection.minimumDuration
              ? "Mindestens 1 Sekunde nach dem Start."
              : value > selection.sourceDuration ? "Außerhalb der Audiodatei." : nil
          },
          onChange: model.setSelectionEnd
        )
        TimeValueField(
          title: "Dauer",
          value: selection.duration,
          identifier: "selection.duration",
          validation: { value in durationError(value, selection: selection) },
          onChange: model.setSelectionDuration
        )
      }
      HStack(spacing: 12) {
        BoundaryPicker(model: model)
        Spacer()
        SelectionLimitBadge(duration: selection.duration)
      }
      DurationPresets(model: model, selection: selection)
    }
  }

  private func durationError(_ value: TimeInterval, selection: TimeSelection) -> String? {
    guard value >= TimeSelection.minimumDuration else {
      return "Die Dauer muss mindestens 1 Sekunde betragen."
    }
    guard value <= TimeSelection.maximumDuration else {
      return "Ein Klingelton darf höchstens 30 Sekunden lang sein."
    }
    guard value <= selection.sourceDuration - selection.start else {
      return "Ab diesem Startpunkt ist die Datei zu kurz."
    }
    return nil
  }
}

private struct DurationPresets: View {
  @Bindable var model: EditorViewModel
  let selection: TimeSelection
  var showsSelectionRing = false

  private let durations: [TimeInterval] = [10, 20, 30]

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Schnelle Länge")
        .font(.caption)
        .foregroundStyle(.secondary)
      HStack(alignment: .center, spacing: 10) {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(durations, id: \.self) { duration in
            durationButton(duration)
          }
        }
        if showsSelectionRing {
          SelectionDurationRing(
            duration: selection.duration,
            maximumDuration: TimeSelection.maximumDuration
          )
          .accessibilityHidden(true)
        }
      }
      Text("Der Start bleibt erhalten. Das Ende verschiebt sich auf die gewählte Länge.")
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Schnelle Länge für die Klingeltonauswahl")
  }

  private var availableDuration: TimeInterval {
    selection.sourceDuration - selection.start
  }

  private func isSelected(_ duration: TimeInterval) -> Bool {
    abs(selection.duration - duration) < 0.01
  }

  private func durationButton(_ duration: TimeInterval) -> some View {
    Button(shortDurationLabel(duration)) {
      model.setSelectionDuration(duration)
    }
    .buttonStyle(.bordered)
    .tint(isSelected(duration) ? RingtoneStudioPalette.coral : nil)
    .disabled(!model.canEditProject || duration > availableDuration)
    .accessibilityIdentifier("selection.duration.\(Int(duration))")
    .accessibilityLabel(
      String(format: String(localized: "Auswahl auf %lld Sekunden setzen"), Int(duration))
    )
    .accessibilityAddTraits(isSelected(duration) ? .isSelected : [])
  }

  private func shortDurationLabel(_ duration: TimeInterval) -> String {
    String(format: String(localized: "%lld Sek."), Int(duration))
  }
}

private struct SelectionDurationRing: View {
  let duration: TimeInterval
  let maximumDuration: TimeInterval

  private var progress: Double {
    min(1, max(0, duration / maximumDuration))
  }

  var body: some View {
    ZStack {
      Circle()
        .stroke(Color.primary.opacity(0.10), lineWidth: 7)
      Circle()
        .trim(from: 0, to: progress)
        .stroke(RingtoneStudioPalette.coral, style: StrokeStyle(lineWidth: 7, lineCap: .round))
        .rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
        Text(TimeText.format(duration))
          .font(.system(.headline, design: .rounded))
          .monospacedDigit()
        Text(String(localized: "von 30 Sek."))
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: 72, height: 72)
  }
}

private struct BoundaryPicker: View {
  @Bindable var model: EditorViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Grenze bearbeiten")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
      Picker("Aktiver Schnittpunkt", selection: $model.activeBoundary) {
        Text("Start").tag(SelectionBoundary.start)
        Text("Ende").tag(SelectionBoundary.end)
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .frame(width: 150)
      .accessibilityIdentifier("selection.boundary")
    }
  }
}

private struct SelectionLimitBadge: View {
  let duration: TimeInterval

  var body: some View {
    Label(
      duration <= TimeSelection.maximumDuration ? "1–30 Sekunden" : "Auswahl zu lang",
      systemImage: duration <= TimeSelection.maximumDuration ? "checkmark.circle" : "exclamationmark.circle"
    )
    .font(.caption)
    .foregroundStyle(duration <= TimeSelection.maximumDuration ? .secondary : Color.red)
    .fixedSize()
    .accessibilityLabel(
      duration <= TimeSelection.maximumDuration
        ? "Gültige Dauer zwischen 1 und 30 Sekunden"
        : "Ungültig: Auswahl ist länger als 30 Sekunden"
    )
  }
}

private struct TimeValueField: View {
  let title: String
  let value: TimeInterval
  let identifier: String
  let validation: (TimeInterval) -> String?
  let onChange: @MainActor @Sendable (TimeInterval) -> Void

  @State private var draft: String
  @State private var validationMessage: String?
  @FocusState private var isFocused: Bool

  init(
    title: String,
    value: TimeInterval,
    identifier: String,
    validation: @escaping (TimeInterval) -> String?,
    onChange: @escaping @MainActor @Sendable (TimeInterval) -> Void
  ) {
    self.title = title
    self.value = value
    self.identifier = identifier
    self.validation = validation
    self.onChange = onChange
    _draft = State(initialValue: TimeText.format(value, fractions: true))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityIdentifier("\(identifier).label")
      TextField("mm:ss.SS", text: $draft)
        .textFieldStyle(.roundedBorder)
        .font(.system(.body, design: .monospaced))
        .frame(minWidth: 96, idealWidth: 108, maxWidth: 126)
        .focused($isFocused)
        .onSubmit(commit)
        .overlay(alignment: .trailing) {
          if validationMessage != nil {
            Image(systemName: "exclamationmark.circle.fill")
              .foregroundStyle(.red)
              .padding(.trailing, 7)
              .accessibilityHidden(true)
          }
        }
        .accessibilityLabel("\(title), Zeit im Format Minuten Doppelpunkt Sekunden")
        .accessibilityValue(draft)
        .accessibilityIdentifier(identifier)
      Text(validationMessage ?? "mm:ss.SS")
        .font(.caption2)
        .foregroundStyle(validationMessage == nil ? Color.secondary.opacity(0.8) : Color.red)
        .lineLimit(1)
        .help(validationMessage ?? "Zeitformat Minuten:Sekunden.Hundertstel")
        .accessibilityLabel(validationMessage ?? "Zeitformat Minuten:Sekunden.Hundertstel")
        .accessibilityIdentifier("\(identifier).validation")
        .accessibilityHidden(validationMessage == nil)
    }
    .onChange(of: value) {
      guard !isFocused else { return }
      draft = TimeText.format(value, fractions: true)
      validationMessage = nil
    }
    .onChange(of: isFocused) {
      if !isFocused { commit() }
    }
  }

  private func commit() {
    guard let parsed = TimeText.parse(draft) else {
      validationMessage = "Bitte mm:ss.SS eingeben."
      return
    }
    if let error = validation(parsed) {
      validationMessage = error
      return
    }
    validationMessage = nil
    onChange(parsed)
    draft = TimeText.format(parsed, fractions: true)
  }
}
