import RingtoneStudioCore
import SwiftUI
import UniformTypeIdentifiers

struct RingtoneStudioRootView: View {
  @Bindable var model: RingtoneEditorModel

  private var allowedTypes: [UTType] {
    ["mp3", "m4a", "wav", "aiff", "aif", "aifc", "caf"]
      .compactMap { UTType(filenameExtension: $0) }
  }

  var body: some View {
    NavigationStack {
      Group {
        if model.document == nil {
          SourceSelectionView(model: model)
            .transition(.opacity.combined(with: .scale(scale: 0.98)))
        } else {
          RingtoneEditorView(model: model)
            .transition(.opacity.combined(with: .move(edge: .trailing)))
        }
      }
      .animation(.snappy, value: model.document?.id)
      .background(Color.ringtoneCanvas.ignoresSafeArea())
    }
    .fileImporter(
      isPresented: $model.showsFileImporter,
      allowedContentTypes: allowedTypes,
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .success(let urls):
        if let url = urls.first { model.importAudio(from: url) }
      case .failure(let error):
        let cocoaError = error as NSError
        if cocoaError.code != CocoaError.Code.userCancelled.rawValue {
          model.report(error, title: "Dateiauswahl fehlgeschlagen")
        }
      }
    }
    .sheet(isPresented: $model.showsDeviceCapture) {
      DeviceAudioCaptureView(model: model)
    }
    .alert(item: $model.alert) { alert in
      Alert(
        title: Text(alert.title),
        message: Text(alert.message),
        dismissButton: .default(Text("OK"))
      )
    }
    .confirmationDialog(
      "Bearbeitung verwerfen?",
      isPresented: $model.showsDiscardConfirmation,
      titleVisibility: .visible
    ) {
      Button("Bearbeitung verwerfen", role: .destructive) {
        model.discardAndCloseProject()
      }
      Button("Abbrechen", role: .cancel) {}
    } message: {
      Text("Der aktuelle Ausschnitt wurde noch nicht exportiert.")
    }
  }
}
