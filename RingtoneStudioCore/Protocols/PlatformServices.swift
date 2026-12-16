import Foundation

public enum PermissionKind: String, CaseIterable, Codable, Sendable {
  case microphone
  case screenCapture
}

public enum PermissionState: String, Codable, Sendable {
  case notDetermined
  case granted
  case denied
  case restricted
  case pickerMediated
}

public protocol PermissionProviding: Sendable {
  func status(for kind: PermissionKind) async -> PermissionState
  func request(_ kind: PermissionKind) async -> PermissionState
  func openSystemSettings(for kind: PermissionKind) async
}

public protocol AudioDeviceProviding: Sendable {
  func currentInputDevices() async throws -> [AudioInputDevice]
  func deviceUpdates() async -> AsyncStream<[AudioInputDevice]>
}

public struct CaptureProgress: Sendable {
  public let elapsed: TimeInterval
  public let level: Float
  public let waveformSamples: [WaveformSample]

  public init(elapsed: TimeInterval, level: Float, waveformSamples: [WaveformSample]) {
    self.elapsed = elapsed
    self.level = level
    self.waveformSamples = waveformSamples
  }
}

public protocol AudioCaptureSession: Sendable {
  var source: AudioSource { get }
  var progress: AsyncStream<CaptureProgress> { get }
  func start() async throws
  func stop() async throws -> AudioDocument
  func cancel() async
}

public protocol AudioCaptureSessionCreating: Sendable {
  func makeSession(for source: AudioSource, maximumDuration: TimeInterval) async throws
    -> any AudioCaptureSession
}

public protocol AudioImporting: Sendable {
  func inspect(url: URL) async throws -> AudioDocument
}

public protocol WaveformAnalyzing: Sendable {
  func analyze(url: URL, maximumSampleCount: Int) async throws -> WaveformEnvelope
  func analyzeProgressively(
    url: URL,
    maximumSampleCount: Int,
    coarseMaximumSampleCount: Int
  ) -> AsyncThrowingStream<WaveformAnalysisUpdate, any Error>
}

public protocol AudioPreviewing: Sendable {
  func play(url: URL, selection: TimeSelection, loop: Bool) async throws
  func play(
    url: URL,
    selection: TimeSelection,
    loop: Bool,
    fadeInDuration: TimeInterval,
    fadeOutDuration: TimeInterval
  ) async throws
  func pause() async
  func resume() async throws
  func seek(to time: TimeInterval) async throws
  func currentTime() async -> TimeInterval?
  func stop() async
}

extension WaveformAnalyzing {
  public func analyzeProgressively(
    url: URL,
    maximumSampleCount: Int,
    coarseMaximumSampleCount: Int = 2_000
  ) -> AsyncThrowingStream<WaveformAnalysisUpdate, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let envelope = try await analyze(url: url, maximumSampleCount: maximumSampleCount)
          continuation.yield(
            WaveformAnalysisUpdate(
              envelope: envelope,
              progress: 1,
              isFinal: true,
              source: .analysis
            ))
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

extension AudioPreviewing {
  public func play(
    url: URL,
    selection: TimeSelection,
    loop: Bool,
    fadeInDuration: TimeInterval,
    fadeOutDuration: TimeInterval
  ) async throws {
    try await play(url: url, selection: selection, loop: loop)
  }

  public func seek(to time: TimeInterval) async throws {}
  public func currentTime() async -> TimeInterval? { nil }
}

public protocol AudioExporting: Sendable {
  func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification
}

public protocol ProjectRecovering: Sendable {
  func save(_ snapshot: ProjectSnapshot) async throws
  func load() async throws -> ProjectSnapshot?
  func clear() async throws
  func cleanOrphanedTemporaryFiles(keeping relativePaths: Set<String>) async throws
}
