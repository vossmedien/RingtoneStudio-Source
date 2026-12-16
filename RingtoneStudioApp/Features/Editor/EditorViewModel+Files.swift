import Foundation
import RingtoneStudioCore

extension EditorViewModel {
  func requestImport() {
    guard requireAvailability(for: .importFile) else { return }
    showsImporter = true
  }

  func receiveImportedURL(_ url: URL) {
    guard requireAvailability(for: .dropFile) else { return }
    let access = SecurityScopedFileAccess(url: url)
    if dirtyState.isDirty {
      pendingReplacementURL = url
      pendingSourceAccess = access
      pendingProjectAction = .replaceFile(url: url, access: access)
      showsPendingProjectDialog = true
    } else {
      Task { await open(url: url, access: access) }
    }
  }

  func confirmPendingReplacement() {
    discardChangesAndPerformPendingProjectAction()
  }

  func discardPendingReplacement() {
    cancelPendingProjectAction()
  }

  func requestExportForPendingProjectAction() {
    guard pendingProjectAction != nil else { return }
    showsPendingProjectDialog = false
    guard dirtyState.isDirty else {
      Task { await performPendingProjectAction(discardingChanges: false) }
      return
    }
    continuesPendingActionAfterExport = true
    showsPendingProjectExportPanel = true
  }

  func cancelPendingProjectActionExport() {
    showsPendingProjectExportPanel = false
    continuesPendingActionAfterExport = false
    cancelPendingProjectAction()
  }

  func discardChangesAndPerformPendingProjectAction() {
    showsPendingProjectDialog = false
    Task { await performPendingProjectAction(discardingChanges: true) }
  }

  func cancelPendingProjectAction() {
    pendingProjectAction = nil
    pendingReplacementURL = nil
    pendingSourceAccess = nil
    showsPendingProjectDialog = false
    showsPendingProjectExportPanel = false
    continuesPendingActionAfterExport = false
  }

  @discardableResult
  func open(
    url: URL,
    access: SecurityScopedFileAccess? = nil
  ) async -> Bool {
    guard requireAvailability(for: .importFile) else { return false }
    let requestID = UUID()
    let startingRevision = currentProjectRevision
    activeImportID = requestID
    isImporting = true
    await stopPlayback()
    cancelAnalysis()
    do {
      let inspected = try await importer.inspect(url: url)
      let inspectedSelection = try TimeSelection.initial(for: inspected.duration)
      try Task.checkCancellation()
      guard activeImportID == requestID else { return false }
      guard currentProjectRevision == startingRevision else {
        alert = EditorAlert(
          title: "Öffnen abgebrochen",
          message:
            "Das aktuelle Projekt wurde während des Öffnens geändert. Die gewählte Datei wurde nicht übernommen."
        )
        finishImport(requestID)
        return false
      }
      // Do not replace the in-memory project or mark it clean while its durable
      // recovery record could not be removed.
      recoverySaveTask?.cancel()
      recoverySaveTask = nil
      do {
        try await recovery.clear()
      } catch {
        if dirtyState.isDirty { scheduleRecoverySave() }
        report(error, title: "Projektwechsel konnte nicht vorbereitet werden")
        finishImport(requestID)
        return false
      }
      installDocument(inspected, selection: inspectedSelection)
      activeSourceAccess = access
      analyzeCurrentDocument()
      dirtyState.reset()
      finishImport(requestID)
      return true
    } catch is CancellationError {
      finishImport(requestID)
      return false
    } catch {
      if activeImportID == requestID {
        report(error, title: "Datei kann nicht geöffnet werden")
      }
      finishImport(requestID)
      return false
    }
  }

  func clearProject() {
    guard requireAvailability(for: .clearProject) else { return }
    if dirtyState.isDirty {
      pendingProjectAction = .clearProject
      showsPendingProjectDialog = true
      return
    }
    Task { await resetProjectAndRecovery() }
  }

  func setSelectionStart(_ value: TimeInterval) {
    guard var selection else { return }
    selection.moveStart(to: value)
    updateSelection(selection, actionName: "Auswahlbeginn ändern")
  }

  func setSelectionEnd(_ value: TimeInterval) {
    guard var selection else { return }
    selection.moveEnd(to: value)
    updateSelection(selection, actionName: "Auswahlende ändern")
  }

  func setSelectionDuration(_ value: TimeInterval) {
    guard var selection else { return }
    selection.setDuration(value)
    updateSelection(selection, actionName: "Auswahldauer ändern")
  }

  func nudgeSelection(direction: Int, step: KeyboardStep) {
    guard var selection else { return }
    selection.nudge(activeBoundary, by: Double(direction) * step.seconds)
    updateSelection(selection, actionName: "Auswahl verschieben")
  }

  @discardableResult
  func setSelection(start: TimeInterval, end: TimeInterval) -> Bool {
    guard let document else { return false }
    do {
      let updated = try TimeSelection(
        start: start,
        end: end,
        sourceDuration: document.duration
      )
      updateSelection(updated, actionName: "Auswahl festlegen")
      return true
    } catch {
      report(error, title: "Ungültiger Ausschnitt")
      return false
    }
  }

  func updateSelection(
    _ updated: TimeSelection,
    actionName: String = "Auswahl ändern",
    registersUndo: Bool = true
  ) {
    guard !isExporting, !isImporting, !recordingState.isActive,
      let previous = selection, previous != updated
    else { return }
    if registersUndo {
      undoManager?.registerUndo(withTarget: self) { target in
        target.updateSelection(previous, actionName: actionName, registersUndo: true)
      }
      undoManager?.setActionName(actionName)
    }
    selection = updated
    playhead = min(max(playhead, updated.start), updated.end)
    if isPlaying || isPlaybackPaused {
      Task { await stopPlayback() }
    }
    dirtyState.markChanged()
    scheduleRecoverySave()
  }

  func setExportConfiguration(
    _ configuration: ExportConfiguration,
    actionName: String = "Exporteinstellungen ändern",
    registersUndo: Bool = true
  ) {
    let previous = exportConfiguration
    guard previous != configuration, !isExporting, !isImporting, !recordingState.isActive else {
      return
    }
    if registersUndo {
      undoManager?.registerUndo(withTarget: self) { target in
        target.setExportConfiguration(previous, actionName: actionName, registersUndo: true)
      }
      undoManager?.setActionName(actionName)
    }
    exportConfiguration = configuration
    dirtyState.markChanged()
    scheduleRecoverySave()
  }

  func setFadeInEnabled(_ enabled: Bool) {
    var configuration = exportConfiguration
    configuration.fadeInDuration = enabled ? 0.02 : 0
    setExportConfiguration(configuration, actionName: "Fade-in ändern")
  }

  func setFadeOutEnabled(_ enabled: Bool) {
    var configuration = exportConfiguration
    configuration.fadeOutDuration = enabled ? 0.02 : 0
    setExportConfiguration(configuration, actionName: "Fade-out ändern")
  }

  private func setDocument(_ document: AudioDocument) throws {
    let initialSelection = try TimeSelection.initial(for: document.duration)
    installDocument(document, selection: initialSelection)
  }

  private func installDocument(
    _ document: AudioDocument,
    selection initialSelection: TimeSelection
  ) {
    undoManager?.removeAllActions()
    self.document = document
    selection = initialSelection
    playhead = 0
    envelope = .empty
    analysisErrorMessage = nil
    liveSamples = []
    lastExport = nil
    lastExportIsStale = false
  }

  func loadRecordedDocument(_ document: AudioDocument) {
    do {
      try setDocument(document)
      dirtyState.markChanged()
      analyzeCurrentDocument()
      scheduleRecoverySave()
    } catch {
      report(error, title: "Aufnahme ist zu kurz")
    }
  }

  func analyzeCurrentDocument() {
    guard let document else { return }
    analysisTask?.cancel()
    let analysisID = UUID()
    activeAnalysisID = analysisID
    isAnalyzing = true
    analysisDuration = nil
    analysisProgress = 0
    isUsingCachedWaveform = false
    analysisErrorMessage = nil
    let started = ContinuousClock.now
    analysisTask = Task { [weak self] in
      guard let self else { return }
      do {
        let updates = waveformAnalyzer.analyzeProgressively(
          url: document.url,
          maximumSampleCount: 24_000,
          coarseMaximumSampleCount: 2_000
        )
        for try await update in updates {
          guard !Task.isCancelled,
            activeAnalysisID == analysisID,
            self.document?.id == document.id
          else { return }
          envelope = update.envelope
          analysisProgress = update.progress
          isUsingCachedWaveform = update.source == .cache
          if update.isFinal {
            let elapsed = started.duration(to: ContinuousClock.now).components
            analysisDuration = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            isAnalyzing = false
          }
        }
      } catch is CancellationError {
        if activeAnalysisID == analysisID { isAnalyzing = false }
      } catch {
        if activeAnalysisID == analysisID {
          isAnalyzing = false
          analysisErrorMessage = error.localizedDescription
        }
      }
    }
  }

  @discardableResult
  private func resetProjectAndRecovery() async -> Bool {
    cancelAnalysis()
    invalidateActiveImport()
    await stopPlayback()
    recoverySaveTask?.cancel()
    recoverySaveTask = nil
    do {
      try await recovery.clear()
    } catch {
      if dirtyState.isDirty { scheduleRecoverySave() }
      report(error, title: "Projekt konnte nicht verworfen werden")
      return false
    }
    document = nil
    selection = nil
    envelope = .empty
    analysisProgress = 0
    isUsingCachedWaveform = false
    analysisErrorMessage = nil
    liveSamples = []
    dirtyState.reset()
    lastExport = nil
    lastExportIsStale = false
    lastExportRevision = nil
    activeSourceAccess = nil
    return true
  }

  func finishImport(_ requestID: UUID) {
    guard activeImportID == requestID else { return }
    activeImportID = nil
    isImporting = false
  }

  func performPendingProjectAction(discardingChanges: Bool) async {
    guard let action = pendingProjectAction else { return }
    pendingProjectAction = nil
    pendingReplacementURL = nil
    pendingSourceAccess = nil
    showsPendingProjectDialog = false
    showsPendingProjectExportPanel = false
    continuesPendingActionAfterExport = false

    switch action {
    case .replaceFile(let url, let access):
      _ = await open(url: url, access: access)
    case .clearProject:
      await resetProjectAndRecovery()
    case .startRecording(let source):
      if discardingChanges, !(await resetProjectAndRecovery()) { return }
      launchRecording(source: source)
    }
  }

  var requiresLifecycleDecision: Bool {
    dirtyState.isDirty || recordingState.isActive || isExporting
  }

  var requiresWindowCloseCoordination: Bool {
    document != nil || recordingState.isActive || isExporting || isImporting || isAnalyzing
      || isPlaying || isPlaybackPaused || pendingProjectAction != nil
  }

  var requiresApplicationTerminationCoordination: Bool {
    requiresLifecycleDecision || isImporting || isAnalyzing || pendingProjectAction != nil
  }

  func prepareCurrentMaterialForLifecycleExport() async -> Bool {
    let documentBeforeRecording = document?.id
    let mustInstallRecording = hasActiveRecordingWork
    if recordingState.isActive || recordingTask != nil || recordingStopTask != nil {
      if isRecording || recordingStopTask != nil {
        stopRecording()
      } else {
        cancelRecording()
      }
      guard await waitForRecordingLifecycleCompletion() else { return false }
    }

    if mustInstallRecording, document?.id == documentBeforeRecording {
      alert = EditorAlert(
        title: "Aufnahme konnte nicht verwendet werden",
        message: "Die neue Aufnahme wurde nicht erfolgreich übernommen. Das Fenster bleibt geöffnet, damit nichts verloren geht."
      )
      return false
    }

    invalidateActiveImport()
    cancelAnalysis()
    analysisErrorMessage = nil
    await stopPlayback()

    guard document != nil, selection != nil else {
      alert = EditorAlert(
        title: "Nichts zu exportieren",
        message: "Die Aufnahme wurde noch nicht gestartet oder enthält kein verwendbares Audio."
      )
      return false
    }
    return true
  }

  @discardableResult
  func discardProjectForLifecycleTransition() async -> Bool {
    cancelPendingProjectAction()

    if recordingState.isActive || recordingTask != nil || recordingStopTask != nil {
      cancelRecording()
      guard await waitForRecordingLifecycleCompletion() else { return false }
    }

    if isExporting {
      guard await cancelExportForLifecycleTransition() else { return false }
    }

    return await resetProjectAndRecovery()
  }

  func cancelTransientWorkForTermination() async {
    cancelPendingProjectAction()
    invalidateActiveImport()
    cancelAnalysis()
    analysisErrorMessage = nil
    await stopPlayback()
  }

  private func waitForRecordingLifecycleCompletion() async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while recordingState.isActive || recordingTask != nil || recordingStopTask != nil
      || activeCapture != nil
    {
      guard ContinuousClock.now < deadline else {
        alert = EditorAlert(
          title: "Aufnahme wird noch beendet",
          message: "Die Audioquelle hat das Beenden nicht rechtzeitig bestätigt. Das Fenster bleibt geöffnet, damit kein Material verloren geht."
        )
        return false
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return true
  }

  private func invalidateActiveImport() {
    activeImportID = nil
    isImporting = false
  }
}

enum PendingProjectAction {
  case replaceFile(url: URL, access: SecurityScopedFileAccess)
  case clearProject
  case startRecording(AudioSource)
}
