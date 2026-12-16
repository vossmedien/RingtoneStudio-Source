import AppKit
import RingtoneStudioCore
import SwiftUI

struct WaveformContentView: View {
  let samples: [WaveformSample]
  let dataRevision: UInt64
  let duration: TimeInterval
  let coverageDuration: TimeInterval
  let selection: TimeSelection?
  let playhead: TimeInterval
  let navigationTime: TimeInterval?
  let placeholder: String
  let placeholderActionTitle: String?
  let onPlaceholderAction: () -> Void
  let onMoveStart: (TimeInterval) -> Void
  let onMoveEnd: (TimeInterval) -> Void
  let onSetSelection: (TimeInterval, TimeInterval) -> Bool
  let onSelectBoundary: (SelectionBoundary) -> Void
  let onSeek: (TimeInterval) -> Void
  let onDragPosition: (TimeInterval) -> Void
  let onDragEnded: () -> Void

  @State private var startDragOrigin: TimeInterval?
  @State private var endDragOrigin: TimeInterval?
  @State private var selectionDragOrigin: TimeInterval?
  @State private var selectionBodyDragOrigin: TimeSelection?
  @State private var transientSelection: TimeSelection?
  @State private var playheadDragOrigin: TimeInterval?

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .topLeading) {
        TiledWaveformCanvas(
          samples: samples,
          dataRevision: dataRevision,
          duration: duration,
          coverageDuration: coverageDuration,
          placeholder: placeholder,
          placeholderActionTitle: placeholderActionTitle,
          onPlaceholderAction: onPlaceholderAction
        )
        if let renderedSelection = transientSelection ?? selection {
          selectionOverlay(renderedSelection, size: geometry.size)
        }
        playheadView(size: geometry.size)
        scrollAnchors(size: geometry.size)
      }
      .contentShape(Rectangle())
      .gesture(selectionAndSeekGesture(size: geometry.size))
      .onHover { hovering in (hovering ? NSCursor.crosshair : NSCursor.arrow).set() }
    }
  }

  private func selectionOverlay(_ selection: TimeSelection, size: CGSize) -> some View {
    let startX = x(for: selection.start, width: size.width)
    let endX = x(for: selection.end, width: size.width)
    return ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(Color.black.opacity(0.1))
        .frame(width: max(0, startX), height: size.height)
        .accessibilityHidden(true)
      Rectangle()
        .fill(Color.black.opacity(0.1))
        .frame(width: max(0, size.width - endX), height: size.height)
        .offset(x: endX)
        .accessibilityHidden(true)
      Rectangle()
        .fill(Color.accentColor.opacity(0.15))
        .frame(width: max(0, endX - startX), height: size.height)
        .offset(x: startX)
        .contentShape(Rectangle())
        .highPriorityGesture(selectionMoveGesture(selection: selection, size: size))
        .onHover { hovering in (hovering ? NSCursor.openHand : NSCursor.arrow).set() }
        .accessibilityLabel("Auswahl")
        .accessibilityValue(
          "\(TimeText.accessible(selection.start)) bis \(TimeText.accessible(selection.end))"
        )
        .accessibilityHint("Ziehen verschiebt die gesamte Auswahl")
      Rectangle().fill(Color.accentColor).frame(width: 3, height: size.height)
        .offset(x: startX - 1.5).accessibilityHidden(true)
      Rectangle().fill(Color.accentColor).frame(width: 3, height: size.height)
        .offset(x: endX - 1.5).accessibilityHidden(true)
      handle(at: startX, boundary: .start, value: selection.start, size: size)
      handle(at: endX, boundary: .end, value: selection.end, size: size)
    }
  }

  private func handle(
    at x: CGFloat,
    boundary: SelectionBoundary,
    value: TimeInterval,
    size: CGSize
  ) -> some View {
    let targetOffset = min(max(x - 14, 0), max(0, size.width - 28))
    // Keep the short boundary labels inside the waveform at either edge.
    // The hit target still follows the exact audio time at x.
    let labelOffset: CGFloat = x < 24 ? 18 : x > size.width - 24 ? -18 : 0
    return Rectangle()
      .fill(Color.clear)
      .frame(width: 28, height: size.height)
      .overlay(alignment: .top) {
        VStack(spacing: 3) {
          Text(boundary == .start ? "Start" : "Ende")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay { Capsule().stroke(Color.accentColor.opacity(0.65)) }
            .offset(x: labelOffset)
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.accentColor)
            .frame(width: 18, height: 28)
            .overlay {
              Image(systemName: "line.3.horizontal")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
            }
        }
      }
      .contentShape(Rectangle())
      .offset(x: targetOffset)
      .highPriorityGesture(
        DragGesture(minimumDistance: 0)
          .onChanged { gesture in
            guard var draft = transientSelection ?? selection else { return }
            onSelectBoundary(boundary)
            if boundary == .start {
              let origin = startDragOrigin ?? value
              startDragOrigin = origin
              draft.moveStart(
                to: origin + Double(gesture.translation.width / size.width) * duration)
            } else {
              let origin = endDragOrigin ?? value
              endDragOrigin = origin
              draft.moveEnd(
                to: origin + Double(gesture.translation.width / size.width) * duration)
            }
            transientSelection = draft
            onDragPosition(boundary == .start ? draft.start : draft.end)
          }
          .onEnded { _ in
            if let draft = transientSelection {
              _ = onSetSelection(draft.start, draft.end)
            }
            transientSelection = nil
            startDragOrigin = nil
            endDragOrigin = nil
            onDragEnded()
          }
      )
      .onHover { hovering in (hovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
      .accessibilityRepresentation {
        Slider(
          value: Binding(
            get: { value },
            set: { newValue in
              onSelectBoundary(boundary)
              if boundary == .start { onMoveStart(newValue) } else { onMoveEnd(newValue) }
            }
          ),
          in: 0...duration,
          step: KeyboardStep.fine.seconds
        ) {
          Text(boundary == .start ? "Startpunkt" : "Endpunkt")
        }
        .accessibilityValue(TimeText.accessible(value))
        .accessibilityHint(
          "Standardmäßig in Schritten von 0,01 Sekunden verstellbar. Zusätzliche Aktionen ändern um 0,1 oder 1 Sekunde."
        )
        .accessibilityIdentifier(
          boundary == .start ? "selection.start-handle" : "selection.end-handle"
        )
        .accessibilityAdjustableAction { direction in
          let delta = direction == .increment
            ? KeyboardStep.fine.seconds
            : -KeyboardStep.fine.seconds
          adjust(boundary, value: value, by: delta)
        }
        .accessibilityAction(named: Text("Um 0,1 Sekunden erhöhen")) {
          adjust(boundary, value: value, by: KeyboardStep.normal.seconds)
        }
        .accessibilityAction(named: Text("Um 0,1 Sekunden verringern")) {
          adjust(boundary, value: value, by: -KeyboardStep.normal.seconds)
        }
        .accessibilityAction(named: Text("Um 1 Sekunde erhöhen")) {
          adjust(boundary, value: value, by: KeyboardStep.coarse.seconds)
        }
        .accessibilityAction(named: Text("Um 1 Sekunde verringern")) {
          adjust(boundary, value: value, by: -KeyboardStep.coarse.seconds)
        }
      }
  }

  private func adjust(
    _ boundary: SelectionBoundary,
    value: TimeInterval,
    by delta: TimeInterval
  ) {
    onSelectBoundary(boundary)
    if boundary == .start {
      onMoveStart(value + delta)
    } else {
      onMoveEnd(value + delta)
    }
  }

  private func playheadView(size: CGSize) -> some View {
    let playheadX = x(for: playhead, width: size.width)
    let hitOffset = min(max(playheadX - 8, 0), max(0, size.width - 16))
    return Rectangle()
      .fill(Color.clear)
      .frame(width: 16, height: size.height)
      .overlay {
        Rectangle()
          .fill(Color.accentColor.opacity(0.95))
          .frame(width: 1.5, height: size.height)
      }
      .contentShape(Rectangle())
      .offset(x: hitOffset)
      .highPriorityGesture(
        DragGesture(minimumDistance: 0)
          .onChanged { gesture in
            let origin = playheadDragOrigin ?? playhead
            playheadDragOrigin = origin
            let target = origin + Double(gesture.translation.width / max(size.width, 1)) * duration
            onSeek(target)
            onDragPosition(target)
          }
          .onEnded { _ in
            playheadDragOrigin = nil
            onDragEnded()
          }
      )
      .onHover { hovering in (hovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
      .accessibilityRepresentation {
        if let selection {
          Slider(
            value: Binding(get: { playhead }, set: { value in onSeek(value) }),
            in: selection.start...selection.end,
            step: KeyboardStep.fine.seconds
          ) {
            Text("Abspielposition")
          }
          .accessibilityValue(TimeText.accessible(playhead))
          .accessibilityIdentifier("editor.playhead")
        }
      }
  }

  @ViewBuilder
  private func scrollAnchors(size: CGSize) -> some View {
    Color.clear.frame(width: 1, height: 1).position(x: 0, y: 1).id(WaveformScrollTarget.start)
    if let navigationTime {
      Color.clear
        .frame(width: 1, height: 1)
        .position(x: x(for: navigationTime, width: size.width), y: 1)
        .id(WaveformScrollTarget.navigation)
    }
  }

  private func selectionAndSeekGesture(size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { gesture in
        let origin = selectionDragOrigin ?? time(for: gesture.startLocation.x, width: size.width)
        selectionDragOrigin = origin
        guard abs(gesture.translation.width) >= 5 else { return }
        let current = time(for: gesture.location.x, width: size.width)
        let lower = min(origin, current)
        let upper = max(origin, current)
        guard upper - lower >= TimeSelection.minimumDuration else { return }
        let boundedStart: TimeInterval
        let boundedEnd: TimeInterval
        if current >= origin {
          boundedStart = lower
          boundedEnd = min(lower + TimeSelection.maximumDuration, upper)
          onSelectBoundary(.end)
        } else {
          boundedEnd = upper
          boundedStart = max(0, upper - min(TimeSelection.maximumDuration, upper - lower))
          onSelectBoundary(.start)
        }
        transientSelection = try? TimeSelection(
          start: boundedStart,
          end: boundedEnd,
          sourceDuration: duration
        )
        onDragPosition(current)
      }
      .onEnded { gesture in
        defer {
          selectionDragOrigin = nil
          transientSelection = nil
          onDragEnded()
        }
        if abs(gesture.translation.width) < 5 {
          onSeek(time(for: gesture.location.x, width: size.width))
        } else if let draft = transientSelection {
          _ = onSetSelection(draft.start, draft.end)
        }
      }
  }

  private func selectionMoveGesture(
    selection: TimeSelection,
    size: CGSize
  ) -> some Gesture {
    DragGesture(minimumDistance: 5)
      .onChanged { gesture in
        let origin = selectionBodyDragOrigin ?? selection
        selectionBodyDragOrigin = origin
        let delta = Double(gesture.translation.width / max(size.width, 1)) * duration
        let newStart = min(max(0, origin.start + delta), duration - origin.duration)
        transientSelection = try? TimeSelection(
          start: newStart,
          end: newStart + origin.duration,
          sourceDuration: duration
        )
        onDragPosition(delta < 0 ? newStart : newStart + origin.duration)
      }
      .onEnded { _ in
        if let draft = transientSelection {
          _ = onSetSelection(draft.start, draft.end)
        }
        transientSelection = nil
        selectionBodyDragOrigin = nil
        onDragEnded()
      }
  }

  private func time(for x: CGFloat, width: CGFloat) -> TimeInterval {
    Double(min(max(x / max(width, 1), 0), 1)) * duration
  }

  private func x(for time: TimeInterval, width: CGFloat) -> CGFloat {
    CGFloat(min(max(time / max(duration, 0.001), 0), 1)) * width
  }
}

private struct TiledWaveformCanvas: View {
  let samples: [WaveformSample]
  let dataRevision: UInt64
  let duration: TimeInterval
  let coverageDuration: TimeInterval
  let placeholder: String
  let placeholderActionTitle: String?
  let onPlaceholderAction: () -> Void

  private let tileWidth: CGFloat = 768

  var body: some View {
    GeometryReader { geometry in
      if samples.isEmpty {
        VStack(spacing: 10) {
          Text(placeholder)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
          if let placeholderActionTitle {
            Button(placeholderActionTitle, systemImage: "arrow.clockwise") {
              onPlaceholderAction()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("analysis.retry-inline")
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        let count = max(1, Int(ceil(geometry.size.width / tileWidth)))
        LazyHStack(spacing: 0) {
          ForEach(0..<count, id: \.self) { index in
            let offset = CGFloat(index) * tileWidth
            let width = min(tileWidth, max(1, geometry.size.width - offset))
            let lower = Double(offset / max(geometry.size.width, 1)) * duration
            let upper = Double((offset + width) / max(geometry.size.width, 1)) * duration
            WaveformTile(
              samples: samples,
              dataRevision: dataRevision,
              totalDuration: duration,
              coverageDuration: coverageDuration,
              timeRange: lower..<min(duration, upper)
            )
            .equatable()
            .frame(width: width, height: geometry.size.height)
          }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
        .accessibilityHidden(true)
      }
    }
  }
}

private struct WaveformTile: View, Equatable {
  let samples: [WaveformSample]
  let dataRevision: UInt64
  let totalDuration: TimeInterval
  let coverageDuration: TimeInterval
  let timeRange: Range<TimeInterval>

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.dataRevision == rhs.dataRevision
      && lhs.totalDuration == rhs.totalDuration
      && lhs.coverageDuration == rhs.coverageDuration
      && lhs.timeRange == rhs.timeRange
  }

  var body: some View {
    Canvas { context, size in
      drawGrid(context: context, size: size)
      drawWaveform(context: context, size: size)
    }
  }

  private func drawGrid(context: GraphicsContext, size: CGSize) {
    let tileDuration = max(0.001, timeRange.upperBound - timeRange.lowerBound)
    let interval = gridInterval(for: tileDuration, width: size.width)
    guard interval > 0 else { return }
    var time = ceil(timeRange.lowerBound / interval) * interval
    while time <= timeRange.upperBound {
      let position = CGFloat((time - timeRange.lowerBound) / tileDuration) * size.width
      var path = Path()
      path.move(to: CGPoint(x: position, y: 0))
      path.addLine(to: CGPoint(x: position, y: size.height))
      context.stroke(path, with: .color(.secondary.opacity(0.14)), lineWidth: 1)
      context.draw(
        Text(TimeText.format(time)).font(.caption2).foregroundStyle(.secondary),
        at: CGPoint(x: position + 4, y: 9),
        anchor: .topLeading
      )
      time += interval
    }
  }

  private func drawWaveform(context: GraphicsContext, size: CGSize) {
    guard !samples.isEmpty, coverageDuration > 0 else { return }
    let coveredStart = min(max(0, timeRange.lowerBound), coverageDuration)
    let coveredEnd = min(max(coveredStart, timeRange.upperBound), coverageDuration)
    guard coveredEnd > coveredStart else { return }

    let lowerIndex = min(
      samples.count - 1,
      max(0, Int(floor(coveredStart / coverageDuration * Double(samples.count))))
    )
    let upperIndex = min(
      samples.count,
      max(lowerIndex + 1, Int(ceil(coveredEnd / coverageDuration * Double(samples.count))))
    )
    let tileDuration = max(0.001, timeRange.upperBound - timeRange.lowerBound)
    let startX = CGFloat((coveredStart - timeRange.lowerBound) / tileDuration) * size.width
    let endX = CGFloat((coveredEnd - timeRange.lowerBound) / tileDuration) * size.width
    let waveformWidth = max(1, endX - startX)
    let reduced = decimated(
      sampleRange: lowerIndex..<upperIndex,
      maximumCount: max(1, Int(waveformWidth.rounded(.up)))
    )
    drawEnvelope(
      reduced.map(\.rms),
      context: context,
      size: size,
      xOffset: startX,
      width: waveformWidth,
      amplitudeScale: 0.34,
      color: RingtoneStudioPalette.waveformCyan.opacity(0.28)
    )
    drawEnvelope(
      reduced.map(\.peak),
      context: context,
      size: size,
      xOffset: startX,
      width: waveformWidth,
      amplitudeScale: 0.43,
      color: RingtoneStudioPalette.waveformIndigo.opacity(0.72)
    )
  }

  private func drawEnvelope(
    _ values: [Float],
    context: GraphicsContext,
    size: CGSize,
    xOffset: CGFloat,
    width: CGFloat,
    amplitudeScale: CGFloat,
    color: Color
  ) {
    guard !values.isEmpty else { return }
    let center = size.height / 2
    let amplitude = max(12, size.height * amplitudeScale)
    var path = Path()
    for (index, value) in values.enumerated() {
      let x = xOffset + CGFloat(index) / CGFloat(max(1, values.count - 1)) * width
      let y = center - CGFloat(value) * amplitude
      if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else {
        path.addLine(to: CGPoint(x: x, y: y))
      }
    }
    for (index, value) in values.enumerated().reversed() {
      let x = xOffset + CGFloat(index) / CGFloat(max(1, values.count - 1)) * width
      path.addLine(to: CGPoint(x: x, y: center + CGFloat(value) * amplitude))
    }
    path.closeSubpath()
    context.fill(path, with: .color(color))
  }

  private func decimated(
    sampleRange: Range<Int>,
    maximumCount: Int
  ) -> [WaveformSample] {
    let sourceCount = sampleRange.count
    guard sourceCount > maximumCount else { return Array(samples[sampleRange]) }
    let stride = Double(sourceCount) / Double(maximumCount)
    return (0..<maximumCount).map { column in
      let lower = sampleRange.lowerBound + Int(Double(column) * stride)
      let upper = min(
        sampleRange.upperBound,
        max(lower + 1, sampleRange.lowerBound + Int(Double(column + 1) * stride))
      )
      var peak: Float = 0
      var rmsSquares: Float = 0
      for sample in samples[lower..<upper] {
        peak = max(peak, sample.peak)
        rmsSquares += sample.rms * sample.rms
      }
      return WaveformSample(
        peak: peak,
        rms: sqrt(rmsSquares / Float(max(1, upper - lower)))
      )
    }
  }

  private func gridInterval(for visibleDuration: TimeInterval, width: CGFloat) -> TimeInterval {
    let secondsPer80Points = visibleDuration / max(1, Double(width / 80))
    return [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900]
      .first { $0 >= secondsPer80Points } ?? 1_800
  }
}
