import Foundation

/// iOS-only capture mixing state stored without absolute paths. The app maps
/// these relative file names back into its managed recordings directory.
public struct CaptureMixRecoverySource: Codable, Equatable, Sendable {
  public let sourceIdentifier: String
  public let relativePath: String?
  public let firstTimestamp: TimeInterval
  public let gain: Float
  public let isMuted: Bool

  public init(
    sourceIdentifier: String,
    relativePath: String?,
    firstTimestamp: TimeInterval,
    gain: Float,
    isMuted: Bool
  ) {
    self.sourceIdentifier = sourceIdentifier
    self.relativePath = relativePath
    self.firstTimestamp = firstTimestamp
    self.gain = gain
    self.isMuted = isMuted
  }
}

public struct CaptureMixRecoverySnapshot: Codable, Equatable, Sendable {
  public let modeIdentifier: String
  public let masterRelativePath: String
  public let sources: [CaptureMixRecoverySource]
  public let soloSourceIdentifier: String?

  public init(
    modeIdentifier: String,
    masterRelativePath: String,
    sources: [CaptureMixRecoverySource],
    soloSourceIdentifier: String?
  ) {
    self.modeIdentifier = modeIdentifier
    self.masterRelativePath = masterRelativePath
    self.sources = sources
    self.soloSourceIdentifier = soloSourceIdentifier
  }
}

public struct ProjectSnapshot: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  public let sourceBookmark: Data?
  public let temporaryRecordingRelativePath: String?
  public let displayName: String
  public let sourceDuration: TimeInterval
  public let selection: TimeSelection
  public let exportConfiguration: ExportConfiguration
  public let loopEnabled: Bool
  public let captureMix: CaptureMixRecoverySnapshot?
  public let savedAt: Date

  public init(
    schemaVersion: Int = currentSchemaVersion,
    sourceBookmark: Data?,
    temporaryRecordingRelativePath: String?,
    displayName: String,
    sourceDuration: TimeInterval,
    selection: TimeSelection,
    exportConfiguration: ExportConfiguration,
    loopEnabled: Bool,
    captureMix: CaptureMixRecoverySnapshot? = nil,
    savedAt: Date = Date()
  ) {
    self.schemaVersion = schemaVersion
    self.sourceBookmark = sourceBookmark
    self.temporaryRecordingRelativePath = temporaryRecordingRelativePath
    self.displayName = displayName
    self.sourceDuration = sourceDuration
    self.selection = selection
    self.exportConfiguration = exportConfiguration
    self.loopEnabled = loopEnabled
    self.captureMix = captureMix
    self.savedAt = savedAt
  }
}

public struct DirtyState: Equatable, Sendable {
  public private(set) var lastPersistedRevision: Int
  public private(set) var currentRevision: Int
  public private(set) var sessionRevision: Int

  public var isDirty: Bool { currentRevision != lastPersistedRevision }

  public init(
    lastPersistedRevision: Int = 0,
    currentRevision: Int = 0,
    sessionRevision: Int = 0
  ) {
    self.lastPersistedRevision = lastPersistedRevision
    self.currentRevision = currentRevision
    self.sessionRevision = sessionRevision
  }

  /// Marks a change that affects the bytes produced by the next export.
  ///
  /// The existing name intentionally remains the default so callers from older
  /// versions keep treating selection and export-configuration changes as dirty.
  public mutating func markChanged() {
    currentRevision &+= 1
  }

  /// Marks an editor-session preference that must not turn the document into an
  /// unexported project. Loop playback is the canonical example.
  public mutating func markSessionChanged() {
    sessionRevision &+= 1
  }

  public mutating func markPersisted() {
    lastPersistedRevision = currentRevision
  }

  public mutating func reset() {
    lastPersistedRevision = 0
    currentRevision = 0
    sessionRevision = 0
  }
}

/// Identifies the exact document edit state an asynchronous operation started
/// from. Results may only be applied while this token is still current.
public struct ProjectRevisionToken: Equatable, Sendable {
  public let documentID: UUID
  public let exportRevision: Int

  public init(documentID: UUID, exportRevision: Int) {
    self.documentID = documentID
    self.exportRevision = exportRevision
  }
}

public enum ProjectOperation: String, CaseIterable, Sendable {
  case importFile
  case dropFile
  case clearProject
  case startRecording
  case export
}

public enum ProjectOperationBlocker: Equatable, Sendable {
  case noDocument
  case noSelection
  case importing
  case analyzing
  case recording
  case exporting
  case unexportedChanges
}

public enum ProjectOperationAvailability: Equatable, Sendable {
  case available
  case blocked(ProjectOperationBlocker)

  public var isAvailable: Bool {
    if case .available = self { return true }
    return false
  }
}
