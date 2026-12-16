import Foundation

public enum DeviceAudioCaptureMode: String, Codable, CaseIterable, Hashable, Sendable {
  case deviceAudio
  case microphone
  case combined

  public var includesDeviceAudio: Bool {
    self == .deviceAudio || self == .combined
  }

  public var includesMicrophone: Bool {
    self == .microphone || self == .combined
  }
}

public enum DeviceAudioCaptureSource: String, Codable, CaseIterable, Hashable, Sendable {
  case deviceAudio
  case microphone
}

public struct DeviceAudioCaptureRequest: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  public let mode: DeviceAudioCaptureMode
  public let deviceAudioGain: Float
  public let microphoneGain: Float

  public init(
    schemaVersion: Int = currentSchemaVersion,
    mode: DeviceAudioCaptureMode = .deviceAudio,
    deviceAudioGain: Float? = nil,
    microphoneGain: Float? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.mode = mode

    let defaultGains: (device: Float, microphone: Float) =
      switch mode {
      case .deviceAudio: (1, 0)
      case .microphone: (0, 1)
      case .combined: (0.5, 0.5)
      }
    var deviceGain = min(max(deviceAudioGain ?? defaultGains.device, 0), 1)
    var microphoneGain = min(max(microphoneGain ?? defaultGains.microphone, 0), 1)

    if !mode.includesDeviceAudio { deviceGain = 0 }
    if !mode.includesMicrophone { microphoneGain = 0 }
    let combinedGain = deviceGain + microphoneGain
    if combinedGain > 1 {
      deviceGain /= combinedGain
      microphoneGain /= combinedGain
    }
    self.deviceAudioGain = deviceGain
    self.microphoneGain = microphoneGain
  }

  public func gain(for source: DeviceAudioCaptureSource) -> Float {
    switch source {
    case .deviceAudio: deviceAudioGain
    case .microphone: microphoneGain
    }
  }
}

public struct DeviceAudioCaptureTrack: Codable, Equatable, Sendable {
  public let source: DeviceAudioCaptureSource
  public let audioFileName: String
  public var firstTimestamp: TimeInterval
  public var elapsed: TimeInterval
  public var sampleRate: Double
  public var channelCount: Int
  public var frameCount: Int64
  public var nonSilentBufferCount: Int

  public init(
    source: DeviceAudioCaptureSource,
    audioFileName: String,
    firstTimestamp: TimeInterval,
    elapsed: TimeInterval,
    sampleRate: Double,
    channelCount: Int,
    frameCount: Int64,
    nonSilentBufferCount: Int
  ) {
    self.source = source
    self.audioFileName = audioFileName
    self.firstTimestamp = firstTimestamp.isFinite ? firstTimestamp : 0
    self.elapsed = max(0, elapsed)
    self.sampleRate = max(0, sampleRate)
    self.channelCount = max(0, channelCount)
    self.frameCount = max(0, frameCount)
    self.nonSilentBufferCount = max(0, nonSilentBufferCount)
  }

  public var containsUsableAudio: Bool {
    frameCount > 0 && elapsed >= 0.1 && nonSilentBufferCount > 0
  }
}

public struct DeviceAudioCaptureEvidence: Codable, Equatable, Sendable {
  public let source: DeviceAudioCaptureSource
  public var bufferCount: Int
  public var frameCount: Int64
  public var nonSilentBufferCount: Int
  public var elapsed: TimeInterval
  public var sampleRate: Double
  public var channelCount: Int

  public init(
    source: DeviceAudioCaptureSource,
    bufferCount: Int,
    frameCount: Int64,
    nonSilentBufferCount: Int,
    elapsed: TimeInterval,
    sampleRate: Double,
    channelCount: Int
  ) {
    self.source = source
    self.bufferCount = max(0, bufferCount)
    self.frameCount = max(0, frameCount)
    self.nonSilentBufferCount = max(0, nonSilentBufferCount)
    self.elapsed = max(0, elapsed)
    self.sampleRate = max(0, sampleRate)
    self.channelCount = max(0, channelCount)
  }
}

public enum DeviceAudioCapturePhase: String, Codable, Sendable {
  case idle
  case recording
  case paused
  case finished
  case failed
  case consumed
}

public struct DeviceAudioCaptureManifest: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 3

  public let schemaVersion: Int
  public let sessionID: UUID
  public var phase: DeviceAudioCapturePhase
  public let startedAt: Date
  public var updatedAt: Date
  public var elapsed: TimeInterval
  public var request: DeviceAudioCaptureRequest
  public var tracks: [DeviceAudioCaptureTrack]
  public var evidence: [DeviceAudioCaptureEvidence]
  public var message: String?

  public init(
    schemaVersion: Int = currentSchemaVersion,
    sessionID: UUID = UUID(),
    phase: DeviceAudioCapturePhase,
    startedAt: Date = Date(),
    updatedAt: Date = Date(),
    elapsed: TimeInterval = 0,
    request: DeviceAudioCaptureRequest = DeviceAudioCaptureRequest(),
    tracks: [DeviceAudioCaptureTrack] = [],
    evidence: [DeviceAudioCaptureEvidence] = [],
    message: String? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.sessionID = sessionID
    self.phase = phase
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.elapsed = max(0, elapsed)
    self.request = request
    self.tracks = tracks
    self.evidence = evidence
    self.message = message
  }

  public var mode: DeviceAudioCaptureMode { request.mode }
  public var nonSilentBufferCount: Int {
    tracks.reduce(0) { $0 + $1.nonSilentBufferCount }
  }
  public var sampleRate: Double { tracks.first?.sampleRate ?? 0 }
  public var channelCount: Int { tracks.first?.channelCount ?? 0 }
  public var audioFileName: String? { tracks.first?.audioFileName }
  public var receivedBufferCount: Int {
    evidence.reduce(0) { $0 + $1.bufferCount }
  }
  public var usableTracks: [DeviceAudioCaptureTrack] {
    tracks.filter(\.containsUsableAudio)
  }

  public func track(for source: DeviceAudioCaptureSource) -> DeviceAudioCaptureTrack? {
    tracks.first { $0.source == source }
  }

  public func captureEvidence(
    for source: DeviceAudioCaptureSource
  ) -> DeviceAudioCaptureEvidence? {
    evidence.first { $0.source == source }
  }
}

public enum DeviceAudioCaptureStoreError: LocalizedError, Equatable, Sendable {
  case appGroupUnavailable
  case invalidManifest
  case unsafeFileName
  case noFinishedCapture
  case silentCapture
  case captureInProgress
  case unconsumedCapture

  public var errorDescription: String? {
    switch self {
    case .appGroupUnavailable:
      "Die gemeinsame Aufnahmeablage ist nicht verfügbar. Prüfe App Group und Signierung."
    case .invalidManifest:
      "Der Aufnahmezustand ist beschädigt oder stammt aus einer inkompatiblen Version."
    case .unsafeFileName:
      "Die Aufnahmedatei liegt außerhalb der sicheren App-Group-Ablage."
    case .noFinishedCapture:
      "Es liegt noch keine abgeschlossene Audioaufnahme vor."
    case .silentCapture:
      "Die Aufnahme enthält kein erkennbares Audio. Geschützte Inhalte oder ein deaktiviertes Mikrofon können von iOS stumm geliefert werden."
    case .captureInProgress:
      "Der Aufnahmemodus kann während einer laufenden Systemaufnahme nicht geändert werden."
    case .unconsumedCapture:
      "Eine abgeschlossene Systemaufnahme wartet noch auf die Übernahme oder das Verwerfen."
    }
  }
}

public final class DeviceAudioCaptureManifestStore: @unchecked Sendable {
  public static let appGroupIdentifier = "group.de.vossmedien.ringtonestudio"

  public let baseURL: URL
  public let capturesURL: URL

  private let manifestURL: URL
  private let requestURL: URL
  private let fileManager: FileManager

  public convenience init(fileManager: FileManager = .default) throws {
    guard
      let container = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
      )
    else {
      throw DeviceAudioCaptureStoreError.appGroupUnavailable
    }
    try self.init(baseURL: container, fileManager: fileManager)
  }

  public init(baseURL: URL, fileManager: FileManager = .default) throws {
    self.fileManager = fileManager
    self.baseURL = baseURL.standardizedFileURL
    capturesURL = self.baseURL
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Application Support", isDirectory: true)
      .appendingPathComponent("Ringtone Studio", isDirectory: true)
      .appendingPathComponent("Device Audio", isDirectory: true)
    manifestURL = capturesURL.appendingPathComponent("capture.json", isDirectory: false)
    requestURL = capturesURL.appendingPathComponent("request.json", isDirectory: false)

    try fileManager.createDirectory(at: capturesURL, withIntermediateDirectories: true)
    try (capturesURL as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
  }

  public func load() throws -> DeviceAudioCaptureManifest? {
    guard fileManager.fileExists(atPath: manifestURL.path) else { return nil }
    let data = try Data(contentsOf: manifestURL, options: .mappedIfSafe)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let version = try decoder.decode(SchemaEnvelope.self, from: data).schemaVersion
    let manifest: DeviceAudioCaptureManifest
    switch version {
    case DeviceAudioCaptureManifest.currentSchemaVersion:
      manifest = try decoder.decode(DeviceAudioCaptureManifest.self, from: data)
    case 2:
      manifest = try migrate(decoder.decode(LegacyV2Manifest.self, from: data))
    case 1:
      manifest = try migrate(decoder.decode(LegacyManifest.self, from: data))
    default:
      throw DeviceAudioCaptureStoreError.invalidManifest
    }
    try validate(manifest)
    return manifest
  }

  public func save(_ manifest: DeviceAudioCaptureManifest) throws {
    try validate(manifest)
    var normalized = manifest
    normalized.updatedAt = Date()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(normalized)
    try data.write(
      to: manifestURL,
      options: [.atomic, .completeFileProtectionUnlessOpen]
    )
  }

  public func loadRequest() throws -> DeviceAudioCaptureRequest? {
    guard fileManager.fileExists(atPath: requestURL.path) else { return nil }
    let request = try JSONDecoder().decode(
      DeviceAudioCaptureRequest.self,
      from: Data(contentsOf: requestURL, options: .mappedIfSafe)
    )
    try validate(request)
    return request
  }

  public func saveRequest(_ request: DeviceAudioCaptureRequest) throws {
    try validate(request)
    try JSONEncoder().encode(request).write(
      to: requestURL,
      options: [.atomic, .completeFileProtectionUnlessOpen]
    )
  }

  public func audioURL(fileName: String) throws -> URL {
    guard !fileName.isEmpty, fileName == URL(fileURLWithPath: fileName).lastPathComponent,
      !fileName.contains(".."), !fileName.contains("/")
    else {
      throw DeviceAudioCaptureStoreError.unsafeFileName
    }
    let url = capturesURL.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
    let directoryPrefix =
      capturesURL.path.hasSuffix("/") ? capturesURL.path : capturesURL.path + "/"
    guard url.path.hasPrefix(directoryPrefix) else {
      throw DeviceAudioCaptureStoreError.unsafeFileName
    }
    return url
  }

  public func newAudioFileName(
    sessionID: UUID,
    source: DeviceAudioCaptureSource = .deviceAudio
  ) -> String {
    let prefix = source == .deviceAudio ? "device-audio" : "microphone-audio"
    return "\(prefix)-\(sessionID.uuidString).caf"
  }

  public func removeAudioFile(named fileName: String) throws {
    let url = try audioURL(fileName: fileName)
    if fileManager.fileExists(atPath: url.path) {
      try fileManager.removeItem(at: url)
    }
  }

  public func resetCapture() throws {
    if let manifest = try? load() {
      for track in manifest.tracks {
        try? removeAudioFile(named: track.audioFileName)
      }
    }
    try removeOrphanedOwnedAudioFiles()
    if fileManager.fileExists(atPath: manifestURL.path) {
      try fileManager.removeItem(at: manifestURL)
    }
  }

  public func reset() throws {
    try resetCapture()
    try resetRequest()
  }

  public func resetRequest() throws {
    if fileManager.fileExists(atPath: requestURL.path) {
      try fileManager.removeItem(at: requestURL)
    }
  }

  private func validate(_ manifest: DeviceAudioCaptureManifest) throws {
    try validate(manifest.request)
    guard manifest.schemaVersion == DeviceAudioCaptureManifest.currentSchemaVersion,
      manifest.elapsed.isFinite,
      manifest.elapsed >= 0,
      manifest.elapsed <= BroadcastAudioRecorder.maximumDuration,
      Set(manifest.tracks.map(\.source)).count == manifest.tracks.count,
      Set(manifest.evidence.map(\.source)).count == manifest.evidence.count
    else {
      throw DeviceAudioCaptureStoreError.invalidManifest
    }
    for track in manifest.tracks {
      let sourceIsRequested =
        switch track.source {
        case .deviceAudio: manifest.mode.includesDeviceAudio
        case .microphone: manifest.mode.includesMicrophone
        }
      guard sourceIsRequested,
        track.firstTimestamp.isFinite,
        track.elapsed.isFinite,
        track.elapsed >= 0,
        track.elapsed <= BroadcastAudioRecorder.maximumDuration,
        track.sampleRate.isFinite,
        track.sampleRate > 0,
        track.channelCount > 0,
        track.frameCount > 0,
        track.nonSilentBufferCount >= 0,
        track.audioFileName
          == newAudioFileName(sessionID: manifest.sessionID, source: track.source)
      else {
        throw DeviceAudioCaptureStoreError.invalidManifest
      }
      _ = try audioURL(fileName: track.audioFileName)
    }
    for evidence in manifest.evidence {
      let sourceIsRequested =
        switch evidence.source {
        case .deviceAudio: manifest.mode.includesDeviceAudio
        case .microphone: manifest.mode.includesMicrophone
        }
      guard sourceIsRequested,
        evidence.bufferCount > 0,
        evidence.frameCount > 0,
        evidence.nonSilentBufferCount >= 0,
        evidence.nonSilentBufferCount <= evidence.bufferCount,
        evidence.elapsed.isFinite,
        evidence.elapsed >= 0,
        evidence.elapsed <= BroadcastAudioRecorder.maximumDuration,
        evidence.sampleRate.isFinite,
        evidence.sampleRate > 0,
        evidence.channelCount > 0
      else {
        throw DeviceAudioCaptureStoreError.invalidManifest
      }
    }
    if manifest.phase == .finished, manifest.usableTracks.isEmpty {
      throw DeviceAudioCaptureStoreError.invalidManifest
    }
    if manifest.phase == .consumed, !manifest.tracks.isEmpty {
      throw DeviceAudioCaptureStoreError.invalidManifest
    }
  }

  private func validate(_ request: DeviceAudioCaptureRequest) throws {
    let deviceGain = request.deviceAudioGain
    let microphoneGain = request.microphoneGain
    guard request.schemaVersion == DeviceAudioCaptureRequest.currentSchemaVersion,
      deviceGain.isFinite,
      microphoneGain.isFinite,
      (0...1).contains(deviceGain),
      (0...1).contains(microphoneGain),
      deviceGain + microphoneGain <= 1.000_001,
      request.mode.includesDeviceAudio || deviceGain == 0,
      request.mode.includesMicrophone || microphoneGain == 0
    else {
      throw DeviceAudioCaptureStoreError.invalidManifest
    }
  }

  private func migrate(_ legacy: LegacyManifest) throws -> DeviceAudioCaptureManifest {
    var tracks: [DeviceAudioCaptureTrack] = []
    if let fileName = legacy.audioFileName {
      _ = try audioURL(fileName: fileName)
      tracks.append(
        DeviceAudioCaptureTrack(
          source: .deviceAudio,
          audioFileName: fileName,
          firstTimestamp: 0,
          elapsed: legacy.elapsed,
          sampleRate: legacy.sampleRate,
          channelCount: legacy.channelCount,
          frameCount: Int64((legacy.elapsed * legacy.sampleRate).rounded()),
          nonSilentBufferCount: legacy.nonSilentBufferCount
        )
      )
    }
    return DeviceAudioCaptureManifest(
      sessionID: legacy.sessionID,
      phase: legacy.phase,
      startedAt: legacy.startedAt,
      updatedAt: legacy.updatedAt,
      elapsed: legacy.elapsed,
      request: DeviceAudioCaptureRequest(mode: .deviceAudio),
      tracks: tracks,
      evidence: tracks.map(evidence(from:)),
      message: legacy.message
    )
  }

  private func migrate(_ legacy: LegacyV2Manifest) -> DeviceAudioCaptureManifest {
    DeviceAudioCaptureManifest(
      sessionID: legacy.sessionID,
      phase: legacy.phase,
      startedAt: legacy.startedAt,
      updatedAt: legacy.updatedAt,
      elapsed: legacy.elapsed,
      request: legacy.request,
      tracks: legacy.tracks,
      evidence: legacy.tracks.map(evidence(from:)),
      message: legacy.message
    )
  }

  private func evidence(from track: DeviceAudioCaptureTrack) -> DeviceAudioCaptureEvidence {
    DeviceAudioCaptureEvidence(
      source: track.source,
      bufferCount: max(1, track.nonSilentBufferCount),
      frameCount: track.frameCount,
      nonSilentBufferCount: track.nonSilentBufferCount,
      elapsed: track.elapsed,
      sampleRate: track.sampleRate,
      channelCount: track.channelCount
    )
  }

  private func removeOrphanedOwnedAudioFiles() throws {
    let urls = try fileManager.contentsOfDirectory(
      at: capturesURL,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )
    for url in urls {
      let name = url.lastPathComponent
      let isOwned =
        (name.hasPrefix("device-audio-") || name.hasPrefix("microphone-audio-"))
        && name.hasSuffix(".caf")
      if isOwned { try? fileManager.removeItem(at: url) }
    }
  }
}

private struct SchemaEnvelope: Decodable {
  let schemaVersion: Int
}

private struct LegacyV2Manifest: Decodable {
  let sessionID: UUID
  let phase: DeviceAudioCapturePhase
  let startedAt: Date
  let updatedAt: Date
  let elapsed: TimeInterval
  let request: DeviceAudioCaptureRequest
  let tracks: [DeviceAudioCaptureTrack]
  let message: String?
}

private struct LegacyManifest: Decodable {
  let sessionID: UUID
  let phase: DeviceAudioCapturePhase
  let startedAt: Date
  let updatedAt: Date
  let elapsed: TimeInterval
  let sampleRate: Double
  let channelCount: Int
  let audioFileName: String?
  let nonSilentBufferCount: Int
  let message: String?
}
