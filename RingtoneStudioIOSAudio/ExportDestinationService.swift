import Foundation
import RingtoneStudioCore

public actor ExportDestinationService {
  private let fileManager: FileManager
  private let exportsDirectory: URL

  public init(fileManager: FileManager = .default, exportsDirectory: URL? = nil) throws {
    self.fileManager = fileManager
    if let exportsDirectory {
      self.exportsDirectory = exportsDirectory.standardizedFileURL
    } else {
      let documents = try fileManager.url(
        for: .documentDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
      )
      self.exportsDirectory = documents.appendingPathComponent(
        "Ringtone Studio Exports",
        isDirectory: true
      )
    }
    try fileManager.createDirectory(at: self.exportsDirectory, withIntermediateDirectories: true)
  }

  public func destination(displayName: String, fileType: ExportFileType) -> URL {
    let safeBase = sanitizedBaseName(displayName)
    var candidate = exportsDirectory.appendingPathComponent(
      "\(safeBase).\(fileType.rawValue)",
      isDirectory: false
    )
    var suffix = 2
    while fileManager.fileExists(atPath: candidate.path) {
      candidate = exportsDirectory.appendingPathComponent(
        "\(safeBase)-\(suffix).\(fileType.rawValue)",
        isDirectory: false
      )
      suffix += 1
    }
    return candidate
  }

  private func sanitizedBaseName(_ value: String) -> String {
    let disallowed = CharacterSet.alphanumerics
      .union(.whitespaces)
      .union(CharacterSet(charactersIn: "-_"))
      .inverted
    let cleaned = value.components(separatedBy: disallowed).joined()
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: " ", with: "-")
    return cleaned.isEmpty ? "Klingelton" : "\(cleaned)-Klingelton"
  }
}
