import Foundation

public struct WaveformSample: Codable, Equatable, Sendable {
  public let peak: Float
  public let rms: Float

  public init(peak: Float, rms: Float) {
    self.peak = min(max(peak, 0), 1)
    self.rms = min(max(rms, 0), 1)
  }
}

public struct WaveformEnvelope: Codable, Equatable, Sendable {
  public let samples: [WaveformSample]
  public let duration: TimeInterval
  public let sampleRate: Double
  public let sourceFrameCount: Int64

  public init(
    samples: [WaveformSample],
    duration: TimeInterval,
    sampleRate: Double,
    sourceFrameCount: Int64
  ) {
    self.samples = samples
    self.duration = max(0, duration)
    self.sampleRate = sampleRate
    self.sourceFrameCount = max(0, sourceFrameCount)
  }

  public static let empty = WaveformEnvelope(
    samples: [],
    duration: 0,
    sampleRate: 0,
    sourceFrameCount: 0
  )
}

public struct WaveformAnalysisUpdate: Sendable {
  public enum Source: String, Codable, Sendable {
    case analysis
    case cache
  }

  public let envelope: WaveformEnvelope
  public let progress: Double
  public let isFinal: Bool
  public let source: Source

  public init(
    envelope: WaveformEnvelope,
    progress: Double,
    isFinal: Bool,
    source: Source
  ) {
    self.envelope = envelope
    self.progress = min(max(progress, 0), 1)
    self.isFinal = isFinal
    self.source = source
  }
}
