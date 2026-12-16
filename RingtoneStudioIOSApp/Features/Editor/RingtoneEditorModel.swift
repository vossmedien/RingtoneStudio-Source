@preconcurrency import AVFoundation
import Foundation
import Observation
import RingtoneStudioAudio
import RingtoneStudioCore

struct RingtoneEditorAlert: Identifiable, Equatable {
  let id = UUID()
  let title: String
  let message: String
}

struct ExportedRingtone: Identifiable, Equatable {
  let verification: ExportVerification
  var id: URL { verification.url }
}

@MainActor
@Observable
final class RingtoneEditorModel {
  var document: AudioDocument?
  var envelope: WaveformEnvelope = .empty
  var selection: TimeSelection?
  var activeBoundary: SelectionBoundary = .start
  var playhead: TimeInterval = 0
  var loopEnabled = false
  var exportConfiguration = ExportConfiguration(
    fadeInDuration: 0.5,
    fadeOutDuration: 0.5
  )
  var dirtyState = DirtyState()

  var isImporting = false
  var isAnalyzing = false
  var analysisProgress: Double = 0
  var isPlaying = false
  var isPlaybackPaused = false
  var isExporting = false
  var showsFileImporter = false
  var showsDeviceCapture = false
  var isContentAuthorized = false
  var captureManifest: DeviceAudioCaptureManifest?
  var captureRequest = DeviceAudioCaptureRequest()
  var captureMixSession: DeviceAudioCaptureMixSession?
  var isUpdatingCaptureConfiguration = false
  var isRemixingCapture = false
  var isQAReferenceTonePrepared = false
  var isQAReferenceTonePlaying = false
  var qaReferenceToneStatus = "Referenzton wird vorbereitet"
  var alert: RingtoneEditorAlert?
  var lastExport: ExportedRingtone?
  var showsDiscardConfirmation = false

  let broadcastExtensionIdentifier = "de.vossmedien.ringtonestudio.ios.broadcast"
  let deviceCaptureAvailabilityMessage: String?

  let importer: any AudioImporting
  let inspector: AudioFileImporter
  let analyzer: any WaveformAnalyzing
  let preview: any AudioPreviewing
  let exporter: any AudioExporting
  let recovery: any ProjectRecovering
  let destinationService: ExportDestinationService
  let audioSession: IOSAudioSessionCoordinator
  let deviceCapture: DeviceAudioCaptureService?
  let recordingsDirectory: URL

  @ObservationIgnored var didBootstrap = false
  @ObservationIgnored var documentGeneration = UUID()
  @ObservationIgnored var importTask: Task<Void, Never>?
  @ObservationIgnored var analysisTask: Task<Void, Never>?
  @ObservationIgnored var playbackTask: Task<Void, Never>?
  @ObservationIgnored var exportTask: Task<Void, Never>?
  @ObservationIgnored var recoveryTask: Task<Void, Never>?
  @ObservationIgnored var captureConfigurationTask: Task<Void, Never>?
  @ObservationIgnored var captureMixTask: Task<Void, Never>?
  @ObservationIgnored var qaReferenceToneTask: Task<Void, Never>?
  @ObservationIgnored var qaReferenceTonePlayer: AVAudioPlayer?
  @ObservationIgnored var captureMixRevision = UUID()
  @ObservationIgnored var consumesCapture = false
  @ObservationIgnored var pendingCaptureSessionID: UUID?
  @ObservationIgnored var exportOperationID = UUID()
  @ObservationIgnored var lastRenderedCaptureMixSession: DeviceAudioCaptureMixSession?

  init(
    importer: any AudioImporting,
    inspector: AudioFileImporter,
    analyzer: any WaveformAnalyzing,
    preview: any AudioPreviewing,
    exporter: any AudioExporting,
    recovery: any ProjectRecovering,
    destinationService: ExportDestinationService,
    audioSession: IOSAudioSessionCoordinator,
    deviceCapture: DeviceAudioCaptureService?,
    deviceCaptureError: String?,
    recordingsDirectory: URL
  ) {
    self.importer = importer
    self.inspector = inspector
    self.analyzer = analyzer
    self.preview = preview
    self.exporter = exporter
    self.recovery = recovery
    self.destinationService = destinationService
    self.audioSession = audioSession
    self.deviceCapture = deviceCapture
    deviceCaptureAvailabilityMessage = deviceCaptureError
    self.recordingsDirectory = recordingsDirectory
  }

  deinit {
    importTask?.cancel()
    analysisTask?.cancel()
    playbackTask?.cancel()
    exportTask?.cancel()
    recoveryTask?.cancel()
    captureConfigurationTask?.cancel()
    captureMixTask?.cancel()
    qaReferenceToneTask?.cancel()
    qaReferenceTonePlayer?.stop()
  }

  var canStartDeviceCapture: Bool {
    deviceCapture != nil && isContentAuthorized && !isBusy
  }

  var isBusy: Bool {
    isImporting || isAnalyzing || isExporting || isRemixingCapture
  }

  var canPreview: Bool {
    document != nil && selection != nil && !isAnalyzing && !isExporting && !isRemixingCapture
  }

  var canExport: Bool {
    document != nil && selection != nil && !isAnalyzing && !isExporting && !isRemixingCapture
  }

  var captureIsActive: Bool {
    captureManifest?.phase == .recording || captureManifest?.phase == .paused
  }

  var showsQAReferenceTone: Bool {
    ProcessInfo.processInfo.environment["RINGTONE_STUDIO_IOS_QA_REFERENCE_TONE"] == "1"
  }

  var fadeInEnabled: Bool { exportConfiguration.fadeInDuration > 0 }
  var fadeOutEnabled: Bool { exportConfiguration.fadeOutDuration > 0 }

  func bootstrapIfNeeded() async {
    guard !didBootstrap else { return }
    didBootstrap = true
    let scenario = ProcessInfo.processInfo.environment["RINGTONE_STUDIO_IOS_UI_SCENARIO"]
    switch scenario {
    case "editor-standard":
      await resetUITestState()
      await loadUITestFixture()
    case "editor-capture-mix":
      await resetUITestState()
      await loadUITestFixture()
      configureUITestCaptureMix()
    case "source-selection":
      await resetUITestState()
      await refreshDeviceCapture()
    case "hardware-device-capture":
      await resetUITestState()
      isContentAuthorized = true
      presentDeviceCapture()
    default:
      await restoreRecoveryIfPossible()
      await refreshDeviceCapture()
    }
  }

  func requestFileImport() {
    guard !isBusy else { return }
    showsFileImporter = true
  }

  func importAudio(from url: URL) {
    importTask?.cancel()
    let generation = UUID()
    documentGeneration = generation
    isImporting = true
    alert = nil
    importTask = Task { [weak self] in
      guard let self else { return }
      do {
        let imported = try await importer.inspect(url: url)
        try Task.checkCancellation()
        guard documentGeneration == generation else { return }
        isImporting = false
        await loadManagedDocument(imported, generation: generation)
      } catch is CancellationError {
        if documentGeneration == generation { isImporting = false }
      } catch {
        guard documentGeneration == generation else { return }
        isImporting = false
        report(error, title: "Datei konnte nicht geöffnet werden")
      }
    }
  }

  func presentDeviceCapture() {
    guard deviceCapture != nil else {
      alert = RingtoneEditorAlert(
        title: "Audioaufnahme nicht verfügbar",
        message: deviceCaptureAvailabilityMessage
          ?? "App Group und Broadcast-Extension sind nicht verfügbar."
      )
      return
    }
    guard isContentAuthorized else {
      alert = RingtoneEditorAlert(
        title: "Nutzungsrecht bestätigen",
        message: "Bestätige zuerst, dass du den aufgenommenen Inhalt verwenden darfst."
      )
      return
    }
    Task {
      await audioSession.deactivate()
      do {
        try await deviceCapture?.prepareForNewCapture(request: captureRequest)
        captureManifest = try await deviceCapture?.snapshot()
        showsDeviceCapture = true
      } catch {
        report(error, title: "Audioaufnahme konnte nicht vorbereitet werden")
      }
    }
  }

  func selectCaptureMode(_ mode: DeviceAudioCaptureMode) {
    guard mode != captureRequest.mode, !captureIsActive else { return }
    captureConfigurationTask?.cancel()
    captureConfigurationTask = Task { [weak self] in
      guard let self else { return }
      isUpdatingCaptureConfiguration = true
      defer { isUpdatingCaptureConfiguration = false }

      if mode.includesMicrophone {
        let isGranted = await audioSession.requestRecordPermission()
        guard !Task.isCancelled else { return }
        guard isGranted else {
          alert = RingtoneEditorAlert(
            title: "Mikrofon nicht freigegeben",
            message:
              "Ohne Mikrofonfreigabe bleibt „Nur Geräteaudio“ verfügbar. Du kannst die Freigabe später in den iOS-Einstellungen ändern."
          )
          return
        }
      }

      let request = DeviceAudioCaptureRequest(mode: mode)
      do {
        try await deviceCapture?.updateCaptureRequest(request)
        guard !Task.isCancelled else { return }
        captureRequest = request
      } catch {
        report(error, title: "Aufnahmemodus konnte nicht geändert werden")
      }
    }
  }

  func setCaptureGain(_ value: Float, for source: DeviceAudioCaptureSource) {
    guard !captureIsActive else { return }
    var deviceGain = captureRequest.deviceAudioGain
    var microphoneGain = captureRequest.microphoneGain
    let boundedValue = min(max(value, 0), 1)
    switch source {
    case .deviceAudio:
      deviceGain = boundedValue
      if captureRequest.mode == .combined {
        microphoneGain = min(microphoneGain, 1 - boundedValue)
      }
    case .microphone:
      microphoneGain = boundedValue
      if captureRequest.mode == .combined {
        deviceGain = min(deviceGain, 1 - boundedValue)
      }
    }
    let request = DeviceAudioCaptureRequest(
      mode: captureRequest.mode,
      deviceAudioGain: deviceGain,
      microphoneGain: microphoneGain
    )
    captureRequest = request
    captureConfigurationTask?.cancel()
    captureConfigurationTask = Task { [weak self] in
      guard let self else { return }
      do {
        try await deviceCapture?.updateCaptureRequest(request)
      } catch is CancellationError {
        return
      } catch {
        report(error, title: "Mixpegel konnte nicht gespeichert werden")
      }
    }
  }

  func setEditorCaptureGain(_ value: Float, for source: DeviceAudioCaptureSource) {
    guard !isExporting, !isRemixingCapture, var session = captureMixSession,
      let sourceIndex = session.sources.firstIndex(where: { $0.source == source }),
      session.sources[sourceIndex].isAvailable
    else {
      return
    }
    let boundedValue = min(max(value, 0), 1)
    session.sources[sourceIndex].gain = boundedValue
    if session.mode == .combined,
      let otherIndex = session.sources.firstIndex(where: { $0.source != source }),
      session.sources[otherIndex].isAvailable
    {
      session.sources[otherIndex].gain = min(
        session.sources[otherIndex].gain,
        1 - boundedValue
      )
    }
    captureMixSession = session
    scheduleCaptureRemix()
  }

  func toggleEditorCaptureMute(_ source: DeviceAudioCaptureSource) {
    guard !isExporting, !isRemixingCapture, var session = captureMixSession,
      let sourceIndex = session.sources.firstIndex(where: { $0.source == source }),
      session.sources[sourceIndex].isAvailable
    else {
      return
    }
    session.sources[sourceIndex].isMuted.toggle()
    if session.sources[sourceIndex].isMuted, session.soloSource == source {
      session.soloSource = nil
    }
    captureMixSession = session
    scheduleCaptureRemix(immediately: true)
  }

  func toggleEditorCaptureSolo(_ source: DeviceAudioCaptureSource) {
    guard !isExporting, !isRemixingCapture, var session = captureMixSession,
      let sourceIndex = session.sources.firstIndex(where: { $0.source == source }),
      session.sources[sourceIndex].isAvailable
    else {
      return
    }
    if session.soloSource == source {
      session.soloSource = nil
    } else {
      session.sources[sourceIndex].isMuted = false
      session.soloSource = source
    }
    captureMixSession = session
    scheduleCaptureRemix(immediately: true)
  }

  func refreshDeviceCapture() async {
    guard let deviceCapture else { return }
    do {
      let snapshot = try await deviceCapture.snapshot()
      captureManifest = snapshot
      if snapshot?.phase == .recording || snapshot?.phase == .paused,
        let request = snapshot?.request
      {
        captureRequest = request
      } else {
        captureRequest = try await deviceCapture.captureRequest()
      }
      guard snapshot?.phase == .finished, !consumesCapture,
        snapshot?.sessionID != pendingCaptureSessionID
      else {
        if snapshot?.phase == .failed, let message = snapshot?.message, showsDeviceCapture {
          alert = RingtoneEditorAlert(title: "Keine verwendbare Aufnahme", message: message)
        }
        return
      }
      guard !dirtyState.isDirty else {
        // Keep the completed capture in the shared store. Replacing a project
        // here would discard its only recoverable edits without consent.
        if !showsDeviceCapture {
          alert = RingtoneEditorAlert(
            title: "Aufnahme bereit",
            message: "Eine abgeschlossene Systemaufnahme wartet. Schließe oder exportiere erst die aktuelle Bearbeitung; die Aufnahme bleibt erhalten."
          )
        }
        return
      }
      consumesCapture = true
      defer { consumesCapture = false }
      let captured = try await deviceCapture.consumeFinishedCapture()
      captureManifest = try await deviceCapture.snapshot()
      showsDeviceCapture = false
      let generation = UUID()
      documentGeneration = generation
      captureMixSession = captured.mixSession
      lastRenderedCaptureMixSession = captured.mixSession
      pendingCaptureSessionID = captured.sessionID
      await loadManagedDocument(captured.document, generation: generation)
    } catch DeviceAudioCaptureStoreError.noFinishedCapture {
      return
    } catch {
      if showsDeviceCapture {
        report(error, title: "Aufnahme konnte nicht übernommen werden")
      }
    }
  }

  func prepareQAReferenceTone() async {
    guard showsQAReferenceTone, !isQAReferenceTonePrepared else { return }
    qaReferenceToneStatus = "Referenzton wird vorbereitet"
    do {
      guard
        let url = Bundle.main.url(forResource: "e2e-sine-62s", withExtension: "wav")
      else {
        throw QAReferenceToneError.missingFixture
      }
      try await audioSession.activatePlayback()
      let player = try AVAudioPlayer(contentsOf: url)
      player.numberOfLoops = 0
      player.volume = 1
      guard player.prepareToPlay() else {
        throw QAReferenceToneError.couldNotPrepare
      }
      qaReferenceTonePlayer = player
      isQAReferenceTonePrepared = true
      qaReferenceToneStatus = "Referenzton bereit"
    } catch {
      qaReferenceTonePlayer = nil
      isQAReferenceTonePrepared = false
      qaReferenceToneStatus = "Vorbereitung fehlgeschlagen"
      await audioSession.deactivate()
      report(error, title: "Referenzton konnte nicht vorbereitet werden")
    }
  }

  func toggleQAReferenceTone() {
    guard showsQAReferenceTone else { return }
    if isQAReferenceTonePlaying {
      stopQAReferenceTone()
      return
    }
    guard isQAReferenceTonePrepared, let player = qaReferenceTonePlayer else { return }

    qaReferenceToneTask?.cancel()
    qaReferenceToneTask = Task { [weak self] in
      guard let self else { return }
      player.currentTime = 0
      guard player.play() else {
        qaReferenceToneStatus = "Wiedergabe fehlgeschlagen"
        alert = RingtoneEditorAlert(
          title: "Referenzton konnte nicht abgespielt werden",
          message: QAReferenceToneError.couldNotStart.localizedDescription
        )
        return
      }
      isQAReferenceTonePlaying = true
      qaReferenceToneStatus = "Referenzton läuft"
      try? await Task.sleep(for: .seconds(8.2))
      guard !Task.isCancelled else { return }
      player.stop()
      player.currentTime = 0
      isQAReferenceTonePlaying = false
      qaReferenceToneStatus = "Referenzton bereit"
    }
  }

  func stopQAReferenceTone() {
    qaReferenceToneTask?.cancel()
    qaReferenceToneTask = nil
    qaReferenceTonePlayer?.stop()
    qaReferenceTonePlayer?.currentTime = 0
    isQAReferenceTonePlaying = false
    qaReferenceToneStatus = "Referenzton bereit"
  }

  func releaseQAReferenceTone() {
    qaReferenceToneTask?.cancel()
    qaReferenceToneTask = nil
    qaReferenceTonePlayer?.stop()
    qaReferenceTonePlayer = nil
    isQAReferenceTonePlaying = false
    isQAReferenceTonePrepared = false
    qaReferenceToneStatus = "Referenzton wird vorbereitet"
    Task {
      await audioSession.deactivate()
    }
  }

}

private enum QAReferenceToneError: LocalizedError {
  case missingFixture
  case couldNotPrepare
  case couldNotStart

  var errorDescription: String? {
    switch self {
    case .missingFixture:
      "Die lokale QA-Audiodatei wurde nicht ins App-Bundle kopiert."
    case .couldNotPrepare:
      "Die lokale QA-Audiodatei konnte nicht für die Wiedergabe vorbereitet werden."
    case .couldNotStart:
      "iOS hat die vorbereitete lokale Wiedergabe nicht gestartet."
    }
  }
}
