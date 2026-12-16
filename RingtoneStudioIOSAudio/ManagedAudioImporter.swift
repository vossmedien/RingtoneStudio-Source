import Foundation
import RingtoneStudioCore

public actor ManagedAudioImporter: AudioImporting {
  private let directories: AppDirectories
  private let inspector: AudioFileImporter
  private let fileManager: FileManager

  public init(
    directories: AppDirectories,
    inspector: AudioFileImporter = AudioFileImporter(),
    fileManager: FileManager = .default
  ) {
    self.directories = directories
    self.inspector = inspector
    self.fileManager = fileManager
  }

  public func inspect(url: URL) async throws -> AudioDocument {
    let original = try await inspector.inspect(url: url)
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }

    let destination = directories.newRecordingURL(
      prefix: "import",
      pathExtension: url.pathExtension.lowercased()
    )
    try SafePath.assertDescendant(destination, of: directories.recordings)
    do {
      try fileManager.copyItem(at: url, to: destination)
      let managed = try await inspector.inspect(url: destination)
      return AudioDocument(
        url: managed.url,
        displayName: original.displayName,
        duration: managed.duration,
        sampleRate: managed.sampleRate,
        channelCount: managed.channelCount,
        isTemporaryRecording: true,
        createdAt: managed.createdAt
      )
    } catch {
      try? fileManager.removeItem(at: destination)
      throw error
    }
  }
}
