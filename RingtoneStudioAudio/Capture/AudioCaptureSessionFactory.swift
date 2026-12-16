import Foundation
import RingtoneStudioCore

public final class AudioCaptureSessionFactory: AudioCaptureSessionCreating, @unchecked Sendable {
  private let directories: AppDirectories
  private let picker: ScreenCapturePickerService

  @MainActor
  public init(
    directories: AppDirectories, picker: ScreenCapturePickerService = ScreenCapturePickerService()
  ) {
    self.directories = directories
    self.picker = picker
  }

  public func makeSession(
    for source: AudioSource,
    maximumDuration: TimeInterval
  ) async throws -> any AudioCaptureSession {
    switch source {
    case .file:
      throw CaptureError.invalidAudioFormat
    case .systemAudio:
      return try SystemAudioCaptureSession(
        maximumDuration: maximumDuration,
        directories: directories,
        picker: picker
      )
    case .inputDevice(let device):
      return MicrophoneCaptureSession(
        device: device,
        maximumDuration: maximumDuration,
        directories: directories
      )
    }
  }
}
