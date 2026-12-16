import Foundation
import RingtoneStudioCore
import XCTest

@testable import RingtoneStudioAudio

final class PreciseAACExporterIntegrationTests: XCTestCase {
  func testExportsThirtySecondRingtoneFromBundledFixtureWithoutMutatingSource() async throws {
    let sourceURL = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "e2e-sine-62s", withExtension: "wav")
    )
    let sourceData = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let destinationURL = root.appendingPathComponent("integration-tone.m4r")
    let selection = try TimeSelection(start: 7.25, end: 37.25, sourceDuration: 62)
    var configuration = ExportConfiguration.standard
    configuration.fadeInDuration = 0.5
    configuration.fadeOutDuration = 0.5

    let verification = try await PreciseAACExporter(directories: directories).export(
      sourceURL: sourceURL,
      destinationURL: destinationURL,
      selection: selection,
      configuration: configuration
    )

    XCTAssertEqual(verification.url, destinationURL)
    XCTAssertEqual(verification.formatDescription, "AAC-LC / MPEG-4")
    XCTAssertTrue(verification.isPlayable)
    XCTAssertEqual(verification.duration, 30, accuracy: 0.08)
    XCTAssertEqual(verification.sampleRate, 44_100, accuracy: 1)
    XCTAssertEqual(verification.channelCount, 2)
    XCTAssertEqual(verification.bitRate, 256_000, accuracy: 8_000)
    XCTAssertGreaterThan(verification.fileSize, 100_000)
    XCTAssertEqual(try Data(contentsOf: sourceURL, options: .mappedIfSafe), sourceData)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        at: directories.exports,
        includingPropertiesForKeys: nil
      ),
      []
    )
  }
}
