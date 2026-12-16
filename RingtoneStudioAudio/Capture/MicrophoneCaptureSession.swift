@preconcurrency import AVFoundation
import AudioToolbox
import Foundation
import RingtoneStudioCore

public struct CaptureDiagnostics: Equatable, Sendable {
  public let callbacksReceived: UInt64
  public let buffersEnqueued: UInt64
  public let buffersDropped: UInt64
  public let bufferCopyFailures: UInt64

  public init(
    callbacksReceived: UInt64,
    buffersEnqueued: UInt64,
    buffersDropped: UInt64,
    bufferCopyFailures: UInt64
  ) {
    self.callbacksReceived = callbacksReceived
    self.buffersEnqueued = buffersEnqueued
    self.buffersDropped = buffersDropped
    self.bufferCopyFailures = bufferCopyFailures
  }

  public static let empty = CaptureDiagnostics(
    callbacksReceived: 0,
    buffersEnqueued: 0,
    buffersDropped: 0,
    bufferCopyFailures: 0
  )
}

public actor MicrophoneCaptureSession: AudioCaptureSession {
  public nonisolated let source: AudioSource
  public nonisolated let progress: AsyncStream<CaptureProgress>

  private let device: AudioInputDevice
  private let maximumDuration: TimeInterval
  private let directories: AppDirectories
  private let progressContinuation: AsyncStream<CaptureProgress>.Continuation
  private var engine: AVAudioEngine?
  private var audioFile: AVAudioFile?
  private var outputURL: URL?
  private var framesWritten: AVAudioFramePosition = 0
  private var lastProgressTime: TimeInterval = 0
  private var bufferContinuation: AsyncStream<PCMBufferBox>.Continuation?
  private var bufferTask: Task<Void, Never>?
  private var callbackMonitorTask: Task<Void, Never>?
  private var bufferPool: PCMBufferPool?
  private var callbackDiagnostics = CaptureCallbackDiagnostics()
  private var stopTask: Task<AudioDocument, any Error>?
  private var captureFailure: CaptureError?
  private var started = false
  private var isDraining = false
  private var reachedMaximum = false
  private var sessionConsumed = false

  public init(device: AudioInputDevice, maximumDuration: TimeInterval, directories: AppDirectories)
  {
    self.device = device
    self.source = .inputDevice(device)
    self.maximumDuration = min(max(maximumDuration, 1), 15 * 60)
    self.directories = directories
    let pair = AsyncStream<CaptureProgress>.makeStream(bufferingPolicy: .bufferingNewest(8))
    progress = pair.stream
    progressContinuation = pair.continuation
  }

  deinit {
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    bufferContinuation?.finish()
    bufferTask?.cancel()
    callbackMonitorTask?.cancel()
    stopTask?.cancel()
    progressContinuation.finish()
  }

  public func diagnostics() -> CaptureDiagnostics {
    callbackDiagnostics.snapshot()
  }

  public func start() async throws {
    guard !started, !sessionConsumed else { throw CaptureError.alreadyRunning }
    guard device.isAlive else { throw CaptureError.deviceUnavailable }

    let url = directories.newRecordingURL(prefix: "input")
    try SafePath.assertDescendant(url, of: directories.recordings)
    let engine = AVAudioEngine()
    let input = engine.inputNode
    try setCurrentDevice(device.id, on: input)
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw CaptureError.invalidAudioFormat
    }

    let file = try AVAudioFile(
      forWriting: url,
      settings: format.settings,
      commonFormat: .pcmFormatFloat32,
      interleaved: false
    )
    guard let pool = PCMBufferPool(format: format, frameCapacity: 4_096, count: 72) else {
      throw CaptureError.bufferCopyFailed
    }
    let diagnostics = CaptureCallbackDiagnostics()
    let bufferPair = AsyncStream<PCMBufferBox>.makeStream(
      bufferingPolicy: .bufferingOldest(64)
    )
    bufferPool = pool
    callbackDiagnostics = diagnostics
    bufferContinuation = bufferPair.continuation
    bufferTask = Task { [weak self, pool] in
      for await box in bufferPair.stream {
        guard !Task.isCancelled else { return }
        await self?.consume(box)
        pool.recycle(box)
      }
    }
    callbackMonitorTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled else { return }
        await self?.pollCallbackDiagnostics()
      }
    }
    input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
      diagnostics.recordCallback()
      guard let box = pool.checkout() else {
        diagnostics.recordDrop()
        return
      }
      guard AudioBufferUtilities.copy(buffer, into: box.buffer) else {
        pool.recycle(box)
        diagnostics.recordCopyFailure()
        return
      }
      diagnostics.recordBufferYield(
        bufferPair.continuation.yield(box),
        submitted: box,
        recyclingWith: pool
      )
    }

    self.engine = engine
    audioFile = file
    outputURL = url
    framesWritten = 0
    lastProgressTime = 0
    captureFailure = nil
    reachedMaximum = false
    isDraining = false
    started = true
    do {
      engine.prepare()
      try engine.start()
      sessionConsumed = true
    } catch {
      started = false
      sessionConsumed = false
      stopEngine()
      bufferContinuation?.finish()
      bufferContinuation = nil
      bufferTask?.cancel()
      bufferTask = nil
      callbackMonitorTask?.cancel()
      callbackMonitorTask = nil
      bufferPool = nil
      audioFile = nil
      outputURL = nil
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }

  public func stop() async throws -> AudioDocument {
    if let stopTask { return try await stopTask.value }
    guard started || reachedMaximum || captureFailure != nil, let url = outputURL else {
      throw CaptureError.notRunning
    }
    started = false
    isDraining = true
    stopEngine()
    bufferContinuation?.finish()
    bufferContinuation = nil
    let pendingTask = bufferTask
    bufferTask = nil
    callbackMonitorTask?.cancel()
    callbackMonitorTask = nil
    let task = Task { [weak self] in
      await pendingTask?.value
      try Task.checkCancellation()
      guard let self else { throw CancellationError() }
      return try await self.completeStop(url: url)
    }
    stopTask = task
    return try await task.value
  }

  private func completeStop(url: URL) throws -> AudioDocument {
    audioFile = nil
    isDraining = false
    reachedMaximum = false
    progressContinuation.finish()
    bufferPool = nil
    if let captureFailure = captureFailure ?? callbackDiagnostics.terminalFailure() {
      self.captureFailure = nil
      try? FileManager.default.removeItem(at: url)
      outputURL = nil
      throw captureFailure
    }

    let file = try AVAudioFile(forReading: url)
    let duration = Double(file.length) / file.processingFormat.sampleRate
    guard duration > 0 else {
      try? FileManager.default.removeItem(at: url)
      outputURL = nil
      throw CaptureError.noAudioCaptured
    }
    let document = AudioDocument(
      url: url,
      displayName: "Aufnahme \(Date.now.formatted(date: .abbreviated, time: .shortened))",
      duration: duration,
      sampleRate: file.processingFormat.sampleRate,
      channelCount: Int(file.processingFormat.channelCount),
      isTemporaryRecording: true
    )
    // A completed recording belongs to the returned document. Clearing the session's
    // temporary-output handle keeps a later, redundant cancel from deleting that document.
    outputURL = nil
    return document
  }

  public func cancel() async {
    sessionConsumed = true
    stopTask?.cancel()
    started = false
    isDraining = false
    stopEngine()
    bufferContinuation?.finish()
    bufferContinuation = nil
    bufferTask?.cancel()
    let pendingTask = bufferTask
    bufferTask = nil
    await pendingTask?.value
    callbackMonitorTask?.cancel()
    callbackMonitorTask = nil
    _ = try? await stopTask?.value
    stopTask = nil
    bufferPool = nil
    audioFile = nil
    captureFailure = nil
    reachedMaximum = false
    if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
    outputURL = nil
    progressContinuation.finish()
  }

  private func consume(_ box: PCMBufferBox) {
    guard started || isDraining, let file = audioFile else { return }
    let buffer = box.buffer
    let sampleRate = buffer.format.sampleRate
    let remainingSeconds = maximumDuration - (Double(framesWritten) / sampleRate)
    guard remainingSeconds > 0 else {
      reachedMaximum = true
      started = false
      stopEngine()
      bufferContinuation?.finish()
      return
    }

    if Double(buffer.frameLength) / sampleRate > remainingSeconds {
      buffer.frameLength = AVAudioFrameCount(max(0, floor(remainingSeconds * sampleRate)))
    }
    guard buffer.frameLength > 0 else { return }
    do {
      try file.write(from: buffer)
      framesWritten += AVAudioFramePosition(buffer.frameLength)
      let elapsed = Double(framesWritten) / sampleRate
      if elapsed - lastProgressTime >= 0.04 || elapsed >= maximumDuration {
        let sample = AudioBufferUtilities.levelSample(from: buffer)
        progressContinuation.yield(
          CaptureProgress(
            elapsed: elapsed,
            level: sample.peak,
            waveformSamples: [sample]
          ))
        lastProgressTime = elapsed
      }
      if elapsed >= maximumDuration {
        reachedMaximum = true
        started = false
        stopEngine()
        bufferContinuation?.finish()
      }
    } catch {
      failCapture(.audioWriteFailed(error.localizedDescription))
    }
  }

  private func failCapture(_ error: CaptureError) {
    guard captureFailure == nil else { return }
    captureFailure = error
    started = false
    stopEngine()
    bufferContinuation?.finish()
    progressContinuation.finish()
  }

  private func pollCallbackDiagnostics() {
    guard let failure = callbackDiagnostics.terminalFailure() else { return }
    failCapture(failure)
  }

  private func stopEngine() {
    guard let engine else { return }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    self.engine = nil
  }

  private func setCurrentDevice(_ id: AudioDeviceID, on input: AVAudioInputNode) throws {
    guard let audioUnit = input.audioUnit else { throw CaptureError.deviceUnavailable }
    var mutableID = id
    let status = AudioUnitSetProperty(
      audioUnit,
      kAudioOutputUnitProperty_CurrentDevice,
      kAudioUnitScope_Global,
      0,
      &mutableID,
      UInt32(MemoryLayout<AudioDeviceID>.size)
    )
    guard status == noErr else { throw CaptureError.coreAudio(status) }
  }
}

final class CaptureCallbackDiagnostics: @unchecked Sendable {
  private let lock = NSLock()
  private var value = CaptureDiagnostics.empty

  func recordCallback() {
    mutate { callbacks, enqueued, dropped, failures in
      callbacks += 1
      _ = (enqueued, dropped, failures)
    }
  }

  func recordEnqueued() {
    mutate { callbacks, enqueued, dropped, failures in
      enqueued += 1
      _ = (callbacks, dropped, failures)
    }
  }

  func recordDrop() {
    mutate { callbacks, enqueued, dropped, failures in
      dropped += 1
      _ = (callbacks, enqueued, failures)
    }
  }

  func recordCopyFailure() {
    mutate { callbacks, enqueued, dropped, failures in
      failures += 1
      _ = (callbacks, enqueued, dropped)
    }
  }

  func recordBufferYield(
    _ result: AsyncStream<PCMBufferBox>.Continuation.YieldResult,
    submitted box: PCMBufferBox,
    recyclingWith pool: PCMBufferPool
  ) {
    switch result {
    case .enqueued:
      recordEnqueued()
    case .dropped(let dropped):
      pool.recycle(dropped)
      recordDrop()
    case .terminated:
      pool.recycle(box)
    @unknown default:
      pool.recycle(box)
      recordDrop()
    }
  }

  func snapshot() -> CaptureDiagnostics {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func terminalFailure() -> CaptureError? {
    let snapshot = snapshot()
    if snapshot.bufferCopyFailures > 0 { return .bufferCopyFailed }
    if snapshot.buffersDropped > 0 { return .bufferOverflow }
    return nil
  }

  private func mutate(
    _ update: (
      inout UInt64,
      inout UInt64,
      inout UInt64,
      inout UInt64
    ) -> Void
  ) {
    lock.lock()
    var callbacks = value.callbacksReceived
    var enqueued = value.buffersEnqueued
    var dropped = value.buffersDropped
    var failures = value.bufferCopyFailures
    update(&callbacks, &enqueued, &dropped, &failures)
    value = CaptureDiagnostics(
      callbacksReceived: callbacks,
      buffersEnqueued: enqueued,
      buffersDropped: dropped,
      bufferCopyFailures: failures
    )
    lock.unlock()
  }
}

public enum CaptureError: LocalizedError, Sendable {
  case alreadyRunning
  case notRunning
  case deviceUnavailable
  case invalidAudioFormat
  case noAudioCaptured
  case permissionDenied
  case pickerCancelled
  case bufferCopyFailed
  case bufferOverflow
  case audioWriteFailed(String)
  case coreAudio(OSStatus)
  case screenCapture(String)

  public var errorDescription: String? {
    switch self {
    case .alreadyRunning: "Es läuft bereits eine Aufnahme."
    case .notRunning: "Es läuft keine Aufnahme."
    case .deviceUnavailable: "Das gewählte Audioeingabegerät ist nicht mehr verfügbar."
    case .invalidAudioFormat: "Das Eingabegerät liefert kein unterstütztes Audioformat."
    case .noAudioCaptured: "Es wurde kein hörbares Audiomaterial aufgezeichnet."
    case .permissionDenied: "Die benötigte Aufnahmefreigabe wurde nicht erteilt."
    case .pickerCancelled: "Die Systemaudio-Auswahl wurde abgebrochen."
    case .bufferCopyFailed: "Ein Audiobuffer konnte nicht sicher übernommen werden."
    case .bufferOverflow:
      "Die Audioaufnahme konnte die eingehenden Buffer nicht verlustfrei verarbeiten."
    case .audioWriteFailed(let message):
      "Ein Audiobuffer konnte nicht gespeichert werden: \(message)"
    case .coreAudio(let status): "CoreAudio hat die Aufnahme abgelehnt (OSStatus \(status))."
    case .screenCapture(let message): "Systemaudio konnte nicht aufgenommen werden: \(message)"
    }
  }
}
