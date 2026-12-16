import Foundation
import RingtoneStudioAudio
import RingtoneStudioCore

@MainActor
final class AppContainer {
  let model: EditorViewModel?
  let startupError: String?

  init() {
    do {
      let directories = try Self.makeDirectories()
      let permissions = SystemPermissionService()
      let devices = CoreAudioDeviceProvider()
      let importer = AudioFileImporter()
      let waveform = WaveformAnalyzer()
      let preview = SelectionPreviewPlayer()
      let recovery = ProjectRecoveryStore(directories: directories)
      let exporter = PreciseAACExporter(directories: directories)
      let picker = ScreenCapturePickerService()
      let captureFactory = AudioCaptureSessionFactory(directories: directories, picker: picker)

      let editorModel = EditorViewModel(
        importer: importer,
        waveformAnalyzer: waveform,
        deviceProvider: devices,
        permissions: permissions,
        captureFactory: captureFactory,
        previewPlayer: preview,
        exporter: exporter,
        recovery: recovery,
        recordingsDirectory: directories.recordings
      )
      editorModel.bootstrap()
      model = editorModel
      if ProcessInfo.processInfo.arguments.contains("--release-smoke-test") {
        FileHandle.standardError.write(Data("RINGTONE_STUDIO_READY\n".utf8))
      }
      startupError = nil
    } catch {
      model = nil
      startupError = error.localizedDescription
    }
  }

  static func makeDirectories(
    arguments: [String] = ProcessInfo.processInfo.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fileManager: FileManager = .default
  ) throws -> AppDirectories {
    if arguments.contains("--ui-testing") {
      let baseURL = fileManager.temporaryDirectory
        .appendingPathComponent("RingtoneStudioUITests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        .standardizedFileURL
      return try AppDirectories(baseURL: baseURL, fileManager: fileManager)
    }

    guard arguments.contains("--release-smoke-test") else {
      return try AppDirectories(fileManager: fileManager)
    }

    let baseURL = fileManager.temporaryDirectory
      .appendingPathComponent("RingtoneStudioReleaseSmoke", isDirectory: true)
      .standardizedFileURL
    return try AppDirectories(baseURL: baseURL, fileManager: fileManager)
  }
}
