@preconcurrency import AVFoundation
import Accelerate
import AudioToolbox
import CoreMedia
import Foundation
import RingtoneStudioCore
@preconcurrency import ScreenCaptureKit

final class ScreenAudioSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  nonisolated let queue = DispatchQueue(label: "de.vossmedien.ringtonestudio.system-audio")
  nonisolated let progress: AsyncStream<CaptureProgress>

  private let progressContinuation: AsyncStream<CaptureProgress>.Continuation
  private let outputURL: URL
  private let maximumDuration: TimeInterval
  private var writer: AVAssetWriter?
  private var writerInput: AVAssetWriterInput?
  private var firstTimestamp: CMTime?
  private var sourceSampleRate: Double = 0
  private var sourceChannelCount = 0
  private var lastElapsed: TimeInterval = 0
  private var lastProgressTime: TimeInterval = 0
  private var acceptsBuffers = true
  private var pendingBuffers: [CMSampleBuffer] = []
  private var pendingReadIndex = 0
  private var finishContinuations: [CheckedContinuation<ScreenAudioResult, any Error>] = []
  private var completion: Completion?
  private var finalizationStarted = false
  private let maximumPendingBufferCount = 512

  private enum Completion {
    case success(ScreenAudioResult)
    case failure(any Error)
  }

  init(outputURL: URL, maximumDuration: TimeInterval) {
    self.outputURL = outputURL
    self.maximumDuration = maximumDuration
    let pair = AsyncStream<CaptureProgress>.makeStream(bufferingPolicy: .bufferingNewest(8))
    progress = pair.stream
    progressContinuation = pair.continuation
    super.init()
  }

  deinit {
    progressContinuation.finish()
  }

  func stream(
    _ stream: SCStream,
    didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of outputType: SCStreamOutputType
  ) {
    guard outputType == .audio else { return }
    consumeAudioSampleBuffer(sampleBuffer)
  }

  func consumeAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
    guard acceptsBuffers, CMSampleBufferDataIsReady(sampleBuffer) else { return }
    do {
      try append(sampleBuffer)
    } catch {
      complete(.failure(error), removeOutput: true)
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: any Error) {
    queue.async { [weak self] in
      self?.complete(
        .failure(CaptureError.screenCapture(error.localizedDescription)),
        removeOutput: true
      )
    }
  }

  func finish() async throws -> ScreenAudioResult {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        if let completion {
          resume(continuation, with: completion)
          return
        }
        finishContinuations.append(continuation)
        guard finishContinuations.count == 1 else { return }

        acceptsBuffers = false
        guard writer != nil, let writerInput, firstTimestamp != nil else {
          complete(.failure(CaptureError.noAudioCaptured), removeOutput: true)
          return
        }
        writerInput.requestMediaDataWhenReady(on: queue) { [weak self] in
          self?.finalizeWhenReady()
        }
      }
    }
  }

  func cancel() async {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        acceptsBuffers = false
        if completion == nil {
          complete(.failure(CancellationError()), removeOutput: true)
        }
        continuation.resume()
      }
    }
  }

  private func append(_ sampleBuffer: CMSampleBuffer) throws {
    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    if writer == nil {
      try startWriter(with: sampleBuffer, at: timestamp)
    }
    guard let firstTimestamp, let writerInput else { throw CaptureError.noAudioCaptured }
    let elapsed = max(0, CMTimeGetSeconds(timestamp - firstTimestamp))
    guard elapsed <= maximumDuration else {
      acceptsBuffers = false
      progressContinuation.finish()
      return
    }
    try drainPendingBuffers(into: writerInput)
    if writerInput.isReadyForMoreMediaData {
      try appendToWriter(sampleBuffer, input: writerInput)
    } else {
      pendingBuffers.append(sampleBuffer)
      if pendingBuffers.count - pendingReadIndex > maximumPendingBufferCount {
        throw CaptureError.screenCapture(
          "Der verlustfreie Audio-Writer konnte mit dem Systemaudio nicht Schritt halten.")
      }
    }
    lastElapsed = elapsed + CMSampleBufferGetDuration(sampleBuffer).seconds

    if elapsed - lastProgressTime >= 0.04 {
      let sample = sampleLevel(from: sampleBuffer)
      progressContinuation.yield(
        CaptureProgress(
          elapsed: min(lastElapsed, maximumDuration),
          level: sample.peak,
          waveformSamples: [sample]
        ))
      lastProgressTime = elapsed
    }
  }

  private func startWriter(with sampleBuffer: CMSampleBuffer, at timestamp: CMTime) throws {
    guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else {
      throw CaptureError.invalidAudioFormat
    }
    guard let description = CMAudioFormatDescriptionGetStreamBasicDescription(format),
      description.pointee.mFormatID == kAudioFormatLinearPCM,
      description.pointee.mSampleRate > 0,
      description.pointee.mChannelsPerFrame > 0
    else {
      throw CaptureError.invalidAudioFormat
    }
    let writer = try AVAssetWriter(outputURL: outputURL, fileType: .caf)
    let input = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: nil,
      sourceFormatHint: format
    )
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw CaptureError.invalidAudioFormat }
    writer.add(input)
    guard writer.startWriting() else {
      throw CaptureError.screenCapture(
        writer.error?.localizedDescription ?? "Der Audiocodec konnte nicht gestartet werden.")
    }
    writer.startSession(atSourceTime: timestamp)
    self.writer = writer
    writerInput = input
    firstTimestamp = timestamp
    sourceSampleRate = description.pointee.mSampleRate
    sourceChannelCount = Int(description.pointee.mChannelsPerFrame)
  }

  private func drainPendingBuffers(into input: AVAssetWriterInput) throws {
    while pendingReadIndex < pendingBuffers.count, input.isReadyForMoreMediaData {
      try appendToWriter(pendingBuffers[pendingReadIndex], input: input)
      pendingReadIndex += 1
    }
    if pendingReadIndex > 64, pendingReadIndex * 2 >= pendingBuffers.count {
      pendingBuffers.removeFirst(pendingReadIndex)
      pendingReadIndex = 0
    }
  }

  private func appendToWriter(_ buffer: CMSampleBuffer, input: AVAssetWriterInput) throws {
    guard input.append(buffer) else {
      throw CaptureError.screenCapture(
        writer?.error?.localizedDescription ?? "Ein Systemaudiobuffer wurde abgelehnt.")
    }
  }

  private func finalizeWhenReady() {
    guard completion == nil, !finalizationStarted else { return }
    guard let writer, let writerInput else {
      complete(.failure(CaptureError.noAudioCaptured), removeOutput: true)
      return
    }
    do {
      try drainPendingBuffers(into: writerInput)
      guard pendingReadIndex == pendingBuffers.count else { return }
      finalizationStarted = true
      writerInput.markAsFinished()
      writer.finishWriting { [weak self] in
        self?.queue.async { [weak self] in
          guard let self, self.completion == nil, let writer = self.writer else { return }
          if writer.status == .completed {
            self.complete(
              .success(
                ScreenAudioResult(
                  duration: self.lastElapsed,
                  sampleRate: self.sourceSampleRate,
                  channelCount: self.sourceChannelCount
                )),
              removeOutput: false
            )
          } else {
            self.complete(
              .failure(
                CaptureError.screenCapture(
                  writer.error?.localizedDescription
                    ?? "Die Aufnahmedatei wurde nicht abgeschlossen."
                )),
              removeOutput: true
            )
          }
        }
      }
    } catch {
      complete(.failure(error), removeOutput: true)
    }
  }

  private func complete(_ result: Completion, removeOutput: Bool) {
    guard completion == nil else { return }
    completion = result
    acceptsBuffers = false
    progressContinuation.finish()

    if case .failure = result {
      writer?.cancelWriting()
    }
    writer = nil
    writerInput = nil
    pendingBuffers.removeAll(keepingCapacity: false)
    pendingReadIndex = 0
    if removeOutput {
      try? FileManager.default.removeItem(at: outputURL)
    }

    let continuations = finishContinuations
    finishContinuations.removeAll(keepingCapacity: false)
    for continuation in continuations {
      resume(continuation, with: result)
    }
  }

  private func resume(
    _ continuation: CheckedContinuation<ScreenAudioResult, any Error>,
    with result: Completion
  ) {
    switch result {
    case .success(let value):
      continuation.resume(returning: value)
    case .failure(let error):
      continuation.resume(throwing: error)
    }
  }

  private func sampleLevel(from sampleBuffer: CMSampleBuffer) -> WaveformSample {
    guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
      let description = CMAudioFormatDescriptionGetStreamBasicDescription(format),
      description.pointee.mFormatID == kAudioFormatLinearPCM,
      description.pointee.mBitsPerChannel == 32,
      description.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0
    else {
      return WaveformSample(peak: 0, rms: 0)
    }

    var neededSize = 0
    guard
      CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
        sampleBuffer,
        bufferListSizeNeededOut: &neededSize,
        bufferListOut: nil,
        bufferListSize: 0,
        blockBufferAllocator: nil,
        blockBufferMemoryAllocator: nil,
        flags: 0,
        blockBufferOut: nil
      ) == noErr, neededSize > 0
    else {
      return WaveformSample(peak: 0, rms: 0)
    }

    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: neededSize,
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { raw.deallocate() }
    var blockBuffer: CMBlockBuffer?
    let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer,
      bufferListSizeNeededOut: nil,
      bufferListOut: raw.assumingMemoryBound(to: AudioBufferList.self),
      bufferListSize: neededSize,
      blockBufferAllocator: kCFAllocatorDefault,
      blockBufferMemoryAllocator: kCFAllocatorDefault,
      flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
      blockBufferOut: &blockBuffer
    )
    guard status == noErr else { return WaveformSample(peak: 0, rms: 0) }

    let buffers = UnsafeMutableAudioBufferListPointer(
      raw.assumingMemoryBound(to: AudioBufferList.self))
    var peak: Float = 0
    var squares: Float = 0
    var valueCount = 0
    for buffer in buffers {
      guard let data = buffer.mData else { continue }
      let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
      guard count > 0 else { continue }
      let values = data.assumingMemoryBound(to: Float.self)
      var bufferPeak: Float = 0
      var bufferSquares: Float = 0
      vDSP_maxmgv(values, 1, &bufferPeak, vDSP_Length(count))
      vDSP_svesq(values, 1, &bufferSquares, vDSP_Length(count))
      peak = max(peak, bufferPeak)
      squares += bufferSquares
      valueCount += count
    }
    guard valueCount > 0 else { return WaveformSample(peak: 0, rms: 0) }
    return WaveformSample(peak: peak, rms: sqrt(squares / Float(valueCount)))
  }
}

struct ScreenAudioResult: Sendable {
  let duration: TimeInterval
  let sampleRate: Double
  let channelCount: Int
}
