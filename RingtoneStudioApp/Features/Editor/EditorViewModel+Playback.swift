import Foundation
import RingtoneStudioCore

extension EditorViewModel {
  func togglePlayback() {
    Task {
      if isPlaying {
        await pausePlayback()
      } else if isPlaybackPaused {
        await resumePlayback()
      } else {
        await startPlayback()
      }
    }
  }

  func startPlayback() async {
    guard let document, let selection, !isRecording, !isExporting, !isImporting else { return }
    do {
      let startTime = playhead >= selection.end - 0.001
        ? selection.start
        : min(max(playhead, selection.start), selection.end)
      try await previewPlayer.play(
        url: document.url,
        selection: selection,
        loop: loopEnabled,
        fadeInDuration: exportConfiguration.fadeInDuration,
        fadeOutDuration: exportConfiguration.fadeOutDuration
      )
      if startTime > selection.start {
        try await previewPlayer.seek(to: startTime)
      }
      isPlaying = true
      isPlaybackPaused = false
      playhead = startTime
      beginPlayheadUpdates(selection: selection)
    } catch {
      isPlaying = false
      isPlaybackPaused = false
      report(error, title: "Vorschau nicht möglich")
    }
  }

  func pausePlayback() async {
    guard isPlaying else { return }
    playbackEndTask?.cancel()
    playbackEndTask = nil
    await previewPlayer.pause()
    if let actualTime = await previewPlayer.currentTime() { playhead = actualTime }
    isPlaying = false
    isPlaybackPaused = true
  }

  func resumePlayback() async {
    guard let selection, isPlaybackPaused else { return }
    do {
      try await previewPlayer.resume()
      isPlaying = true
      isPlaybackPaused = false
      beginPlayheadUpdates(selection: selection)
    } catch {
      isPlaying = false
      isPlaybackPaused = false
      report(error, title: "Vorschau nicht möglich")
    }
  }

  func stopPlayback() async {
    seekTask?.cancel()
    seekTask = nil
    playbackEndTask?.cancel()
    playbackEndTask = nil
    await previewPlayer.stop()
    isPlaying = false
    isPlaybackPaused = false
    if let selection { playhead = selection.start }
  }

  func seek(to time: TimeInterval) {
    guard let selection, !isRecording else { return }
    let bounded = min(max(time, selection.start), selection.end)
    playhead = bounded
    guard isPlaying || isPlaybackPaused else { return }

    let shouldResumeUpdates = isPlaying
    seekTask?.cancel()
    seekTask = Task { [weak self] in
      guard let self else { return }
      do {
        try await previewPlayer.seek(to: bounded)
        guard !Task.isCancelled else { return }
        playhead = await previewPlayer.currentTime() ?? bounded
        if shouldResumeUpdates { beginPlayheadUpdates(selection: selection) }
      } catch is CancellationError {
        return
      } catch {
        report(error, title: "Abspielposition konnte nicht gesetzt werden")
      }
    }
  }

  func toggleLoop() {
    setLoopEnabled(!loopEnabled)
  }

  func setLoopEnabled(_ enabled: Bool, registersUndo: Bool = true) {
    let previous = loopEnabled
    guard previous != enabled else { return }
    if registersUndo {
      undoManager?.registerUndo(withTarget: self) { target in
        target.setLoopEnabled(previous, registersUndo: true)
      }
      undoManager?.setActionName("Wiederholung ändern")
    }
    loopEnabled = enabled
    dirtyState.markSessionChanged()
    scheduleRecoverySave()
    if isPlaying || isPlaybackPaused {
      Task {
        await stopPlayback()
        await startPlayback()
      }
    }
  }

  private func beginPlayheadUpdates(selection: TimeSelection) {
    playbackEndTask?.cancel()
    playbackEndTask = Task { [weak self] in
      guard let self else { return }
      while !Task.isCancelled {
        if let actualTime = await previewPlayer.currentTime() {
          playhead = min(max(actualTime, selection.start), selection.end)
        } else if !loopEnabled {
          playhead = selection.end
          isPlaying = false
          isPlaybackPaused = false
          return
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }
}
