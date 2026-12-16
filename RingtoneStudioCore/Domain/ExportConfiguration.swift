import Foundation

public enum ExportFileType: String, CaseIterable, Codable, Sendable {
  case ringtone = "m4r"
  case garageBand = "m4a"

  public var title: String {
    switch self {
    case .ringtone: "Klingelton (.m4r)"
    case .garageBand: "GarageBand (.m4a)"
    }
  }
}

public struct ExportConfiguration: Equatable, Codable, Sendable {
  public var fileType: ExportFileType
  public var sampleRate: Double
  public var channelCount: Int
  public var bitRate: Int
  public var fadeInDuration: TimeInterval
  public var fadeOutDuration: TimeInterval

  public init(
    fileType: ExportFileType = .ringtone,
    sampleRate: Double = 44_100,
    channelCount: Int = 2,
    bitRate: Int = 256_000,
    fadeInDuration: TimeInterval = 0.02,
    fadeOutDuration: TimeInterval = 0.02
  ) {
    self.fileType = fileType
    self.sampleRate = sampleRate
    self.channelCount = channelCount
    self.bitRate = bitRate
    self.fadeInDuration = max(0, fadeInDuration)
    self.fadeOutDuration = max(0, fadeOutDuration)
  }

  public static let standard = ExportConfiguration()
}

public struct ExportVerification: Equatable, Codable, Sendable {
  public let url: URL
  public let duration: TimeInterval
  public let formatDescription: String
  public let sampleRate: Double
  public let channelCount: Int
  public let bitRate: Int
  public let fileSize: Int64
  public let isPlayable: Bool

  public init(
    url: URL,
    duration: TimeInterval,
    formatDescription: String,
    sampleRate: Double,
    channelCount: Int,
    bitRate: Int,
    fileSize: Int64,
    isPlayable: Bool
  ) {
    self.url = url
    self.duration = duration
    self.formatDescription = formatDescription
    self.sampleRate = sampleRate
    self.channelCount = channelCount
    self.bitRate = bitRate
    self.fileSize = fileSize
    self.isPlayable = isPlayable
  }
}

public enum ExportError: LocalizedError, Equatable, Sendable {
  case selectionTooLong
  case selectionInvalid
  case destinationExtensionMismatch
  case symbolicLinkDestination
  case protectedSource
  case encodingFailed(String)
  case verificationFailed(String)
  case atomicMoveFailed

  public var errorDescription: String? {
    switch self {
    case .selectionTooLong: "Der Export überschreitet die maximale Dauer von 30 Sekunden."
    case .selectionInvalid: "Die Auswahl kann nicht exportiert werden."
    case .destinationExtensionMismatch: "Die Dateiendung passt nicht zum gewählten Exportformat."
    case .symbolicLinkDestination:
      "Ein symbolischer Link kann nicht als sicheres Exportziel verwendet werden."
    case .protectedSource: "Geschützte Audioquellen können nicht exportiert werden."
    case .encodingFailed(let reason): "Der AAC-Export ist fehlgeschlagen: \(reason)"
    case .verificationFailed(let reason): "Der Export konnte nicht bestätigt werden: \(reason)"
    case .atomicMoveFailed: "Die fertige Datei konnte nicht sicher am Ziel abgelegt werden."
    }
  }
}
