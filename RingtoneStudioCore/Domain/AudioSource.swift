import Foundation

public enum AudioSourceKind: String, CaseIterable, Codable, Sendable {
  case file
  case systemAudio
  case inputDevice

  public var title: String {
    switch self {
    case .file: "Datei"
    case .systemAudio: "Systemaudio"
    case .inputDevice: "Mikrofon"
    }
  }
}

public struct AudioInputDevice: Identifiable, Hashable, Codable, Sendable {
  public let id: UInt32
  public let name: String
  public let manufacturer: String?
  public let isDefault: Bool
  public let isAlive: Bool
  public let isRunning: Bool
  public let isVirtual: Bool
  public let channelCount: Int
  public let nominalSampleRate: Double

  public init(
    id: UInt32,
    name: String,
    manufacturer: String? = nil,
    isDefault: Bool = false,
    isAlive: Bool = true,
    isRunning: Bool = false,
    isVirtual: Bool = false,
    channelCount: Int,
    nominalSampleRate: Double
  ) {
    self.id = id
    self.name = name
    self.manufacturer = manufacturer
    self.isDefault = isDefault
    self.isAlive = isAlive
    self.isRunning = isRunning
    self.isVirtual = isVirtual
    self.channelCount = channelCount
    self.nominalSampleRate = nominalSampleRate
  }

  public static func preferred(from devices: [AudioInputDevice]) -> AudioInputDevice? {
    devices.first(where: { $0.isDefault && $0.isAlive })
      ?? devices.first(where: { $0.isAlive && !$0.isVirtual })
      ?? devices.first(where: \.isAlive)
  }
}

public enum AudioSource: Hashable, Codable, Sendable {
  case file(URL)
  case systemAudio
  case inputDevice(AudioInputDevice)

  public var kind: AudioSourceKind {
    switch self {
    case .file: .file
    case .systemAudio: .systemAudio
    case .inputDevice: .inputDevice
    }
  }
}

public enum SupportedAudioFormat: String, CaseIterable, Sendable {
  case mp3
  case m4a
  case wav
  case aiff
  case caf

  public static let allowedExtensions = Set(allCases.map(\.rawValue) + ["aif", "aifc"])

  public static func supports(url: URL) -> Bool {
    allowedExtensions.contains(url.pathExtension.lowercased())
  }
}
