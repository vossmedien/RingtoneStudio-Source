import Foundation

public struct TimeSelection: Equatable, Codable, Sendable {
  public static let minimumDuration: TimeInterval = 1
  public static let maximumDuration: TimeInterval = 30
  private static let durationTolerance: TimeInterval = 0.000_001

  public private(set) var start: TimeInterval
  public private(set) var end: TimeInterval
  public let sourceDuration: TimeInterval

  public var duration: TimeInterval { end - start }

  public init(
    start: TimeInterval = 0,
    end: TimeInterval,
    sourceDuration: TimeInterval
  ) throws {
    guard sourceDuration >= Self.minimumDuration, sourceDuration.isFinite else {
      throw TimeSelectionError.sourceTooShort
    }
    self.sourceDuration = sourceDuration
    self.start = 0
    self.end = Self.minimumDuration
    try set(start: start, end: end)
  }

  public static func initial(for sourceDuration: TimeInterval) throws -> Self {
    try Self(
      start: 0,
      end: min(maximumDuration, sourceDuration),
      sourceDuration: sourceDuration
    )
  }

  public mutating func set(start newStart: TimeInterval, end newEnd: TimeInterval) throws {
    guard newStart.isFinite, newEnd.isFinite else { throw TimeSelectionError.nonFinite }
    guard newStart >= 0, newEnd <= sourceDuration else { throw TimeSelectionError.outOfBounds }
    let newDuration = newEnd - newStart
    guard newDuration + Self.durationTolerance >= Self.minimumDuration else {
      throw TimeSelectionError.tooShort
    }
    guard newDuration - Self.durationTolerance <= Self.maximumDuration else {
      throw TimeSelectionError.tooLong
    }
    start = newStart
    end = newEnd
  }

  public mutating func moveStart(to value: TimeInterval) {
    start = Self.clamp(value, lower: 0, upper: end - Self.minimumDuration)
    if duration > Self.maximumDuration {
      end = start + Self.maximumDuration
    }
  }

  public mutating func moveEnd(to value: TimeInterval) {
    end = Self.clamp(value, lower: start + Self.minimumDuration, upper: sourceDuration)
    if duration > Self.maximumDuration {
      start = end - Self.maximumDuration
    }
  }

  public mutating func setDuration(_ value: TimeInterval) {
    let bounded = Self.clamp(value, lower: Self.minimumDuration, upper: Self.maximumDuration)
    end = min(start + bounded, sourceDuration)
    if duration < Self.minimumDuration {
      start = max(0, end - Self.minimumDuration)
    }
  }

  public mutating func nudge(_ boundary: SelectionBoundary, by amount: TimeInterval) {
    switch boundary {
    case .start:
      moveStart(to: start + amount)
    case .end:
      moveEnd(to: end + amount)
    }
  }

  private static func clamp(_ value: TimeInterval, lower: TimeInterval, upper: TimeInterval)
    -> TimeInterval
  {
    min(max(value, lower), upper)
  }
}

public enum SelectionBoundary: String, Codable, Sendable {
  case start
  case end
}

public enum KeyboardStep: String, CaseIterable, Codable, Sendable {
  case fine
  case normal
  case coarse

  public var seconds: TimeInterval {
    switch self {
    case .fine: 0.01
    case .normal: 0.1
    case .coarse: 1
    }
  }
}

public enum TimeSelectionError: LocalizedError, Equatable, Sendable {
  case sourceTooShort
  case nonFinite
  case outOfBounds
  case tooShort
  case tooLong

  public var errorDescription: String? {
    switch self {
    case .sourceTooShort: "Die Quelle muss mindestens eine Sekunde lang sein."
    case .nonFinite: "Die Zeitangabe ist ungültig."
    case .outOfBounds: "Die Auswahl liegt außerhalb der Audiodatei."
    case .tooShort: "Der Ausschnitt muss mindestens eine Sekunde lang sein."
    case .tooLong: "Ein Klingelton darf höchstens 30 Sekunden lang sein."
    }
  }
}
