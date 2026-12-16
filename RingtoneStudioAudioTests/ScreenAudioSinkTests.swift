@preconcurrency import AVFoundation
import AudioToolbox
import XCTest

@testable import RingtoneStudioAudio

final class ScreenAudioSinkTests: XCTestCase {
  func testConcurrentFinishWithoutBuffersResumesEveryCallerExactlyOnce() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("empty.caf")
    let sink = ScreenAudioSink(outputURL: output, maximumDuration: 10)

    let first = Task { await screenAudioFinishOutcome(from: sink) }
    let second = Task { await screenAudioFinishOutcome(from: sink) }
    let firstOutcome = await first.value
    let secondOutcome = await second.value

    XCTAssertEqual(firstOutcome, .noAudioCaptured)
    XCTAssertEqual(secondOutcome, .noAudioCaptured)
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
  }

  func testCancelMakesFutureFinishReturnCancellationWithoutLeavingOutput() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("cancelled.caf")
    let sink = ScreenAudioSink(outputURL: output, maximumDuration: 10)

    await sink.cancel()
    let outcome = await screenAudioFinishOutcome(from: sink)

    XCTAssertEqual(outcome, .cancelled)
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
  }

  func testValidPCMSampleBuffersFinalizeLosslessCAFForEveryFinishCaller() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("screen-source.wav")
    let output = root.appendingPathComponent("screen-finalized.caf")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 0.25,
      sampleRate: 48_000,
      channels: 2,
      kind: .sine(frequency: 440, amplitude: 0.25)
    )
    let asset = AVURLAsset(url: source)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(tracks.first)
    let reader = try AVAssetReader(asset: asset)
    let readerOutput = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
    )
    readerOutput.alwaysCopiesSampleData = false
    XCTAssertTrue(reader.canAdd(readerOutput))
    reader.add(readerOutput)
    XCTAssertTrue(reader.startReading())

    let sink = ScreenAudioSink(outputURL: output, maximumDuration: 10)
    var submittedBufferCount = 0
    while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
      submittedBufferCount += 1
      sink.queue.sync {
        sink.consumeAudioSampleBuffer(sampleBuffer)
      }
    }
    XCTAssertGreaterThan(submittedBufferCount, 0)
    XCTAssertEqual(reader.status, .completed)

    async let first = sink.finish()
    async let second = sink.finish()
    let (firstResult, secondResult) = try await (first, second)

    XCTAssertEqual(firstResult.duration, 0.25, accuracy: 0.02)
    XCTAssertEqual(secondResult.duration, firstResult.duration, accuracy: 0.000_001)
    XCTAssertEqual(firstResult.sampleRate, 48_000, accuracy: 1)
    XCTAssertEqual(secondResult.sampleRate, firstResult.sampleRate, accuracy: 0.000_001)
    XCTAssertEqual(firstResult.channelCount, 2)
    XCTAssertEqual(secondResult.channelCount, firstResult.channelCount)
    let finalized = try AVAudioFile(forReading: output)
    XCTAssertGreaterThan(finalized.length, 0)
    XCTAssertEqual(finalized.processingFormat.sampleRate, 48_000, accuracy: 1)
    XCTAssertEqual(finalized.processingFormat.channelCount, 2)
  }
}

private func screenAudioFinishOutcome(from sink: ScreenAudioSink) async -> FinishOutcome {
  do {
    _ = try await sink.finish()
    return .success
  } catch is CancellationError {
    return .cancelled
  } catch let error as CaptureError {
    if case .noAudioCaptured = error { return .noAudioCaptured }
    return .other(error.localizedDescription)
  } catch {
    return .other(error.localizedDescription)
  }
}

private enum FinishOutcome: Equatable, Sendable {
  case success
  case noAudioCaptured
  case cancelled
  case other(String)
}
