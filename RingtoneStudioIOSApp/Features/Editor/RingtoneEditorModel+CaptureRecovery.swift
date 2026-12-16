import Foundation
import RingtoneStudioAudio
import RingtoneStudioCore

extension RingtoneEditorModel {
  func scheduleCaptureRemix(immediately: Bool = false) {
    guard !isExporting, let session = captureMixSession, let deviceCapture else { return }
    captureMixTask?.cancel()
    isRemixingCapture = true
    let revision = UUID()
    captureMixRevision = revision
    captureMixTask = Task { [weak self] in
      guard let self else { return }
      do {
        if !immediately {
          try await Task.sleep(for: .milliseconds(180))
        }
        try Task.checkCancellation()
        guard captureMixRevision == revision else { return }
        analysisTask?.cancel()
        await stopPlayback()

        let preservedSelection = selection
        let preservedConfiguration = exportConfiguration
        let preservedLoop = loopEnabled
        let remixed = try await deviceCapture.remixCapture(session)
        try Task.checkCancellation()
        guard captureMixRevision == revision else { return }

        let generation = UUID()
        documentGeneration = generation
        await loadManagedDocument(
          remixed,
          generation: generation,
          restoredSelection: preservedSelection,
          restoredConfiguration: preservedConfiguration,
          restoredLoop: preservedLoop
        )
        guard captureMixRevision == revision else { return }
        lastRenderedCaptureMixSession = session
        isRemixingCapture = false
        scheduleRecoverySave()
      } catch is CancellationError {
        if captureMixRevision == revision { isRemixingCapture = false }
      } catch {
        guard captureMixRevision == revision else { return }
        captureMixSession = lastRenderedCaptureMixSession
        isRemixingCapture = false
        report(error, title: "Spuren konnten nicht neu gemischt werden")
      }
    }
  }

  func startPlaybackPolling() {
    playbackTask?.cancel()
    playbackTask = Task { [weak self] in
      guard let self else { return }
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(40))
        guard !Task.isCancelled else { return }
        if let currentTime = await preview.currentTime() {
          playhead = currentTime
        } else {
          stopPlaybackState()
          await audioSession.deactivate()
          return
        }
      }
    }
  }

  func stopPlayback() async {
    playbackTask?.cancel()
    playbackTask = nil
    await preview.stop()
    await audioSession.deactivate()
    stopPlaybackState()
  }

  func stopPlaybackState() {
    playbackTask?.cancel()
    playbackTask = nil
    isPlaying = false
    isPlaybackPaused = false
  }

  func scheduleRecoverySave() {
    recoveryTask?.cancel()
    recoveryTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      await self?.saveRecoveryIfNeeded()
    }
  }

  func saveRecoveryIfNeeded() async {
    guard dirtyState.isDirty, let document, let selection,
      document.isTemporaryRecording,
      document.url.deletingLastPathComponent().standardizedFileURL
        == recordingsDirectory.standardizedFileURL
    else {
      return
    }
    let snapshot = ProjectSnapshot(
      sourceBookmark: nil,
      temporaryRecordingRelativePath: document.url.lastPathComponent,
      displayName: document.displayName,
      sourceDuration: document.duration,
      selection: selection,
      exportConfiguration: exportConfiguration,
      loopEnabled: loopEnabled,
      captureMix: captureMixRecoverySnapshot()
    )
    do {
      try await recovery.save(snapshot)
      if let pendingCaptureSessionID {
        try await deviceCapture?.acknowledgeImportedCapture(sessionID: pendingCaptureSessionID)
        self.pendingCaptureSessionID = nil
        captureManifest = try await deviceCapture?.snapshot()
      }
    } catch {
      // The shared capture remains intact until the recovery record exists.
      return
    }
  }

  func restoreRecoveryIfPossible() async {
    do {
      guard let snapshot = try await recovery.load() else {
        try await recovery.cleanOrphanedTemporaryFiles(keeping: [])
        return
      }
      guard let fileName = snapshot.temporaryRecordingRelativePath,
        fileName == URL(fileURLWithPath: fileName).lastPathComponent
      else {
        try await recovery.clear()
        try await recovery.cleanOrphanedTemporaryFiles(keeping: [])
        return
      }
      let url = recordingsDirectory.appendingPathComponent(fileName, isDirectory: false)
        .standardizedFileURL
      let prefix =
        recordingsDirectory.path.hasSuffix("/")
        ? recordingsDirectory.path : recordingsDirectory.path + "/"
      guard url.path.hasPrefix(prefix) else {
        try await recovery.clear()
        try await recovery.cleanOrphanedTemporaryFiles(keeping: [])
        return
      }
      let retainedFiles = Set([fileName]).union(
        snapshot.captureMix?.sources.compactMap(\.relativePath) ?? []
      )
      try await recovery.cleanOrphanedTemporaryFiles(keeping: retainedFiles)
      let inspected = try await inspector.inspect(url: url)
      let document = AudioDocument(
        url: inspected.url,
        displayName: snapshot.displayName,
        duration: inspected.duration,
        sampleRate: inspected.sampleRate,
        channelCount: inspected.channelCount,
        isTemporaryRecording: true,
        createdAt: inspected.createdAt
      )
      let generation = UUID()
      documentGeneration = generation
      captureMixSession = restoreCaptureMix(snapshot.captureMix, document: document)
      lastRenderedCaptureMixSession = captureMixSession
      await loadManagedDocument(
        document,
        generation: generation,
        restoredSelection: snapshot.selection,
        restoredConfiguration: snapshot.exportConfiguration,
        restoredLoop: snapshot.loopEnabled
      )
    } catch is CancellationError {
      return
    } catch {
      // I/O can be transient while iOS restores the app. Preserve the snapshot
      // and managed recording for the next launch or an explicit discard.
      alert = RingtoneEditorAlert(
        title: "Wiederherstellung ausstehend",
        message: "Die ungesicherte Aufnahme bleibt erhalten und wird beim nächsten Start erneut versucht."
      )
    }
  }

  func captureMixRecoverySnapshot() -> CaptureMixRecoverySnapshot? {
    guard let session = captureMixSession,
      session.masterURL.lastPathComponent == document?.url.lastPathComponent,
      session.masterURL.deletingLastPathComponent().standardizedFileURL
        == recordingsDirectory.standardizedFileURL
    else {
      return nil
    }
    guard session.sources.allSatisfy({ source in
      guard let url = source.audioURL else { return true }
      return url.deletingLastPathComponent().standardizedFileURL
        == recordingsDirectory.standardizedFileURL
    }) else {
      return nil
    }
    let sources = session.sources.map { source in
      CaptureMixRecoverySource(
        sourceIdentifier: source.source.rawValue,
        relativePath: source.audioURL?.lastPathComponent,
        firstTimestamp: source.firstTimestamp,
        gain: source.gain,
        isMuted: source.isMuted
      )
    }
    guard sources.allSatisfy({
      guard let relativePath = $0.relativePath else { return true }
      return managedRecordingURL(for: relativePath) != nil
    }) else {
      return nil
    }
    return CaptureMixRecoverySnapshot(
      modeIdentifier: session.mode.rawValue,
      masterRelativePath: session.masterURL.lastPathComponent,
      sources: sources,
      soloSourceIdentifier: session.soloSource?.rawValue
    )
  }

  func restoreCaptureMix(
    _ snapshot: CaptureMixRecoverySnapshot?,
    document: AudioDocument
  ) -> DeviceAudioCaptureMixSession? {
    guard let snapshot,
      snapshot.masterRelativePath == document.url.lastPathComponent,
      let mode = DeviceAudioCaptureMode(rawValue: snapshot.modeIdentifier),
      snapshot.sources.count == Set(snapshot.sources.map(\.sourceIdentifier)).count
    else {
      return nil
    }
    let sources = snapshot.sources.compactMap { source -> DeviceAudioCaptureMixSource? in
      guard let kind = DeviceAudioCaptureSource(rawValue: source.sourceIdentifier) else {
        return nil
      }
      let url: URL?
      if let relativePath = source.relativePath {
        url = managedRecordingURL(for: relativePath)
      } else {
        url = nil
      }
      return DeviceAudioCaptureMixSource(
        source: kind,
        audioURL: url,
        firstTimestamp: source.firstTimestamp,
        gain: source.gain,
        isMuted: source.isMuted
      )
    }
    guard sources.count == snapshot.sources.count else { return nil }
    return DeviceAudioCaptureMixSession(
      mode: mode,
      masterURL: document.url,
      displayName: document.displayName,
      startedAt: document.createdAt,
      sources: sources,
      soloSource: snapshot.soloSourceIdentifier.flatMap(DeviceAudioCaptureSource.init(rawValue:))
    )
  }

  func managedRecordingURL(for relativePath: String) -> URL? {
    guard relativePath == URL(fileURLWithPath: relativePath).lastPathComponent else {
      return nil
    }
    let url = recordingsDirectory.appendingPathComponent(relativePath, isDirectory: false)
      .standardizedFileURL
    guard url.deletingLastPathComponent().standardizedFileURL
      == recordingsDirectory.standardizedFileURL,
      FileManager.default.fileExists(atPath: url.path)
    else {
      return nil
    }
    return url
  }

  func clearProject() {
    importTask?.cancel()
    analysisTask?.cancel()
    exportTask?.cancel()
    recoveryTask?.cancel()
    captureMixTask?.cancel()
    qaReferenceToneTask?.cancel()
    qaReferenceToneTask = nil
    qaReferenceTonePlayer?.stop()
    qaReferenceTonePlayer = nil
    isQAReferenceTonePrepared = false
    isQAReferenceTonePlaying = false
    qaReferenceToneStatus = "Referenzton wird vorbereitet"
    let mixSession = captureMixSession
    captureMixSession = nil
    lastRenderedCaptureMixSession = nil
    pendingCaptureSessionID = nil
    captureMixRevision = UUID()
    isRemixingCapture = false
    Task {
      await stopPlayback()
      if let mixSession {
        try? await deviceCapture?.removeManagedMixSources(mixSession)
      }
    }
    if let document, document.isTemporaryRecording,
      document.url.deletingLastPathComponent().standardizedFileURL
        == recordingsDirectory.standardizedFileURL
    {
      try? FileManager.default.removeItem(at: document.url)
    }
    documentGeneration = UUID()
    document = nil
    envelope = .empty
    selection = nil
    playhead = 0
    lastExport = nil
    dirtyState.reset()
    isAnalyzing = false
    isImporting = false
    isExporting = false
    try? FileManager.default.createDirectory(
      at: recordingsDirectory,
      withIntermediateDirectories: true
    )
    Task { try? await recovery.clear() }
  }

  func loadUITestFixture() async {
    guard let url = Bundle.main.url(forResource: "e2e-sine-62s", withExtension: "wav") else {
      alert = RingtoneEditorAlert(
        title: "UI-Test-Fixture fehlt",
        message: "e2e-sine-62s.wav wurde nicht ins App-Bundle kopiert."
      )
      return
    }
    importAudio(from: url)
    await importTask?.value
    if let selection {
      playhead = min(selection.end, 18.24)
    }
  }

  func configureUITestCaptureMix() {
    guard let document else { return }
    let fileManager = FileManager.default
    let deviceURL = recordingsDirectory.appendingPathComponent(
      "ui-test-device-\(UUID().uuidString).wav",
      isDirectory: false
    )
    let microphoneURL = recordingsDirectory.appendingPathComponent(
      "ui-test-microphone-\(UUID().uuidString).wav",
      isDirectory: false
    )
    do {
      try fileManager.copyItem(at: document.url, to: deviceURL)
      try fileManager.copyItem(at: document.url, to: microphoneURL)
      captureMixSession = DeviceAudioCaptureMixSession(
        mode: .combined,
        masterURL: document.url,
        displayName: document.displayName,
        startedAt: document.createdAt,
        sources: [
          DeviceAudioCaptureMixSource(
            source: .deviceAudio,
            audioURL: deviceURL,
            firstTimestamp: 0,
            gain: 0.5
          ),
          DeviceAudioCaptureMixSource(
            source: .microphone,
            audioURL: microphoneURL,
            firstTimestamp: 0.25,
            gain: 0.5
          ),
        ]
      )
    } catch {
      try? fileManager.removeItem(at: deviceURL)
      try? fileManager.removeItem(at: microphoneURL)
      report(error, title: "UI-Test-Mix konnte nicht vorbereitet werden")
    }
  }

  func resetUITestState() async {
    // UI tests run in the shipping app bundle on hardware. They may prepare
    // local fixtures, but must never clear a user's recovery or ReplayKit data.
    captureRequest = DeviceAudioCaptureRequest(mode: .deviceAudio)
  }

}
