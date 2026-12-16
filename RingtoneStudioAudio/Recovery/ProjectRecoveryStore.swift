import Foundation
import RingtoneStudioCore

public actor ProjectRecoveryStore: ProjectRecovering {
  private let directories: AppDirectories
  private let fileManager: FileManager
  private let recoveryFileName = "current-project.json"

  public init(directories: AppDirectories, fileManager: FileManager = .default) {
    self.directories = directories
    self.fileManager = fileManager
  }

  public func save(_ snapshot: ProjectSnapshot) async throws {
    let url = directories.recovery.appendingPathComponent(recoveryFileName, isDirectory: false)
    try SafePath.assertDescendant(url, of: directories.recovery)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(snapshot)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
  }

  public func load() async throws -> ProjectSnapshot? {
    let url = directories.recovery.appendingPathComponent(recoveryFileName, isDirectory: false)
    try SafePath.assertDescendant(url, of: directories.recovery)
    guard fileManager.fileExists(atPath: url.path) else { return nil }
    let data = try Data(contentsOf: url)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let snapshot = try decoder.decode(ProjectSnapshot.self, from: data)
    guard snapshot.schemaVersion == ProjectSnapshot.currentSchemaVersion else {
      try fileManager.removeItem(at: url)
      return nil
    }
    return snapshot
  }

  public func clear() async throws {
    let url = directories.recovery.appendingPathComponent(recoveryFileName, isDirectory: false)
    try SafePath.assertDescendant(url, of: directories.recovery)
    if fileManager.fileExists(atPath: url.path) {
      try fileManager.removeItem(at: url)
    }
  }

  public func cleanOrphanedTemporaryFiles(keeping relativePaths: Set<String>) async throws {
    let urls = try fileManager.contentsOfDirectory(
      at: directories.recordings,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
    for url in urls {
      try Task.checkCancellation()
      try SafePath.assertDescendant(url, of: directories.recordings)
      let relativePath = url.lastPathComponent
      guard !relativePaths.contains(relativePath) else { continue }
      let values = try url.resourceValues(forKeys: [.isRegularFileKey])
      if values.isRegularFile == true { try fileManager.removeItem(at: url) }
    }

    let exportURLs = try fileManager.contentsOfDirectory(
      at: directories.exports,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
    for url in exportURLs {
      try SafePath.assertDescendant(url, of: directories.exports)
      try fileManager.removeItem(at: url)
    }
  }
}
