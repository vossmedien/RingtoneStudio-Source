import AppKit

/// Öffnet AirDrop für eine fertige Datei.
///
/// macOS ruft `didShareItems` auch dann auf, wenn jemand im AirDrop-Fenster auf
/// „Abbrechen“ klickt (gemessen am 22.12.2026). Ob die Datei angekommen ist, weiß
/// deshalb nur der Mensch am iPhone; gemeldet wird hier nur das Ende des Fensters.
@MainActor
final class AirDropBridge: NSObject, NSSharingServiceDelegate {
  enum Outcome: Equatable {
    case closed
    case failed
    case unavailable
  }

  private static var active: AirDropBridge?
  private var continuation: CheckedContinuation<Outcome, Never>?

  static func send(_ url: URL) async -> Outcome {
    if UITestEnvironmentFlags.simulatesAirDrop { return .closed }
    guard active == nil else { return .failed }
    guard let service = NSSharingService(named: .sendViaAirDrop),
      service.canPerform(withItems: [url])
    else { return .unavailable }
    let bridge = AirDropBridge()
    active = bridge
    defer { active = nil }
    service.delegate = bridge
    return await withCheckedContinuation { continuation in
      bridge.continuation = continuation
      service.perform(withItems: [url])
    }
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    finish(.closed)
  }

  func sharingService(
    _ sharingService: NSSharingService,
    didFailToShareItems items: [Any],
    error: any Error
  ) {
    finish(.failed)
  }

  func sharingService(
    _ sharingService: NSSharingService,
    sourceWindowForShareItems items: [Any],
    sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
  ) -> NSWindow? {
    NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible)
  }

  private func finish(_ outcome: Outcome) {
    continuation?.resume(returning: outcome)
    continuation = nil
  }
}
