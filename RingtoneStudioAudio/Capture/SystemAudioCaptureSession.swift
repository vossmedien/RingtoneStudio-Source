import Foundation
import RingtoneStudioCore
@preconcurrency import ScreenCaptureKit

@MainActor
protocol ScreenCapturePicking: Sendable {
  func chooseDisplay() async throws -> SCContentFilter
}

extension ScreenCapturePickerService: ScreenCapturePicking {}

public actor SystemAudioCaptureSession: AudioCaptureSession {
  public nonisolated let source: AudioSource = .systemAudio
  public nonisolated let progress: AsyncStream<CaptureProgress>

  private let maximumDuration: TimeInterval
  private let picker: any ScreenCapturePicking
  private let outputURL: URL
  private let sink: ScreenAudioSink
  private var stream: SCStream?
  private var pickerTask: Task<SCContentFilter, any Error>?
  private var stopTask: Task<AudioDocument, any Error>?
  private var isStarting = false
  private var started = false
  private var sessionConsumed = false

  public init(
    maximumDuration: TimeInterval,
    directories: AppDirectories,
    picker: ScreenCapturePickerService
  ) throws {
    self.maximumDuration = min(max(maximumDuration, 1), 15 * 60)
    self.picker = picker
    outputURL = directories.newRecordingURL(prefix: "system", pathExtension: "caf")
    try SafePath.assertDescendant(outputURL, of: directories.recordings)
    sink = ScreenAudioSink(outputURL: outputURL, maximumDuration: self.maximumDuration)
    progress = sink.progress
  }

  init(
    maximumDuration: TimeInterval,
    directories: AppDirectories,
    pickerForTesting picker: any ScreenCapturePicking
  ) throws {
    self.maximumDuration = min(max(maximumDuration, 1), 15 * 60)
    self.picker = picker
    outputURL = directories.newRecordingURL(prefix: "system", pathExtension: "caf")
    try SafePath.assertDescendant(outputURL, of: directories.recordings)
    sink = ScreenAudioSink(outputURL: outputURL, maximumDuration: self.maximumDuration)
    progress = sink.progress
  }

  public func start() async throws {
    guard !started, !isStarting, !sessionConsumed else { throw CaptureError.alreadyRunning }
    isStarting = true
    defer {
      isStarting = false
      pickerTask = nil
    }

    let selectionTask = Task { @MainActor [picker] in
      try await picker.chooseDisplay()
    }
    pickerTask = selectionTask
    let filter = try await withTaskCancellationHandler(
      operation: { try await selectionTask.value },
      onCancel: { selectionTask.cancel() },
      isolation: self
    )
    try Task.checkCancellation()
    guard !sessionConsumed else { throw CancellationError() }

    let configuration = SCStreamConfiguration()
    configuration.capturesAudio = true
    configuration.excludesCurrentProcessAudio = true
    configuration.sampleRate = 48_000
    configuration.channelCount = 2
    configuration.width = 2
    configuration.height = 2
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    configuration.queueDepth = 3
    configuration.showsCursor = false

    let stream = SCStream(filter: filter, configuration: configuration, delegate: sink)
    self.stream = stream
    do {
      try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
      try await stream.startCapture()
      try Task.checkCancellation()
      guard !sessionConsumed else { throw CancellationError() }
      started = true
      sessionConsumed = true
    } catch {
      self.stream = nil
      sessionConsumed = true
      try? await stream.stopCapture()
      await sink.cancel()
      throw error
    }
  }

  public func stop() async throws -> AudioDocument {
    if let stopTask { return try await stopTask.value }
    guard started, let stream else { throw CaptureError.notRunning }
    started = false
    self.stream = nil
    let task = Task {
      do {
        try await stream.stopCapture()
        try Task.checkCancellation()
        let result = try await sink.finish()
        guard result.duration > 0 else { throw CaptureError.noAudioCaptured }
        return AudioDocument(
          url: outputURL,
          displayName: "Systemaudio \(Date.now.formatted(date: .abbreviated, time: .shortened))",
          duration: result.duration,
          sampleRate: result.sampleRate,
          channelCount: result.channelCount,
          isTemporaryRecording: true
        )
      } catch {
        await sink.cancel()
        throw error
      }
    }
    stopTask = task
    return try await task.value
  }

  public func cancel() async {
    sessionConsumed = true
    let pendingPickerTask = pickerTask
    pendingPickerTask?.cancel()
    stopTask?.cancel()
    if let stream { try? await stream.stopCapture() }
    stream = nil
    started = false
    _ = await pendingPickerTask?.result
    _ = try? await stopTask?.value
    stopTask = nil
    await sink.cancel()
  }
}
