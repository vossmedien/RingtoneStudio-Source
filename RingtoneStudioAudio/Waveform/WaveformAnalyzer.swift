@preconcurrency import AVFoundation
import Accelerate
import CryptoKit
import Foundation
import RingtoneStudioCore

public actor WaveformAnalyzer: WaveformAnalyzing {
  private static let cacheVersion = 3
  private static let cacheSampleByteCount = 64 * 1_024
  private static let memoryCacheSampleLimit = 240_000
  private static let diskCacheFileLimit = 64
  private static let diskCacheByteLimit = 64 * 1_024 * 1_024

  private let readChunkFrames: AVAudioFrameCount
  private let cacheDirectoryOverride: URL?
  private let fileManager: FileManager
  private var memoryCache: [WaveformCacheKey: WaveformEnvelope] = [:]
  private var memoryCacheOrder: [WaveformCacheKey] = []
  private var memoryCacheSampleCount = 0

  public init(
    readChunkFrames: AVAudioFrameCount = 65_536,
    cacheDirectory: URL? = nil,
    fileManager: FileManager = .default
  ) {
    self.readChunkFrames = max(1_024, readChunkFrames)
    cacheDirectoryOverride = cacheDirectory
    self.fileManager = fileManager
  }

  public func analyze(url: URL, maximumSampleCount: Int) async throws -> WaveformEnvelope {
    try analyzeInternal(url: url, maximumSampleCount: maximumSampleCount, onUpdate: nil)
  }

  /// Delivers an early, bounded-detail envelope while the source is decoded and a final
  /// high-detail envelope afterwards. Cached analyses complete with a single final update.
  public nonisolated func analyzeProgressively(
    url: URL,
    maximumSampleCount: Int,
    coarseMaximumSampleCount: Int = 2_000
  ) -> AsyncThrowingStream<WaveformAnalysisUpdate, any Error> {
    AsyncThrowingStream(bufferingPolicy: .bufferingNewest(4)) { continuation in
      let task = Task {
        do {
          _ = try await self.analyzeInternal(
            url: url,
            maximumSampleCount: maximumSampleCount
          ) { update in
            let envelope = update.isFinal
              ? update.envelope
              : update.envelope.downsampled(
                maximumSampleCount: max(1, coarseMaximumSampleCount))
            continuation.yield(
              WaveformAnalysisUpdate(
                envelope: envelope,
                progress: update.progress,
                isFinal: update.isFinal,
                source: update.source
              ))
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func analyzeInternal(
    url: URL,
    maximumSampleCount: Int,
    onUpdate: (@Sendable (WaveformAnalysisUpdate) -> Void)?
  ) throws -> WaveformEnvelope {
    try Task.checkCancellation()
    guard maximumSampleCount > 0 else { return .empty }

    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }

    let fingerprint = try sourceFingerprint(for: url)
    let cacheKey = WaveformCacheKey(
      fingerprint: fingerprint,
      maximumSampleCount: maximumSampleCount
    )
    if let cached = memoryCache[cacheKey] {
      touchMemoryCache(cacheKey)
      onUpdate?(
        WaveformAnalysisUpdate(
          envelope: cached,
          progress: 1,
          isFinal: true,
          source: .cache
        ))
      return cached
    }
    if let cached = loadCachedEnvelope(for: cacheKey) {
      insertIntoMemoryCache(cached, for: cacheKey)
      onUpdate?(
        WaveformAnalysisUpdate(
          envelope: cached,
          progress: 1,
          isFinal: true,
          source: .cache
        ))
      return cached
    }

    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let frameCount = file.length
    guard frameCount > 0, format.channelCount > 0, format.sampleRate > 0 else {
      throw AudioDocumentError.unreadable
    }

    let framesPerSample = max(1, Int64(ceil(Double(frameCount) / Double(maximumSampleCount))))
    let capacity = min(readChunkFrames, AVAudioFrameCount(min(Int64(readChunkFrames), max(1, frameCount))))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
      throw AudioDocumentError.unreadable
    }

    var accumulator = EnvelopeAccumulator(framesPerSample: framesPerSample)
    var lastUpdateTime = ContinuousClock.now
    var deliveredInitialUpdate = false
    while file.framePosition < frameCount {
      try Task.checkCancellation()
      buffer.frameLength = 0
      try file.read(into: buffer, frameCount: capacity)
      if buffer.frameLength == 0 { break }
      accumulator.consume(buffer)

      guard let onUpdate else { continue }
      let now = ContinuousClock.now
      if !deliveredInitialUpdate || lastUpdateTime.duration(to: now) >= .milliseconds(150) {
        deliveredInitialUpdate = true
        lastUpdateTime = now
        let analyzedFrameCount = min(frameCount, file.framePosition)
        onUpdate(
          WaveformAnalysisUpdate(
            envelope: WaveformEnvelope(
              samples: accumulator.samples,
              // A progressive envelope contains the decoded prefix only. Keeping
              // its own covered duration prevents the UI from stretching that
              // prefix across the still-undecoded remainder of a long file.
              duration: Double(analyzedFrameCount) / format.sampleRate,
              sampleRate: format.sampleRate,
              sourceFrameCount: analyzedFrameCount
            ),
            progress: Double(file.framePosition) / Double(frameCount),
            isFinal: false,
            source: .analysis
          ))
      }
    }
    accumulator.finishBucket()

    let envelope = WaveformEnvelope(
      samples: accumulator.samples,
      duration: Double(frameCount) / format.sampleRate,
      sampleRate: format.sampleRate,
      sourceFrameCount: frameCount
    )
    insertIntoMemoryCache(envelope, for: cacheKey)
    storeCachedEnvelope(envelope, for: cacheKey)
    onUpdate?(
      WaveformAnalysisUpdate(
        envelope: envelope,
        progress: 1,
        isFinal: true,
        source: .analysis
      ))
    return envelope
  }

  private func sourceFingerprint(for url: URL) throws -> String {
    let values = try url.resourceValues(forKeys: [
      .fileSizeKey,
      .contentModificationDateKey,
      .fileResourceIdentifierKey,
      .isRegularFileKey,
    ])
    guard values.isRegularFile == true, let fileSize = values.fileSize, fileSize > 0 else {
      throw AudioDocumentError.unreadable
    }

    var hasher = SHA256()
    let metadata = [
      "waveform-cache-v\(Self.cacheVersion)",
      "size=\(fileSize)",
      "modified=\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)",
      "resource=\(String(describing: values.fileResourceIdentifier))",
    ].joined(separator: "|")
    hasher.update(data: Data(metadata.utf8))

    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let sampleSize = min(Self.cacheSampleByteCount, fileSize)
    let maximumOffset = max(0, fileSize - sampleSize)
    let offsets = Set([
      0,
      maximumOffset / 4,
      maximumOffset / 2,
      (maximumOffset * 3) / 4,
      maximumOffset,
    ]).sorted()
    for offset in offsets {
      try Task.checkCancellation()
      try handle.seek(toOffset: UInt64(offset))
      if let data = try handle.read(upToCount: sampleSize) {
        hasher.update(data: data)
      }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private func loadCachedEnvelope(for key: WaveformCacheKey) -> WaveformEnvelope? {
    guard let url = cacheURL(for: key),
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      let record = try? JSONDecoder().decode(WaveformCacheRecord.self, from: data),
      record.version == Self.cacheVersion,
      record.fingerprint == key.fingerprint,
      record.maximumSampleCount == key.maximumSampleCount,
      record.envelope.samples.count <= key.maximumSampleCount + 1
    else {
      return nil
    }
    return record.envelope
  }

  private func storeCachedEnvelope(_ envelope: WaveformEnvelope, for key: WaveformCacheKey) {
    guard let url = cacheURL(for: key, createDirectory: true) else { return }
    let record = WaveformCacheRecord(
      version: Self.cacheVersion,
      fingerprint: key.fingerprint,
      maximumSampleCount: key.maximumSampleCount,
      envelope: envelope
    )
    guard let data = try? JSONEncoder().encode(record) else { return }
    guard (try? data.write(to: url, options: [.atomic])) != nil else { return }
    pruneDiskCache(in: url.deletingLastPathComponent(), preserving: url)
  }

  private func insertIntoMemoryCache(
    _ envelope: WaveformEnvelope,
    for key: WaveformCacheKey
  ) {
    if let previous = memoryCache.updateValue(envelope, forKey: key) {
      memoryCacheSampleCount -= previous.samples.count
    }
    memoryCacheSampleCount += envelope.samples.count
    touchMemoryCache(key)
    while memoryCacheSampleCount > Self.memoryCacheSampleLimit,
      let oldest = memoryCacheOrder.first,
      memoryCacheOrder.count > 1
    {
      memoryCacheOrder.removeFirst()
      if let removed = memoryCache.removeValue(forKey: oldest) {
        memoryCacheSampleCount -= removed.samples.count
      }
    }
  }

  private func touchMemoryCache(_ key: WaveformCacheKey) {
    memoryCacheOrder.removeAll { $0 == key }
    memoryCacheOrder.append(key)
  }

  private func pruneDiskCache(in directory: URL, preserving newestURL: URL) {
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [
          .contentModificationDateKey, .totalFileAllocatedSizeKey, .fileSizeKey,
          .isRegularFileKey,
        ],
        options: [.skipsHiddenFiles]
      )
    else { return }
    let records = files.compactMap { url -> DiskCacheFile? in
      guard url.pathExtension == "json",
        let values = try? url.resourceValues(forKeys: [
          .contentModificationDateKey, .totalFileAllocatedSizeKey, .fileSizeKey,
          .isRegularFileKey,
        ]),
        values.isRegularFile == true
      else { return nil }
      return DiskCacheFile(
        url: url,
        modifiedAt: values.contentModificationDate ?? .distantPast,
        byteCount: values.totalFileAllocatedSize ?? values.fileSize ?? 0
      )
    }.sorted { left, right in
      if left.url == newestURL { return true }
      if right.url == newestURL { return false }
      return left.modifiedAt > right.modifiedAt
    }

    var retainedCount = 0
    var retainedBytes = 0
    for record in records {
      let fits = retainedCount < Self.diskCacheFileLimit
        && retainedBytes + record.byteCount <= Self.diskCacheByteLimit
      if fits || record.url == newestURL {
        retainedCount += 1
        retainedBytes += record.byteCount
      } else {
        try? fileManager.removeItem(at: record.url)
      }
    }
  }

  private func cacheURL(for key: WaveformCacheKey, createDirectory: Bool = false) -> URL? {
    let directory = cacheDirectoryOverride
      ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Ringtone Studio", isDirectory: true)
      .appendingPathComponent("Waveforms", isDirectory: true)
    guard let directory else { return nil }
    if createDirectory {
      try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    return directory.appendingPathComponent(
      "\(key.fingerprint)-\(key.maximumSampleCount).json",
      isDirectory: false
    )
  }
}

private struct WaveformCacheKey: Hashable, Sendable {
  let fingerprint: String
  let maximumSampleCount: Int
}

private struct WaveformCacheRecord: Codable, Sendable {
  let version: Int
  let fingerprint: String
  let maximumSampleCount: Int
  let envelope: WaveformEnvelope
}

private struct DiskCacheFile: Sendable {
  let url: URL
  let modifiedAt: Date
  let byteCount: Int
}

extension WaveformEnvelope {
  public func downsampled(maximumSampleCount: Int) -> WaveformEnvelope {
    guard maximumSampleCount > 0 else { return .empty }
    guard samples.count > maximumSampleCount else { return self }

    let ratio = Double(samples.count) / Double(maximumSampleCount)
    var reduced: [WaveformSample] = []
    reduced.reserveCapacity(maximumSampleCount)
    for outputIndex in 0..<maximumSampleCount {
      let lower = min(samples.count - 1, Int(floor(Double(outputIndex) * ratio)))
      let upper = min(
        samples.count,
        max(lower + 1, Int(ceil(Double(outputIndex + 1) * ratio)))
      )
      var peak: Float = 0
      var squaredRMS: Double = 0
      for sample in samples[lower..<upper] {
        peak = max(peak, sample.peak)
        squaredRMS += Double(sample.rms * sample.rms)
      }
      reduced.append(
        WaveformSample(
          peak: peak,
          rms: Float(sqrt(squaredRMS / Double(upper - lower)))
        ))
    }
    return WaveformEnvelope(
      samples: reduced,
      duration: duration,
      sampleRate: sampleRate,
      sourceFrameCount: sourceFrameCount
    )
  }

  public func samples(
    inSourceTimeRange range: Range<TimeInterval>,
    maximumSampleCount: Int
  ) -> [WaveformSample] {
    guard duration > 0, !samples.isEmpty, maximumSampleCount > 0 else { return [] }
    let lowerTime = min(max(0, range.lowerBound), duration)
    let upperTime = min(max(lowerTime, range.upperBound), duration)
    let lowerIndex = min(samples.count, Int(floor(lowerTime / duration * Double(samples.count))))
    let upperIndex = min(
      samples.count,
      max(lowerIndex, Int(ceil(upperTime / duration * Double(samples.count))))
    )
    guard lowerIndex < upperIndex else { return [] }
    let visible = WaveformEnvelope(
      samples: Array(samples[lowerIndex..<upperIndex]),
      duration: upperTime - lowerTime,
      sampleRate: sampleRate,
      sourceFrameCount: Int64(
        Double(sourceFrameCount) * ((upperTime - lowerTime) / duration)
      )
    )
    return visible.downsampled(maximumSampleCount: maximumSampleCount).samples
  }
}

struct EnvelopeAccumulator {
  let framesPerSample: Int64
  private(set) var samples: [WaveformSample] = []
  private var bucketFrames: Int64 = 0
  private var bucketPeak: Float = 0
  private var squaredSum: Double = 0
  private var squaredValueCount: Int64 = 0

  init(framesPerSample: Int64) {
    self.framesPerSample = max(1, framesPerSample)
  }

  mutating func consume(_ buffer: AVAudioPCMBuffer) {
    guard let channels = buffer.floatChannelData else { return }
    let frameLength = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    var frameOffset = 0

    while frameOffset < frameLength {
      let remainingBucketFrames = Int(framesPerSample - bucketFrames)
      let segmentLength = min(remainingBucketFrames, frameLength - frameOffset)
      let vectorLength = vDSP_Length(segmentLength)
      for channel in 0..<channelCount {
        let values = channels[channel].advanced(by: frameOffset)
        var segmentPeak: Float = 0
        var segmentSquaredSum: Float = 0
        vDSP_maxmgv(values, 1, &segmentPeak, vectorLength)
        vDSP_svesq(values, 1, &segmentSquaredSum, vectorLength)
        bucketPeak = max(bucketPeak, segmentPeak)
        squaredSum += Double(segmentSquaredSum)
      }
      bucketFrames += Int64(segmentLength)
      squaredValueCount += Int64(segmentLength * channelCount)
      frameOffset += segmentLength
      if bucketFrames >= framesPerSample { finishBucket() }
    }
  }

  mutating func finishBucket() {
    guard bucketFrames > 0, squaredValueCount > 0 else { return }
    let rms = Float(sqrt(squaredSum / Double(squaredValueCount)))
    samples.append(WaveformSample(peak: bucketPeak, rms: rms))
    bucketFrames = 0
    bucketPeak = 0
    squaredSum = 0
    squaredValueCount = 0
  }
}
