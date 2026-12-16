import Foundation

public struct AppDirectories: Sendable {
  public let applicationSupport: URL
  public let recordings: URL
  public let exports: URL
  public let recovery: URL

  public init(fileManager: FileManager = .default) throws {
    let base = try fileManager.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ).appendingPathComponent("Ringtone Studio", isDirectory: true)

    try self.init(baseURL: base, fileManager: fileManager)
  }

  public init(baseURL: URL, fileManager: FileManager = .default) throws {
    let base = baseURL.standardizedFileURL

    applicationSupport = base
    recordings = base.appendingPathComponent("Recordings", isDirectory: true)
    exports = base.appendingPathComponent("Exports", isDirectory: true)
    recovery = base.appendingPathComponent("Recovery", isDirectory: true)

    for directory in [applicationSupport, recordings, exports, recovery] {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      try (directory as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
    }
  }

  public func newRecordingURL(prefix: String, pathExtension: String = "caf") -> URL {
    recordings.appendingPathComponent(
      "\(prefix)-\(UUID().uuidString).\(pathExtension)",
      isDirectory: false
    )
  }

  public func newExportURL() -> URL {
    exports.appendingPathComponent("export-\(UUID().uuidString).m4a", isDirectory: false)
  }
}

public enum AppDirectoryError: LocalizedError, Sendable, Equatable {
  case unsafePath

  public var errorDescription: String? {
    "Ein temporärer Pfad liegt außerhalb des App-Containers."
  }
}

public enum SafePath {
  public static func assertDescendant(_ candidate: URL, of directory: URL) throws {
    let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let resolvedDirectory = directory.standardizedFileURL.resolvingSymlinksInPath()
    let prefix =
      resolvedDirectory.path.hasSuffix("/") ? resolvedDirectory.path : resolvedDirectory.path + "/"
    guard resolvedCandidate.path.hasPrefix(prefix) else { throw AppDirectoryError.unsafePath }
  }
}
