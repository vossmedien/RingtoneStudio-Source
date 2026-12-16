import Foundation
import RingtoneStudioAudio
import RingtoneStudioCore

extension RingtoneEditorModel {
  func updateSelection(_ boundary: SelectionBoundary, to value: TimeInterval) {
    guard !isRemixingCapture, var selection else { return }
    activeBoundary = boundary
    switch boundary {
    case .start:
      selection.moveStart(to: value)
    case .end:
      selection.moveEnd(to: value)
    }
    applySelection(selection)
  }

  func setSelectionStart(_ value: TimeInterval) {
    updateSelection(.start, to: value)
  }

  func setSelectionEnd(_ value: TimeInterval) {
    updateSelection(.end, to: value)
  }

  func seek(to value: TimeInterval) {
    guard let selection else { return }
    let bounded = min(max(value, selection.start), selection.end)
    playhead = bounded
    guard isPlaying || isPlaybackPaused else { return }
    Task {
      do {
        try await preview.seek(to: bounded)
      } catch {
        stopPlaybackState()
      }
    }
  }

  func togglePlayback() {
    guard canPreview, let document, let selection else { return }
    if isPlaying {
      Task {
        await preview.pause()
        isPlaying = false
        isPlaybackPaused = true
        playbackTask?.cancel()
      }
      return
    }

    Task {
      do {
        try await audioSession.activatePlayback()
        if isPlaybackPaused {
          try await preview.resume()
        } else {
          try await preview.play(
            url: document.url,
            selection: selection,
            loop: loopEnabled,
            fadeInDuration: exportConfiguration.fadeInDuration,
            fadeOutDuration: exportConfiguration.fadeOutDuration
          )
          let start = min(max(playhead, selection.start), selection.end - 0.001)
          if start > selection.start {
            try await preview.seek(to: start)
          }
          playhead = start
        }
        isPlaying = true
        isPlaybackPaused = false
        startPlaybackPolling()
      } catch {
        stopPlaybackState()
        report(error, title: "Vorschau nicht möglich")
      }
    }
  }

  func jumpToSelectionStart() {
    guard let selection else { return }
    seek(to: selection.start)
  }

  func toggleLoop() {
    guard !isRemixingCapture else { return }
    loopEnabled.toggle()
    dirtyState.markSessionChanged()
    if isPlaying || isPlaybackPaused {
      Task {
        await stopPlayback()
        togglePlayback()
      }
    }
    scheduleRecoverySave()
  }

  func setFadeInEnabled(_ enabled: Bool) {
    guard !isRemixingCapture, enabled != fadeInEnabled else { return }
    exportConfiguration.fadeInDuration = enabled ? 0.5 : 0
    markExportSettingChanged()
  }

  func setFadeOutEnabled(_ enabled: Bool) {
    guard !isRemixingCapture, enabled != fadeOutEnabled else { return }
    exportConfiguration.fadeOutDuration = enabled ? 0.5 : 0
    markExportSettingChanged()
  }

  func export(_ fileType: ExportFileType) {
    guard canExport, let document, let selection else { return }
    exportTask?.cancel()
    isExporting = true
    alert = nil
    lastExport = nil
    let generation = documentGeneration
    let exportRevision = dirtyState.currentRevision
    let operationID = UUID()
    exportOperationID = operationID
    var configuration = exportConfiguration
    configuration.fileType = fileType

    exportTask = Task { [weak self] in
      guard let self else { return }
      do {
        let destination = await destinationService.destination(
          displayName: document.displayName,
          fileType: fileType
        )
        let verification = try await exporter.export(
          sourceURL: document.url,
          destinationURL: destination,
          selection: selection,
          configuration: configuration
        )
        try Task.checkCancellation()
        guard documentGeneration == generation, exportOperationID == operationID else { return }
        isExporting = false
        guard dirtyState.currentRevision == exportRevision else { return }
        lastExport = ExportedRingtone(verification: verification)
        exportConfiguration = configuration
        dirtyState.markPersisted()
        try? await recovery.clear()
      } catch is CancellationError {
        if documentGeneration == generation, exportOperationID == operationID { isExporting = false }
      } catch {
        guard documentGeneration == generation, exportOperationID == operationID else { return }
        isExporting = false
        report(error, title: "Klingelton konnte nicht erstellt werden")
      }
    }
  }

  func cancelExport() {
    exportTask?.cancel()
    exportTask = nil
    exportOperationID = UUID()
    isExporting = false
  }

  func requestCloseProject() {
    if dirtyState.isDirty {
      showsDiscardConfirmation = true
    } else {
      clearProject()
    }
  }

  func discardAndCloseProject() {
    showsDiscardConfirmation = false
    clearProject()
  }

  func persistRecoveryNow() {
    recoveryTask?.cancel()
    recoveryTask = Task { [weak self] in
      await self?.saveRecoveryIfNeeded()
    }
  }

  func report(_ error: any Error, title: String) {
    alert = RingtoneEditorAlert(title: title, message: error.localizedDescription)
  }

  func loadManagedDocument(
    _ document: AudioDocument,
    generation: UUID,
    restoredSelection: TimeSelection? = nil,
    restoredConfiguration: ExportConfiguration? = nil,
    restoredLoop: Bool? = nil
  ) async {
    guard documentGeneration == generation else { return }
    await stopPlayback()
    self.document = document
    envelope = .empty
    lastExport = nil
    analysisProgress = 0
    do {
      if let restoredSelection {
        selection = restoredSelection
      } else {
        selection = try TimeSelection.initial(for: document.duration)
      }
      playhead = selection?.start ?? 0
      if let restoredConfiguration { exportConfiguration = restoredConfiguration }
      if let restoredLoop { loopEnabled = restoredLoop }
      dirtyState.reset()
      dirtyState.markChanged()
    } catch {
      report(error, title: "Audio ist zu kurz")
      self.document = nil
      return
    }

    isAnalyzing = true
    analysisTask?.cancel()
    analysisTask = Task { [weak self] in
      guard let self else { return }
      do {
        let updates = analyzer.analyzeProgressively(
          url: document.url,
          maximumSampleCount: 16_000,
          coarseMaximumSampleCount: 1_200
        )
        for try await update in updates {
          try Task.checkCancellation()
          guard documentGeneration == generation else { return }
          envelope = update.envelope
          analysisProgress = update.progress
          isAnalyzing = !update.isFinal
        }
        if documentGeneration == generation {
          isAnalyzing = false
          scheduleRecoverySave()
        }
      } catch is CancellationError {
        if documentGeneration == generation { isAnalyzing = false }
      } catch {
        guard documentGeneration == generation else { return }
        isAnalyzing = false
        report(error, title: "Wellenform konnte nicht erstellt werden")
      }
    }
  }

  func applySelection(_ newSelection: TimeSelection) {
    guard newSelection != selection else { return }
    selection = newSelection
    playhead = min(max(playhead, newSelection.start), newSelection.end)
    dirtyState.markChanged()
    lastExport = nil
    Task { await stopPlayback() }
    scheduleRecoverySave()
  }

  func markExportSettingChanged() {
    dirtyState.markChanged()
    lastExport = nil
    Task { await stopPlayback() }
    scheduleRecoverySave()
  }

}
