import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class WaveformCacheTests: XCTestCase {
  func testDiskCacheHitAcrossAnalyzerInstances() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("cache-source.m4a")
    let cache = root.appendingPathComponent("WaveformCache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 12)

    let initial = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source
    )
    XCTAssertEqual(initial.last?.source, .analysis)
    XCTAssertEqual(initial.last?.isFinal, true)
    XCTAssertEqual(initial.last?.envelope.duration ?? 0, 12, accuracy: 0.05)

    let reopened = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source
    )
    XCTAssertEqual(reopened.count, 1)
    XCTAssertEqual(reopened[0].source, .cache)
    XCTAssertTrue(reopened[0].isFinal)
    XCTAssertEqual(reopened[0].envelope, initial.last?.envelope)
  }

  func testCacheInvalidatesAfterSourceReplacement() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("replace-me.m4a")
    let cache = root.appendingPathComponent("WaveformCache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 4)
    _ = try await WaveformAnalyzer(cacheDirectory: cache).analyze(
      url: source,
      maximumSampleCount: 2_000
    )

    try FileManager.default.removeItem(at: source)
    try AudioTestSupport.makeAACFile(at: source, duration: 7)
    let updates = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source,
      maximumSampleCount: 2_000
    )

    XCTAssertEqual(updates.last?.source, .analysis)
    XCTAssertEqual(updates.last?.isFinal, true)
    XCTAssertEqual(updates.last?.envelope.duration ?? 0, 7, accuracy: 0.05)
  }

  func testCorruptCacheFallsBackToAnalysisAndRepairsRecord() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("corrupt-cache-source.m4a")
    let cache = root.appendingPathComponent("WaveformCache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 6)
    _ = try await WaveformAnalyzer(cacheDirectory: cache).analyze(
      url: source,
      maximumSampleCount: 2_000
    )
    let records = try FileManager.default.contentsOfDirectory(
      at: cache,
      includingPropertiesForKeys: [.isRegularFileKey]
    )
    let record = try XCTUnwrap(records.first { $0.pathExtension == "json" })
    try Data("not valid waveform JSON".utf8).write(to: record, options: [.atomic])

    let repaired = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source,
      maximumSampleCount: 2_000
    )
    XCTAssertEqual(repaired.last?.source, .analysis)
    XCTAssertEqual(repaired.last?.isFinal, true)

    let reopened = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source,
      maximumSampleCount: 2_000
    )
    XCTAssertEqual(reopened.count, 1)
    XCTAssertEqual(reopened[0].source, .cache)
    XCTAssertTrue(reopened[0].isFinal)
  }

  func testProgressiveAnalysisPublishesUsablePreviewBeforeFinalEnvelope() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("progressive-source.m4a")
    let cache = root.appendingPathComponent("WaveformCache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 30)

    let updates = try await collectUpdates(
      from: WaveformAnalyzer(cacheDirectory: cache),
      source: source,
      maximumSampleCount: 8_000,
      coarseMaximumSampleCount: 500
    )
    let preview = try XCTUnwrap(updates.first { !$0.isFinal && !$0.envelope.samples.isEmpty })
    let final = try XCTUnwrap(updates.last)

    XCTAssertEqual(preview.source, .analysis)
    XCTAssertLessThan(preview.progress, 1)
    XCTAssertLessThanOrEqual(preview.envelope.samples.count, 500)
    XCTAssertTrue(final.isFinal)
    XCTAssertEqual(final.source, .analysis)
    XCTAssertEqual(final.progress, 1)
    XCTAssertEqual(final.envelope.duration, 30, accuracy: 0.05)
    XCTAssertGreaterThan(preview.envelope.duration, 0)
    XCTAssertLessThan(preview.envelope.duration, final.envelope.duration)
    XCTAssertLessThan(preview.envelope.sourceFrameCount, final.envelope.sourceFrameCount)
    XCTAssertEqual(
      preview.envelope.duration / final.envelope.duration,
      preview.progress,
      accuracy: 0.02,
      "A progressive prefix must describe its decoded time span instead of being stretched over the full file"
    )
    XCTAssertGreaterThanOrEqual(final.envelope.samples.count, preview.envelope.samples.count)
  }

  func testDiskCachePrunesOldVariantsToBoundedRecordCount() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("pruning-source.m4a")
    let cache = root.appendingPathComponent("WaveformCache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 1)

    let analyzer = WaveformAnalyzer(cacheDirectory: cache)
    let variants = Array(32..<(32 + 70))
    for maximumSampleCount in variants {
      _ = try await analyzer.analyze(
        url: source,
        maximumSampleCount: maximumSampleCount
      )
    }

    let records = try FileManager.default.contentsOfDirectory(
      at: cache,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    ).filter { $0.pathExtension == "json" }
    XCTAssertLessThanOrEqual(records.count, 64)
    XCTAssertTrue(
      records.contains { $0.deletingPathExtension().lastPathComponent.hasSuffix("-101") },
      "Pruning must preserve the newest cache record"
    )
  }

  private func collectUpdates(
    from analyzer: WaveformAnalyzer,
    source: URL,
    maximumSampleCount: Int = 4_000,
    coarseMaximumSampleCount: Int = 500
  ) async throws -> [WaveformAnalysisUpdate] {
    var updates: [WaveformAnalysisUpdate] = []
    for try await update in analyzer.analyzeProgressively(
      url: source,
      maximumSampleCount: maximumSampleCount,
      coarseMaximumSampleCount: coarseMaximumSampleCount
    ) {
      updates.append(update)
    }
    return updates
  }
}
