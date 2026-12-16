@preconcurrency import AVFoundation
import Foundation
import RingtoneStudioCore

public actor AudioFileImporter: AudioImporting {
  public init() {}

  public func inspect(url: URL) async throws -> AudioDocument {
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }
    guard SupportedAudioFormat.supports(url: url) else {
      throw AudioDocumentError.unsupportedFormat(url.pathExtension.lowercased())
    }

    let resourceValues = try url.resourceValues(forKeys: [
      .isRegularFileKey,
      .isReadableKey,
      .isSymbolicLinkKey,
    ])
    guard resourceValues.isSymbolicLink != true else {
      throw AudioDocumentError.symbolicLinkRejected
    }
    guard resourceValues.isRegularFile == true, resourceValues.isReadable == true else {
      throw AudioDocumentError.unreadable
    }

    let asset = AVURLAsset(url: url)
    do {
      let protected = try await asset.load(.hasProtectedContent)
      guard !protected else { throw AudioDocumentError.protectedContent }

      let file = try AVAudioFile(forReading: url)
      let format = file.processingFormat
      let duration = Double(file.length) / format.sampleRate
      let sampleRate = format.sampleRate
      let channels = Int(format.channelCount)
      guard duration.isFinite, duration >= TimeSelection.minimumDuration else {
        throw AudioDocumentError.invalidDuration
      }
      guard sampleRate > 0, channels > 0 else { throw AudioDocumentError.unreadable }

      return AudioDocument(
        url: url,
        displayName: url.deletingPathExtension().lastPathComponent,
        duration: duration,
        sampleRate: sampleRate,
        channelCount: channels,
        isTemporaryRecording: false
      )
    } catch let error as AudioDocumentError {
      throw error
    } catch {
      throw AudioDocumentError.unreadable
    }
  }
}
