import Foundation
import RingtoneStudioCore

public struct DeviceAudioCaptureMixSource: Identifiable, Equatable, Sendable {
  public var id: DeviceAudioCaptureSource { source }

  public let source: DeviceAudioCaptureSource
  public let audioURL: URL?
  public let firstTimestamp: TimeInterval
  public var gain: Float
  public var isMuted: Bool

  public init(
    source: DeviceAudioCaptureSource,
    audioURL: URL?,
    firstTimestamp: TimeInterval,
    gain: Float,
    isMuted: Bool = false
  ) {
    self.source = source
    self.audioURL = audioURL
    self.firstTimestamp = firstTimestamp.isFinite ? firstTimestamp : 0
    self.gain = min(max(gain, 0), 1)
    self.isMuted = isMuted
  }

  public var isAvailable: Bool { audioURL != nil }
}

public struct DeviceAudioCaptureMixSession: Equatable, Sendable {
  public let mode: DeviceAudioCaptureMode
  public let masterURL: URL
  public let displayName: String
  public let startedAt: Date
  public var sources: [DeviceAudioCaptureMixSource]
  public var soloSource: DeviceAudioCaptureSource?

  public init(
    mode: DeviceAudioCaptureMode,
    masterURL: URL,
    displayName: String,
    startedAt: Date,
    sources: [DeviceAudioCaptureMixSource],
    soloSource: DeviceAudioCaptureSource? = nil
  ) {
    self.mode = mode
    self.masterURL = masterURL
    self.displayName = displayName
    self.startedAt = startedAt
    self.sources = sources
    self.soloSource = soloSource
  }

  public func source(_ source: DeviceAudioCaptureSource) -> DeviceAudioCaptureMixSource? {
    sources.first { $0.source == source }
  }

  func effectiveGain(for source: DeviceAudioCaptureMixSource) -> Float {
    guard source.isAvailable, !source.isMuted else { return 0 }
    if let soloSource, soloSource != source.source { return 0 }
    return source.gain
  }
}

public struct DeviceAudioCaptureImport: Sendable {
  public let sessionID: UUID
  public let document: AudioDocument
  public let mixSession: DeviceAudioCaptureMixSession?

  public init(
    sessionID: UUID,
    document: AudioDocument,
    mixSession: DeviceAudioCaptureMixSession?
  ) {
    self.sessionID = sessionID
    self.document = document
    self.mixSession = mixSession
  }
}
