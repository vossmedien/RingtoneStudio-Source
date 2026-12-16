@preconcurrency import AVFoundation
import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class WaveformAndImportTests: XCTestCase {
  func testAnalyzesMonoSineAtFortyFourOne() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("mono.wav")
    try AudioTestSupport.makePCMFile(
      at: url,
      duration: 2,
      sampleRate: 44_100,
      channels: 1,
      kind: .sine(frequency: 440, amplitude: 0.5)
    )

    let result = try await WaveformAnalyzer(readChunkFrames: 1_024).analyze(
      url: url, maximumSampleCount: 100)
    XCTAssertEqual(result.sampleRate, 44_100)
    XCTAssertEqual(result.duration, 2, accuracy: 0.01)
    XCTAssertLessThanOrEqual(result.samples.count, 101)
    XCTAssertGreaterThan(result.samples.map(\.peak).max() ?? 0, 0.49)
    XCTAssertEqual(result.samples.map(\.rms).max() ?? 0, 0.354, accuracy: 0.02)
  }

  func testAnalyzesStereoSilenceAtFortyEight() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("silence.aiff")
    try AudioTestSupport.makePCMFile(
      at: url,
      duration: 1.5,
      sampleRate: 48_000,
      channels: 2,
      kind: .silence
    )

    let result = try await WaveformAnalyzer().analyze(url: url, maximumSampleCount: 64)
    XCTAssertEqual(result.sampleRate, 48_000)
    XCTAssertEqual(result.sourceFrameCount, 72_000)
    XCTAssertTrue(result.samples.allSatisfy { $0.peak == 0 && $0.rms == 0 })
  }

  func testImporterReturnsMetadataAndRejectsUnsupportedExtension() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("source.wav")
    try AudioTestSupport.makePCMFile(
      at: url,
      duration: 1.25,
      sampleRate: 48_000,
      channels: 2,
      kind: .sine(frequency: 220, amplitude: 0.2)
    )

    let document = try await AudioFileImporter().inspect(url: url)
    XCTAssertEqual(document.displayName, "source")
    XCTAssertEqual(document.sampleRate, 48_000)
    XCTAssertEqual(document.channelCount, 2)
    XCTAssertEqual(document.duration, 1.25, accuracy: 0.01)

    let unsupported = root.appendingPathComponent("source.flac")
    try Data([0, 1, 2]).write(to: unsupported)
    do {
      _ = try await AudioFileImporter().inspect(url: unsupported)
      XCTFail("Unsupported input should fail")
    } catch {
      XCTAssertEqual(error as? AudioDocumentError, .unsupportedFormat("flac"))
    }

    let malformed = root.appendingPathComponent("broken.mp3")
    try Data(repeating: 0xCC, count: 4_096).write(to: malformed)
    do {
      _ = try await AudioFileImporter().inspect(url: malformed)
      XCTFail("Malformed input should fail")
    } catch {
      XCTAssertEqual(error as? AudioDocumentError, .unreadable)
    }

    let linked = root.appendingPathComponent("linked.wav")
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: url)
    do {
      _ = try await AudioFileImporter().inspect(url: linked)
      XCTFail("Symbolic-link input should fail")
    } catch {
      XCTAssertEqual(error as? AudioDocumentError, .symbolicLinkRejected)
    }
  }

  func testImporterAcceptsStandardIntegerPCMWaveFixture() async throws {
    let fixture = fixtureURL("e2e-sine-62s.wav")

    let document = try await AudioFileImporter().inspect(url: fixture)
    XCTAssertEqual(document.duration, 62, accuracy: 0.01)
    XCTAssertEqual(document.sampleRate, 44_100)
    XCTAssertEqual(document.channelCount, 1)
  }

  func testImporterDecodesEveryDeclaredInputFormat() async throws {
    for fileName in [
      "format-sine-2s.mp3",
      "format-sine-2s.m4a",
      "format-sine-2s.wav",
      "format-sine-2s.aiff",
      "format-sine-2s.caf",
    ] {
      let document = try await AudioFileImporter().inspect(url: fixtureURL(fileName))
      XCTAssertEqual(document.duration, 2, accuracy: 0.08, fileName)
      XCTAssertEqual(document.sampleRate, 44_100, accuracy: 1, fileName)
      XCTAssertEqual(document.channelCount, 1, fileName)
    }
  }

  private func fixtureURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Tests/Fixtures/\(name)")
  }
}
