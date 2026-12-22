import AppKit
import RingtoneStudioCore
import UniformTypeIdentifiers

@MainActor
enum SavePanelBridge {
  static func chooseDestination(
    fileType: ExportFileType,
    suggestedName: String
  ) async -> URL? {
    let panel = NSSavePanel()
    if fileType == .ringtone {
      panel.title = "Klingeltondatei exportieren"
      panel.message = "Speichert eine .m4r-Datei für Archiv-, Finder- oder andere Dateipfade."
      panel.prompt = "Exportieren"
    } else {
      panel.title = "Für iPhone speichern"
      panel.message =
        "Speichert den Ton als .m4a. Auf dem iPhone legst du ihn über „Teilen“ als Klingelton fest."
      panel.prompt = "Speichern"
    }
    panel.nameFieldStringValue = "\(suggestedName).\(fileType.rawValue)"
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.allowsOtherFileTypes = false
    if let type = UTType(filenameExtension: fileType.rawValue) {
      panel.allowedContentTypes = [type]
    }

    return await withCheckedContinuation { continuation in
      if let window = NSApp.keyWindow {
        panel.beginSheetModal(for: window) { response in
          continuation.resume(returning: response == .OK ? panel.url : nil)
        }
      } else {
        continuation.resume(returning: panel.runModal() == .OK ? panel.url : nil)
      }
    }
  }
}
