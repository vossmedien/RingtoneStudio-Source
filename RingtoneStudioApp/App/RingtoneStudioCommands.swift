import SwiftUI

struct RingtoneStudioCommands: Commands {
  let model: EditorViewModel

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("Audiodatei öffnen …") { model.requestImport() }
        .keyboardShortcut("o")
        .disabled(!model.canImport)
    }

    CommandMenu("Aufnahme") {
      Button("Systemaudio aufnehmen …") { model.startSystemRecording() }
        .keyboardShortcut("r", modifiers: [.command, .option])
        .disabled(!model.canStartRecording || !model.isContentAuthorized)
      Button("Audioeingang aufnehmen") { model.startInputRecording() }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(
          !model.canStartRecording || model.selectedInputDevice == nil
            || !model.isContentAuthorized
        )
      if model.isRecording {
        Divider()
        Button("Aufnahme stoppen") { model.stopRecording() }
          .keyboardShortcut(".", modifiers: [.command])
      }
    }

    CommandMenu("Wiedergabe") {
      Button(model.playbackButtonTitle) { model.togglePlayback() }
        .keyboardShortcut(.space, modifiers: [])
        .disabled(!model.canTogglePlayback)
      Toggle(
        "Auswahl wiederholen",
        isOn: Binding(
          get: { model.loopEnabled },
          set: { _ in model.toggleLoop() }
        )
      )
      .keyboardShortcut("l")
      .disabled(model.document == nil)
      Divider()
      Button("Zum Auswahlstart") {
        if let selection = model.selection { model.seek(to: selection.start) }
      }
      .keyboardShortcut(.leftArrow, modifiers: [.command])
      .disabled(model.selection == nil || model.isRecording)
      Button("Zum Auswahlende") {
        if let selection = model.selection { model.seek(to: selection.end) }
      }
      .keyboardShortcut(.rightArrow, modifiers: [.command])
      .disabled(model.selection == nil || model.isRecording)
    }

    CommandMenu("Export") {
      Button("Aufs iPhone …") { model.sendToIPhone() }
        .keyboardShortcut("i", modifiers: [.command, .shift])
        .disabled(!model.canExport || model.isSendingToIPhone)
      Button("Als Klingelton sichern …") {
        Task {
          guard
            let url = await SavePanelBridge.chooseDestination(
              fileType: .ringtone,
              suggestedName: model.suggestedExportName
            )
          else { return }
          model.export(to: url, as: .ringtone)
        }
      }
      .keyboardShortcut("e")
      .disabled(!model.canExport)
      if model.isExporting {
        Divider()
        Button("Export abbrechen") { model.cancelExport() }
          .keyboardShortcut(.cancelAction)
      }
    }
  }
}
