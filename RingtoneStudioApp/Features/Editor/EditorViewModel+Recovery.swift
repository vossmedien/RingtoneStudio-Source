import Foundation
import RingtoneStudioCore

extension EditorViewModel {
  func scheduleRecoverySave() {
    recoverySaveTask?.cancel()
    let expectedRevision = currentProjectRevision
    recoverySaveTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled, let self, currentProjectRevision == expectedRevision else { return }
      _ = await persistRecoverySnapshot(expectedRevision: expectedRevision)
    }
  }

  func loadRecoveryIfAvailable() async {
    do {
      guard let snapshot = try await recovery.load() else {
        try await recovery.cleanOrphanedTemporaryFiles(keeping: [])
        return
      }
      let keep = snapshot.temporaryRecordingRelativePath.map { Set([$0]) } ?? []
      try await recovery.cleanOrphanedTemporaryFiles(keeping: keep)
      pendingRecovery = snapshot
      showsRecoveryPrompt = true
    } catch {
      report(error, title: "Wiederherstellung nicht möglich")
    }
  }

  func restorePendingRecovery() {
    guard let snapshot = pendingRecovery else { return }
    pendingRecovery = nil
    showsRecoveryPrompt = false
    Task { await restore(snapshot) }
  }

  func discardPendingRecovery() {
    showsRecoveryPrompt = false
    let snapshot = pendingRecovery
    Task { [weak self] in
      guard let self else { return }
      do {
        try await recovery.clear()
        try await recovery.cleanOrphanedTemporaryFiles(keeping: [])
        if pendingRecovery == snapshot { pendingRecovery = nil }
      } catch {
        if pendingRecovery == nil { pendingRecovery = snapshot }
        report(error, title: "Wiederherstellung konnte nicht verworfen werden")
      }
    }
  }

  @discardableResult
  func flushRecoveryNow() async -> Bool {
    recoverySaveTask?.cancel()
    recoverySaveTask = nil
    return await persistRecoverySnapshot(expectedRevision: currentProjectRevision)
  }

  @discardableResult
  private func persistRecoverySnapshot(
    expectedRevision: ProjectRevisionToken?
  ) async -> Bool {
    guard dirtyState.isDirty, let document, let selection else {
      do {
        try await recovery.clear()
        return true
      } catch {
        report(error, title: "Wiederherstellung konnte nicht bereinigt werden")
        return false
      }
    }
    guard currentProjectRevision == expectedRevision else { return false }
    do {
      let bookmark: Data?
      let recordingPath: String?
      if document.isTemporaryRecording {
        bookmark = nil
        recordingPath = document.url.lastPathComponent
      } else {
        bookmark = try document.url.bookmarkData(
          options: [.withSecurityScope],
          includingResourceValuesForKeys: nil,
          relativeTo: nil
        )
        recordingPath = nil
      }
      let snapshot = ProjectSnapshot(
        sourceBookmark: bookmark,
        temporaryRecordingRelativePath: recordingPath,
        displayName: document.displayName,
        sourceDuration: document.duration,
        selection: selection,
        exportConfiguration: exportConfiguration,
        loopEnabled: loopEnabled
      )
      guard !Task.isCancelled, currentProjectRevision == expectedRevision else { return false }
      try await recovery.save(snapshot)
      return true
    } catch {
      report(error, title: "Wiederherstellung konnte nicht gesichert werden")
      return false
    }
  }

  private func restore(_ snapshot: ProjectSnapshot) async {
    guard requireAvailability(for: .importFile) else { return }
    let requestID = UUID()
    let startingRevision = currentProjectRevision
    activeImportID = requestID
    isImporting = true
    do {
      let url: URL
      if let path = snapshot.temporaryRecordingRelativePath {
        guard path == URL(fileURLWithPath: path).lastPathComponent else {
          throw RecoveryError.invalidPath
        }
        url = recordingsDirectory.appendingPathComponent(path, isDirectory: false)
      } else if let bookmark = snapshot.sourceBookmark {
        var stale = false
        url = try URL(
          resolvingBookmarkData: bookmark,
          options: [.withSecurityScope],
          relativeTo: nil,
          bookmarkDataIsStale: &stale
        )
        guard !stale else { throw RecoveryError.staleBookmark }
      } else {
        throw RecoveryError.missingSource
      }

      let access = SecurityScopedFileAccess(url: url)
      let inspected = try await importer.inspect(url: url)
      try Task.checkCancellation()
      guard activeImportID == requestID, currentProjectRevision == startingRevision else {
        finishImport(requestID)
        return
      }
      activeSourceAccess = access
      if snapshot.temporaryRecordingRelativePath != nil {
        document = AudioDocument(
          id: inspected.id,
          url: inspected.url,
          displayName: snapshot.displayName,
          duration: inspected.duration,
          sampleRate: inspected.sampleRate,
          channelCount: inspected.channelCount,
          isTemporaryRecording: true,
          createdAt: inspected.createdAt
        )
      } else {
        document = inspected
      }
      selection =
        snapshot.selection.sourceDuration == inspected.duration
        ? snapshot.selection
        : try TimeSelection.initial(for: inspected.duration)
      exportConfiguration = snapshot.exportConfiguration
      loopEnabled = snapshot.loopEnabled
      playhead = selection?.start ?? 0
      analysisErrorMessage = nil
      dirtyState.markChanged()
      analyzeRestoredDocument()
      finishImport(requestID)
    } catch is CancellationError {
      finishImport(requestID)
    } catch {
      if activeImportID == requestID {
        report(error, title: "Projekt konnte nicht wiederhergestellt werden")
      }
      finishImport(requestID)
      pendingRecovery = snapshot
    }
  }

  private func analyzeRestoredDocument() {
    guard let document else { return }
    analysisTask?.cancel()
    let analysisID = UUID()
    activeAnalysisID = analysisID
    isAnalyzing = true
    analysisProgress = 0
    isUsingCachedWaveform = false
    analysisErrorMessage = nil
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
          if update.isFinal { isAnalyzing = false }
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
}

enum RecoveryError: LocalizedError {
  case invalidPath
  case staleBookmark
  case missingSource

  var errorDescription: String? {
    switch self {
    case .invalidPath: "Der temporäre Aufnahmepfad ist ungültig."
    case .staleBookmark: "Die ursprüngliche Datei wurde verschoben. Bitte wähle sie erneut aus."
    case .missingSource: "Die ursprüngliche Audioquelle fehlt."
    }
  }
}
