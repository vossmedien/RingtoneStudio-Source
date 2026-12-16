import Foundation
import RingtoneStudioCore
import SwiftUI
import UniformTypeIdentifiers

struct EditorWindowView: View {
  @Bindable var model: EditorViewModel
  @Environment(\.undoManager) private var undoManager
  @State private var pendingRecordingAuthorization: PendingRecordingAuthorization?

  private var allowedTypes: [UTType] {
    ["mp3", "m4a", "wav", "aiff", "aif", "caf"].compactMap { UTType(filenameExtension: $0) }
  }

  var body: some View {
    Group {
      if model.document == nil && !model.recordingState.isActive {
        SourceWelcomeView(
          model: model,
          requestSystemAudio: { requestRecordingAuthorization(for: .systemAudio) },
          requestInputRecording: { requestRecordingAuthorization(for: .inputDevice) }
        )
      } else {
        editor
      }
    }
    .frame(minWidth: 760, minHeight: 540)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      model.document == nil && !model.recordingState.isActive
        ? "Audioquelle wählen" : "Ringtone-Editor"
    )
    .background(
      WindowDirtyStateBridge(isDirty: model.dirtyState.isDirty).frame(width: 0, height: 0)
    )
    .toolbar { toolbar }
    .fileImporter(
      isPresented: $model.showsImporter,
      allowedContentTypes: allowedTypes,
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .success(let urls):
        if let url = urls.first { model.receiveImportedURL(url) }
      case .failure(let error):
        if !isUserCancellation(error) {
          model.report(error, title: "Dateiauswahl fehlgeschlagen")
        }
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first else { return false }
      guard model.canDropFile else {
        _ = model.requireAvailability(for: .dropFile)
        return true
      }
      guard SupportedAudioFormat.supports(url: url) else {
        model.alert = EditorAlert(
          title: "Dateiformat nicht unterstützt",
          message: "Verwende eine MP3-, M4A-, WAV-, AIFF- oder CAF-Datei."
        )
        return true
      }
      model.receiveImportedURL(url)
      return true
    }
    .alert(item: $model.alert) { alert in
      return Alert(
        title: Text(alert.title),
        message: Text(alert.message),
        dismissButton: .default(Text("OK"))
      )
    }
    .confirmationDialog(
      "Ungesicherte Änderungen",
      isPresented: pendingProjectDialogBinding
    ) {
      Button("Exportieren …") { model.requestExportForPendingProjectAction() }
      Button("Änderungen verwerfen", role: .destructive) {
        model.discardChangesAndPerformPendingProjectAction()
      }
      Button("Abbrechen", role: .cancel) { model.cancelPendingProjectAction() }
    } message: {
      Text(
        "Die aktuelle Auswahl wurde seit dem letzten Export geändert. Exportiere sie, verwirf die Änderungen oder bleibe im Projekt."
      )
    }
    .alert("Projekt wiederherstellen?", isPresented: $model.showsRecoveryPrompt) {
      Button("Wiederherstellen") { model.restorePendingRecovery() }
      Button("Verwerfen", role: .destructive) { model.discardPendingRecovery() }
    } message: {
      Text(recoveryPromptMessage)
        .accessibilityLabel(recoveryPromptMessage)
        .accessibilityIdentifier("recovery.message")
    }
    .sheet(item: $pendingRecordingAuthorization) { request in
      RecordingAuthorizationSheet(request: request) {
        model.acknowledgeContentNotice()
        switch request {
        case .systemAudio:
          model.startSystemRecording()
        case .inputDevice:
          model.startInputRecording()
        }
      }
    }
    .onAppear { model.bindUndoManager(undoManager) }
    .onChange(of: model.showsPendingProjectExportPanel) { _, isPresented in
      if isPresented { choosePendingProjectExport() }
    }
    .modifier(UITestEnvironmentModifier())
  }

  private var editor: some View {
    GeometryReader { geometry in
      let compactHeight = geometry.size.height < 620
      VStack(spacing: 0) {
        DocumentHeaderView(model: model)
        Divider()
        if geometry.size.width >= 1_000 {
          wideEditor(compactHeight: compactHeight)
        } else {
          compactEditor(compactHeight: compactHeight)
        }
      }
    }
  }

  private func wideEditor(compactHeight: Bool) -> some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        WaveformEditorView(
          model: model,
          minimumDetailHeight: compactHeight ? 130 : 180,
          idealDetailHeight: compactHeight ? 190 : 290
        )
        .padding(.horizontal, 20)
        .padding(.top, compactHeight ? 10 : 16)
        TransportView(model: model)
          .padding(.horizontal, 20)
          .padding(.vertical, compactHeight ? 8 : 12)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Label("Klingelton", systemImage: "waveform.badge.plus")
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
          TimelineControlsView(model: model, layout: .inspector)
          Divider()
          ExportBarView(model: model, layout: .inspector)
        }
        .padding(16)
      }
      .frame(width: 320)
      .background(Color(nsColor: .windowBackgroundColor))
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Klingelton-Inspektor")
      .accessibilityIdentifier("editor.inspector")
    }
  }

  private func compactEditor(compactHeight: Bool) -> some View {
    VStack(spacing: 0) {
      WaveformEditorView(
        model: model,
        minimumDetailHeight: compactHeight ? 118 : 180,
        idealDetailHeight: compactHeight ? 145 : 290
      )
      .padding(.horizontal, compactHeight ? 14 : 20)
      .padding(.top, compactHeight ? 9 : 16)
      TimelineControlsView(model: model)
        .padding(.horizontal, compactHeight ? 14 : 20)
        .padding(.vertical, compactHeight ? 7 : 11)
      TransportView(model: model)
        .padding(.horizontal, compactHeight ? 14 : 20)
        .padding(.bottom, compactHeight ? 8 : 12)
      Divider()
      ExportBarView(model: model, showsIdleDetails: !compactHeight)
        .padding(.horizontal, compactHeight ? 14 : 20)
        .padding(.vertical, compactHeight ? 8 : 11)
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItemGroup(placement: .navigation) {
      Button("Datei öffnen", systemImage: "doc.badge.plus") { model.requestImport() }
        .disabled(!model.canImport)
        .help("Lokale Audiodatei öffnen (⌘O)")
        .accessibilityIdentifier("toolbar.open-file")
    }
    ToolbarItemGroup(placement: .primaryAction) {
      if model.recordingState.isActive {
        Button(
          model.isRecording ? "Aufnahme stoppen" : "Vorbereitung abbrechen",
          systemImage: model.isRecording ? "stop.fill" : "xmark.circle"
        ) {
          if model.isRecording { model.stopRecording() } else { model.cancelRecording() }
        }
        .tint(.red)
        .accessibilityIdentifier(
          model.isRecording ? "toolbar.stop-recording" : "toolbar.cancel-preparation")
      } else {
        Button("Systemaudio", systemImage: "macbook.and.iphone") {
          requestRecordingAuthorization(for: .systemAudio)
        }
        .disabled(!model.canStartRecording)
        .help(
          model.isContentAuthorized
            ? "Systemaudio aufnehmen (⌥⌘R)"
            : "Einmal bestätigen und anschließend Systemaudio aufnehmen"
        )
        .accessibilityIdentifier("toolbar.system-audio")
        if model.isContentAuthorized, !model.inputDevices.isEmpty {
          Menu("Audioeingang", systemImage: "mic") {
            ForEach(model.inputDevices) { device in
              Button {
                model.chooseInputDevice(device.id)
                model.startInputRecording()
              } label: {
                Label(device.name, systemImage: device.isDefault ? "checkmark.circle" : "mic")
              }
            }
          }
          .disabled(!model.canStartRecording)
          .accessibilityLabel("Mikrofon-Eingang")
          .accessibilityIdentifier("toolbar.input-device")
        } else if !model.inputDevices.isEmpty {
          Button("Audioeingang freischalten", systemImage: "mic") {
            requestRecordingAuthorization(for: .inputDevice)
          }
          .disabled(!model.canStartRecording)
          .help("Einmal bestätigen und anschließend den Audioeingang aufnehmen")
          .accessibilityLabel(
            "Mikrofon-Eingang, Aufnahmefreigabe erforderlich. Anklicken zum Freischalten"
          )
          .accessibilityIdentifier("toolbar.input-device")
        } else {
          Button("Audioeingang", systemImage: "mic") {}
            .disabled(true)
            .help("Kein Audioeingang verfügbar")
            .accessibilityLabel("Mikrofon-Eingang, kein Audioeingang verfügbar")
            .accessibilityIdentifier("toolbar.input-device")
        }
      }
    }
  }

  private func requestRecordingAuthorization(for request: PendingRecordingAuthorization) {
    guard model.canStartRecording else { return }
    if model.isContentAuthorized {
      switch request {
      case .systemAudio:
        model.startSystemRecording()
      case .inputDevice:
        model.startInputRecording()
      }
    } else {
      pendingRecordingAuthorization = request
    }
  }

  private var recoveryPromptMessage: String {
    guard let snapshot = model.pendingRecovery else {
      return "Ringtone Studio hat eine automatisch gesicherte Bearbeitung gefunden."
    }
    let saved = snapshot.savedAt.formatted(date: .abbreviated, time: .shortened)
    return
      "\(snapshot.displayName) · Auswahl \(TimeText.format(snapshot.selection.start, fractions: true))–\(TimeText.format(snapshot.selection.end, fractions: true)) · gesichert am \(saved)."
  }

  private func choosePendingProjectExport() {
    Task {
      guard
        let url = await SavePanelBridge.chooseDestination(
          fileType: .ringtone,
          suggestedName: model.suggestedExportName
        )
      else {
        model.cancelPendingProjectActionExport()
        return
      }
      model.exportForPendingProjectAction(to: url, as: .ringtone)
    }
  }

  private var pendingProjectDialogBinding: Binding<Bool> {
    Binding(
      get: { model.showsPendingProjectDialog },
      set: { isPresented in
        if isPresented {
          model.showsPendingProjectDialog = true
        } else if model.showsPendingProjectExportPanel
          || model.continuesPendingActionAfterExport
        {
          model.showsPendingProjectDialog = false
        } else {
          model.cancelPendingProjectAction()
        }
      }
    )
  }

  private func isUserCancellation(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    let cocoaError = error as NSError
    return cocoaError.domain == NSCocoaErrorDomain
      && cocoaError.code == CocoaError.Code.userCancelled.rawValue
  }
}

private enum PendingRecordingAuthorization: String, Identifiable {
  case systemAudio
  case inputDevice

  var id: Self { self }

  var confirmationTitle: String {
    switch self {
    case .systemAudio:
      "Bestätigen und Systemaudio wählen"
    case .inputDevice:
      "Bestätigen und Mikrofon starten"
    }
  }

  var sourceName: String {
    switch self {
    case .systemAudio:
      "die macOS-Systemaudioauswahl"
    case .inputDevice:
      "der ausgewählte Mikrofoneingang"
    }
  }
}

private struct RecordingAuthorizationSheet: View {
  @Environment(\.dismiss) private var dismiss
  let request: PendingRecordingAuthorization
  let confirm: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top, spacing: 14) {
        Image(systemName: "checkmark.shield")
          .font(.system(size: 28, weight: .semibold))
          .foregroundStyle(.tint)
          .frame(width: 48, height: 48)
          .background(Color.accentColor.opacity(0.12), in: Circle())
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("Aufnahme freischalten")
            .font(.title2)
            .fontWeight(.semibold)
          Text("Einmalige Bestätigung")
            .foregroundStyle(.secondary)
        }
      }

      Text("Ich nehme nur Inhalte auf, die ich verwenden darf.")
        .font(.headline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.accentColor.opacity(0.08),
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )

      Text(
        "Danach wird \(request.sourceName) geöffnet. Die Bestätigung gilt für diese App-Sitzung."
      )
      .font(.callout)
      .foregroundStyle(.secondary)

      HStack {
        Spacer()
        Button("Abbrechen") { dismiss() }
        Button(request.confirmationTitle) {
          dismiss()
          Task { @MainActor in
            await Task.yield()
            confirm()
          }
        }
        .buttonStyle(.borderedProminent)
      }
    }
    .padding(22)
    .frame(width: 520)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("recording.authorization-sheet")
  }
}
