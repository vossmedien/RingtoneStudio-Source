@preconcurrency import AVFoundation
import AudioToolbox
import Foundation
import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class DeviceAudioCapturePipelineTests: XCTestCase {
  func testCaptureMixRecoverySnapshotRoundTripsRelativeNames() throws {
    let selection = try TimeSelection(start: 0, end: 2, sourceDuration: 2)
    let snapshot = ProjectSnapshot(
      sourceBookmark: nil,
      temporaryRecordingRelativePath: "master.caf",
      displayName: "Recovered capture",
      sourceDuration: 2,
      selection: selection,
      exportConfiguration: .standard,
      loopEnabled: false,
      captureMix: CaptureMixRecoverySnapshot(
        modeIdentifier: DeviceAudioCaptureMode.combined.rawValue,
        masterRelativePath: "master.caf",
        sources: [
          CaptureMixRecoverySource(
            sourceIdentifier: DeviceAudioCaptureSource.deviceAudio.rawValue,
            relativePath: "device.caf",
            firstTimestamp: 0,
            gain: 0.5,
            isMuted: false
          )
        ],
        soloSourceIdentifier: nil
      )
    )

    let decoded = try JSONDecoder().decode(
      ProjectSnapshot.self,
      from: JSONEncoder().encode(snapshot)
    )

    XCTAssertEqual(decoded.captureMix?.masterRelativePath, "master.caf")
    XCTAssertEqual(decoded.captureMix?.sources.first?.relativePath, "device.caf")

    var legacyJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
    )
    legacyJSON.removeValue(forKey: "captureMix")
    let legacy = try JSONDecoder().decode(
      ProjectSnapshot.self,
      from: JSONSerialization.data(withJSONObject: legacyJSON)
    )
    XCTAssertNil(legacy.captureMix)
  }

  @MainActor
  func testPrepareForNewCapturePreservesFinishedCaptureUntilItIsConsumed() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(baseURL: root)
    let sessionID = UUID()
    let fileName = store.newAudioFileName(sessionID: sessionID, source: .deviceAudio)
    let audioURL = try store.audioURL(fileName: fileName)
    try Data([1, 2, 3]).write(to: audioURL, options: .atomic)
    let manifest = DeviceAudioCaptureManifest(
      sessionID: sessionID,
      phase: .finished,
      elapsed: 2,
      request: DeviceAudioCaptureRequest(mode: .deviceAudio),
      tracks: [
        DeviceAudioCaptureTrack(
          source: .deviceAudio,
          audioFileName: fileName,
          firstTimestamp: 0,
          elapsed: 2,
          sampleRate: 44_100,
          channelCount: 1,
          frameCount: 88_200,
          nonSilentBufferCount: 2
        )
      ],
      evidence: [
        DeviceAudioCaptureEvidence(
          source: .deviceAudio,
          bufferCount: 2,
          frameCount: 88_200,
          nonSilentBufferCount: 2,
          elapsed: 2,
          sampleRate: 44_100,
          channelCount: 1
        )
      ]
    )
    try store.save(manifest)
    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)

    try await service.prepareForNewCapture()

    let snapshot = try await service.snapshot()
    XCTAssertEqual(snapshot?.phase, .finished)
    XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
  }

  @MainActor
  func testPrepareForNewCaptureRecoversCorruptPersistedManifest() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(
      baseURL: root.appendingPathComponent("AppGroup", isDirectory: true)
    )
    let manifestURL = store.capturesURL.appendingPathComponent("capture.json")
    try Data("{not-json".utf8).write(to: manifestURL, options: .atomic)
    let orphanURL = store.capturesURL.appendingPathComponent("device-audio-orphan.caf")
    try Data([1, 2, 3]).write(to: orphanURL, options: .atomic)

    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)
    let request = DeviceAudioCaptureRequest(mode: .microphone)

    try await service.prepareForNewCapture(request: request)

    let snapshot = try await service.snapshot()
    let storedRequest = try await service.captureRequest()

    XCTAssertNil(snapshot)
    XCTAssertEqual(storedRequest, request)
    XCTAssertFalse(FileManager.default.fileExists(atPath: manifestURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
  }

  @MainActor
  func testPrepareForNewCaptureRecoversInterruptedRecordingAfterHeartbeatExpires()
    async throws
  {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(
      baseURL: root.appendingPathComponent("AppGroup", isDirectory: true)
    )
    let sessionID = UUID()
    let fileName = store.newAudioFileName(sessionID: sessionID, source: .deviceAudio)
    let audioURL = try store.audioURL(fileName: fileName)
    try Data([1, 2, 3]).write(to: audioURL, options: .atomic)
    let staleDate = Date().addingTimeInterval(-30)
    let staleManifest = DeviceAudioCaptureManifest(
      sessionID: sessionID,
      phase: .recording,
      startedAt: staleDate,
      updatedAt: staleDate,
      elapsed: 6,
      request: DeviceAudioCaptureRequest(mode: .deviceAudio),
      tracks: [
        DeviceAudioCaptureTrack(
          source: .deviceAudio,
          audioFileName: fileName,
          firstTimestamp: 100,
          elapsed: 6,
          sampleRate: 44_100,
          channelCount: 2,
          frameCount: 264_600,
          nonSilentBufferCount: 0
        )
      ],
      evidence: [
        DeviceAudioCaptureEvidence(
          source: .deviceAudio,
          bufferCount: 258,
          frameCount: 264_600,
          nonSilentBufferCount: 0,
          elapsed: 6,
          sampleRate: 44_100,
          channelCount: 2
        )
      ]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(staleManifest).write(
      to: store.capturesURL.appendingPathComponent("capture.json"),
      options: .atomic
    )

    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)
    let nextRequest = DeviceAudioCaptureRequest(mode: .microphone)

    try await service.prepareForNewCapture(request: nextRequest)

    let snapshot = try await service.snapshot()
    let captureRequest = try await service.captureRequest()
    XCTAssertNil(snapshot)
    XCTAssertEqual(captureRequest, nextRequest)
    XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
  }

  @MainActor
  func testCaptureRequestRecoversCorruptPersistedRequest() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(
      baseURL: root.appendingPathComponent("AppGroup", isDirectory: true)
    )
    let requestURL = store.capturesURL.appendingPathComponent("request.json")
    try Data("{not-json".utf8).write(to: requestURL, options: .atomic)
    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)

    let request = try await service.captureRequest()

    XCTAssertEqual(request, DeviceAudioCaptureRequest())
    XCTAssertFalse(FileManager.default.fileExists(atPath: requestURL.path))
  }

  func testCaptureWithoutAppAudioFailsWithoutPublishingAFile() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(baseURL: root)
    let recorder = BroadcastAudioRecorder(store: store)
    try recorder.start()
    let manifest = try recorder.finish()

    XCTAssertEqual(manifest.phase, .failed)
    XCTAssertNil(manifest.audioFileName)
    XCTAssertTrue(manifest.tracks.isEmpty)
    XCTAssertTrue(manifest.evidence.isEmpty)
    XCTAssertEqual(manifest.nonSilentBufferCount, 0)
    XCTAssertTrue(manifest.message?.contains("keine angeforderten Audiobuffer") == true)
    let persisted = try XCTUnwrap(store.load())
    XCTAssertEqual(persisted.phase, .failed)
    XCTAssertNil(persisted.audioFileName)
  }

  @MainActor
  func testPCMAppAudioBuffersBecomeConsumableManagedRecording() async throws {
    let sourceURL = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "e2e-sine-62s", withExtension: "wav")
    )
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(
      baseURL: root.appendingPathComponent("AppGroup", isDirectory: true)
    )
    let recorder = BroadcastAudioRecorder(store: store)
    try recorder.start(request: DeviceAudioCaptureRequest(mode: .deviceAudio))

    let asset = AVURLAsset(url: sourceURL)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(tracks.first)
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: .zero,
      duration: CMTime(seconds: 3, preferredTimescale: 44_100)
    )
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
    )
    XCTAssertTrue(reader.canAdd(output))
    reader.add(output)
    XCTAssertTrue(reader.startReading())

    while let sampleBuffer = output.copyNextSampleBuffer() {
      try recorder.append(sampleBuffer)
    }
    XCTAssertEqual(reader.status, .completed)

    let finished = try recorder.finish()
    XCTAssertEqual(finished.phase, .finished)
    let replacement = BroadcastAudioRecorder(store: store)
    XCTAssertThrowsError(try replacement.start()) { error in
      XCTAssertEqual(error as? DeviceAudioCaptureStoreError, .unconsumedCapture)
    }
    XCTAssertNoThrow(try recorder.heartbeat())
    XCTAssertEqual(try store.load()?.phase, .finished)
    XCTAssertEqual(finished.mode, .deviceAudio)
    XCTAssertEqual(finished.tracks.count, 1)
    XCTAssertEqual(finished.track(for: .deviceAudio)?.containsUsableAudio, true)
    XCTAssertEqual(finished.elapsed, 3, accuracy: 0.1)
    XCTAssertEqual(finished.sampleRate, 44_100, accuracy: 1)
    XCTAssertEqual(finished.channelCount, 1)
    XCTAssertGreaterThan(finished.nonSilentBufferCount, 0)
    XCTAssertGreaterThan(
      try XCTUnwrap(finished.captureEvidence(for: .deviceAudio)).bufferCount,
      0
    )

    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(
      directories: directories,
      store: store
    )
    let imported = try await service.consumeFinishedCapture()
    let document = imported.document
    try await service.acknowledgeImportedCapture(sessionID: imported.sessionID)

    XCTAssertTrue(document.isTemporaryRecording)
    XCTAssertNil(imported.mixSession)
    XCTAssertEqual(document.duration, 3, accuracy: 0.1)
    XCTAssertEqual(document.sampleRate, 44_100, accuracy: 1)
    XCTAssertEqual(document.channelCount, 1)
    XCTAssertEqual(
      document.url.deletingLastPathComponent().standardizedFileURL,
      directories.recordings.standardizedFileURL
    )
    XCTAssertTrue(FileManager.default.fileExists(atPath: document.url.path))
    let consumedManifest = try await serviceSnapshot(service)
    XCTAssertEqual(consumedManifest.phase, .consumed)
    XCTAssertTrue(consumedManifest.tracks.isEmpty)
  }

  @MainActor
  func testCombinedTracksAreTimestampAlignedMixedAndConsumed() async throws {
    let sourceURL = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "e2e-sine-62s", withExtension: "wav")
    )
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(
      baseURL: root.appendingPathComponent("AppGroup", isDirectory: true)
    )
    let request = DeviceAudioCaptureRequest(
      mode: .combined,
      deviceAudioGain: 0.5,
      microphoneGain: 0.5
    )
    let recorder = BroadcastAudioRecorder(store: store)
    try recorder.start(request: request)

    let asset = AVURLAsset(url: sourceURL)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(tracks.first)
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: .zero,
      duration: CMTime(seconds: 2, preferredTimescale: 44_100)
    )
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
    )
    XCTAssertTrue(reader.canAdd(output))
    reader.add(output)
    XCTAssertTrue(reader.startReading())

    while let sampleBuffer = output.copyNextSampleBuffer() {
      try recorder.append(sampleBuffer, source: .deviceAudio)
      try recorder.append(sampleBuffer, source: .microphone)
    }
    XCTAssertEqual(reader.status, .completed)

    var finished = try recorder.finish()
    XCTAssertEqual(finished.phase, .finished)
    XCTAssertEqual(finished.mode, .combined)
    XCTAssertEqual(finished.usableTracks.count, 2)
    XCTAssertEqual(finished.evidence.map(\.source), [.deviceAudio, .microphone])
    XCTAssertEqual(finished.track(for: .deviceAudio)?.containsUsableAudio, true)
    XCTAssertEqual(finished.track(for: .microphone)?.containsUsableAudio, true)

    let microphoneIndex = try XCTUnwrap(
      finished.tracks.firstIndex(where: { $0.source == .microphone })
    )
    finished.tracks[microphoneIndex].firstTimestamp += 0.25
    try store.save(finished)

    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)
    let imported = try await service.consumeFinishedCapture()
    let document = imported.document
    try await service.acknowledgeImportedCapture(sessionID: imported.sessionID)

    XCTAssertEqual(document.duration, 2.25, accuracy: 0.12)
    XCTAssertGreaterThan(document.sampleRate, 0)
    XCTAssertGreaterThan(document.channelCount, 0)
    XCTAssertTrue(FileManager.default.fileExists(atPath: document.url.path))
    let peak = try peakAmplitude(in: document.url)
    XCTAssertGreaterThan(peak, 0.001)
    XCTAssertLessThanOrEqual(peak, 1.001)
    let mixSession = try XCTUnwrap(imported.mixSession)
    XCTAssertEqual(mixSession.sources.count, 2)
    XCTAssertTrue(mixSession.sources.allSatisfy(\.isAvailable))
    for source in mixSession.sources {
      XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(source.audioURL).path))
    }

    let consumedManifest = try await serviceSnapshot(service)
    XCTAssertEqual(consumedManifest.phase, .consumed)
    XCTAssertTrue(consumedManifest.tracks.isEmpty)
  }

  @MainActor
  func testCombinedCaptureKeepsUsableDeviceTrackWhenMicrophoneIsMissing() async throws {
    let sourceURL = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "e2e-sine-62s", withExtension: "wav")
    )
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = try DeviceAudioCaptureManifestStore(baseURL: root)
    let recorder = BroadcastAudioRecorder(store: store)
    try recorder.start(request: DeviceAudioCaptureRequest(mode: .combined))

    let asset = AVURLAsset(url: sourceURL)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(tracks.first)
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: .zero,
      duration: CMTime(seconds: 1, preferredTimescale: 44_100)
    )
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
    )
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    while let sampleBuffer = output.copyNextSampleBuffer() {
      try recorder.append(sampleBuffer, source: .deviceAudio)
    }

    let finished = try recorder.finish()
    XCTAssertEqual(finished.phase, .finished)
    XCTAssertEqual(finished.usableTracks.map(\.source), [.deviceAudio])
    XCTAssertTrue(finished.message?.contains("Mikrofon") == true)

    let capturedTrack = try XCTUnwrap(finished.track(for: .deviceAudio))
    let capturedURL = try store.audioURL(fileName: capturedTrack.audioFileName)
    let capturedPeak = try peakFrameMagnitude(in: capturedURL)
    let directories = try AppDirectories(
      baseURL: root.appendingPathComponent("AppData", isDirectory: true)
    )
    let service = DeviceAudioCaptureService(directories: directories, store: store)
    let imported = try await service.consumeFinishedCapture()
    let document = imported.document
    try await service.acknowledgeImportedCapture(sessionID: imported.sessionID)
    let mixedPeak = try peakFrameMagnitude(in: document.url)
    var mixSession = try XCTUnwrap(imported.mixSession)
    let managedSource = try XCTUnwrap(mixSession.source(.deviceAudio))
    let managedSourceURL = try XCTUnwrap(managedSource.audioURL)

    XCTAssertGreaterThan(capturedPeak, 0.001)
    XCTAssertGreaterThan(mixedPeak / capturedPeak, 0.3)
    XCTAssertLessThan(mixedPeak, capturedPeak)
    XCTAssertFalse(FileManager.default.fileExists(atPath: capturedURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: managedSourceURL.path))

    let deviceIndex = try XCTUnwrap(
      mixSession.sources.firstIndex(where: { $0.source == .deviceAudio })
    )
    mixSession.sources[deviceIndex].gain = 0.25
    let remixedDocument = try await service.remixCapture(mixSession)
    let remixedPeak = try peakFrameMagnitude(in: remixedDocument.url)
    XCTAssertEqual(remixedDocument.url, document.url)
    XCTAssertEqual(remixedPeak / mixedPeak, 0.5, accuracy: 0.05)

    try await service.removeManagedMixSources(mixSession)
    XCTAssertFalse(FileManager.default.fileExists(atPath: managedSourceURL.path))
    let consumedManifest = try await serviceSnapshot(service)
    XCTAssertEqual(consumedManifest.phase, .consumed)
  }

  private func serviceSnapshot(
    _ service: DeviceAudioCaptureService
  ) async throws -> DeviceAudioCaptureManifest {
    let snapshot = try await service.snapshot()
    return try XCTUnwrap(snapshot)
  }

  private func peakAmplitude(in url: URL) throws -> Float {
    let file = try AVAudioFile(forReading: url)
    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat,
        frameCapacity: 4_096
      )
    else {
      XCTFail("PCM-Puffer konnte nicht erstellt werden")
      return 0
    }
    var peak: Float = 0
    while file.framePosition < file.length {
      try file.read(into: buffer)
      guard let channels = buffer.floatChannelData else { continue }
      for channel in 0..<Int(buffer.format.channelCount) {
        for frame in 0..<Int(buffer.frameLength) {
          peak = max(peak, abs(channels[channel][frame]))
        }
      }
    }
    return peak
  }

  private func peakFrameMagnitude(in url: URL) throws -> Float {
    let file = try AVAudioFile(forReading: url)
    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat,
        frameCapacity: 4_096
      )
    else {
      XCTFail("PCM-Puffer konnte nicht erstellt werden")
      return 0
    }
    var peak: Float = 0
    while file.framePosition < file.length {
      try file.read(into: buffer)
      guard let channels = buffer.floatChannelData else { continue }
      for frame in 0..<Int(buffer.frameLength) {
        var sumOfSquares: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
          let sample = channels[channel][frame]
          sumOfSquares += sample * sample
        }
        peak = max(peak, sqrt(sumOfSquares))
      }
    }
    return peak
  }
}
