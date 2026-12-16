import Foundation

public struct RecordingSession: Equatable, Codable, Sendable {
  public let id: UUID
  public let source: AudioSource
  public let startedAt: Date
  public let maximumDuration: TimeInterval

  public init(
    id: UUID = UUID(),
    source: AudioSource,
    startedAt: Date = Date(),
    maximumDuration: TimeInterval = 15 * 60
  ) {
    self.id = id
    self.source = source
    self.startedAt = startedAt
    self.maximumDuration = maximumDuration
  }
}

public struct RecordingResult: Equatable, Codable, Sendable {
  public let session: RecordingSession
  public let document: AudioDocument

  public init(session: RecordingSession, document: AudioDocument) {
    self.session = session
    self.document = document
  }
}

public struct RecordingFailure: Equatable, Codable, Sendable {
  public let source: AudioSource?
  public let message: String
  public let recoverySuggestion: String?

  public init(source: AudioSource?, message: String, recoverySuggestion: String? = nil) {
    self.source = source
    self.message = message
    self.recoverySuggestion = recoverySuggestion
  }
}

public enum RecordingState: Equatable, Codable, Sendable {
  case idle
  case requestingPermission(AudioSource)
  case preparing(AudioSource)
  case recording(RecordingSession)
  case stopping(RecordingSession)
  case completed(RecordingResult)
  case cancelled(AudioSource?)
  case failed(RecordingFailure)

  public var isActive: Bool {
    switch self {
    case .requestingPermission, .preparing, .recording, .stopping: true
    case .idle, .completed, .cancelled, .failed: false
    }
  }

  public var activeSource: AudioSource? {
    switch self {
    case .requestingPermission(let source), .preparing(let source): source
    case .recording(let session), .stopping(let session): session.source
    case .completed(let result): result.session.source
    case .cancelled(let source): source
    case .failed(let failure): failure.source
    case .idle: nil
    }
  }
}

public enum RecordingEvent: Equatable, Sendable {
  case startRequested(AudioSource)
  case permissionGranted
  case permissionDenied(message: String)
  case prepared(RecordingSession)
  case stopRequested
  case finished(AudioDocument)
  case cancelRequested
  case failed(message: String, recoverySuggestion: String?)
  case reset
}

public enum RecordingTransitionError: LocalizedError, Equatable, Sendable {
  case invalidTransition(state: String, event: String)
  case sourceMismatch

  public var errorDescription: String? {
    switch self {
    case .invalidTransition(let state, let event):
      "Ungültiger Aufnahmeübergang: \(event) ist im Zustand \(state) nicht erlaubt."
    case .sourceMismatch:
      "Das Aufnahmeergebnis gehört nicht zur aktiven Sitzung."
    }
  }
}

public struct RecordingStateMachine: Sendable {
  public private(set) var state: RecordingState

  public init(state: RecordingState = .idle) {
    self.state = state
  }

  @discardableResult
  public mutating func handle(_ event: RecordingEvent) throws -> RecordingState {
    switch (state, event) {
    case (.idle, .startRequested(let source)),
      (.completed, .startRequested(let source)),
      (.cancelled, .startRequested(let source)),
      (.failed, .startRequested(let source)):
      state = .requestingPermission(source)

    case (.requestingPermission(let source), .permissionGranted):
      state = .preparing(source)

    case (.requestingPermission(let source), .permissionDenied(let message)):
      state = .failed(
        RecordingFailure(
          source: source,
          message: message,
          recoverySuggestion:
            "Öffne die Systemeinstellungen und erlaube den Zugriff, bevor du es erneut versuchst."
        ))

    case (.preparing(let source), .prepared(let session)):
      guard source == session.source else { throw RecordingTransitionError.sourceMismatch }
      state = .recording(session)

    case (.recording(let session), .stopRequested):
      state = .stopping(session)

    case (.stopping(let session), .finished(let document)):
      state = .completed(RecordingResult(session: session, document: document))

    case (.requestingPermission(let source), .cancelRequested),
      (.preparing(let source), .cancelRequested):
      state = .cancelled(source)

    case (.recording(let session), .cancelRequested),
      (.stopping(let session), .cancelRequested):
      state = .cancelled(session.source)

    case (_, .failed(let message, let suggestion)):
      state = .failed(
        RecordingFailure(
          source: state.activeSource,
          message: message,
          recoverySuggestion: suggestion
        ))

    case (.completed, .reset), (.cancelled, .reset), (.failed, .reset):
      state = .idle

    default:
      throw RecordingTransitionError.invalidTransition(
        state: String(describing: state),
        event: String(describing: event)
      )
    }
    return state
  }
}
