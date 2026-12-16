@preconcurrency import AVFoundation
import Darwin
import RingtoneStudioCore
import XCTest

@testable import RingtoneStudioAudio

final class PerformanceTests: XCTestCase {
  private let maximumSampleCount = 24_000

  func testRepresentativeFormatMatrixPublishesReferenceMeasurements() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let wave = performanceFixtureURL("e2e-sine-62s.wav")
    let mp3 = performanceFixtureURL("format-sine-2s.mp3")
    let m4a = performanceFixtureURL("format-sine-2s.m4a")
    let aiff = root.appendingPathComponent("silence-48k-stereo.aiff")
    let caf = root.appendingPathComponent("tone-48k-stereo.caf")
    try AudioTestSupport.makePCMFile(
      at: aiff,
      duration: 10,
      sampleRate: 48_000,
      channels: 2,
      kind: .silence
    )
    try AudioTestSupport.makePCMFile(
      at: caf,
      duration: 10,
      sampleRate: 48_000,
      channels: 2,
      kind: .sine(frequency: 523.25, amplitude: 0.35)
    )

    let cases: [FormatPerformanceCase] = [
      .init(name: "WAV 44.1 kHz mono non-silent, 62 s", url: wave, expectsSilence: false),
      .init(name: "AIFF 48 kHz stereo silence, 10 s", url: aiff, expectsSilence: true),
      .init(name: "MP3 44.1 kHz mono non-silent, 2 s", url: mp3, expectsSilence: false),
      .init(name: "M4A/AAC 44.1 kHz mono non-silent, 2 s", url: m4a, expectsSilence: false),
      .init(name: "CAF 48 kHz stereo non-silent, 10 s", url: caf, expectsSilence: false),
    ]

    var report = [AudioTestSupport.performanceEnvironmentDescription()]
    for (caseIndex, testCase) in cases.enumerated() {
      let file = try AVAudioFile(forReading: testCase.url)
      let sampleRate = file.processingFormat.sampleRate
      let channels = file.processingFormat.channelCount
      var elapsed: [Double] = []
      var lastEnvelope: WaveformEnvelope?

      // One decoder/vectorization warm-up followed by three cold-cache reference samples.
      _ = try await WaveformAnalyzer(
        cacheDirectory: root.appendingPathComponent("matrix-warm-\(caseIndex)", isDirectory: true)
      ).analyze(url: testCase.url, maximumSampleCount: 8_000)
      for repetition in 0..<3 {
        let measurement = try await AudioTestSupport.elapsedSeconds {
          try await WaveformAnalyzer(
            cacheDirectory: root.appendingPathComponent(
              "matrix-\(caseIndex)-\(repetition)", isDirectory: true)
          ).analyze(url: testCase.url, maximumSampleCount: 8_000)
        }
        elapsed.append(measurement.elapsed)
        lastEnvelope = measurement.value
      }

      guard let lastEnvelope else {
        XCTFail("No envelope produced for \(testCase.name)")
        continue
      }
      XCTAssertGreaterThan(lastEnvelope.samples.count, 0, testCase.name)
      if testCase.expectsSilence {
        XCTAssertTrue(
          lastEnvelope.samples.allSatisfy { $0.peak == 0 && $0.rms == 0 },
          testCase.name
        )
      } else {
        XCTAssertGreaterThan(lastEnvelope.samples.map(\.peak).max() ?? 0, 0, testCase.name)
      }
      let statistics = PerformanceStatistics(elapsed)
      report.append(
        [
          testCase.name,
          "decoded format: \(Int(sampleRate.rounded())) Hz, \(channels) channel(s)",
          statistics.description,
        ].joined(separator: "\n")
      )
    }

    attach(report.joined(separator: "\n\n"), name: "Representative input-format matrix")
  }

  func testFiveMinuteAACProgressiveFullAndCachedBudgets() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("five-minutes-44k-stereo.m4a")
    try AudioTestSupport.makeAACFile(
      at: source,
      duration: 5 * 60,
      sampleRate: 44_100,
      channels: 2,
      bitRate: 256_000
    )
    try assertRepresentativeAAC(source, expectedDuration: 5 * 60)

    // Warm the decoder and vectorized code paths without warming a measured cache.
    _ = try await WaveformAnalyzer(
      cacheDirectory: root.appendingPathComponent("warm-up-cache", isDirectory: true)
    ).analyze(url: source, maximumSampleCount: maximumSampleCount)

    let repetitionCount = max(
      3,
      AudioTestSupport.environmentInteger("RINGTONE_STUDIO_PERF_REPETITIONS", default: 5)
    )
    var coarseMeasurements: [Double] = []
    var fullMeasurements: [Double] = []
    var populatedCacheDirectory: URL?

    for index in 0..<repetitionCount {
      let cacheDirectory = root.appendingPathComponent("cold-cache-\(index)", isDirectory: true)
      let measurement = try await measureProgressiveAnalysis(
        source: source,
        cacheDirectory: cacheDirectory
      )
      XCTAssertGreaterThan(measurement.firstUpdate.envelope.samples.count, 0)
      XCTAssertLessThanOrEqual(measurement.firstUpdate.envelope.samples.count, 2_000)
      XCTAssertFalse(measurement.firstUpdate.isFinal)
      XCTAssertEqual(measurement.firstUpdate.source, .analysis)
      XCTAssertEqual(measurement.finalEnvelope.duration, 5 * 60, accuracy: 0.02)
      XCTAssertLessThanOrEqual(measurement.finalEnvelope.samples.count, maximumSampleCount + 1)
      coarseMeasurements.append(measurement.firstUpdateElapsed)
      fullMeasurements.append(measurement.finalElapsed)
      if populatedCacheDirectory == nil { populatedCacheDirectory = cacheDirectory }
    }

    guard let populatedCacheDirectory else {
      XCTFail("No cold analysis populated a cache")
      return
    }

    // A new actor is used for every measured reopen, ruling out the actor's memory cache.
    _ = try await WaveformAnalyzer(cacheDirectory: populatedCacheDirectory).analyze(
      url: source,
      maximumSampleCount: maximumSampleCount
    )
    var cachedMeasurements: [Double] = []
    for _ in 0..<repetitionCount {
      let analyzer = WaveformAnalyzer(cacheDirectory: populatedCacheDirectory)
      let measured = try await AudioTestSupport.elapsedSeconds {
        try await firstCachedUpdate(analyzer: analyzer, source: source)
      }
      XCTAssertTrue(measured.value.isFinal)
      XCTAssertEqual(measured.value.source, .cache)
      XCTAssertEqual(measured.value.envelope.duration, 5 * 60, accuracy: 0.02)
      cachedMeasurements.append(measured.elapsed)
    }

    let coarse = PerformanceStatistics(coarseMeasurements)
    let full = PerformanceStatistics(fullMeasurements)
    let cached = PerformanceStatistics(cachedMeasurements)
    let coarseBudget = AudioTestSupport.environmentDouble(
      "RINGTONE_STUDIO_COARSE_BUDGET_SECONDS", default: 0.5)
    let fullBudget = AudioTestSupport.environmentDouble(
      "RINGTONE_STUDIO_FULL_BUDGET_SECONDS", default: 1.5)
    let cachedBudget = AudioTestSupport.environmentDouble(
      "RINGTONE_STUDIO_CACHE_BUDGET_SECONDS", default: 0.25)

    attach(
      [
        AudioTestSupport.performanceEnvironmentDescription(),
        "fixture: AAC-LC, 44.1 kHz, stereo, 256 kbit/s, non-silent multitone, 300 s",
        "first progressive update (budget p95 <= \(coarseBudget) s):\n\(coarse.description)",
        "full envelope (budget p95 <= \(fullBudget) s):\n\(full.description)",
        "disk-cache reopen (budget p95 <= \(cachedBudget) s):\n\(cached.description)",
      ].joined(separator: "\n\n"),
      name: "Five-minute AAC performance"
    )

    XCTAssertLessThanOrEqual(
      coarse.p95,
      coarseBudget,
      "The measured first progressive AAC update missed the reference budget"
    )
    XCTAssertLessThanOrEqual(
      full.p95,
      fullBudget,
      "The measured complete five-minute AAC envelope missed the reference budget"
    )
    XCTAssertLessThanOrEqual(
      cached.p95,
      cachedBudget,
      "The measured disk-cache reopen missed the reference budget"
    )
  }

  func testFiveMinuteCachedReopenPublishesXCTClockAndMemoryMetrics() throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("five-minutes-metrics.m4a")
    let cacheDirectory = root.appendingPathComponent("metrics-cache", isDirectory: true)
    try AudioTestSupport.makeAACFile(at: source, duration: 5 * 60)
    try assertRepresentativeAAC(source, expectedDuration: 5 * 60)

    let cachePrimer = WaveformAnalyzer(cacheDirectory: cacheDirectory)
    _ = try BlockingAsync.run(timeout: 30) {
      try await cachePrimer.analyze(url: source, maximumSampleCount: 24_000)
    }

    let options = XCTMeasureOptions()
    options.iterationCount = 3
    var measurementError: (any Error)?
    measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: options) {
      guard measurementError == nil else { return }
      do {
        let analyzer = WaveformAnalyzer(cacheDirectory: cacheDirectory)
        let envelope = try BlockingAsync.run(timeout: 10) {
          try await analyzer.analyze(url: source, maximumSampleCount: 24_000)
        }
        XCTAssertEqual(envelope.duration, 5 * 60, accuracy: 0.02)
      } catch {
        measurementError = error
      }
    }
    if let measurementError { throw measurementError }
  }

  func testOneHourAACAnalysisPeakRSSStaysUnderBudget() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("one-hour-44k-stereo.m4a")
    let warmUpSource = root.appendingPathComponent("decoder-warm-up.m4a")
    try AudioTestSupport.makeAACFile(at: source, duration: 60 * 60)
    try AudioTestSupport.makeAACFile(at: warmUpSource, duration: 5)
    try assertRepresentativeAAC(source, expectedDuration: 60 * 60)

    _ = try await WaveformAnalyzer(
      cacheDirectory: root.appendingPathComponent("decoder-warm-up-cache", isDirectory: true)
    ).analyze(url: warmUpSource, maximumSampleCount: 1_000)

    let residentBefore = residentMemoryBytes()
    let sampler = PeakResidentMemorySampler(initialValue: residentBefore)
    await sampler.recordCurrentValue()
    let samplerTask = Task { await sampler.run() }

    let measured: (value: WaveformEnvelope, elapsed: Double)
    do {
      measured = try await AudioTestSupport.elapsedSeconds {
        try await WaveformAnalyzer(
          cacheDirectory: root.appendingPathComponent("one-hour-cache", isDirectory: true)
        ).analyze(url: source, maximumSampleCount: maximumSampleCount)
      }
    } catch {
      _ = await sampler.stop()
      await samplerTask.value
      throw error
    }
    let peakResidentMemory = await sampler.stop()
    await samplerTask.value

    XCTAssertEqual(measured.value.duration, 60 * 60, accuracy: 0.03)
    XCTAssertLessThanOrEqual(measured.value.samples.count, maximumSampleCount + 1)
    XCTAssertGreaterThan(peakResidentMemory, 0)

    let memoryBudgetMiB = AudioTestSupport.environmentDouble(
      "RINGTONE_STUDIO_RSS_BUDGET_MIB", default: 200)
    let memoryBudgetBytes = UInt64(memoryBudgetMiB * 1_024 * 1_024)
    attach(
      [
        AudioTestSupport.performanceEnvironmentDescription(),
        "fixture: AAC-LC, 44.1 kHz, stereo, 256 kbit/s, non-silent multitone, 3600 s",
        "analysis elapsed: \(String(format: "%.6f", measured.elapsed)) s",
        "resident before: \(residentBefore) bytes",
        "observed peak RSS: \(peakResidentMemory) bytes",
        "budget: \(memoryBudgetBytes) bytes (\(memoryBudgetMiB) MiB)",
      ].joined(separator: "\n"),
      name: "One-hour AAC peak RSS"
    )
    XCTAssertLessThanOrEqual(
      peakResidentMemory,
      memoryBudgetBytes,
      "The measured one-hour AAC analysis exceeded the peak-RSS budget"
    )
  }

  private func measureProgressiveAnalysis(
    source: URL,
    cacheDirectory: URL
  ) async throws -> (
    firstUpdate: WaveformAnalysisUpdate,
    firstUpdateElapsed: Double,
    finalEnvelope: WaveformEnvelope,
    finalElapsed: Double
  ) {
    let clock = ContinuousClock()
    let started = clock.now
    var firstUpdate: WaveformAnalysisUpdate?
    var firstElapsed: Double?
    var finalEnvelope: WaveformEnvelope?
    var finalElapsed: Double?
    let analyzer = WaveformAnalyzer(cacheDirectory: cacheDirectory)

    for try await update in analyzer.analyzeProgressively(
      url: source,
      maximumSampleCount: maximumSampleCount,
      coarseMaximumSampleCount: 2_000
    ) {
      let elapsed = AudioTestSupport.seconds(started.duration(to: clock.now))
      if firstUpdate == nil, !update.isFinal, !update.envelope.samples.isEmpty {
        firstUpdate = update
        firstElapsed = elapsed
      }
      if update.isFinal {
        finalEnvelope = update.envelope
        finalElapsed = elapsed
      }
    }

    guard let firstUpdate, let firstElapsed, let finalEnvelope, let finalElapsed else {
      throw PerformanceTestError.missingProgressiveUpdate
    }
    return (firstUpdate, firstElapsed, finalEnvelope, finalElapsed)
  }

  private func firstCachedUpdate(
    analyzer: WaveformAnalyzer,
    source: URL
  ) async throws -> WaveformAnalysisUpdate {
    for try await update in analyzer.analyzeProgressively(
      url: source,
      maximumSampleCount: maximumSampleCount,
      coarseMaximumSampleCount: 2_000
    ) {
      return update
    }
    throw PerformanceTestError.missingCachedUpdate
  }

  private func assertRepresentativeAAC(_ url: URL, expectedDuration: TimeInterval) throws {
    let file = try AVAudioFile(forReading: url)
    XCTAssertEqual(file.processingFormat.sampleRate, 44_100, accuracy: 1)
    XCTAssertEqual(file.processingFormat.channelCount, 2)
    XCTAssertEqual(
      Double(file.length) / file.processingFormat.sampleRate,
      expectedDuration,
      accuracy: 0.08
    )
    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    XCTAssertEqual(values.isRegularFile, true)
    XCTAssertGreaterThan(values.fileSize ?? 0, 10_000)
  }

  private func performanceFixtureURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Tests/Fixtures/\(name)")
  }

  private func attach(_ text: String, name: String) {
    print(
      "[RingtoneStudioPerformance] \(name): "
        + text.replacingOccurrences(of: "\n", with: "; ")
    )
    let attachment = XCTAttachment(string: text)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

private struct FormatPerformanceCase: Sendable {
  let name: String
  let url: URL
  let expectsSilence: Bool
}

private enum PerformanceTestError: LocalizedError {
  case missingProgressiveUpdate
  case missingCachedUpdate
  case blockingOperationTimedOut
  case blockingOperationReturnedNoResult

  var errorDescription: String? {
    switch self {
    case .missingProgressiveUpdate:
      "The analyzer did not publish both a progressive and a final update."
    case .missingCachedUpdate:
      "The analyzer did not publish a cached update."
    case .blockingOperationTimedOut:
      "The asynchronous XCTMetric operation timed out."
    case .blockingOperationReturnedNoResult:
      "The asynchronous XCTMetric operation returned no result."
    }
  }
}

private actor PeakResidentMemorySampler {
  private var isRunning = true
  private var peak: UInt64

  init(initialValue: UInt64) {
    peak = initialValue
  }

  func recordCurrentValue() {
    peak = max(peak, residentMemoryBytes())
  }

  func run() async {
    while isRunning {
      recordCurrentValue()
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  func stop() -> UInt64 {
    recordCurrentValue()
    isRunning = false
    return peak
  }
}

private enum BlockingAsync {
  static func run<T: Sendable>(
    timeout: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
  ) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = LockedResultBox<T>()
    Task.detached {
      do {
        box.set(.success(try await operation()))
      } catch {
        box.set(.failure(error))
      }
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + timeout) == .success else {
      throw PerformanceTestError.blockingOperationTimedOut
    }
    return try box.get()
  }
}

private final class LockedResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Result<Value, any Error>?

  func set(_ result: Result<Value, any Error>) {
    lock.lock()
    self.result = result
    lock.unlock()
  }

  func get() throws -> Value {
    lock.lock()
    defer { lock.unlock() }
    guard let result else { throw PerformanceTestError.blockingOperationReturnedNoResult }
    return try result.get()
  }
}

private func residentMemoryBytes() -> UInt64 {
  var info = mach_task_basic_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size
  )
  let status = withUnsafeMutablePointer(to: &info) { pointer in
    pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
      task_info(
        mach_task_self_,
        task_flavor_t(MACH_TASK_BASIC_INFO),
        rebound,
        &count
      )
    }
  }
  return status == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}
