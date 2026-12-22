import Foundation
import RingtoneStudioAudio
import RingtoneStudioCore
import XCTest

@testable import RingtoneStudioApp

@MainActor
final class TimeTextTests: XCTestCase {
  func testFractionalFormattingCarriesIntoNextMinuteAndRemainsParseable() throws {
    let text = TimeText.format(59.999, fractions: true)

    XCTAssertEqual(text, "01:00.00")
    XCTAssertEqual(try XCTUnwrap(TimeText.parse(text)), 60, accuracy: 0.000_001)
  }

  func testFractionalFormattingKeepsValueBelowMinuteCarryThreshold() throws {
    let text = TimeText.format(59.994, fractions: true)

    XCTAssertEqual(text, "00:59.99")
    XCTAssertEqual(try XCTUnwrap(TimeText.parse(text)), 59.99, accuracy: 0.000_001)
  }

  func testFractionalFormattingCarriesAcrossHourBoundary() throws {
    let text = TimeText.format(3_599.999, fractions: true)

    XCTAssertEqual(text, "60:00.00")
    XCTAssertEqual(try XCTUnwrap(TimeText.parse(text)), 3_600, accuracy: 0.000_001)
  }
}

@MainActor
final class EditorViewModelStateTests: XCTestCase {
  func testConcurrentRecordingStopRequestsStopCaptureExactlyOnce() async throws {
    let capture = ControlledCapture(source: .systemAudio)
    let model = makeModel(captureFactory: CaptureFactoryStub(capture: capture))

    model.startSystemRecording()
    try await waitUntil { model.isRecording }

    model.stopRecording()
    model.stopRecording()
    model.stopRecording()
    try await waitUntil { await capture.stopCallCount == 1 }
    await capture.releaseStop()
    try await waitUntil {
      if case .completed = model.recordingState { return true }
      return false
    }

    let stopCallCount = await capture.stopCallCount
    XCTAssertEqual(stopCallCount, 1)
    XCTAssertNil(model.recordingStopTask)
    XCTAssertNotNil(model.document)
  }

  func testRecordingPermissionTimerResetsForEverySession() async throws {
    let device = AudioInputDevice(
      id: 42,
      name: "Test microphone",
      isDefault: true,
      channelCount: 1,
      nominalSampleRate: 48_000
    )
    let capture = ControlledCapture(source: .inputDevice(device))
    let model = makeModel(captureFactory: CaptureFactoryStub(capture: capture))
    model.inputDevices = [device]
    model.selectedInputDeviceID = device.id
    model.lastPermissionCheckElapsed = 812

    model.startInputRecording()
    try await waitUntil { model.isRecording }

    XCTAssertEqual(model.lastPermissionCheckElapsed, -.infinity)
    model.cancelRecording()
    try await waitUntil { !model.recordingState.isActive }
  }

  func testDelayedPermissionCallbackFromOldSessionCannotMutateNewRecording() async throws {
    let device = AudioInputDevice(
      id: 43,
      name: "Session isolation microphone",
      isDefault: true,
      channelCount: 1,
      nominalSampleRate: 48_000
    )
    let oldCapture = ControlledCapture(source: .inputDevice(device), documentName: "Old")
    let newCapture = ControlledCapture(source: .inputDevice(device), documentName: "New")
    let factory = SequenceCaptureFactory(captures: [oldCapture, newCapture])
    let permissions = DelayedOldSessionPermissions()
    let model = makeModel(captureFactory: factory, permissions: permissions)
    model.inputDevices = [device]
    model.selectedInputDeviceID = device.id

    model.startInputRecording()
    try await waitUntil { model.isRecording }
    let oldToken = try XCTUnwrap(model.activeRecordingToken)

    await oldCapture.emitProgress(elapsed: 2, level: 0.4)
    try await waitUntil { await permissions.statusCallCount == 2 }

    model.cancelRecording()
    try await waitUntil { !model.recordingState.isActive && model.activeRecordingToken == nil }
    model.startInputRecording()
    try await waitUntil { model.isRecording && model.activeRecordingToken != oldToken }
    let newToken = try XCTUnwrap(model.activeRecordingToken)

    await permissions.releaseDelayedStatus(as: .denied)
    try await Task.sleep(for: .milliseconds(100))

    let unexpectedNewStopCount = await newCapture.stopCallCount
    XCTAssertEqual(unexpectedNewStopCount, 0)
    XCTAssertEqual(model.activeRecordingToken, newToken)
    XCTAssertTrue(model.isRecording)
    XCTAssertEqual(model.permissionStates[.microphone], .granted)
    XCTAssertNil(model.alert)

    // Ensure a failing assertion cannot strand a deliberately delayed stop task.
    await newCapture.releaseStop()
    model.cancelRecording()
    try await Task.sleep(for: .milliseconds(50))
  }

  func testSecondSequentialRecordingStopsSafelyWhenPermissionIsRevoked() async throws {
    let device = AudioInputDevice(
      id: 44,
      name: "Sequential microphone",
      isDefault: true,
      channelCount: 1,
      nominalSampleRate: 48_000
    )
    let firstCapture = ControlledCapture(
      source: .inputDevice(device),
      documentName: "First Recording"
    )
    let secondCapture = ControlledCapture(
      source: .inputDevice(device),
      documentName: "Second Recording"
    )
    let factory = SequenceCaptureFactory(captures: [firstCapture, secondCapture])
    let permissions = ScriptedPermissions(statuses: [.granted, .granted, .denied])
    let model = makeModel(captureFactory: factory, permissions: permissions)
    model.inputDevices = [device]
    model.selectedInputDeviceID = device.id

    model.startInputRecording()
    try await waitUntil { model.isRecording }
    model.stopRecording()
    try await waitUntil { await firstCapture.stopCallCount == 1 }
    await firstCapture.releaseStop()
    try await waitUntil {
      if case .completed = model.recordingState { return true }
      return false
    }
    XCTAssertEqual(model.document?.displayName, "First Recording")

    // A successful export between recordings makes the current project clean.
    model.dirtyState.markPersisted()
    model.startInputRecording()
    try await waitUntil {
      let makeCallCount = await factory.makeCallCount
      return model.isRecording && makeCallCount == 2
    }

    await secondCapture.emitProgress(elapsed: 2, level: 0.5)
    try await waitUntil { await secondCapture.stopCallCount == 1 }
    await secondCapture.releaseStop()
    try await waitUntil {
      if case .completed = model.recordingState { return model.alert?.title == "Freigabe entzogen" }
      return false
    }

    let firstStopCallCount = await firstCapture.stopCallCount
    let secondStopCallCount = await secondCapture.stopCallCount
    XCTAssertEqual(firstStopCallCount, 1)
    XCTAssertEqual(secondStopCallCount, 1)
    XCTAssertEqual(model.document?.displayName, "Second Recording")
    XCTAssertEqual(model.permissionStates[.microphone], .denied)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testSelectionChangeSupportsUndoAndRedo() throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Undo Selection")
    let original = try TimeSelection(start: 2, end: 12, sourceDuration: document.duration)
    let updated = try TimeSelection(start: 8, end: 28, sourceDuration: document.duration)
    model.document = document
    model.selection = original
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    model.bindUndoManager(undoManager)

    undoManager.beginUndoGrouping()
    XCTAssertTrue(model.setSelection(start: updated.start, end: updated.end))
    undoManager.endUndoGrouping()
    XCTAssertEqual(model.selection, updated)

    undoManager.undo()
    XCTAssertEqual(model.selection, original)

    undoManager.redo()
    XCTAssertEqual(model.selection, updated)
  }

  func testFadeValuesSupportUndoAndRedo() throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Undo Fades")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    let original = model.exportConfiguration
    var updated = original
    updated.fadeInDuration = 0.35
    updated.fadeOutDuration = 0.6
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    model.bindUndoManager(undoManager)

    undoManager.beginUndoGrouping()
    model.setExportConfiguration(updated, actionName: "Fades ändern")
    undoManager.endUndoGrouping()
    XCTAssertEqual(model.exportConfiguration.fadeInDuration, 0.35)
    XCTAssertEqual(model.exportConfiguration.fadeOutDuration, 0.6)

    undoManager.undo()
    XCTAssertEqual(model.exportConfiguration.fadeInDuration, original.fadeInDuration)
    XCTAssertEqual(model.exportConfiguration.fadeOutDuration, original.fadeOutDuration)

    undoManager.redo()
    XCTAssertEqual(model.exportConfiguration.fadeInDuration, 0.35)
    XCTAssertEqual(model.exportConfiguration.fadeOutDuration, 0.6)
  }

  func testExportResultCannotCleanAProjectEditedWhileExportWasRunning() async throws {
    let exporter = ControlledExporter()
    let model = makeModel(exporter: exporter)
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    let startingRevision = model.currentProjectRevision

    model.export(to: URL(fileURLWithPath: "/tmp/stale-export.m4r"), as: .ringtone)
    try await waitUntil { await exporter.callCount == 1 }
    // Public edit commands are intentionally gated while exporting. Mutating the
    // revision directly models a late callback or future operation that changed
    // project state after the exporter captured its token.
    model.dirtyState.markChanged()
    await exporter.release()
    try await waitUntil { !model.isExporting }

    XCTAssertNotEqual(model.currentProjectRevision, startingRevision)
    XCTAssertTrue(model.dirtyState.isDirty)
    XCTAssertNil(model.lastExport)
    XCTAssertEqual(model.alert?.title, "Export nicht mehr aktuell")
  }

  func testCancellationDoesNotPublishAnExportResult() async throws {
    let exporter = ControlledExporter()
    let model = makeModel(exporter: exporter)
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.export(to: URL(fileURLWithPath: "/tmp/cancelled-export.m4r"), as: .ringtone)
    try await waitUntil { await exporter.callCount == 1 }
    model.cancelExport()
    await exporter.release()
    try await waitUntil { !model.isExporting }

    XCTAssertNil(model.lastExport)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testCancellationAfterAtomicPublishStillCommitsExportState() async throws {
    let destination = FileManager.default.temporaryDirectory.appendingPathComponent(
      "published-then-cancelled-\(UUID().uuidString).m4r"
    )
    defer { try? FileManager.default.removeItem(at: destination) }
    let model = makeModel(exporter: PublishedThenCancelledExporter())
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    XCTAssertTrue(model.export(to: destination, as: .ringtone))
    try await waitUntil { !model.isExporting }

    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(model.lastExport?.url, destination)
    XCTAssertTrue(model.isLastExportCurrent)
    XCTAssertFalse(model.lastExportIsStale)
    XCTAssertFalse(model.dirtyState.isDirty)
    XCTAssertNil(model.alert)
  }

  func testPublishedExportIsInvalidatedByNextExportRelevantEdit() async throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.export(to: URL(fileURLWithPath: "/tmp/current-export.m4r"), as: .ringtone)
    try await waitUntil { model.lastExport != nil }
    XCTAssertTrue(model.isLastExportCurrent)

    model.setSelectionEnd(11)

    XCTAssertNil(model.lastExport)
    XCTAssertTrue(model.lastExportIsStale)
    XCTAssertFalse(model.isLastExportCurrent)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testSendingToIPhoneSkipsSavePanelAndPersistsOnlyAfterConfirmation() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("iphone-handoff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var outcomes: [AirDropBridge.Outcome] = [.failed, .closed]
    var sent: [URL] = []
    let model = makeModel(
      exporter: WritingExporter(),
      recordingsDirectory: root.appendingPathComponent("Recordings", isDirectory: true),
      airDrop: { url in
        sent.append(url)
        return outcomes.removeFirst()
      }
    )
    let document = makeDocument(id: UUID(), name: "Marimba am See")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.sendToIPhone()
    try await waitUntil { sent.count == 1 && !model.isSendingToIPhone }
    XCTAssertEqual(sent.first?.pathExtension, "m4a")
    XCTAssertEqual(
      sent.first?.deletingLastPathComponent().standardizedFileURL, model.iPhoneDirectory.standardizedFileURL)
    XCTAssertTrue(model.dirtyState.isDirty, "AirDrop allein darf das Projekt nicht als gesichert zählen")
    XCTAssertFalse(model.showsIPhoneGuide)

    model.sendToIPhone()
    try await waitUntil { model.showsIPhoneGuide }
    XCTAssertEqual(sent.count, 2)
    XCTAssertEqual(sent[0], sent[1])
    XCTAssertTrue(model.dirtyState.isDirty, "macOS meldet auch einen Abbruch als geteilt")

    model.confirmIPhoneTransfer()
    XCTAssertFalse(model.showsIPhoneGuide)
    XCTAssertFalse(model.dirtyState.isDirty)
    XCTAssertNil(model.alert)
  }

  func testUnavailableAirDropExplainsWhatToDo() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("iphone-handoff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = makeModel(
      exporter: WritingExporter(),
      recordingsDirectory: root.appendingPathComponent("Recordings", isDirectory: true),
      airDrop: { _ in .unavailable }
    )
    let document = makeDocument(id: UUID(), name: "Ton")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 5, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.sendToIPhone()
    try await waitUntil { model.alert != nil }
    XCTAssertEqual(model.alert?.title, "AirDrop ist gerade nicht verfügbar")
    XCTAssertTrue(model.dirtyState.isDirty)
    XCTAssertFalse(model.showsIPhoneGuide)
  }

  func testFadeChangeInvalidatesCurrentExportAndMarksProjectDirty() async throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Fade Revision")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.export(to: URL(fileURLWithPath: "/tmp/fade-current-export.m4r"), as: .ringtone)
    try await waitUntil { model.lastExport != nil }
    let exportedRevision = model.currentProjectRevision
    XCTAssertTrue(model.isLastExportCurrent)
    XCTAssertFalse(model.dirtyState.isDirty)

    model.setFadeInEnabled(false)

    XCTAssertEqual(model.exportConfiguration.fadeInDuration, 0)
    XCTAssertNotEqual(model.currentProjectRevision, exportedRevision)
    XCTAssertNil(model.lastExport)
    XCTAssertTrue(model.lastExportIsStale)
    XCTAssertFalse(model.isLastExportCurrent)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testImportResultIsRejectedWhenStartingRevisionChanged() async throws {
    let replacement = makeDocument(id: UUID(), name: "Replacement")
    let importer = ControlledImporter(result: replacement)
    let model = makeModel(importer: importer)
    let original = makeDocument(id: UUID(), name: "Original")
    model.document = original
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: original.duration)

    let importTask = Task {
      await model.open(url: URL(fileURLWithPath: "/tmp/replacement.wav"))
    }
    try await waitUntil { await importer.callCount == 1 }
    // Editing controls are disabled while an import is in flight; a revision
    // change still has to protect against asynchronous callbacks from older work.
    model.dirtyState.markChanged()
    await importer.release()

    let imported = await importTask.value
    XCTAssertFalse(imported)
    XCTAssertEqual(model.document?.id, original.id)
    XCTAssertEqual(model.alert?.title, "Öffnen abgebrochen")
  }

  func testOldWaveformAnalysisCannotOverwriteSecondImport() async throws {
    let analyzer = ControlledProgressiveAnalyzer()
    let model = makeModel(waveformAnalyzer: analyzer)
    let firstURL = URL(fileURLWithPath: "/tmp/First Analysis.wav")
    let secondURL = URL(fileURLWithPath: "/tmp/Second Analysis.wav")
    let firstEnvelope = WaveformEnvelope(
      samples: [WaveformSample(peak: 0.15, rms: 0.05)],
      duration: 60,
      sampleRate: 48_000,
      sourceFrameCount: 2_880_000
    )
    let secondEnvelope = WaveformEnvelope(
      samples: [WaveformSample(peak: 0.9, rms: 0.4)],
      duration: 60,
      sampleRate: 48_000,
      sourceFrameCount: 2_880_000
    )

    let openedFirst = await model.open(url: firstURL)
    XCTAssertTrue(openedFirst)
    try await waitUntil { await analyzer.hasRequest(for: firstURL) }
    let openedSecond = await model.open(url: secondURL)
    XCTAssertTrue(openedSecond)
    try await waitUntil { await analyzer.hasRequest(for: secondURL) }

    await analyzer.emitFinal(secondEnvelope, for: secondURL)
    try await waitUntil { model.envelope == secondEnvelope && !model.isAnalyzing }
    await analyzer.emitFinal(firstEnvelope, for: firstURL)
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(model.document?.url, secondURL)
    XCTAssertEqual(model.envelope, secondEnvelope)
    XCTAssertEqual(model.analysisProgress, 1)
    XCTAssertFalse(model.isAnalyzing)
    XCTAssertNil(model.analysisErrorMessage)
  }

  func testReceiveImportedURLCannotMutateProjectDuringRecordingOrExport() async throws {
    let replacement = makeDocument(id: UUID(), name: "Blocked Replacement")
    let importer = ControlledImporter(result: replacement)
    let original = makeDocument(id: UUID(), name: "Protected Project")
    let originalSelection = try TimeSelection(start: 1, end: 11, sourceDuration: original.duration)
    let recordingModel = makeModel(importer: importer)
    recordingModel.document = original
    recordingModel.selection = originalSelection
    recordingModel.dirtyState.markChanged()
    let recordingRevision = recordingModel.currentProjectRevision
    recordingModel.recordingState = .recording(RecordingSession(source: .systemAudio))

    recordingModel.receiveImportedURL(URL(fileURLWithPath: "/tmp/recording-drop.wav"))

    XCTAssertEqual(recordingModel.document?.id, original.id)
    XCTAssertEqual(recordingModel.selection, originalSelection)
    XCTAssertEqual(recordingModel.currentProjectRevision, recordingRevision)
    XCTAssertNil(recordingModel.pendingReplacementURL)
    XCTAssertNil(recordingModel.pendingProjectAction)
    XCTAssertFalse(recordingModel.isImporting)
    XCTAssertEqual(recordingModel.alert?.title, "Aktion gerade nicht möglich")

    let exporter = ControlledExporter()
    let exportModel = makeModel(importer: importer, exporter: exporter)
    exportModel.document = original
    exportModel.selection = originalSelection
    exportModel.dirtyState.markChanged()
    let exportRevision = exportModel.currentProjectRevision
    exportModel.export(to: URL(fileURLWithPath: "/tmp/blocked-import-export.m4r"), as: .ringtone)
    try await waitUntil { await exporter.callCount == 1 }

    exportModel.receiveImportedURL(URL(fileURLWithPath: "/tmp/export-drop.wav"))

    XCTAssertEqual(exportModel.document?.id, original.id)
    XCTAssertEqual(exportModel.selection, originalSelection)
    XCTAssertEqual(exportModel.currentProjectRevision, exportRevision)
    XCTAssertNil(exportModel.pendingReplacementURL)
    XCTAssertNil(exportModel.pendingProjectAction)
    XCTAssertFalse(exportModel.isImporting)
    XCTAssertEqual(exportModel.alert?.title, "Aktion gerade nicht möglich")
    let importCallCount = await importer.callCount
    XCTAssertEqual(importCallCount, 0)

    await exporter.release()
    try await waitUntil { !exportModel.isExporting }
  }

  func testReportingSystemPickerCancellationDoesNotPublishAlert() {
    let model = makeModel()

    model.report(CancellationError(), title: "Dateiauswahl fehlgeschlagen")

    XCTAssertNil(model.alert)
  }

  func testLoopIsSessionStateAndDoesNotInvalidateCleanExportState() throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)

    model.toggleLoop()

    XCTAssertTrue(model.loopEnabled)
    XCTAssertFalse(model.dirtyState.isDirty)
    XCTAssertEqual(model.dirtyState.sessionRevision, 1)
  }

  func testCentralOperationAvailabilityBlocksEveryOperationDuringRecordingAndExport() throws {
    let model = makeModel()
    XCTAssertEqual(model.availability(for: .export), .blocked(.noDocument))

    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)

    model.recordingState = .recording(RecordingSession(source: .systemAudio))
    for operation in ProjectOperation.allCases {
      XCTAssertEqual(model.availability(for: operation), .blocked(.recording))
    }
    XCTAssertFalse(model.canImport)
    XCTAssertFalse(model.canDropFile)
    XCTAssertFalse(model.canClearProject)
    XCTAssertFalse(model.canStartRecording)
    XCTAssertFalse(model.canExport)
    XCTAssertFalse(model.canEditProject)

    model.recordingState = .idle
    model.isExporting = true

    for operation in ProjectOperation.allCases {
      XCTAssertEqual(model.availability(for: operation), .blocked(.exporting))
    }
    XCTAssertFalse(model.canImport)
    XCTAssertFalse(model.canDropFile)
    XCTAssertFalse(model.canClearProject)
    XCTAssertFalse(model.canStartRecording)
    XCTAssertFalse(model.canExport)
    XCTAssertFalse(model.canEditProject)
  }

  func testDirtyProjectTransitionUsesDedicatedThreeWayDialogState() throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()

    model.clearProject()

    XCTAssertTrue(model.hasPendingProjectAction)
    XCTAssertTrue(model.showsPendingProjectDialog)
    XCTAssertNil(model.alert)

    model.requestExportForPendingProjectAction()

    XCTAssertTrue(model.hasPendingProjectAction)
    XCTAssertFalse(model.showsPendingProjectDialog)
    XCTAssertTrue(model.showsPendingProjectExportPanel)

    model.cancelPendingProjectActionExport()
    XCTAssertFalse(model.hasPendingProjectAction)
  }

  func testValidDragSelectionUsesSingleValidatedMutationAPI() throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)

    XCTAssertTrue(model.setSelection(start: 12, end: 31))
    XCTAssertEqual(model.selection?.start, 12)
    XCTAssertEqual(model.selection?.end, 31)
    XCTAssertFalse(model.setSelection(start: 10, end: 10.5))
    XCTAssertEqual(model.selection?.start, 12)
    XCTAssertEqual(model.alert?.title, "Ungültiger Ausschnitt")
  }

  func testPendingProjectActionIsClearedWhenItsExportIsCancelled() async throws {
    let exporter = ControlledExporter()
    let model = makeModel(exporter: exporter)
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    model.clearProject()
    model.requestExportForPendingProjectAction()

    XCTAssertTrue(
      model.exportForPendingProjectAction(
        to: URL(fileURLWithPath: "/tmp/cancelled-transition.m4r"),
        as: .ringtone
      ))
    try await waitUntil { await exporter.callCount == 1 }
    model.cancelExport()
    await exporter.release()
    try await waitUntil { !model.isExporting }

    XCTAssertNil(model.pendingProjectAction)
    XCTAssertFalse(model.showsPendingProjectDialog)
    XCTAssertFalse(model.showsPendingProjectExportPanel)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testPendingProjectActionIsClearedWhenItsExportFails() async throws {
    let model = makeModel(exporter: FailingExporter())
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    model.clearProject()
    model.requestExportForPendingProjectAction()

    XCTAssertTrue(
      model.exportForPendingProjectAction(
        to: URL(fileURLWithPath: "/tmp/failed-transition.m4r"),
        as: .ringtone
      ))
    try await waitUntil { !model.isExporting }

    XCTAssertNil(model.pendingProjectAction)
    XCTAssertEqual(model.alert?.title, "Export fehlgeschlagen")
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testDiscardBeforeNewRecordingActuallyRemovesOldProject() async throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    model.pendingProjectAction = .startRecording(.systemAudio)

    await model.performPendingProjectAction(discardingChanges: true)

    XCTAssertNil(model.document)
    XCTAssertNil(model.selection)
    XCTAssertFalse(model.dirtyState.isDirty)
    XCTAssertNil(model.pendingProjectAction)
  }

  func testLifecycleCancelKeepsDirtyProjectOpen() async throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    let coordinator = ProjectLifecycleCoordinator(
      decisionProvider: { _ in .cancel },
      destinationProvider: { _, _ in XCTFail("Cancel must not open a save panel"); return nil }
    )

    let mayClose = await coordinator.resolveTransition(
      for: model,
      destination: .closeWindow
    )

    XCTAssertFalse(mayClose)
    XCTAssertEqual(model.document?.id, document.id)
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testLifecycleDiscardClearsProjectAndRecovery() async throws {
    let recovery = TrackingRecovery()
    let model = makeModel(recovery: recovery)
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    let coordinator = ProjectLifecycleCoordinator(
      decisionProvider: { _ in .discard },
      destinationProvider: { _, _ in XCTFail("Discard must not open a save panel"); return nil }
    )

    let mayClose = await coordinator.resolveTransition(
      for: model,
      destination: .closeWindow
    )

    XCTAssertTrue(mayClose)
    XCTAssertNil(model.document)
    XCTAssertFalse(model.dirtyState.isDirty)
    let clearCount = await recovery.clearCount
    XCTAssertEqual(clearCount, 1)
  }

  func testLifecycleExportWaitsForVerifiedCurrentRevision() async throws {
    let model = makeModel()
    let document = makeDocument(id: UUID(), name: "Original")
    model.document = document
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: document.duration)
    model.dirtyState.markChanged()
    let destination = URL(fileURLWithPath: "/tmp/lifecycle-export.m4r")
    let coordinator = ProjectLifecycleCoordinator(
      decisionProvider: { _ in .export },
      destinationProvider: { _, _ in destination }
    )

    let mayTerminate = await coordinator.resolveTransition(
      for: model,
      destination: .terminateApplication
    )

    XCTAssertTrue(mayTerminate)
    XCTAssertEqual(model.lastExport?.url, destination)
    XCTAssertTrue(model.isLastExportCurrent)
    XCTAssertFalse(model.dirtyState.isDirty)
  }

  func testOpenKeepsDirtyProjectWhenRecoveryCannotBeCleared() async throws {
    let model = makeModel(recovery: FailingClearRecovery())
    let original = makeDocument(id: UUID(), name: "Original")
    model.document = original
    model.selection = try TimeSelection(start: 0, end: 10, sourceDuration: original.duration)
    model.dirtyState.markChanged()

    let opened = await model.open(url: URL(fileURLWithPath: "/tmp/Replacement.wav"))

    XCTAssertFalse(opened)
    XCTAssertEqual(model.document?.id, original.id)
    XCTAssertTrue(model.dirtyState.isDirty)
    XCTAssertEqual(model.alert?.title, "Projektwechsel konnte nicht vorbereitet werden")
  }

  func testSleepFinalizationFlushesRecoveryWithoutDebounceDelay() async throws {
    let recovery = TrackingRecovery()
    let capture = ControlledCapture(source: .systemAudio)
    let model = makeModel(
      captureFactory: CaptureFactoryStub(capture: capture),
      recovery: recovery
    )
    model.startSystemRecording()
    try await waitUntil { model.isRecording }

    model.suspendActiveRecording(reason: "Ruhezustand")
    try await waitUntil { await capture.stopCallCount == 1 }
    await capture.releaseStop()

    try await waitUntil(timeout: .milliseconds(300)) { await recovery.saveCount == 1 }
    XCTAssertEqual(model.alert?.title, "Aufnahme beendet")
    XCTAssertTrue(model.dirtyState.isDirty)
  }

  func testReleaseSmokeUsesSandboxTemporaryApplicationSupport() throws {
    let fileManager = FileManager.default
    let baseURL = fileManager.temporaryDirectory
      .appendingPathComponent("RingtoneStudioReleaseSmoke", isDirectory: true)
    defer { try? fileManager.removeItem(at: baseURL) }

    let directories = try AppContainer.makeDirectories(
      arguments: ["Ringtone Studio", "--release-smoke-test"],
      fileManager: fileManager
    )

    XCTAssertEqual(directories.applicationSupport.standardizedFileURL, baseURL.standardizedFileURL)
    for directory in [directories.recordings, directories.exports, directories.recovery] {
      XCTAssertTrue(fileManager.fileExists(atPath: directory.path))
      XCTAssertNoThrow(try SafePath.assertDescendant(directory, of: baseURL))
    }
  }

  private func makeModel(
    importer: any AudioImporting = ImmediateImporter(),
    waveformAnalyzer: any WaveformAnalyzing = ImmediateAnalyzer(),
    captureFactory: any AudioCaptureSessionCreating = EmptyCaptureFactory(),
    permissions: any PermissionProviding = GrantedPermissions(),
    exporter: any AudioExporting = ImmediateExporter(),
    recovery: any ProjectRecovering = RecoveryStub(),
    recordingsDirectory: URL = URL(fileURLWithPath: "/tmp", isDirectory: true),
    airDrop: @escaping @MainActor (URL) async -> AirDropBridge.Outcome = { _ in .failed }
  ) -> EditorViewModel {
    EditorViewModel(
      importer: importer,
      waveformAnalyzer: waveformAnalyzer,
      deviceProvider: EmptyDeviceProvider(),
      permissions: permissions,
      captureFactory: captureFactory,
      previewPlayer: PreviewStub(),
      exporter: exporter,
      recovery: recovery,
      recordingsDirectory: recordingsDirectory,
      airDrop: airDrop
    )
  }

  private func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @escaping @MainActor () async -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Condition was not met before timeout")
  }

  private func makeDocument(id: UUID, name: String) -> AudioDocument {
    AudioDocument(
      id: id,
      url: URL(fileURLWithPath: "/tmp/\(name).caf"),
      displayName: name,
      duration: 60,
      sampleRate: 48_000,
      channelCount: 2,
      isTemporaryRecording: true
    )
  }
}

private struct ImmediateImporter: AudioImporting {
  func inspect(url: URL) async throws -> AudioDocument {
    AudioDocument(
      url: url,
      displayName: url.deletingPathExtension().lastPathComponent,
      duration: 60,
      sampleRate: 48_000,
      channelCount: 2,
      isTemporaryRecording: false
    )
  }
}

private actor ControlledImporter: AudioImporting {
  private let result: AudioDocument
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false
  private(set) var callCount = 0

  init(result: AudioDocument) {
    self.result = result
  }

  func inspect(url: URL) async throws -> AudioDocument {
    callCount += 1
    if !released {
      await withCheckedContinuation { continuation = $0 }
    }
    try Task.checkCancellation()
    return result
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }
}

private struct ImmediateAnalyzer: WaveformAnalyzing {
  func analyze(url: URL, maximumSampleCount: Int) async throws -> WaveformEnvelope { .empty }
}

private actor ControlledProgressiveAnalyzer: WaveformAnalyzing {
  private var continuations:
    [URL: AsyncThrowingStream<WaveformAnalysisUpdate, any Error>.Continuation] = [:]

  func analyze(url: URL, maximumSampleCount: Int) async throws -> WaveformEnvelope { .empty }

  nonisolated func analyzeProgressively(
    url: URL,
    maximumSampleCount: Int,
    coarseMaximumSampleCount: Int
  ) -> AsyncThrowingStream<WaveformAnalysisUpdate, any Error> {
    AsyncThrowingStream { continuation in
      Task { await self.register(continuation, for: url) }
    }
  }

  func hasRequest(for url: URL) -> Bool {
    continuations[url] != nil
  }

  func emitFinal(_ envelope: WaveformEnvelope, for url: URL) {
    guard let continuation = continuations[url] else { return }
    continuation.yield(
      WaveformAnalysisUpdate(
        envelope: envelope,
        progress: 1,
        isFinal: true,
        source: .analysis
      ))
    continuation.finish()
  }

  private func register(
    _ continuation: AsyncThrowingStream<WaveformAnalysisUpdate, any Error>.Continuation,
    for url: URL
  ) {
    continuations[url] = continuation
  }
}

private struct EmptyDeviceProvider: AudioDeviceProviding {
  func currentInputDevices() async throws -> [AudioInputDevice] { [] }
  func deviceUpdates() async -> AsyncStream<[AudioInputDevice]> {
    AsyncStream { $0.finish() }
  }
}

private actor GrantedPermissions: PermissionProviding {
  func status(for kind: PermissionKind) async -> PermissionState { .granted }
  func request(_ kind: PermissionKind) async -> PermissionState { .granted }
  func openSystemSettings(for kind: PermissionKind) async {}
}

private actor ScriptedPermissions: PermissionProviding {
  private var statuses: [PermissionState]
  private(set) var statusCallCount = 0

  init(statuses: [PermissionState]) {
    self.statuses = statuses
  }

  func status(for kind: PermissionKind) async -> PermissionState {
    statusCallCount += 1
    guard !statuses.isEmpty else { return .granted }
    return statuses.removeFirst()
  }

  func request(_ kind: PermissionKind) async -> PermissionState {
    await status(for: kind)
  }

  func openSystemSettings(for kind: PermissionKind) async {}
}

private actor DelayedOldSessionPermissions: PermissionProviding {
  private var delayedStatusContinuation: CheckedContinuation<PermissionState, Never>?
  private(set) var statusCallCount = 0

  func status(for kind: PermissionKind) async -> PermissionState {
    statusCallCount += 1
    if statusCallCount == 2 {
      return await withCheckedContinuation { continuation in
        delayedStatusContinuation = continuation
      }
    }
    return .granted
  }

  func request(_ kind: PermissionKind) async -> PermissionState { .granted }
  func openSystemSettings(for kind: PermissionKind) async {}

  func releaseDelayedStatus(as status: PermissionState) {
    delayedStatusContinuation?.resume(returning: status)
    delayedStatusContinuation = nil
  }
}

private struct EmptyCaptureFactory: AudioCaptureSessionCreating {
  func makeSession(
    for source: AudioSource,
    maximumDuration: TimeInterval
  ) async throws -> any AudioCaptureSession {
    throw CancellationError()
  }
}

private struct CaptureFactoryStub: AudioCaptureSessionCreating {
  let capture: any AudioCaptureSession

  func makeSession(
    for source: AudioSource,
    maximumDuration: TimeInterval
  ) async throws -> any AudioCaptureSession {
    capture
  }
}

private actor SequenceCaptureFactory: AudioCaptureSessionCreating {
  private var captures: [any AudioCaptureSession]
  private(set) var makeCallCount = 0

  init(captures: [any AudioCaptureSession]) {
    self.captures = captures
  }

  func makeSession(
    for source: AudioSource,
    maximumDuration: TimeInterval
  ) async throws -> any AudioCaptureSession {
    guard !captures.isEmpty else { throw CancellationError() }
    let capture = captures.removeFirst()
    guard capture.source == source else { throw RecordingTransitionError.sourceMismatch }
    makeCallCount += 1
    return capture
  }
}

private actor ControlledCapture: AudioCaptureSession {
  nonisolated let source: AudioSource
  nonisolated let progress: AsyncStream<CaptureProgress>
  private let progressContinuation: AsyncStream<CaptureProgress>.Continuation
  private let documentName: String
  private var stopContinuation: CheckedContinuation<Void, Never>?
  private var stopReleased = false
  private(set) var stopCallCount = 0

  init(source: AudioSource, documentName: String = "Recording") {
    self.source = source
    self.documentName = documentName
    let pair = AsyncStream<CaptureProgress>.makeStream()
    progress = pair.stream
    progressContinuation = pair.continuation
  }

  func start() async throws {}

  func stop() async throws -> AudioDocument {
    stopCallCount += 1
    if !stopReleased {
      await withCheckedContinuation { stopContinuation = $0 }
    }
    try Task.checkCancellation()
    return AudioDocument(
      url: URL(fileURLWithPath: "/tmp/\(documentName).caf"),
      displayName: documentName,
      duration: 5,
      sampleRate: 48_000,
      channelCount: 2,
      isTemporaryRecording: true
    )
  }

  func cancel() async {
    progressContinuation.finish()
    releaseStop()
  }

  func emitProgress(elapsed: TimeInterval, level: Float) {
    progressContinuation.yield(
      CaptureProgress(elapsed: elapsed, level: level, waveformSamples: [])
    )
  }

  func releaseStop() {
    stopReleased = true
    stopContinuation?.resume()
    stopContinuation = nil
  }
}

private actor PreviewStub: AudioPreviewing {
  func play(url: URL, selection: TimeSelection, loop: Bool) async throws {}
  func pause() async {}
  func resume() async throws {}
  func stop() async {}
}

private struct ImmediateExporter: AudioExporting {
  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    makeVerification(
      url: destinationURL, configuration: configuration, duration: selection.duration)
  }
}

private struct WritingExporter: AudioExporting {
  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    try Data("ton".utf8).write(to: destinationURL, options: .atomic)
    return makeVerification(
      url: destinationURL, configuration: configuration, duration: selection.duration)
  }
}

private struct FailingExporter: AudioExporting {
  struct Failure: LocalizedError {
    var errorDescription: String? { "Simulierter Exportfehler" }
  }

  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    throw Failure()
  }
}

private struct PublishedThenCancelledExporter: AudioExporting {
  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    try Data("atomically published".utf8).write(to: destinationURL, options: .atomic)
    let verification = makeVerification(
      url: destinationURL,
      configuration: configuration,
      duration: selection.duration
    )
    withUnsafeCurrentTask { task in
      task?.cancel()
    }
    return verification
  }
}

private actor ControlledExporter: AudioExporting {
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false
  private(set) var callCount = 0

  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    callCount += 1
    if !released {
      await withCheckedContinuation { continuation = $0 }
    }
    try Task.checkCancellation()
    return makeVerification(
      url: destinationURL,
      configuration: configuration,
      duration: selection.duration
    )
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }
}

private actor RecoveryStub: ProjectRecovering {
  func save(_ snapshot: ProjectSnapshot) async throws {}
  func load() async throws -> ProjectSnapshot? { nil }
  func clear() async throws {}
  func cleanOrphanedTemporaryFiles(keeping relativePaths: Set<String>) async throws {}
}

private actor TrackingRecovery: ProjectRecovering {
  private(set) var saveCount = 0
  private(set) var clearCount = 0

  func save(_ snapshot: ProjectSnapshot) async throws { saveCount += 1 }
  func load() async throws -> ProjectSnapshot? { nil }
  func clear() async throws { clearCount += 1 }
  func cleanOrphanedTemporaryFiles(keeping relativePaths: Set<String>) async throws {}
}

private actor FailingClearRecovery: ProjectRecovering {
  struct Failure: LocalizedError {
    var errorDescription: String? { "Simulierter Recovery-Fehler" }
  }

  func save(_ snapshot: ProjectSnapshot) async throws {}
  func load() async throws -> ProjectSnapshot? { nil }
  func clear() async throws { throw Failure() }
  func cleanOrphanedTemporaryFiles(keeping relativePaths: Set<String>) async throws {}
}

private func makeVerification(
  url: URL,
  configuration: ExportConfiguration,
  duration: TimeInterval
) -> ExportVerification {
  ExportVerification(
    url: url,
    duration: duration,
    formatDescription: "AAC-LC",
    sampleRate: configuration.sampleRate,
    channelCount: configuration.channelCount,
    bitRate: configuration.bitRate,
    fileSize: 1_024,
    isPlayable: true
  )
}
