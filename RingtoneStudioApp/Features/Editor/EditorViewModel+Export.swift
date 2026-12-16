import AppKit
import Foundation
import RingtoneStudioCore

extension EditorViewModel {
  @discardableResult
  func export(to destination: URL, as fileType: ExportFileType) -> Bool {
    guard requireAvailability(for: .export) else { return false }
    guard let document, let selection, let revision = currentProjectRevision else { return false }
    let exportID = UUID()
    activeExportID = exportID
    isExporting = true
    showsPendingProjectExportPanel = false
    var configuration = exportConfiguration
    configuration.fileType = fileType
    let shouldContinuePendingAction = continuesPendingActionAfterExport

    exportTask = Task { [weak self] in
      guard let self else { return }
      do {
        let verification = try await exporter.export(
          sourceURL: document.url,
          destinationURL: destination,
          selection: selection,
          configuration: configuration
        )
        // Returning from the exporter is the commit boundary: the verified bytes
        // have already been atomically published. Cancellation before this point
        // is still propagated by the exporter; cancellation after it must not
        // make the UI claim that an existing destination was never exported.
        guard verification.duration <= TimeSelection.maximumDuration + 0.12 else {
          throw ExportError.selectionTooLong
        }
        guard activeExportID == exportID, currentProjectRevision == revision else {
          finishExport(exportID)
          abandonPendingActionAfterExportIfNeeded(shouldContinuePendingAction)
          alert = EditorAlert(
            title: "Export nicht mehr aktuell",
            message:
              "Die Datei wurde erstellt, aber das Projekt hat sich währenddessen geändert. Der aktuelle Ausschnitt bleibt deshalb als nicht exportiert markiert."
          )
          return
        }
        exportConfiguration = configuration
        lastExport = verification
        lastExportIsStale = false
        lastExportRevision = revision
        recoverySaveTask?.cancel()
        recoverySaveTask = nil
        do {
          try await recovery.clear()
        } catch {
          finishExport(exportID)
          abandonPendingActionAfterExportIfNeeded(shouldContinuePendingAction)
          if dirtyState.isDirty { scheduleRecoverySave() }
          alert = EditorAlert(
            title: "Export gespeichert, Projektstatus nicht bereinigt",
            message:
              "Die Audiodatei wurde erstellt, aber die automatische Wiederherstellung konnte nicht entfernt werden: \(error.localizedDescription)"
          )
          return
        }
        dirtyState.markPersisted()
        finishExport(exportID)
        if shouldContinuePendingAction,
          pendingProjectAction != nil,
          currentProjectRevision == revision,
          !dirtyState.isDirty
        {
          await performPendingProjectAction(discardingChanges: false)
        } else {
          continuesPendingActionAfterExport = false
        }
      } catch is CancellationError {
        finishExport(exportID)
        abandonPendingActionAfterExportIfNeeded(shouldContinuePendingAction)
      } catch {
        if activeExportID == exportID {
          finishExport(exportID)
          abandonPendingActionAfterExportIfNeeded(shouldContinuePendingAction)
          report(error, title: "Export fehlgeschlagen")
        }
      }
    }
    return true
  }

  @discardableResult
  func exportForPendingProjectAction(
    to destination: URL,
    as fileType: ExportFileType
  ) -> Bool {
    guard pendingProjectAction != nil else { return false }
    continuesPendingActionAfterExport = true
    showsPendingProjectExportPanel = false
    let started = export(to: destination, as: fileType)
    if !started { continuesPendingActionAfterExport = false }
    return started
  }

  func cancelExport() {
    guard isExporting else { return }
    exportTask?.cancel()
  }

  func waitForCurrentExportForLifecycle() async -> Bool {
    guard isExporting else { return isLastExportCurrent && !dirtyState.isDirty }
    guard await waitForExportLifecycleCompletion() else { return false }
    return !isExporting && isLastExportCurrent && !dirtyState.isDirty
  }

  func cancelExportForLifecycleTransition() async -> Bool {
    guard isExporting else { return true }
    cancelExport()
    return await waitForExportLifecycleCompletion()
  }

  func exportAndWaitForLifecycle(
    to destination: URL,
    as fileType: ExportFileType
  ) async -> Bool {
    let revision = currentProjectRevision
    guard export(to: destination, as: fileType) else { return false }
    guard await waitForExportLifecycleCompletion() else {
      cancelExport()
      return false
    }
    return !isExporting && lastExportRevision == revision && isLastExportCurrent
      && !dirtyState.isDirty
  }

  func revealLastExport() {
    guard let url = lastExport?.url else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  var suggestedExportName: String {
    let raw = document?.displayName ?? "Klingelton"
    let invalid = CharacterSet(charactersIn: "/:")
    return raw.components(separatedBy: invalid).joined(separator: "-")
  }

  private func finishExport(_ exportID: UUID) {
    guard activeExportID == exportID else { return }
    activeExportID = nil
    exportTask = nil
    isExporting = false
  }

  private func abandonPendingActionAfterExportIfNeeded(_ wasPendingActionExport: Bool) {
    if wasPendingActionExport {
      cancelPendingProjectAction()
    } else {
      continuesPendingActionAfterExport = false
    }
  }

  private func waitForExportLifecycleCompletion() async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while isExporting {
      guard ContinuousClock.now < deadline else {
        alert = EditorAlert(
          title: "Export wird noch beendet",
          message:
            "Der Export hat das Beenden nicht rechtzeitig bestätigt. Das Fenster bleibt geöffnet, damit kein Projektzustand verloren geht."
        )
        return false
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return true
  }
}
