import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class RecoveryTests: XCTestCase {
  func testSnapshotRoundTripAndScopedCleanup() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let store = ProjectRecoveryStore(directories: directories)
    let keep = directories.recordings.appendingPathComponent("keep.caf")
    let orphan = directories.recordings.appendingPathComponent("orphan.caf")
    let unfinishedExport = directories.exports.appendingPathComponent("unfinished.m4a")
    try Data([1]).write(to: keep)
    try Data([2]).write(to: orphan)
    try Data([3]).write(to: unfinishedExport)

    let selection = try TimeSelection(start: 2, end: 10, sourceDuration: 20)
    let snapshot = ProjectSnapshot(
      sourceBookmark: nil,
      temporaryRecordingRelativePath: keep.lastPathComponent,
      displayName: "Recovered",
      sourceDuration: 20,
      selection: selection,
      exportConfiguration: .standard,
      loopEnabled: true
    )
    try await store.save(snapshot)
    let loaded = try await store.load()
    XCTAssertEqual(loaded?.displayName, "Recovered")
    XCTAssertEqual(loaded?.selection, selection)
    XCTAssertEqual(loaded?.loopEnabled, true)

    try await store.cleanOrphanedTemporaryFiles(keeping: [keep.lastPathComponent])
    XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: unfinishedExport.path))

    try await store.clear()
    let cleared = try await store.load()
    XCTAssertNil(cleared)
  }

  func testSafePathRejectsSiblingAndParentTraversal() throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let safe = root.appendingPathComponent("Safe", isDirectory: true)
    try FileManager.default.createDirectory(at: safe, withIntermediateDirectories: true)
    XCTAssertNoThrow(try SafePath.assertDescendant(safe.appendingPathComponent("file"), of: safe))
    XCTAssertThrowsError(
      try SafePath.assertDescendant(root.appendingPathComponent("outside"), of: safe))
    XCTAssertThrowsError(
      try SafePath.assertDescendant(safe.appendingPathComponent("../escape"), of: safe))
  }
}
