import Foundation
import Observation
import RingtoneStudioAudio
import RingtoneStudioCore

@MainActor
@Observable
final class IOSAppContainer {
  let model: RingtoneEditorModel?
  let startupError: String?

  init() {
    do {
      let isUITest = ProcessInfo.processInfo.environment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] != nil
      let directories: AppDirectories
      if isUITest {
        let baseURL = FileManager.default.temporaryDirectory.appendingPathComponent(
          "RingtoneStudio-iOS-UI-\(UUID().uuidString)",
          isDirectory: true
        )
        directories = try AppDirectories(baseURL: baseURL)
      } else {
        directories = try AppDirectories()
      }
      let inspector = AudioFileImporter()
      let importer = ManagedAudioImporter(directories: directories, inspector: inspector)
      let analyzer = WaveformAnalyzer()
      let preview = SelectionPreviewPlayer()
      let exporter = PreciseAACExporter(directories: directories)
      let recovery = ProjectRecoveryStore(directories: directories)
      let destinationService = try ExportDestinationService(exportsDirectory: directories.exports)
      let audioSession = IOSAudioSessionCoordinator()

      let deviceCapture: DeviceAudioCaptureService?
      let deviceCaptureError: String?
      do {
        deviceCapture = try DeviceAudioCaptureService(directories: directories)
        deviceCaptureError = nil
      } catch {
        deviceCapture = nil
        deviceCaptureError = error.localizedDescription
      }

      model = RingtoneEditorModel(
        importer: importer,
        inspector: inspector,
        analyzer: analyzer,
        preview: preview,
        exporter: exporter,
        recovery: recovery,
        destinationService: destinationService,
        audioSession: audioSession,
        deviceCapture: deviceCapture,
        deviceCaptureError: deviceCaptureError,
        recordingsDirectory: directories.recordings
      )
      startupError = nil
    } catch {
      model = nil
      startupError = error.localizedDescription
    }
  }
}
