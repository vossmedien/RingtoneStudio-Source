import RingtoneStudioCore
import SwiftUI

struct WaveformSelectionView: View {
  @Bindable var model: RingtoneEditorModel
  @State private var startDragOrigin: TimeInterval?
  @State private var endDragOrigin: TimeInterval?
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let duration = max(model.document?.duration ?? model.envelope.duration, 0.001)
      let selection = model.selection
      let startX = xPosition(selection?.start ?? 0, duration: duration, width: size.width)
      let endX = xPosition(selection?.end ?? 0, duration: duration, width: size.width)
      let playheadX = xPosition(model.playhead, duration: duration, width: size.width)
      let handlesOverlap = abs(endX - startX) < 54
      let handleWidth: CGFloat = handlesOverlap ? 32 : 54
      let displayedStartX = handlesOverlap ? startX - 17 : startX
      let displayedEndX = handlesOverlap ? endX + 17 : endX

      ZStack {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(Color.ringtoneWaveformCanvas)

        waveformCanvas(
          size: size,
          duration: duration,
          startX: startX,
          endX: endX,
          playheadX: playheadX
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

        timeTicks(duration: duration, size: size)

        if let selection {
          SelectionHandle(
            title: "Start",
            x: displayedStartX,
            width: size.width,
            height: size.height,
            hitWidth: handleWidth,
            value: selection.start,
            onDrag: { translation in
              if startDragOrigin == nil { startDragOrigin = selection.start }
              let origin = startDragOrigin ?? selection.start
              model.updateSelection(
                .start,
                to: origin + Double(translation / max(1, size.width)) * duration
              )
            },
            onEnded: { startDragOrigin = nil },
            onAdjust: { amount in model.updateSelection(.start, to: selection.start + amount) }
          )

          SelectionHandle(
            title: "Ende",
            x: displayedEndX,
            width: size.width,
            height: size.height,
            hitWidth: handleWidth,
            value: selection.end,
            onDrag: { translation in
              if endDragOrigin == nil { endDragOrigin = selection.end }
              let origin = endDragOrigin ?? selection.end
              model.updateSelection(
                .end,
                to: origin + Double(translation / max(1, size.width)) * duration
              )
            },
            onEnded: { endDragOrigin = nil },
            onAdjust: { amount in model.updateSelection(.end, to: selection.end + amount) }
          )
        }

        if model.isAnalyzing {
          VStack(spacing: 8) {
            ProgressView(value: model.analysisProgress)
              .tint(.ringtoneCoral)
            Text("Wellenform wird analysiert …")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(12)
          .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
          .padding(16)
          .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .stroke(
            Color.primary.opacity(contrast == .increased ? 0.42 : 0.13),
            lineWidth: contrast == .increased ? 2 : 1
          )
      }
      .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
      .onTapGesture(coordinateSpace: .local) { location in
        let time = Double(min(max(location.x, 0), size.width) / max(1, size.width)) * duration
        model.seek(to: time)
      }
    }
  }

  private func waveformCanvas(
    size: CGSize,
    duration: TimeInterval,
    startX: CGFloat,
    endX: CGFloat,
    playheadX: CGFloat
  ) -> some View {
    Canvas { context, canvasSize in
      let topInset: CGFloat = 42
      let bottomInset: CGFloat = 32
      let plotHeight = max(1, canvasSize.height - topInset - bottomInset)
      let centerY = topInset + plotHeight / 2

      if endX > startX {
        let selectionRect = CGRect(
          x: startX,
          y: topInset,
          width: endX - startX,
          height: plotHeight
        )
        context.fill(Path(selectionRect), with: .color(.ringtoneCoral.opacity(0.18)))
      }

      let samples = model.envelope.samples
      let analyzedCoverage = min(max(model.envelope.duration / duration, 0), 1)
      let columns = max(1, Int(canvasSize.width.rounded(.down)))
      for column in 0..<columns {
        let sample: WaveformSample
        if samples.isEmpty {
          let phase = Double(column) / 17
          let amplitude = Float(0.18 + abs(sin(phase)) * 0.2)
          sample = WaveformSample(peak: amplitude, rms: amplitude * 0.65)
        } else {
          let columnStart = Double(column) / Double(columns)
          guard columnStart < analyzedCoverage else { continue }
          let columnEnd = min(Double(column + 1) / Double(columns), analyzedCoverage)
          let startIndex = min(
            samples.count - 1,
            Int(columnStart / analyzedCoverage * Double(samples.count))
          )
          let endIndex = min(
            samples.count,
            max(startIndex + 1, Int(ceil(columnEnd / analyzedCoverage * Double(samples.count))))
          )
          let range = samples[startIndex..<endIndex]
          sample = WaveformSample(
            peak: range.map(\.peak).max() ?? 0,
            rms: range.map(\.rms).max() ?? 0
          )
        }
        let peak = CGFloat(max(0.035, sample.peak)) * plotHeight * 0.47
        let x = CGFloat(column) + 0.5
        var path = Path()
        path.move(to: CGPoint(x: x, y: centerY - peak))
        path.addLine(to: CGPoint(x: x, y: centerY + peak))
        let insideSelection = x >= startX && x <= endX
        context.stroke(
          path,
          with: .color(insideSelection ? Color.primary.opacity(0.68) : .ringtoneWaveform),
          lineWidth: 1
        )
      }

      var playhead = Path()
      playhead.move(to: CGPoint(x: playheadX, y: topInset))
      playhead.addLine(to: CGPoint(x: playheadX, y: topInset + plotHeight))
      context.stroke(playhead, with: .color(.ringtoneCoral), lineWidth: 1.5)

      let triangle = Path { path in
        path.move(to: CGPoint(x: playheadX - 6, y: topInset))
        path.addLine(to: CGPoint(x: playheadX + 6, y: topInset))
        path.addLine(to: CGPoint(x: playheadX, y: topInset + 8))
        path.closeSubpath()
      }
      context.fill(triangle, with: .color(.ringtoneCoral))
    }
  }

  private func timeTicks(duration: TimeInterval, size: CGSize) -> some View {
    ZStack {
      ForEach(0..<5, id: \.self) { index in
        let ratio = Double(index) / 4
        Text(IOSTimeText.format(duration * ratio, fractions: false))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .position(
            x: min(max(CGFloat(ratio) * size.width, 24), size.width - 24),
            y: 17
          )
      }
    }
    .accessibilityHidden(true)
  }

  private func xPosition(
    _ time: TimeInterval,
    duration: TimeInterval,
    width: CGFloat
  ) -> CGFloat {
    CGFloat(min(max(time / duration, 0), 1)) * width
  }
}

private struct SelectionHandle: View {
  let title: String
  let x: CGFloat
  let width: CGFloat
  let height: CGFloat
  let hitWidth: CGFloat
  let value: TimeInterval
  let onDrag: (CGFloat) -> Void
  let onEnded: () -> Void
  let onAdjust: (TimeInterval) -> Void

  var body: some View {
    VStack(spacing: 0) {
      Text(title)
        .font(.caption2.bold())
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color.ringtoneCoral, in: Capsule())
      Capsule()
        .fill(Color.ringtoneCoral)
        .frame(width: 4, height: max(44, height - 84))
      Text(IOSTimeText.format(value))
        .font(.caption2.monospacedDigit().weight(.semibold))
        .foregroundStyle(Color.ringtoneCoral)
        .padding(.top, 4)
    }
    .frame(width: hitWidth, height: height - 8, alignment: .top)
    .contentShape(Rectangle())
    .position(
      x: min(max(x, hitWidth / 2), max(hitWidth / 2, width - hitWidth / 2)),
      y: height / 2
    )
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { onDrag($0.translation.width) }
        .onEnded { _ in onEnded() }
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title)-Grenze")
    .accessibilityValue(IOSTimeText.accessible(value))
    .accessibilityHint("Nach links oder rechts ziehen, um die Grenze zu ändern")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: onAdjust(0.1)
      case .decrement: onAdjust(-0.1)
      @unknown default: break
      }
    }
  }

}
