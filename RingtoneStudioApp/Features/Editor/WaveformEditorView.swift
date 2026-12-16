import AppKit
import RingtoneStudioCore
import SwiftUI

struct WaveformEditorView: View {
  @Bindable var model: EditorViewModel
  var minimumDetailHeight: CGFloat = 180
  var idealDetailHeight: CGFloat = 290
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @FocusState private var hasKeyboardFocus: Bool
  @State private var scrollOffset: CGFloat = 0
  @State private var viewportWidth: CGFloat = 1
  @State private var navigationRequest: WaveformNavigationRequest?
  @State private var lastDragAutoScrollDestination: TimeInterval?

  private var displayedSamples: [WaveformSample] {
    model.isRecording ? model.liveSamples : model.envelope.samples
  }

  private var displayedDuration: TimeInterval {
    if model.isRecording { return max(1, model.recordingElapsed) }
    return model.document?.duration ?? 1
  }

  private var displayedCoverageDuration: TimeInterval {
    if model.isRecording { return max(0, model.recordingElapsed) }
    return min(displayedDuration, max(0, model.envelope.duration))
  }

  private var maximumZoom: Double {
    min(240, max(12, displayedDuration / TimeSelection.maximumDuration * 2))
  }

  private var waveformBorderColor: Color {
    UITestEnvironmentFlags.usesIncreasedContrast(systemValue: colorSchemeContrast)
      ? Color.primary.opacity(0.7)
      : Color(nsColor: .separatorColor)
  }

  private var waveformBorderWidth: CGFloat {
    UITestEnvironmentFlags.usesIncreasedContrast(systemValue: colorSchemeContrast) ? 2 : 1
  }

  var body: some View {
    VStack(spacing: 10) {
      waveformDetail
      waveformFooter
    }
  }

  private var waveformDetail: some View {
    GeometryReader { outer in
      ScrollViewReader { proxy in
        waveformScrollView(in: outer, proxy: proxy)
      }
    }
    .frame(minHeight: minimumDetailHeight, idealHeight: idealDetailHeight)
    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .stroke(
          hasKeyboardFocus ? Color.accentColor : waveformBorderColor,
          lineWidth: hasKeyboardFocus ? max(2, waveformBorderWidth) : waveformBorderWidth
        )
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private var waveformFooter: some View {
    if !model.isRecording {
      overviewAndZoom
    } else {
      HStack {
        Text("Live-Wellenform")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        LevelMeter(level: model.liveLevel)
      }
    }
  }

  private func waveformScrollView(
    in outer: GeometryProxy,
    proxy: ScrollViewProxy
  ) -> some View {
    let contentWidth = detailWidth(for: outer.size.width)
    return ScrollView(.horizontal) {
      WaveformContentView(
        samples: displayedSamples,
        dataRevision: model.waveformRevision,
        duration: displayedDuration,
        coverageDuration: displayedCoverageDuration,
        selection: model.isRecording ? nil : model.selection,
        playhead: model.playhead,
        navigationTime: navigationRequest?.time,
        placeholder: waveformPlaceholder,
        placeholderActionTitle: model.analysisErrorMessage == nil
          ? nil : "Erneut analysieren",
        onPlaceholderAction: model.retryAnalysis,
        onMoveStart: model.setSelectionStart,
        onMoveEnd: model.setSelectionEnd,
        onSetSelection: model.setSelection,
        onSelectBoundary: { model.activeBoundary = $0 },
        onSeek: model.seek,
        onDragPosition: { autoScrollDuringDrag(to: $0, contentWidth: contentWidth) },
        onDragEnded: endWaveformDrag
      )
      .frame(width: contentWidth)
      .background {
        GeometryReader { content in
          Color.clear.preference(
            key: WaveformScrollOffsetKey.self,
            value: -content.frame(in: .named(WaveformCoordinateSpace.detail)).minX
          )
        }
      }
    }
    .coordinateSpace(name: WaveformCoordinateSpace.detail)
    .scrollIndicators(.visible)
    .contentShape(Rectangle())
    .focusable(!model.isRecording, interactions: .edit)
    .focused($hasKeyboardFocus)
    .onTapGesture { hasKeyboardFocus = true }
    .onKeyPress(keys: [.leftArrow, .rightArrow], action: handleArrowKey)
    .onPreferenceChange(WaveformScrollOffsetKey.self) {
      updateScrollOffset($0, contentWidth: contentWidth, viewportWidth: outer.size.width)
    }
    .onChange(of: navigationRequest?.id) { scrollToNavigation(using: proxy) }
    .onChange(of: model.playhead) { followPlayhead(contentWidth: contentWidth) }
    .onChange(of: model.selection) { followSelection(contentWidth: contentWidth) }
    .onChange(of: model.document?.id, initial: true) {
      handleDocumentChange(viewportWidth: outer.size.width)
    }
    .onChange(of: model.isRecording) { handleRecordingChange() }
    .onChange(of: outer.size.width) { viewportWidth = max(1, outer.size.width) }
    .accessibilityLabel("Wellenform-Editor")
    .accessibilityHint(
      "Klicken setzt die Abspielposition. Ziehen erstellt eine Auswahl. Pfeiltasten verschieben den gewählten Schnittpunkt. Die Leertaste startet oder pausiert die Wiedergabe."
    )
    .accessibilityIdentifier("editor.waveform")
  }

  private func handleArrowKey(_ press: KeyPress) -> KeyPress.Result {
    guard model.canEditProject else { return .ignored }
    let direction = press.key == .leftArrow ? -1 : 1
    let step: KeyboardStep =
      if press.modifiers.contains(.option) {
        .fine
      } else if press.modifiers.contains(.shift) {
        .coarse
      } else {
        .normal
      }
    model.nudgeSelection(direction: direction, step: step)
    return .handled
  }

  private func updateScrollOffset(
    _ value: CGFloat,
    contentWidth: CGFloat,
    viewportWidth: CGFloat
  ) {
    let maximum = max(0, contentWidth - viewportWidth)
    scrollOffset = min(max(0, value), maximum)
  }

  private func scrollToNavigation(using proxy: ScrollViewProxy) {
    guard let request = navigationRequest else { return }
    let anchor: UnitPoint = request.scrollTarget == .start ? .leading : .center
    withAnimation(.easeOut(duration: 0.16)) {
      proxy.scrollTo(request.scrollTarget, anchor: anchor)
    }
  }

  private func followPlayhead(contentWidth: CGFloat) {
    guard model.isPlaying, !model.isRecording else { return }
    let range = visibleTimeRange(contentWidth: contentWidth)
    if model.playhead < range.lowerBound || model.playhead > range.upperBound {
      navigate(to: model.playhead)
    }
  }

  private func followSelection(contentWidth: CGFloat) {
    guard let selection = model.selection, !model.isRecording else { return }
    let target = model.activeBoundary == .start ? selection.start : selection.end
    let range = visibleTimeRange(contentWidth: contentWidth)
    if target < range.lowerBound || target > range.upperBound {
      navigate(to: target)
    }
  }

  private func handleDocumentChange(viewportWidth: CGFloat) {
    self.viewportWidth = max(1, viewportWidth)
    guard model.document != nil else { return }
    // Short source files retain their full context so both selection edges are
    // visible immediately. Long recordings still open selection-focused.
    if displayedDuration <= TimeSelection.maximumDuration * 3 {
      showAll()
    } else {
      fitSelection()
    }
  }

  private func handleRecordingChange() {
    guard model.isRecording else { return }
    scrollOffset = 0
    lastDragAutoScrollDestination = nil
    showAll()
  }

  private func endWaveformDrag() {
    lastDragAutoScrollDestination = nil
  }

  private var overviewAndZoom: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        overview.frame(minWidth: 220, maxWidth: .infinity)
        zoomControls
      }
      VStack(spacing: 8) {
        overview
        zoomControls.frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  private var overview: some View {
    OverviewWaveformView(
      samples: displayedSamples,
      dataRevision: model.waveformRevision,
      duration: displayedDuration,
      coverageDuration: displayedCoverageDuration,
      selection: model.selection,
      viewportStartFraction: viewportStartFraction,
      viewportLengthFraction: viewportLengthFraction,
      onNavigate: { time in
        model.seek(to: time)
        navigate(to: time)
      }
    )
    .frame(height: 42)
    .accessibilityLabel("Übersicht der gesamten Audiodatei")
    .accessibilityHint("Klicken oder ziehen, um den sichtbaren Bereich zu verschieben")
    .accessibilityIdentifier("editor.overview")
  }

  private var zoomControls: some View {
    HStack(spacing: 7) {
      Button("Verkleinern", systemImage: "minus.magnifyingglass") {
        changeZoom(to: model.zoom / 1.5)
      }
      .labelStyle(.iconOnly)
      .disabled(model.zoom <= 1.001)
      .help("Verkleinern")
      Slider(
        value: Binding(get: { model.zoom }, set: { changeZoom(to: $0) }),
        in: 1...maximumZoom
      )
      .frame(width: 112)
      .disabled(maximumZoom <= 1)
      .accessibilityLabel("Wellenform-Zoom")
      .accessibilityValue("\(Int(model.zoom * 100)) Prozent")
      .accessibilityIdentifier("editor.zoom")
      Button("Vergrößern", systemImage: "plus.magnifyingglass") {
        changeZoom(to: model.zoom * 1.5)
      }
      .labelStyle(.iconOnly)
      .disabled(model.zoom >= maximumZoom - 0.001)
      .help("Vergrößern")
      Divider().frame(height: 24)
      Button("Auswahl einpassen", systemImage: "viewfinder") { fitSelection() }
        .help("Die Auswahl bildschirmfüllend anzeigen")
        .accessibilityIdentifier("editor.fit-selection")
      Button("Gesamte Datei", systemImage: "arrow.left.and.right") { showAll() }
        .help("Die gesamte Datei anzeigen")
        .accessibilityIdentifier("editor.show-all")
    }
    .controlSize(.small)
  }

  private var waveformPlaceholder: String {
    if model.isRecording { return "Wellenform wird während der Aufnahme aufgebaut …" }
    if model.isAnalyzing { return "Wellenform wird analysiert …" }
    if let error = model.analysisErrorMessage {
      return "Wellenform konnte nicht erstellt werden. \(error)"
    }
    return "Für diese Datei ist noch keine Wellenform verfügbar."
  }

  private var viewportStartFraction: Double {
    let width = max(1, viewportWidth * model.zoom)
    return min(max(Double(scrollOffset / width), 0), 1)
  }

  private var viewportLengthFraction: Double {
    min(1, 1 / max(model.zoom, 1))
  }

  private func detailWidth(for availableWidth: CGFloat) -> CGFloat {
    max(availableWidth, availableWidth * model.zoom)
  }

  private func visibleTimeRange(contentWidth: CGFloat) -> ClosedRange<TimeInterval> {
    // Selection changes can arrive before the first geometry preference update.
    // Use the current layout width as a deterministic fallback so the initial
    // fit-selection request is not immediately replaced by a scroll to one edge.
    let effectiveViewportWidth = viewportWidth > 8
      ? viewportWidth
      : contentWidth / CGFloat(max(model.zoom, 1))
    let start = Double(scrollOffset / max(contentWidth, 1)) * displayedDuration
    let end =
      Double((scrollOffset + effectiveViewportWidth) / max(contentWidth, 1)) * displayedDuration
    return max(0, start)...min(displayedDuration, end)
  }

  private func changeZoom(to proposedZoom: Double) {
    let anchorTime: TimeInterval
    if model.isPlaying || model.isPlaybackPaused {
      anchorTime = model.playhead
    } else if let selection = model.selection {
      anchorTime = model.activeBoundary == .start ? selection.start : selection.end
    } else {
      let oldContentWidth = max(1, viewportWidth * model.zoom)
      anchorTime =
        Double((scrollOffset + viewportWidth / 2) / oldContentWidth) * displayedDuration
    }
    model.zoom = min(max(1, proposedZoom), maximumZoom)
    navigate(to: anchorTime)
  }

  private func fitSelection() {
    guard let selection = model.selection else { return }
    model.zoom = min(
      maximumZoom,
      max(1, displayedDuration / max(selection.duration, TimeSelection.minimumDuration) * 0.88)
    )
    navigate(to: (selection.start + selection.end) / 2)
  }

  private func showAll() {
    model.zoom = 1
    navigationRequest = WaveformNavigationRequest(time: 0, scrollTarget: .start)
  }

  private func navigate(to time: TimeInterval) {
    navigationRequest = WaveformNavigationRequest(
      time: min(max(time, 0), displayedDuration),
      scrollTarget: .navigation
    )
  }

  private func autoScrollDuringDrag(to time: TimeInterval, contentWidth: CGFloat) {
    guard model.zoom > 1.001 else { return }
    let range = visibleTimeRange(contentWidth: contentWidth)
    let visibleDuration = max(0.01, range.upperBound - range.lowerBound)
    let edgeMargin = max(0.05, visibleDuration * 0.08)
    let center = (range.lowerBound + range.upperBound) / 2
    let destination: TimeInterval
    if time <= range.lowerBound + edgeMargin {
      destination = max(0, center - visibleDuration * 0.12)
    } else if time >= range.upperBound - edgeMargin {
      destination = min(displayedDuration, center + visibleDuration * 0.12)
    } else {
      return
    }
    if let lastDragAutoScrollDestination,
      abs(destination - lastDragAutoScrollDestination) < visibleDuration * 0.04
    {
      return
    }
    lastDragAutoScrollDestination = destination
    navigate(to: destination)
  }
}

private struct WaveformNavigationRequest: Equatable {
  let id = UUID()
  let time: TimeInterval
  let scrollTarget: WaveformScrollTarget
}

enum WaveformScrollTarget: Hashable {
  case start
  case navigation
}

private enum WaveformCoordinateSpace {
  static let detail = "ringtone-studio.waveform-detail"
}

private struct WaveformScrollOffsetKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct OverviewWaveformView: View {
  let samples: [WaveformSample]
  let dataRevision: UInt64
  let duration: TimeInterval
  let coverageDuration: TimeInterval
  let selection: TimeSelection?
  let viewportStartFraction: Double
  let viewportLengthFraction: Double
  let onNavigate: (TimeInterval) -> Void

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        OverviewWaveformCanvas(
          samples: samples,
          dataRevision: dataRevision,
          duration: duration,
          coverageDuration: coverageDuration
        )
        .equatable()
        if let selection {
          Rectangle()
            .fill(Color.accentColor.opacity(0.16))
            .overlay { Rectangle().stroke(Color.accentColor.opacity(0.72), lineWidth: 1) }
            .frame(
              width: max(2, geometry.size.width * CGFloat(selection.duration / max(duration, 0.001)))
            )
            .offset(x: geometry.size.width * CGFloat(selection.start / max(duration, 0.001)))
            .accessibilityHidden(true)
        }
        let viewportWidth = max(12, geometry.size.width * CGFloat(viewportLengthFraction))
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .stroke(Color.primary.opacity(0.75), lineWidth: 1.5)
          .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
          .frame(width: viewportWidth, height: geometry.size.height - 4)
          .offset(
            x: min(
              geometry.size.width - viewportWidth,
              geometry.size.width * CGFloat(viewportStartFraction)
            )
          )
          .padding(.vertical, 2)
          .accessibilityHidden(true)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { gesture in
            let fraction = min(max(gesture.location.x / max(geometry.size.width, 1), 0), 1)
            onNavigate(Double(fraction) * duration)
          }
      )
      .onHover { hovering in (hovering ? NSCursor.pointingHand : NSCursor.arrow).set() }
    }
    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
    .overlay { RoundedRectangle(cornerRadius: 7).stroke(.separator) }
  }
}

private struct OverviewWaveformCanvas: View, Equatable {
  let samples: [WaveformSample]
  let dataRevision: UInt64
  let duration: TimeInterval
  let coverageDuration: TimeInterval

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.dataRevision == rhs.dataRevision
      && lhs.duration == rhs.duration
      && lhs.coverageDuration == rhs.coverageDuration
  }

  var body: some View {
    Canvas { context, size in
      guard !samples.isEmpty, duration > 0, coverageDuration > 0 else { return }
      let center = size.height / 2
      let coverageFraction = min(max(coverageDuration / duration, 0), 1)
      let coveredWidth = max(1, size.width * CGFloat(coverageFraction))
      let count = min(samples.count, max(1, Int(coveredWidth.rounded(.up))))
      let stride = Double(samples.count) / Double(count)
      for column in 0..<count {
        let lower = Int(Double(column) * stride)
        let upper = min(samples.count, max(lower + 1, Int(Double(column + 1) * stride)))
        var peak: Float = 0
        for sample in samples[lower..<upper] { peak = max(peak, sample.peak) }
        let x = CGFloat(column) / CGFloat(max(1, count - 1)) * coveredWidth
        var line = Path()
        line.move(to: CGPoint(x: x, y: center - CGFloat(peak) * center * 0.78))
        line.addLine(to: CGPoint(x: x, y: center + CGFloat(peak) * center * 0.78))
        context.stroke(line, with: .color(.secondary.opacity(0.5)), lineWidth: 1)
      }
    }
    .accessibilityHidden(true)
  }
}

private struct LevelMeter: View {
  let level: Float

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "waveform")
      ProgressView(value: Double(level), total: 1)
        .progressViewStyle(.linear)
        .frame(width: 150)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Live-Pegel")
    .accessibilityValue("\(Int(level * 100)) Prozent")
  }
}
