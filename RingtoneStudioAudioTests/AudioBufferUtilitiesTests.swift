@preconcurrency import AVFoundation
import XCTest

@testable import RingtoneStudioAudio

final class AudioBufferUtilitiesTests: XCTestCase {
  func testBufferPoolHasExplicitBoundAndRecyclesBuffers() throws {
    let format = try XCTUnwrap(
      AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 96_000,
        channels: 2,
        interleaved: false
      ))
    let pool = try XCTUnwrap(PCMBufferPool(format: format, frameCapacity: 4_096, count: 2))

    let first = try XCTUnwrap(pool.checkout())
    let second = try XCTUnwrap(pool.checkout())
    XCTAssertNil(pool.checkout(), "The real-time pool must fail explicitly instead of allocating")

    first.buffer.frameLength = 512
    pool.recycle(first)
    let recycled = try XCTUnwrap(pool.checkout())
    XCTAssertTrue(recycled === first)
    XCTAssertEqual(recycled.buffer.frameLength, 0)

    pool.recycle(recycled)
    pool.recycle(second)
  }

  func testCopyAndVectorizedLevelPreserveStereoSignal() throws {
    let format = try XCTUnwrap(
      AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        channels: 2,
        interleaved: false
      ))
    let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
    let destination = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
    source.frameLength = 1_024
    let sourceChannels = try XCTUnwrap(source.floatChannelData)
    for channel in 0..<2 {
      for frame in 0..<1_024 {
        sourceChannels[channel][frame] = frame.isMultiple(of: 2) ? 0.5 : -0.5
      }
    }

    XCTAssertTrue(AudioBufferUtilities.copy(source, into: destination))
    XCTAssertEqual(destination.frameLength, source.frameLength)
    let destinationChannels = try XCTUnwrap(destination.floatChannelData)
    XCTAssertEqual(destinationChannels[0][17], -0.5, accuracy: 0.000_1)
    XCTAssertEqual(destinationChannels[1][22], 0.5, accuracy: 0.000_1)

    let level = AudioBufferUtilities.levelSample(from: destination)
    XCTAssertEqual(level.peak, 0.5, accuracy: 0.000_1)
    XCTAssertEqual(level.rms, 0.5, accuracy: 0.000_1)
  }

  func testCopyRejectsInsufficientDestinationWithoutGrowingIt() throws {
    let format = try XCTUnwrap(
      AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 44_100,
        channels: 1,
        interleaved: false
      ))
    let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048))
    let destination = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
    source.frameLength = 2_048

    XCTAssertFalse(AudioBufferUtilities.copy(source, into: destination))
    XCTAssertEqual(destination.frameCapacity, 1_024)
  }
}
