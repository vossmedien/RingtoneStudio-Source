import Foundation

enum IOSTimeText {
  static func format(_ value: TimeInterval, fractions: Bool = true) -> String {
    let bounded = max(0, value.isFinite ? value : 0)
    let totalHundredths = Int((bounded * 100).rounded())
    let minutes = totalHundredths / 6_000
    let seconds = (totalHundredths / 100) % 60
    let hundredths = totalHundredths % 100
    if fractions {
      return String(format: "%02d:%02d.%02d", minutes, seconds, hundredths)
    }
    return String(format: "%02d:%02d", minutes, seconds)
  }

  static func accessible(_ value: TimeInterval) -> String {
    let bounded = max(0, value.isFinite ? value : 0)
    let minutes = Int(bounded) / 60
    let seconds = Int(bounded) % 60
    let hundredths = Int((bounded * 100).rounded()) % 100
    return "\(minutes) Minuten, \(seconds) Sekunden und \(hundredths) Hundertstel"
  }
}
