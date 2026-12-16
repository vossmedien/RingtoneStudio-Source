import Foundation
import RingtoneStudioCore

extension EditorViewModel {
  func startDeviceObservation() {
    deviceTask?.cancel()
    let observationID = UUID()
    activeDeviceObservationID = observationID
    isLoadingInputDevices = true
    inputDeviceErrorMessage = nil
    deviceTask = Task { [weak self] in
      guard let self else { return }
      do {
        let devices = try await deviceProvider.currentInputDevices()
        guard activeDeviceObservationID == observationID else { return }
        applyDeviceUpdate(devices)
        isLoadingInputDevices = false
      } catch {
        guard activeDeviceObservationID == observationID else { return }
        isLoadingInputDevices = false
        inputDeviceErrorMessage = error.localizedDescription
        report(error, title: "Audioeingänge nicht verfügbar")
      }
      let stream = await deviceProvider.deviceUpdates()
      for await devices in stream {
        guard !Task.isCancelled, activeDeviceObservationID == observationID else { return }
        inputDeviceErrorMessage = nil
        isLoadingInputDevices = false
        applyDeviceUpdate(devices)
      }
    }
  }

  func chooseInputDevice(_ id: UInt32) {
    guard inputDevices.contains(where: { $0.id == id }) else { return }
    selectedInputDeviceID = id
  }

  func startSystemRecording() {
    requestRecording(source: .systemAudio)
  }

  func startInputRecording() {
    guard let device = selectedInputDevice else {
      alert = EditorAlert(
        title: "Kein Audioeingang",
        message: "Schließe ein Mikrofon oder Audioeingabegerät an und wähle es aus."
      )
      return
    }
    requestRecording(source: .inputDevice(device))
  }

  func stopRecording() {
    Task { await finishRecording() }
  }

  func cancelRecording() {
    Task { await cancelActiveRecording() }
  }

  func suspendActiveRecording(reason: String) {
    guard isRecording else { return }
    Task {
      await finishRecording()
      if await flushRecoveryNow() {
        alert = EditorAlert(title: "Aufnahme beendet", message: reason)
      }
    }
  }

  func launchRecording(source: AudioSource) {
    guard recordingTask == nil, recordingStopTask == nil else { return }
    guard requireAvailability(for: .startRecording) else { return }
    let token = UUID()
    activeRecordingToken = token
    recordingStartToken = token
    lastPermissionCheckElapsed = -.infinity
    recordingElapsed = 0
    liveLevel = 0
    liveSamples = []
    recordingTask = Task { [weak self] in
      await self?.beginRecording(source: source, token: token)
    }
  }

  private func requestRecording(source: AudioSource) {
    guard recordingTask == nil, recordingStopTask == nil else { return }
    guard requireAvailability(for: .startRecording, allowingUnexportedChanges: true) else {
      return
    }
    if dirtyState.isDirty {
      pendingProjectAction = .startRecording(source)
      showsPendingProjectDialog = true
      return
    }
    launchRecording(source: source)
  }

  private func beginRecording(source: AudioSource, token: UUID) async {
    defer {
      if recordingStartToken == token {
        recordingTask = nil
        recordingStartToken = nil
      }
    }
    guard activeRecordingToken == token else { return }
    await stopPlayback()
    guard !recordingState.isActive else { return }
    do {
      recordingState = try stateMachine.handle(.startRequested(source))
      if let kind = permissionKind(for: source) {
        var status = await permissions.status(for: kind)
        try Task.checkCancellation()
        guard activeRecordingToken == token else { return }
        if status == .notDetermined {
          status = await permissions.request(kind)
          try Task.checkCancellation()
          guard activeRecordingToken == token else { return }
        }
        permissionStates[kind] = status
        guard status == .granted else {
          recordingState = try stateMachine.handle(
            .permissionDenied(message: permissionMessage(for: kind)))
          activeRecordingToken = nil
          alert = EditorAlert(title: "Freigabe erforderlich", message: permissionMessage(for: kind))
          return
        }
      }
      try Task.checkCancellation()
      guard activeRecordingToken == token else { return }
      recordingState = try stateMachine.handle(.permissionGranted)
      let capture = try await captureFactory.makeSession(for: source, maximumDuration: 15 * 60)
      try Task.checkCancellation()
      guard activeRecordingToken == token else {
        await capture.cancel()
        return
      }
      activeCapture = capture
      try await capture.start()
      try Task.checkCancellation()
      guard activeRecordingToken == token else {
        await capture.cancel()
        return
      }
      let session = RecordingSession(
        id: token,
        source: source,
        maximumDuration: 15 * 60
      )
      recordingState = try stateMachine.handle(.prepared(session))
      recordingElapsed = 0
      liveLevel = 0
      liveSamples = []
      lastPermissionCheckElapsed = -.infinity
      observeProgress(from: capture, token: token)
    } catch is CancellationError {
      guard activeRecordingToken == token else { return }
      let capture = activeCapture
      activeCapture = nil
      activeRecordingToken = nil
      await capture?.cancel()
      recordingState = (try? stateMachine.handle(.cancelRequested)) ?? .cancelled(source)
    } catch {
      guard activeRecordingToken == token else { return }
      let capture = activeCapture
      activeCapture = nil
      activeRecordingToken = nil
      await capture?.cancel()
      recordingState =
        (try? stateMachine.handle(
          .failed(
            message: error.localizedDescription,
            recoverySuggestion: "Prüfe die Quelle und die Datenschutzfreigaben."
          ))) ?? .failed(RecordingFailure(source: source, message: error.localizedDescription))
      report(error, title: "Aufnahme konnte nicht gestartet werden")
    }
  }

  private func finishRecording() async {
    if let recordingStopTask {
      await recordingStopTask.value
      return
    }
    guard let capture = activeCapture, let recordingToken = activeRecordingToken else { return }
    let stopToken = UUID()
    activeStopToken = stopToken
    progressTask?.cancel()
    progressTask = nil
    activeCapture = nil
    do {
      if case .recording = recordingState {
        recordingState = try stateMachine.handle(.stopRequested)
      }
    } catch {
      recordingState =
        (try? stateMachine.handle(
          .failed(
            message: error.localizedDescription,
            recoverySuggestion: "Wähle die Quelle erneut aus."
          )))
        ?? .failed(RecordingFailure(source: capture.source, message: error.localizedDescription))
      report(error, title: "Aufnahme wurde beendet")
      activeRecordingToken = nil
      activeStopToken = nil
      await capture.cancel()
      return
    }

    let task = Task { [weak self] in
      guard let self else { return }
      await performRecordingStop(
        capture: capture,
        recordingToken: recordingToken,
        stopToken: stopToken
      )
    }
    recordingStopTask = task
    await task.value
  }

  private func performRecordingStop(
    capture: any AudioCaptureSession,
    recordingToken: UUID,
    stopToken: UUID
  ) async {
    defer {
      if activeStopToken == stopToken {
        recordingStopTask = nil
        activeStopToken = nil
      }
    }
    do {
      let result = try await capture.stop()
      try Task.checkCancellation()
      guard activeRecordingToken == recordingToken, activeStopToken == stopToken else { return }
      recordingState = try stateMachine.handle(.finished(result))
      activeRecordingToken = nil
      liveLevel = 0
      loadRecordedDocument(result)
    } catch is CancellationError {
      guard activeRecordingToken == recordingToken, activeStopToken == stopToken else { return }
      await capture.cancel()
      activeRecordingToken = nil
      recordingState =
        (try? stateMachine.handle(.cancelRequested)) ?? .cancelled(capture.source)
    } catch {
      guard activeRecordingToken == recordingToken, activeStopToken == stopToken else { return }
      activeRecordingToken = nil
      recordingState =
        (try? stateMachine.handle(
          .failed(
            message: error.localizedDescription,
            recoverySuggestion: "Wähle die Quelle erneut aus."
          )))
        ?? .failed(RecordingFailure(source: capture.source, message: error.localizedDescription))
      report(error, title: "Aufnahme wurde beendet")
    }
  }

  private func cancelActiveRecording() async {
    if let recordingStopTask {
      await recordingStopTask.value
      return
    }

    let startTask = recordingTask
    startTask?.cancel()
    progressTask?.cancel()
    progressTask = nil
    let capture = activeCapture
    activeCapture = nil
    activeRecordingToken = nil
    await capture?.cancel()
    await startTask?.value
    if recordingState.isActive {
      do {
        recordingState = try stateMachine.handle(.cancelRequested)
      } catch {
        recordingState = .failed(RecordingFailure(source: nil, message: error.localizedDescription))
      }
    }
    recordingElapsed = 0
    liveLevel = 0
    liveSamples = []
  }

  private func observeProgress(from capture: any AudioCaptureSession, token: UUID) {
    progressTask?.cancel()
    progressTask = Task { [weak self] in
      guard let self else { return }
      for await progress in capture.progress {
        guard !Task.isCancelled, activeRecordingToken == token else { return }
        recordingElapsed = progress.elapsed
        liveLevel = progress.level
        liveSamples.append(contentsOf: progress.waveformSamples)
        if liveSamples.count > 24_000 {
          liveSamples.removeFirst(liveSamples.count - 24_000)
        }
        if progress.elapsed >= 15 * 60 - 0.01 {
          await finishRecording()
          return
        }
        if let kind = permissionKind(for: capture.source),
          permissionStates[kind] == .granted,
          progress.elapsed - lastPermissionCheckElapsed >= 2
        {
          lastPermissionCheckElapsed = progress.elapsed
          let current = await permissions.status(for: kind)
          guard !Task.isCancelled, activeRecordingToken == token else { return }
          if current != .granted {
            permissionStates[kind] = current
            await finishRecording()
            alert = EditorAlert(
              title: "Freigabe entzogen",
              message: permissionMessage(for: kind)
            )
            return
          }
        }
      }
      if isRecording, activeRecordingToken == token, self.activeCapture != nil {
        await finishRecording()
      }
    }
  }

  private func applyDeviceUpdate(_ devices: [AudioInputDevice]) {
    let previous = selectedInputDeviceID
    inputDevices = devices
    if let previous, devices.contains(where: { $0.id == previous }) {
      selectedInputDeviceID = previous
    } else {
      selectedInputDeviceID = AudioInputDevice.preferred(from: devices)?.id
    }

    if case .inputDevice(let activeDevice) = activeCapture?.source,
      !devices.contains(where: { $0.id == activeDevice.id && $0.isAlive })
    {
      Task { await handleDeviceLoss() }
    }
  }

  private func handleDeviceLoss() async {
    guard isRecording else { return }
    await finishRecording()
    recordingState =
      (try? stateMachine.handle(
        .failed(
          message: "Das Audioeingabegerät wurde während der Aufnahme getrennt.",
          recoverySuggestion: "Schließe das Gerät erneut an und starte eine neue Aufnahme."
        ))) ?? .failed(RecordingFailure(source: nil, message: "Audioeingabegerät getrennt"))
    alert = EditorAlert(
      title: "Audioeingang getrennt",
      message:
        "Die Aufnahme wurde sicher beendet. Bereits aufgezeichnetes Material bleibt erhalten."
    )
  }

  private func permissionKind(for source: AudioSource) -> PermissionKind? {
    switch source {
    case .file: nil
    case .systemAudio: nil
    case .inputDevice: .microphone
    }
  }

  private func permissionMessage(for kind: PermissionKind) -> String {
    switch kind {
    case .microphone:
      "Erlaube Ringtone Studio unter Datenschutz & Sicherheit > Mikrofon den Zugriff auf Audioeingänge."
    case .screenCapture:
      "Erlaube Ringtone Studio unter Datenschutz & Sicherheit > Bildschirm- & Systemaudioaufnahme den Zugriff."
    }
  }
}
