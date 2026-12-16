@preconcurrency import AVFoundation
import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class ExportTests: XCTestCase {
  func testRingtoneExportIsAACPlayablePreciseAndDoesNotMutateSource() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.wav")
    let destination = root.appendingPathComponent("tone.m4r")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 8,
      sampleRate: 48_000,
      channels: 1,
      kind: .sine(frequency: 440, amplitude: 0.65)
    )
    let sourceDigest = try AudioTestSupport.digest(of: source)
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let exporter = PreciseAACExporter(directories: directories)
    let selection = try TimeSelection(start: 1.25, end: 6.75, sourceDuration: 8)

    let verification = try await exporter.export(
      sourceURL: source,
      destinationURL: destination,
      selection: selection,
      configuration: .standard
    )

    XCTAssertEqual(verification.formatDescription, "AAC-LC / MPEG-4")
    XCTAssertTrue(verification.isPlayable)
    XCTAssertEqual(verification.sampleRate, 44_100, accuracy: 1)
    XCTAssertEqual(verification.channelCount, 2)
    XCTAssertEqual(verification.bitRate, 256_000, accuracy: 8_000)
    XCTAssertEqual(verification.duration, 5.5, accuracy: 0.04)
    XCTAssertGreaterThan(verification.fileSize, 1_000)
    XCTAssertEqual(try AudioTestSupport.digest(of: source), sourceDigest)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        at: directories.exports,
        includingPropertiesForKeys: nil
      ),
      []
    )
  }

  func testFadeReducesBeginningAndEndEnergy() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("constant.wav")
    let destination = root.appendingPathComponent("faded.m4a")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 4,
      sampleRate: 44_100,
      channels: 2,
      kind: .sine(frequency: 660, amplitude: 0.8)
    )
    var configuration = ExportConfiguration.standard
    configuration.fileType = .garageBand
    configuration.fadeInDuration = 0.25
    configuration.fadeOutDuration = 0.25
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let selection = try TimeSelection(start: 0, end: 4, sourceDuration: 4)
    _ = try await PreciseAACExporter(directories: directories).export(
      sourceURL: source,
      destinationURL: destination,
      selection: selection,
      configuration: configuration
    )

    let decoded = try AVAudioFile(forReading: destination)
    let frames = decoded.length
    let edgeFrames = AVAudioFramePosition(decoded.processingFormat.sampleRate * 0.025)
    let middleStart = frames / 2
    let head = try AudioTestSupport.averageAbsoluteAmplitude(
      url: destination, frameRange: 0..<edgeFrames)
    let middle = try AudioTestSupport.averageAbsoluteAmplitude(
      url: destination,
      frameRange: middleStart..<(middleStart + edgeFrames)
    )
    let tail = try AudioTestSupport.averageAbsoluteAmplitude(
      url: destination,
      frameRange: max(0, frames - edgeFrames)..<frames
    )
    XCTAssertLessThan(head, middle * 0.35)
    XCTAssertLessThan(tail, middle * 0.35)
    try preserveProofIfRequested(destination, as: "RingtoneStudio-GarageBand-faded.m4a")
  }

  func testSilenceAndImpulseRemainDecodable() async throws {
    for (name, kind) in [
      ("silence", TestAudioKind.silence),
      ("impulse", TestAudioKind.impulse(frame: 44_100, amplitude: 1)),
    ] {
      let root = try AudioTestSupport.temporaryDirectory(name)
      defer { try? FileManager.default.removeItem(at: root) }
      let source = root.appendingPathComponent("\(name).caf")
      let destination = root.appendingPathComponent("\(name).m4r")
      try AudioTestSupport.makePCMFile(
        at: source,
        duration: 2,
        sampleRate: 44_100,
        channels: 2,
        kind: kind
      )
      let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
      let selection = try TimeSelection(start: 0, end: 2, sourceDuration: 2)
      let verification = try await PreciseAACExporter(directories: directories).export(
        sourceURL: source,
        destinationURL: destination,
        selection: selection,
        configuration: .standard
      )
      XCTAssertTrue(verification.isPlayable)
      XCTAssertEqual(verification.duration, 2, accuracy: 0.04)
    }
  }

  func testMidFlightCancellationCancelsReaderAndWriterResumesOnceAndPublishesNothing()
    async throws
  {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("cancel-source.wav")
    let destination = root.appendingPathComponent("cancelled.m4r")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 4,
      sampleRate: 48_000,
      channels: 2,
      kind: .sine(frequency: 440, amplitude: 0.5)
    )
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let probe = ExportPumpCancellationProbe()
    let exporter = PreciseAACExporter(
      directories: directories,
      writerPumpHooks: AssetWriterPumpHooks(
        didInstallContinuation: { probe.didInstallContinuation() },
        didResolveContinuation: { readerStatus, writerStatus in
          probe.didResolveContinuation(
            readerStatus: readerStatus,
            writerStatus: writerStatus
          )
        }
      )
    )
    let selection = try TimeSelection(start: 0, end: 4, sourceDuration: 4)

    let exportTask = Task {
      try await exporter.export(
        sourceURL: source,
        destinationURL: destination,
        selection: selection,
        configuration: .standard
      )
    }
    probe.attachCancellation { exportTask.cancel() }

    do {
      _ = try await exportTask.value
      XCTFail("A cancelled export must not publish a result")
    } catch is CancellationError {
      // Expected: cancellation is propagated after the writer-pump continuation exists.
    }

    let resolution = probe.resolutionSnapshot()
    XCTAssertEqual(resolution.count, 1)
    XCTAssertEqual(resolution.readerStatus, .cancelled)
    XCTAssertEqual(resolution.writerStatus, .cancelled)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        at: directories.exports,
        includingPropertiesForKeys: nil
      ),
      []
    )
  }

  func testRejectsExtensionMismatch() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.wav")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 2,
      sampleRate: 44_100,
      channels: 1,
      kind: .silence
    )
    let selection = try TimeSelection(start: 0, end: 2, sourceDuration: 2)
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    do {
      _ = try await PreciseAACExporter(directories: directories).export(
        sourceURL: source,
        destinationURL: root.appendingPathComponent("wrong.m4a"),
        selection: selection,
        configuration: .standard
      )
      XCTFail("Extension mismatch should fail")
    } catch {
      XCTAssertEqual(error as? ExportError, .destinationExtensionMismatch)
    }
  }

  func testRejectsSymbolicLinkDestinationWithoutChangingTarget() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.wav")
    let target = root.appendingPathComponent("real-target.m4r")
    let destination = root.appendingPathComponent("linked-target.m4r")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 2,
      sampleRate: 44_100,
      channels: 1,
      kind: .sine(frequency: 440, amplitude: 0.5)
    )
    let original = Data("unchanged".utf8)
    try original.write(to: target)
    try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: target)
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let selection = try TimeSelection(start: 0, end: 2, sourceDuration: 2)

    do {
      _ = try await PreciseAACExporter(directories: directories).export(
        sourceURL: source,
        destinationURL: destination,
        selection: selection,
        configuration: .standard
      )
      XCTFail("Symbolic-link destination should fail")
    } catch {
      XCTAssertEqual(error as? ExportError, .symbolicLinkDestination)
    }

    XCTAssertEqual(try Data(contentsOf: target), original)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        at: directories.exports,
        includingPropertiesForKeys: nil
      ),
      []
    )
  }

  func testMaximumThirtySecondSelectionStaysWithinRingtoneLimit() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("long.wav")
    let destination = root.appendingPathComponent("maximum.m4r")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 31,
      sampleRate: 44_100,
      channels: 1,
      kind: .sine(frequency: 330, amplitude: 0.4)
    )
    let directories = try AppDirectories(baseURL: root.appendingPathComponent("AppData"))
    let selection = try TimeSelection(start: 0.5, end: 30.5, sourceDuration: 31)
    let verification = try await PreciseAACExporter(directories: directories).export(
      sourceURL: source,
      destinationURL: destination,
      selection: selection,
      configuration: .standard
    )
    XCTAssertGreaterThanOrEqual(verification.duration, 29.95)
    XCTAssertLessThanOrEqual(verification.duration, 30.12)
    try preserveProofIfRequested(destination, as: "RingtoneStudio-maximum-30s.m4r")
  }

  private func preserveProofIfRequested(_ source: URL, as fileName: String) throws {
    guard
      let rawDirectory = ProcessInfo.processInfo.environment[
        "RINGTONE_STUDIO_EXPORT_PROOF_DIRECTORY"
      ],
      !rawDirectory.isEmpty
    else { return }

    let directory = URL(fileURLWithPath: rawDirectory, isDirectory: true).standardizedFileURL
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appendingPathComponent(fileName, isDirectory: false)
    if FileManager.default.fileExists(atPath: destination.path) {
      try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.copyItem(at: source, to: destination)
  }
}

private final class ExportPumpCancellationProbe: @unchecked Sendable {
  struct ResolutionSnapshot {
    let count: Int
    let readerStatus: AVAssetReader.Status?
    let writerStatus: AVAssetWriter.Status?
  }

  private let condition = NSCondition()
  private var cancelExport: (@Sendable () -> Void)?
  private var resolutionCount = 0
  private var readerStatus: AVAssetReader.Status?
  private var writerStatus: AVAssetWriter.Status?

  func didInstallContinuation() {
    condition.lock()
    while cancelExport == nil {
      condition.wait()
    }
    let cancelExport = cancelExport
    self.cancelExport = nil
    condition.unlock()
    cancelExport?()
  }

  func attachCancellation(_ cancel: @escaping @Sendable () -> Void) {
    condition.lock()
    cancelExport = cancel
    condition.broadcast()
    condition.unlock()
  }

  func didResolveContinuation(
    readerStatus: AVAssetReader.Status,
    writerStatus: AVAssetWriter.Status
  ) {
    condition.lock()
    resolutionCount += 1
    self.readerStatus = readerStatus
    self.writerStatus = writerStatus
    condition.unlock()
  }

  func resolutionSnapshot() -> ResolutionSnapshot {
    condition.lock()
    defer { condition.unlock() }
    return ResolutionSnapshot(
      count: resolutionCount,
      readerStatus: readerStatus,
      writerStatus: writerStatus
    )
  }
}
