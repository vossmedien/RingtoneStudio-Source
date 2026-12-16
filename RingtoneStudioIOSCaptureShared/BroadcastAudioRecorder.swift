@preconcurrency import AVFoundation
import CoreMedia
import Foundation

enum BroadcastAudioRecorderError: LocalizedError {
  case notStarted
  case invalidSampleBuffer
  case unsupportedFormat
  case formatChanged(DeviceAudioCaptureSource)
  case copyFailed(OSStatus)

  var errorDescription: String? {
    switch self {
    case .notStarted:
      "Die Audioaufnahme wurde nicht initialisiert."
    case .invalidSampleBuffer:
      "ReplayKit hat einen ungültigen Audiobuffer geliefert."
    case .unsupportedFormat:
      "Das von ReplayKit gelieferte Audioformat wird nicht unterstützt."
    case .formatChanged(let source):
      "Das Audioformat für \(source == .deviceAudio ? "Geräteaudio" : "Mikrofon") hat sich während der Aufnahme unerwartet geändert."
    case .copyFailed(let status):
      "Ein ReplayKit-Audiobuffer konnte nicht kopiert werden (OSStatus \(status))."
    }
  }
}

final class BroadcastAudioRecorder {
  static let maximumDuration: TimeInterval = 15 * 60

  private let store: DeviceAudioCaptureManifestStore
  private var manifest: DeviceAudioCaptureManifest?
  private var writers: [DeviceAudioCaptureSource: BroadcastTrackWriter] = [:]
  private var lastManifestWrite: TimeInterval = 0
  private var lastHeartbeatWriteAt = Date.distantPast

  init(store: DeviceAudioCaptureManifestStore) {
    self.store = store
  }

  func start(request explicitRequest: DeviceAudioCaptureRequest? = nil) throws {
    if let existing = try store.load(), existing.phase == .finished {
      throw DeviceAudioCaptureStoreError.unconsumedCapture
    }
    try store.resetCapture()
    let request: DeviceAudioCaptureRequest
    if let explicitRequest {
      request = explicitRequest
    } else {
      request = try store.loadRequest() ?? DeviceAudioCaptureRequest()
    }
    try store.saveRequest(request)
    let manifest = DeviceAudioCaptureManifest(
      phase: .recording,
      request: request,
      message: recordingMessage(for: request.mode)
    )
    try store.save(manifest)
    self.manifest = manifest
    lastHeartbeatWriteAt = Date()
  }

  func append(_ sampleBuffer: CMSampleBuffer) throws {
    try append(sampleBuffer, source: .deviceAudio)
  }

  func append(
    _ sampleBuffer: CMSampleBuffer,
    source: DeviceAudioCaptureSource
  ) throws {
    guard var manifest else { throw BroadcastAudioRecorderError.notStarted }
    guard manifest.phase == .recording else { return }
    guard shouldCapture(source, for: manifest.mode) else { return }

    let writer: BroadcastTrackWriter
    if let existing = writers[source] {
      writer = existing
    } else {
      let fileName = store.newAudioFileName(sessionID: manifest.sessionID, source: source)
      writer = BroadcastTrackWriter(source: source, fileName: fileName, store: store)
      writers[source] = writer
    }

    let result = try writer.append(sampleBuffer)
    let track = result.track
    if let index = manifest.tracks.firstIndex(where: { $0.source == source }) {
      manifest.tracks[index] = track
    } else {
      manifest.tracks.append(track)
      manifest.tracks.sort { $0.source.rawValue < $1.source.rawValue }
    }
    if let index = manifest.evidence.firstIndex(where: { $0.source == source }) {
      manifest.evidence[index] = result.evidence
    } else {
      manifest.evidence.append(result.evidence)
      manifest.evidence.sort { $0.source.rawValue < $1.source.rawValue }
    }
    manifest.elapsed = max(manifest.elapsed, manifest.tracks.map(\.elapsed).max() ?? 0)
    if manifest.elapsed >= Self.maximumDuration {
      // ReplayKit can deliver one buffer across the duration boundary. Keep
      // the usable capture and complete it instead of sending it through the
      // failure path, which deletes every track.
      manifest.elapsed = Self.maximumDuration
      for index in manifest.tracks.indices {
        manifest.tracks[index].elapsed = min(
          manifest.tracks[index].elapsed,
          Self.maximumDuration
        )
      }
      for index in manifest.evidence.indices {
        manifest.evidence[index].elapsed = min(
          manifest.evidence[index].elapsed,
          Self.maximumDuration
        )
      }
      self.manifest = manifest
      _ = try finish()
      return
    }
    self.manifest = manifest
    if manifest.elapsed - lastManifestWrite >= 0.25 {
      try store.save(manifest)
      lastManifestWrite = manifest.elapsed
      lastHeartbeatWriteAt = Date()
    }
  }

  func heartbeat() throws {
    guard var manifest else { throw BroadcastAudioRecorderError.notStarted }
    guard manifest.phase == .recording || manifest.phase == .paused else { return }
    let now = Date()
    guard now.timeIntervalSince(lastHeartbeatWriteAt) >= 0.5 else { return }
    manifest.elapsed = max(
      manifest.elapsed,
      min(now.timeIntervalSince(manifest.startedAt), Self.maximumDuration)
    )
    try store.save(manifest)
    self.manifest = manifest
    lastHeartbeatWriteAt = now
  }

  func pause() throws {
    guard manifest?.phase == .recording else { return }
    try updatePhase(.paused, message: "Audioaufnahme pausiert.")
  }

  func resume() throws {
    guard let manifest else { throw BroadcastAudioRecorderError.notStarted }
    guard manifest.phase == .paused else { return }
    try updatePhase(.recording, message: recordingMessage(for: manifest.mode))
  }

  @discardableResult
  func finish() throws -> DeviceAudioCaptureManifest {
    guard var manifest else { throw BroadcastAudioRecorderError.notStarted }
    guard manifest.phase == .recording || manifest.phase == .paused else { return manifest }
    for writer in writers.values {
      writer.close()
    }

    let unusableTracks = manifest.tracks.filter { !$0.containsUsableAudio }
    for track in unusableTracks {
      try? store.removeAudioFile(named: track.audioFileName)
    }
    manifest.tracks = manifest.usableTracks

    if manifest.tracks.isEmpty {
      manifest.phase = .failed
      manifest.message = failureMessage(for: manifest)
    } else {
      manifest.phase = .finished
      manifest.message = completionMessage(for: manifest)
    }
    try store.save(manifest)
    self.manifest = manifest
    writers.removeAll()
    return manifest
  }

  func fail(_ error: any Error) {
    guard manifest?.phase == .recording || manifest?.phase == .paused else { return }
    for writer in writers.values {
      writer.close()
      try? store.removeAudioFile(named: writer.fileName)
    }
    writers.removeAll()
    guard var manifest else { return }
    manifest.phase = .failed
    manifest.message = error.localizedDescription
    manifest.tracks.removeAll()
    try? store.save(manifest)
    self.manifest = manifest
  }

  private func updatePhase(_ phase: DeviceAudioCapturePhase, message: String) throws {
    guard var manifest else { throw BroadcastAudioRecorderError.notStarted }
    manifest.phase = phase
    manifest.message = message
    try store.save(manifest)
    self.manifest = manifest
    lastHeartbeatWriteAt = Date()
  }

  private func shouldCapture(
    _ source: DeviceAudioCaptureSource,
    for mode: DeviceAudioCaptureMode
  ) -> Bool {
    switch source {
    case .deviceAudio: mode.includesDeviceAudio
    case .microphone: mode.includesMicrophone
    }
  }

  private func recordingMessage(for mode: DeviceAudioCaptureMode) -> String {
    switch mode {
    case .deviceAudio:
      "Geräteaudio wird aufgenommen. Das Mikrofon ist aus."
    case .microphone:
      "Das Mikrofon wird aufgenommen. Geräteaudio ist aus."
    case .combined:
      "Geräteaudio und Mikrofon werden als getrennte Spuren aufgenommen."
    }
  }

  private func completionMessage(for manifest: DeviceAudioCaptureManifest) -> String {
    let hasDeviceAudio = manifest.track(for: .deviceAudio)?.containsUsableAudio == true
    let hasMicrophone = manifest.track(for: .microphone)?.containsUsableAudio == true
    return switch (manifest.mode, hasDeviceAudio, hasMicrophone) {
    case (.combined, true, true):
      "Geräteaudio und Mikrofon wurden aufgenommen und können gemischt werden."
    case (.combined, true, false):
      "Geräteaudio wurde aufgenommen; vom Mikrofon kam kein hörbares Signal."
    case (.combined, false, true):
      "Mikrofon wurde aufgenommen; Geräteaudio kam stumm an oder war geschützt."
    case (.microphone, _, true):
      "Mikrofon wurde lokal aufgenommen und kann übernommen werden."
    default:
      "Geräteaudio wurde lokal aufgenommen und kann übernommen werden."
    }
  }

  private func failureMessage(for manifest: DeviceAudioCaptureManifest) -> String {
    guard !manifest.evidence.isEmpty else {
      return
        "ReplayKit hat während der Systemaufnahme keine angeforderten Audiobuffer geliefert. Die Quelle wurde von iOS nicht für die Broadcast-Extension freigegeben."
    }
    guard manifest.evidence.allSatisfy({ $0.nonSilentBufferCount == 0 }) else {
      return
        "ReplayKit hat ein Signal geliefert, die Aufnahme war aber zu kurz für eine verwendbare Audiospur."
    }
    return
      "ReplayKit hat nur stille Audiobuffer geliefert. Geschützte oder von der Quell-App ausgeschlossene Inhalte bleiben dadurch stumm."
  }
}

private struct BroadcastTrackWriteResult {
  let track: DeviceAudioCaptureTrack
  let evidence: DeviceAudioCaptureEvidence
}

private final class BroadcastTrackWriter {
  let source: DeviceAudioCaptureSource
  let fileName: String

  private let store: DeviceAudioCaptureManifestStore
  private var audioFile: AVAudioFile?
  private var recordingFormat: AVAudioFormat?
  private var firstTimestamp: CMTime?
  private var writtenFrameCount: AVAudioFramePosition = 0
  private var receivedBufferCount = 0
  private var nonSilentBufferCount = 0
  private var elapsed: TimeInterval = 0

  init(
    source: DeviceAudioCaptureSource,
    fileName: String,
    store: DeviceAudioCaptureManifestStore
  ) {
    self.source = source
    self.fileName = fileName
    self.store = store
  }

  func append(_ sampleBuffer: CMSampleBuffer) throws -> BroadcastTrackWriteResult {
    guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer),
      let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer)
    else {
      throw BroadcastAudioRecorderError.invalidSampleBuffer
    }
    let format = AVAudioFormat(cmAudioFormatDescription: formatDescription)
    guard format.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
      format.sampleRate > 0, format.channelCount > 0
    else {
      throw BroadcastAudioRecorderError.unsupportedFormat
    }

    let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
    guard frameCount > 0, frameCount <= Int(Int32.max),
      let pcmBuffer = AVAudioPCMBuffer(
        pcmFormat: format,
        frameCapacity: AVAudioFrameCount(frameCount)
      )
    else {
      throw BroadcastAudioRecorderError.invalidSampleBuffer
    }
    pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
    let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sampleBuffer,
      at: 0,
      frameCount: Int32(frameCount),
      into: pcmBuffer.mutableAudioBufferList
    )
    guard copyStatus == noErr else {
      throw BroadcastAudioRecorderError.copyFailed(copyStatus)
    }

    if let recordingFormat {
      guard recordingFormat == format else {
        throw BroadcastAudioRecorderError.formatChanged(source)
      }
    } else {
      let outputURL = try store.audioURL(fileName: fileName)
      audioFile = try AVAudioFile(
        forWriting: outputURL,
        settings: format.settings,
        commonFormat: format.commonFormat,
        interleaved: format.isInterleaved
      )
      recordingFormat = format
      firstTimestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    }

    try audioFile?.write(from: pcmBuffer)
    writtenFrameCount += AVAudioFramePosition(frameCount)
    receivedBufferCount += 1
    measureLevel(in: pcmBuffer)

    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    let timestampElapsed = firstTimestamp.map { CMTimeGetSeconds(timestamp - $0) } ?? 0
    let frameElapsed = Double(writtenFrameCount) / format.sampleRate
    elapsed = max(0, max(timestampElapsed.isFinite ? timestampElapsed : 0, frameElapsed))

    let track = DeviceAudioCaptureTrack(
      source: source,
      audioFileName: fileName,
      firstTimestamp: firstTimestamp.map { CMTimeGetSeconds($0) } ?? 0,
      elapsed: elapsed,
      sampleRate: format.sampleRate,
      channelCount: Int(format.channelCount),
      frameCount: Int64(writtenFrameCount),
      nonSilentBufferCount: nonSilentBufferCount
    )
    let evidence = DeviceAudioCaptureEvidence(
      source: source,
      bufferCount: receivedBufferCount,
      frameCount: Int64(writtenFrameCount),
      nonSilentBufferCount: nonSilentBufferCount,
      elapsed: elapsed,
      sampleRate: format.sampleRate,
      channelCount: Int(format.channelCount)
    )
    return BroadcastTrackWriteResult(track: track, evidence: evidence)
  }

  func close() {
    audioFile = nil
    recordingFormat = nil
  }

  private func measureLevel(in buffer: AVAudioPCMBuffer) {
    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    guard frameCount > 0, channelCount > 0 else { return }
    let stride = max(1, frameCount / 256)
    var peak: Float = 0

    switch buffer.format.commonFormat {
    case .pcmFormatFloat32:
      guard let channelData = buffer.floatChannelData else { return }
      for channel in 0..<channelCount {
        let samples = channelData[buffer.format.isInterleaved ? 0 : channel]
        var frame = 0
        while frame < frameCount {
          peak = max(
            peak,
            abs(
              samples[
                sampleIndex(
                  frame: frame,
                  channel: channel,
                  channelCount: channelCount,
                  isInterleaved: buffer.format.isInterleaved
                )]))
          frame += stride
        }
      }
    case .pcmFormatFloat64:
      return
    case .pcmFormatInt16:
      guard let channelData = buffer.int16ChannelData else { return }
      for channel in 0..<channelCount {
        let samples = channelData[buffer.format.isInterleaved ? 0 : channel]
        var frame = 0
        while frame < frameCount {
          let sample = samples[
            sampleIndex(
              frame: frame,
              channel: channel,
              channelCount: channelCount,
              isInterleaved: buffer.format.isInterleaved
            )]
          peak = max(peak, abs(Float(sample) / Float(Int16.max)))
          frame += stride
        }
      }
    case .pcmFormatInt32:
      guard let channelData = buffer.int32ChannelData else { return }
      for channel in 0..<channelCount {
        let samples = channelData[buffer.format.isInterleaved ? 0 : channel]
        var frame = 0
        while frame < frameCount {
          let sample = samples[
            sampleIndex(
              frame: frame,
              channel: channel,
              channelCount: channelCount,
              isInterleaved: buffer.format.isInterleaved
            )]
          peak = max(peak, abs(Float(sample) / Float(Int32.max)))
          frame += stride
        }
      }
    case .otherFormat:
      return
    @unknown default:
      return
    }
    if peak > 0.000_1 { nonSilentBufferCount += 1 }
  }

  private func sampleIndex(
    frame: Int,
    channel: Int,
    channelCount: Int,
    isInterleaved: Bool
  ) -> Int {
    isInterleaved ? frame * channelCount + channel : frame
  }
}
