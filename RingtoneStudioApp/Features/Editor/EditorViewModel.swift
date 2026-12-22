import AppKit
import Foundation
import Observation
import RingtoneStudioCore

@MainActor
@Observable
final class EditorViewModel {
  var document: AudioDocument?
  var envelope: WaveformEnvelope = .empty {
    didSet { waveformRevision &+= 1 }
  }
  var selection: TimeSelection?
  var activeBoundary: SelectionBoundary = .start
  var zoom = 1.0
  var playhead: TimeInterval = 0
  var loopEnabled = false
  var isPlaying = false
  var isPlaybackPaused = false
  var isAnalyzing = false
  var isImporting = false
  var analysisDuration: TimeInterval?
  var analysisProgress: Double = 0
  var isUsingCachedWaveform = false
  var analysisErrorMessage: String?

  var inputDevices: [AudioInputDevice] = []
  var isLoadingInputDevices = false
  var inputDeviceErrorMessage: String?
  var selectedInputDeviceID: UInt32?
  var permissionStates: [PermissionKind: PermissionState] = [:]
  var recordingState: RecordingState = .idle
  var recordingElapsed: TimeInterval = 0
  var liveLevel: Float = 0
  var liveSamples: [WaveformSample] = [] {
    didSet { waveformRevision &+= 1 }
  }
  private(set) var waveformRevision: UInt64 = 0

  var exportConfiguration = ExportConfiguration.standard
  var isExporting = false
  var lastExport: ExportVerification?
  var lastExportIsStale = false
  var showsIPhoneGuide = false
  var isSendingToIPhone = false
  var alert: EditorAlert?
  var pendingReplacementURL: URL?
  var showsImporter = false
  var showsRecoveryPrompt = false
  var pendingRecovery: ProjectSnapshot?
  var isContentAuthorized = false
  var pendingProjectAction: PendingProjectAction?
  var showsPendingProjectDialog = false
  var showsPendingProjectExportPanel = false

  var dirtyState = DirtyState() {
    didSet {
      guard oldValue.currentRevision != dirtyState.currentRevision else { return }
      if lastExport != nil { lastExportIsStale = true }
      lastExport = nil
      lastExportRevision = nil
    }
  }
  var stateMachine = RecordingStateMachine()
  var activeCapture: (any AudioCaptureSession)?

  @ObservationIgnored let importer: any AudioImporting
  @ObservationIgnored let waveformAnalyzer: any WaveformAnalyzing
  @ObservationIgnored let deviceProvider: any AudioDeviceProviding
  @ObservationIgnored let permissions: any PermissionProviding
  @ObservationIgnored let captureFactory: any AudioCaptureSessionCreating
  @ObservationIgnored let previewPlayer: any AudioPreviewing
  @ObservationIgnored let exporter: any AudioExporting
  @ObservationIgnored let recovery: any ProjectRecovering
  @ObservationIgnored let recordingsDirectory: URL
  /// Fertige Töne für AirDrop. Es liegt immer nur der letzte dort.
  @ObservationIgnored let iPhoneDirectory: URL
  @ObservationIgnored let airDrop: @MainActor (URL) async -> AirDropBridge.Outcome
  @ObservationIgnored var analysisTask: Task<Void, Never>?
  @ObservationIgnored var deviceTask: Task<Void, Never>?
  @ObservationIgnored var progressTask: Task<Void, Never>?
  @ObservationIgnored var playbackEndTask: Task<Void, Never>?
  @ObservationIgnored var seekTask: Task<Void, Never>?
  @ObservationIgnored var recoverySaveTask: Task<Void, Never>?
  @ObservationIgnored var recordingTask: Task<Void, Never>?
  @ObservationIgnored var recordingStopTask: Task<Void, Never>?
  @ObservationIgnored var exportTask: Task<Void, Never>?
  @ObservationIgnored var activeRecordingToken: UUID?
  @ObservationIgnored var recordingStartToken: UUID?
  @ObservationIgnored var activeStopToken: UUID?
  @ObservationIgnored var activeExportID: UUID?
  @ObservationIgnored var activeImportID: UUID?
  @ObservationIgnored var activeAnalysisID: UUID?
  @ObservationIgnored var activeDeviceObservationID: UUID?
  @ObservationIgnored var lastExportRevision: ProjectRevisionToken?
  @ObservationIgnored var continuesPendingActionAfterExport = false
  @ObservationIgnored var lastPermissionCheckElapsed: TimeInterval = -.infinity
  @ObservationIgnored var activeSourceAccess: SecurityScopedFileAccess?
  @ObservationIgnored var pendingSourceAccess: SecurityScopedFileAccess?
  @ObservationIgnored weak var undoManager: UndoManager?

  init(
    importer: any AudioImporting,
    waveformAnalyzer: any WaveformAnalyzing,
    deviceProvider: any AudioDeviceProviding,
    permissions: any PermissionProviding,
    captureFactory: any AudioCaptureSessionCreating,
    previewPlayer: any AudioPreviewing,
    exporter: any AudioExporting,
    recovery: any ProjectRecovering,
    recordingsDirectory: URL,
    airDrop: @escaping @MainActor (URL) async -> AirDropBridge.Outcome = { await AirDropBridge.send($0) }
  ) {
    self.importer = importer
    self.waveformAnalyzer = waveformAnalyzer
    self.deviceProvider = deviceProvider
    self.permissions = permissions
    self.captureFactory = captureFactory
    self.previewPlayer = previewPlayer
    self.exporter = exporter
    self.recovery = recovery
    self.recordingsDirectory = recordingsDirectory
    iPhoneDirectory = recordingsDirectory.deletingLastPathComponent()
      .appendingPathComponent("iPhone", isDirectory: true)
    self.airDrop = airDrop
  }

  deinit {
    analysisTask?.cancel()
    deviceTask?.cancel()
    progressTask?.cancel()
    playbackEndTask?.cancel()
    seekTask?.cancel()
    recoverySaveTask?.cancel()
    recordingTask?.cancel()
    recordingStopTask?.cancel()
    exportTask?.cancel()
  }

  var isRecording: Bool {
    if case .recording = recordingState { return true }
    return false
  }

  var isPreparingRecording: Bool {
    recordingState.isActive && !isRecording
  }

  var hasActiveRecordingWork: Bool {
    recordingState.isActive || recordingTask != nil || recordingStopTask != nil || activeCapture != nil
  }

  var isBusy: Bool {
    recordingState.isActive || isExporting || isAnalyzing || isImporting
  }

  var selectedInputDevice: AudioInputDevice? {
    inputDevices.first { $0.id == selectedInputDeviceID }
  }

  var canExport: Bool {
    availability(for: .export).isAvailable
  }

  var canImport: Bool {
    availability(for: .importFile).isAvailable
  }

  var canDropFile: Bool {
    availability(for: .dropFile).isAvailable
  }

  var canClearProject: Bool {
    availability(for: .clearProject).isAvailable
  }

  var canStartRecording: Bool {
    let availability = availability(for: .startRecording)
    return availability.isAvailable || availability == .blocked(.unexportedChanges)
  }

  var canEditProject: Bool {
    document != nil && !recordingState.isActive && !isExporting && !isImporting
  }

  var canTogglePlayback: Bool {
    document != nil && selection != nil && !recordingState.isActive && !isExporting
      && !isImporting && !isAnalyzing
  }

  var currentProjectRevision: ProjectRevisionToken? {
    guard let document else { return nil }
    return ProjectRevisionToken(
      documentID: document.id,
      exportRevision: dirtyState.currentRevision
    )
  }

  var isLastExportCurrent: Bool {
    lastExport != nil && lastExportRevision == currentProjectRevision
  }

  var hasPendingProjectAction: Bool {
    pendingProjectAction != nil
  }

  func availability(for operation: ProjectOperation) -> ProjectOperationAvailability {
    if isExporting { return .blocked(.exporting) }
    if isImporting { return .blocked(.importing) }
    if recordingState.isActive { return .blocked(.recording) }

    switch operation {
    case .importFile, .dropFile:
      return .available
    case .clearProject:
      return document == nil ? .blocked(.noDocument) : .available
    case .startRecording:
      if isAnalyzing { return .blocked(.analyzing) }
      if dirtyState.isDirty { return .blocked(.unexportedChanges) }
      return .available
    case .export:
      if isAnalyzing { return .blocked(.analyzing) }
      guard document != nil else { return .blocked(.noDocument) }
      guard selection != nil else { return .blocked(.noSelection) }
      return .available
    }
  }

  func operationBlockMessage(_ blocker: ProjectOperationBlocker) -> String {
    switch blocker {
    case .noDocument: "Öffne oder nimm zuerst eine Audiodatei auf."
    case .noSelection: "Lege zuerst einen gültigen Ausschnitt fest."
    case .importing: "Warte, bis die Audiodatei geöffnet wurde."
    case .analyzing: "Warte, bis die Audiodatei analysiert wurde."
    case .recording: "Beende zuerst die laufende Aufnahme."
    case .exporting: "Warte, bis der Export abgeschlossen ist, oder brich ihn ab."
    case .unexportedChanges: "Exportiere oder verwirf zuerst den aktuellen Ausschnitt."
    }
  }

  @discardableResult
  func requireAvailability(
    for operation: ProjectOperation,
    allowingUnexportedChanges: Bool = false
  ) -> Bool {
    let result = availability(for: operation)
    if result.isAvailable { return true }
    if allowingUnexportedChanges, result == .blocked(.unexportedChanges) { return true }
    if case .blocked(let blocker) = result {
      alert = EditorAlert(
        title: "Aktion gerade nicht möglich", message: operationBlockMessage(blocker))
    }
    return false
  }

  var playbackButtonTitle: String {
    if isPlaying { return "Pause" }
    if isPlaybackPaused { return "Fortsetzen" }
    return "Wiedergabe"
  }

  var playbackButtonSystemImage: String {
    isPlaying ? "pause.fill" : "play.fill"
  }

  func bootstrap() {
    #if DEBUG
      if applyUITestScenarioIfRequested() { return }
    #endif
    startDeviceObservation()
    Task { await refreshPermissions() }
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
        Task { try? await recovery.clear() }
      } else {
        Task { await loadRecoveryIfAvailable() }
      }
    #else
      Task { await loadRecoveryIfAvailable() }
    #endif
  }

  func refreshPermissions() async {
    for kind in PermissionKind.allCases {
      permissionStates[kind] = await permissions.status(for: kind)
    }
  }

  func openPermissionSettings(_ kind: PermissionKind) {
    Task { await permissions.openSystemSettings(for: kind) }
  }

  func cancelAnalysis() {
    analysisTask?.cancel()
    analysisTask = nil
    activeAnalysisID = nil
    isAnalyzing = false
  }

  func retryAnalysis() {
    guard document != nil, !isAnalyzing else { return }
    analyzeCurrentDocument()
  }

  func acknowledgeContentNotice() {
    isContentAuthorized = true
  }

  func bindUndoManager(_ undoManager: UndoManager?) {
    self.undoManager = undoManager
  }

  func report(_ error: any Error, title: String = "Aktion fehlgeschlagen") {
    guard !(error is CancellationError) else { return }
    alert = EditorAlert(title: title, message: error.localizedDescription)
  }
}

struct EditorAlert: Identifiable, Equatable {
  let id = UUID()
  let title: String
  let message: String
}
