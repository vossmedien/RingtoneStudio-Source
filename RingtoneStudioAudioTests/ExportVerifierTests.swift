import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class ExportVerifierTests: XCTestCase {
  func testVerifierRejectsInternallyValidFileWithWrongDuration() async throws {
    let fixture = try await makeVerifiedExport(duration: 4)
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    do {
      _ = try await ExportVerifier.verify(
        url: fixture.destination,
        expectedMaximumDuration: 8,
        expectedSampleRate: 44_100,
        expectedBitRate: 256_000,
        expectedChannelCount: 2
      )
      XCTFail("A shorter, otherwise valid AAC file must not satisfy an eight-second export")
    } catch let error as ExportError {
      guard case .verificationFailed(let reason) = error else {
        XCTFail("Unexpected export error: \(error)")
        return
      }
      XCTAssertTrue(reason.contains("erwartet") && reason.contains("8.0"), reason)
    }
  }

  func testVerifierRejectsTruncatedAACInsteadOfOnlyTrustingMetadata() async throws {
    let fixture = try await makeVerifiedExport(duration: 6)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let truncated = fixture.root.appendingPathComponent("truncated.m4r")
    var data = try Data(contentsOf: fixture.destination)
    XCTAssertGreaterThan(data.count, 4_096)
    data.removeLast(max(1_024, data.count / 3))
    try data.write(to: truncated, options: [.atomic])

    do {
      _ = try await ExportVerifier.verify(
        url: truncated,
        expectedMaximumDuration: 6,
        expectedSampleRate: 44_100,
        expectedBitRate: 256_000,
        expectedChannelCount: 2
      )
      XCTFail("A truncated AAC file must fail full streaming verification")
    } catch {
      XCTAssertTrue(error is ExportError, "Unexpected verification error: \(error)")
    }
  }

  private func makeVerifiedExport(duration: TimeInterval) async throws -> (
    root: URL,
    destination: URL
  ) {
    let root = try AudioTestSupport.temporaryDirectory()
    do {
      let source = root.appendingPathComponent("source.wav")
      let destination = root.appendingPathComponent("verified.m4r")
      try AudioTestSupport.makePCMFile(
        at: source,
        duration: max(10, duration + 1),
        sampleRate: 48_000,
        channels: 2,
        kind: .sine(frequency: 523.25, amplitude: 0.55)
      )
      let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
      let selection = try TimeSelection(
        start: 0.5,
        end: 0.5 + duration,
        sourceDuration: max(10, duration + 1)
      )
      _ = try await PreciseAACExporter(directories: directories).export(
        sourceURL: source,
        destinationURL: destination,
        selection: selection,
        configuration: .standard
      )
      return (root, destination)
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw error
    }
  }
}
