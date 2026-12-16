@preconcurrency import AVFAudio
import Foundation

public actor IOSAudioSessionCoordinator {
  public init() {}

  public func requestRecordPermission() async -> Bool {
    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      true
    case .denied:
      false
    case .undetermined:
      await withCheckedContinuation { continuation in
        AVAudioApplication.requestRecordPermission { granted in
          continuation.resume(returning: granted)
        }
      }
    @unknown default:
      false
    }
  }

  public func activatePlayback() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default, options: [])
    try session.setActive(true)
  }

  public func deactivate() {
    try? AVAudioSession.sharedInstance().setActive(
      false,
      options: [.notifyOthersOnDeactivation]
    )
  }
}
