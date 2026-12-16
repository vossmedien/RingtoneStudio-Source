import Foundation
import RingtoneStudioCore
import XCTest

@testable import RingtoneStudioAudio

final class ExportDestinationServiceTests: XCTestCase {
  func testCreatesSafeUniqueRingtoneDestinations() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try ExportDestinationService(exportsDirectory: directory)

    let first = await service.destination(displayName: "Mein / Ton", fileType: .ringtone)
    try Data([1]).write(to: first)
    let second = await service.destination(displayName: "Mein / Ton", fileType: .ringtone)

    XCTAssertEqual(first.pathExtension, "m4r")
    XCTAssertEqual(second.pathExtension, "m4r")
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(
      first.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
    XCTAssertFalse(first.lastPathComponent.contains("/"))
  }
}
