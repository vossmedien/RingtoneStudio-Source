import Foundation

@MainActor
final class SecurityScopedFileAccess {
  let url: URL
  private let didStartAccessing: Bool

  init(url: URL) {
    self.url = url
    didStartAccessing = url.startAccessingSecurityScopedResource()
  }

  deinit {
    if didStartAccessing {
      url.stopAccessingSecurityScopedResource()
    }
  }
}
