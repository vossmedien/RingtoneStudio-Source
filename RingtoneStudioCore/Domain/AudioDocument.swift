import Foundation

public struct AudioDocument: Identifiable, Hashable, Codable, Sendable {
  public let id: UUID
  public let url: URL
  public let displayName: String
  public let duration: TimeInterval
  public let sampleRate: Double
  public let channelCount: Int
  public let isTemporaryRecording: Bool
  public let createdAt: Date

  public init(
    id: UUID = UUID(),
    url: URL,
    displayName: String,
    duration: TimeInterval,
    sampleRate: Double,
    channelCount: Int,
    isTemporaryRecording: Bool,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.url = url
    self.displayName = displayName
    self.duration = max(0, duration)
    self.sampleRate = sampleRate
    self.channelCount = channelCount
    self.isTemporaryRecording = isTemporaryRecording
    self.createdAt = createdAt
  }
}

public enum AudioDocumentError: LocalizedError, Equatable, Sendable {
  case unsupportedFormat(String)
  case unreadable
  case protectedContent
  case invalidDuration
  case symbolicLinkRejected
  case outsideUserSelection

  public var errorDescription: String? {
    switch self {
    case .unsupportedFormat(let fileExtension):
      "Das Format .\(fileExtension) wird nicht unterstützt. Verwende MP3, M4A, WAV, AIFF oder CAF."
    case .unreadable:
      "Die Audiodatei kann nicht gelesen oder decodiert werden."
    case .protectedContent:
      "Geschützte Audiodateien können nicht verarbeitet werden."
    case .invalidDuration:
      "Die Audiodatei enthält keine verwendbare Audiospur."
    case .symbolicLinkRejected:
      "Symbolische Verknüpfungen werden aus Sicherheitsgründen nicht geöffnet."
    case .outsideUserSelection:
      "Auf die gewählte Datei konnte nicht sicher zugegriffen werden."
    }
  }
}
