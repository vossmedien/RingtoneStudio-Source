import Foundation
import XCTest

@testable import RingtoneStudioAudio

final class DeviceAudioCaptureManifestTests: XCTestCase {
  func testRoundTripPreservesFinishedCaptureEvidence() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)
    let sessionID = UUID()
    let deviceFileName = store.newAudioFileName(sessionID: sessionID, source: .deviceAudio)
    let microphoneFileName = store.newAudioFileName(sessionID: sessionID, source: .microphone)
    let request = DeviceAudioCaptureRequest(
      mode: .combined,
      deviceAudioGain: 0.65,
      microphoneGain: 0.35
    )
    let manifest = DeviceAudioCaptureManifest(
      sessionID: sessionID,
      phase: .finished,
      elapsed: 12.5,
      request: request,
      tracks: [
        DeviceAudioCaptureTrack(
          source: .deviceAudio,
          audioFileName: deviceFileName,
          firstTimestamp: 101,
          elapsed: 12.5,
          sampleRate: 48_000,
          channelCount: 2,
          frameCount: 600_000,
          nonSilentBufferCount: 24
        ),
        DeviceAudioCaptureTrack(
          source: .microphone,
          audioFileName: microphoneFileName,
          firstTimestamp: 101.125,
          elapsed: 12.25,
          sampleRate: 44_100,
          channelCount: 1,
          frameCount: 540_225,
          nonSilentBufferCount: 18
        ),
      ],
      evidence: [
        DeviceAudioCaptureEvidence(
          source: .deviceAudio,
          bufferCount: 30,
          frameCount: 600_000,
          nonSilentBufferCount: 24,
          elapsed: 12.5,
          sampleRate: 48_000,
          channelCount: 2
        ),
        DeviceAudioCaptureEvidence(
          source: .microphone,
          bufferCount: 26,
          frameCount: 540_225,
          nonSilentBufferCount: 18,
          elapsed: 12.25,
          sampleRate: 44_100,
          channelCount: 1
        ),
      ],
      message: "Fertig"
    )

    try store.save(manifest)
    let loaded = try XCTUnwrap(store.load())

    XCTAssertEqual(loaded.sessionID, sessionID)
    XCTAssertEqual(loaded.phase, .finished)
    XCTAssertEqual(loaded.elapsed, 12.5, accuracy: 0.001)
    XCTAssertEqual(loaded.mode, .combined)
    XCTAssertEqual(loaded.request, request)
    XCTAssertEqual(loaded.tracks.count, 2)
    XCTAssertEqual(loaded.sampleRate, 48_000)
    XCTAssertEqual(loaded.channelCount, 2)
    XCTAssertEqual(loaded.track(for: .deviceAudio)?.audioFileName, deviceFileName)
    XCTAssertEqual(loaded.track(for: .microphone)?.audioFileName, microphoneFileName)
    XCTAssertEqual(loaded.nonSilentBufferCount, 42)
    XCTAssertEqual(loaded.receivedBufferCount, 56)
    XCTAssertEqual(loaded.captureEvidence(for: .deviceAudio)?.bufferCount, 30)
  }

  func testCaptureRequestNormalizesModesAndCombinedHeadroom() {
    let deviceOnly = DeviceAudioCaptureRequest(
      mode: .deviceAudio,
      deviceAudioGain: 0.8,
      microphoneGain: 0.8
    )
    XCTAssertEqual(deviceOnly.deviceAudioGain, 0.8, accuracy: 0.001)
    XCTAssertEqual(deviceOnly.microphoneGain, 0, accuracy: 0.001)

    let combined = DeviceAudioCaptureRequest(
      mode: .combined,
      deviceAudioGain: 0.8,
      microphoneGain: 0.8
    )
    XCTAssertEqual(combined.deviceAudioGain, 0.5, accuracy: 0.001)
    XCTAssertEqual(combined.microphoneGain, 0.5, accuracy: 0.001)
    XCTAssertLessThanOrEqual(combined.deviceAudioGain + combined.microphoneGain, 1)
  }

  func testLoadsSchemaTwoManifestAndSynthesizesCaptureEvidence() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)
    let sessionID = UUID()
    let fileName = store.newAudioFileName(sessionID: sessionID, source: .deviceAudio)
    let manifestURL = store.capturesURL.appendingPathComponent("capture.json")
    let legacyManifest = Data(
      """
      {
        "schemaVersion": 2,
        "sessionID": "\(sessionID.uuidString)",
        "phase": "finished",
        "startedAt": "2026-08-31T20:00:00Z",
        "updatedAt": "2026-08-31T20:00:01Z",
        "elapsed": 1,
        "request": {
          "schemaVersion": 1,
          "mode": "deviceAudio",
          "deviceAudioGain": 1,
          "microphoneGain": 0
        },
        "tracks": [{
          "source": "deviceAudio",
          "audioFileName": "\(fileName)",
          "firstTimestamp": 100,
          "elapsed": 1,
          "sampleRate": 48000,
          "channelCount": 2,
          "frameCount": 48000,
          "nonSilentBufferCount": 5
        }],
        "message": "Fertig"
      }
      """.utf8
    )
    try legacyManifest.write(to: manifestURL, options: .atomic)

    let loaded = try XCTUnwrap(store.load())

    XCTAssertEqual(loaded.schemaVersion, DeviceAudioCaptureManifest.currentSchemaVersion)
    XCTAssertEqual(loaded.sessionID, sessionID)
    XCTAssertEqual(loaded.phase, .finished)
    XCTAssertEqual(loaded.receivedBufferCount, 5)
    XCTAssertEqual(loaded.captureEvidence(for: .deviceAudio)?.frameCount, 48_000)
    XCTAssertEqual(loaded.captureEvidence(for: .deviceAudio)?.nonSilentBufferCount, 5)
  }

  func testStoreRejectsUnnormalizedPersistedCaptureRequest() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)
    let requestURL = store.capturesURL.appendingPathComponent("request.json")
    let invalidRequest = Data(
      """
      {"schemaVersion":1,"mode":"combined","deviceAudioGain":1,"microphoneGain":1}
      """.utf8
    )
    try invalidRequest.write(to: requestURL, options: .atomic)

    XCTAssertThrowsError(try store.loadRequest()) { error in
      XCTAssertEqual(error as? DeviceAudioCaptureStoreError, .invalidManifest)
    }
  }

  func testStoreRejectsTrackThatWasNotRequested() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)
    let sessionID = UUID()
    let microphoneFileName = store.newAudioFileName(
      sessionID: sessionID,
      source: .microphone
    )
    let manifest = DeviceAudioCaptureManifest(
      sessionID: sessionID,
      phase: .finished,
      request: DeviceAudioCaptureRequest(mode: .deviceAudio),
      tracks: [
        DeviceAudioCaptureTrack(
          source: .microphone,
          audioFileName: microphoneFileName,
          firstTimestamp: 0,
          elapsed: 1,
          sampleRate: 48_000,
          channelCount: 1,
          frameCount: 48_000,
          nonSilentBufferCount: 1
        )
      ]
    )

    XCTAssertThrowsError(try store.save(manifest)) { error in
      XCTAssertEqual(error as? DeviceAudioCaptureStoreError, .invalidManifest)
    }
  }

  func testRejectsTraversingAudioFileNames() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)

    XCTAssertThrowsError(try store.audioURL(fileName: "../outside.caf")) { error in
      XCTAssertEqual(error as? DeviceAudioCaptureStoreError, .unsafeFileName)
    }
    XCTAssertThrowsError(try store.audioURL(fileName: "/tmp/outside.caf")) { error in
      XCTAssertEqual(error as? DeviceAudioCaptureStoreError, .unsafeFileName)
    }
  }

  func testResetRemovesManifestAndOwnedAudioFile() throws {
    let temporaryDirectory = makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let store = try DeviceAudioCaptureManifestStore(baseURL: temporaryDirectory)
    let sessionID = UUID()
    let fileName = store.newAudioFileName(sessionID: sessionID)
    let audioURL = try store.audioURL(fileName: fileName)
    try Data([1, 2, 3]).write(to: audioURL)
    try store.save(
      DeviceAudioCaptureManifest(
        sessionID: sessionID,
        phase: .failed,
        tracks: [
          DeviceAudioCaptureTrack(
            source: .deviceAudio,
            audioFileName: fileName,
            firstTimestamp: 0,
            elapsed: 1,
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            nonSilentBufferCount: 1
          )
        ]
      )
    )

    try store.reset()

    XCTAssertNil(try store.load())
    XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
  }

  private func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
