import Foundation
@preconcurrency import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
  private var recorder: BroadcastAudioRecorder?
  private var hasFailed = false

  override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
    do {
      let store = try DeviceAudioCaptureManifestStore()
      let recorder = BroadcastAudioRecorder(store: store)
      try recorder.start()
      self.recorder = recorder
    } catch {
      stopForFailure(error)
    }
  }

  override func broadcastPaused() {
    do {
      try recorder?.pause()
    } catch {
      stopForFailure(error)
    }
  }

  override func broadcastResumed() {
    do {
      try recorder?.resume()
    } catch {
      stopForFailure(error)
    }
  }

  override func broadcastFinished() {
    guard !hasFailed else { return }
    do {
      try recorder?.finish()
    } catch {
      recorder?.fail(error)
    }
    recorder = nil
  }

  override func processSampleBuffer(
    _ sampleBuffer: CMSampleBuffer,
    with sampleBufferType: RPSampleBufferType
  ) {
    guard !hasFailed else { return }
    switch sampleBufferType {
    case .audioApp:
      do {
        try recorder?.append(sampleBuffer, source: .deviceAudio)
      } catch {
        stopForFailure(error)
      }
    case .audioMic:
      do {
        try recorder?.append(sampleBuffer, source: .microphone)
      } catch {
        stopForFailure(error)
      }
    case .video:
      // The product needs audio only. Discarding video also keeps the
      // Broadcast Upload extension's memory and storage footprint bounded.
      // A throttled manifest heartbeat still distinguishes a live silent
      // source from an extension that iOS terminated without a finish callback.
      do {
        try recorder?.heartbeat()
      } catch {
        stopForFailure(error)
      }
    @unknown default:
      break
    }
  }

  private func stopForFailure(_ error: any Error) {
    guard !hasFailed else { return }
    hasFailed = true
    recorder?.fail(error)
    recorder = nil
    let nsError = NSError(
      domain: "de.vossmedien.ringtonestudio.device-audio",
      code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "Die Audioaufnahme wurde beendet.",
        NSLocalizedFailureReasonErrorKey: error.localizedDescription,
      ]
    )
    finishBroadcastWithError(nsError)
  }
}
