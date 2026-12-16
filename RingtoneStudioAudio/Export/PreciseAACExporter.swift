@preconcurrency import AVFoundation
import AudioToolbox
import Foundation
import RingtoneStudioCore

struct AssetWriterPumpHooks: Sendable {
  let didInstallContinuation: @Sendable () -> Void
  let didResolveContinuation: @Sendable (AVAssetReader.Status, AVAssetWriter.Status) -> Void
}

public actor PreciseAACExporter: AudioExporting {
  private let directories: AppDirectories
  private let fileManager: FileManager
  private let writerPumpHooks: AssetWriterPumpHooks?

  public init(directories: AppDirectories, fileManager: FileManager = .default) {
    self.directories = directories
    self.fileManager = fileManager
    writerPumpHooks = nil
  }

  init(
    directories: AppDirectories,
    fileManager: FileManager = .default,
    writerPumpHooks: AssetWriterPumpHooks
  ) {
    self.directories = directories
    self.fileManager = fileManager
    self.writerPumpHooks = writerPumpHooks
  }

  public func export(
    sourceURL: URL,
    destinationURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws -> ExportVerification {
    try Task.checkCancellation()
    guard selection.duration <= TimeSelection.maximumDuration + 0.000_001 else {
      throw ExportError.selectionTooLong
    }
    guard selection.duration + 0.000_001 >= TimeSelection.minimumDuration else {
      throw ExportError.selectionInvalid
    }
    guard destinationURL.pathExtension.lowercased() == configuration.fileType.rawValue else {
      throw ExportError.destinationExtensionMismatch
    }
    guard sourceURL.standardizedFileURL != destinationURL.standardizedFileURL else {
      throw ExportError.atomicMoveFailed
    }
    let destinationAttributes = try? fileManager.attributesOfItem(atPath: destinationURL.path)
    if destinationAttributes?[.type] as? FileAttributeType == .typeSymbolicLink {
      throw ExportError.symbolicLinkDestination
    }

    let temporaryURL = directories.newExportURL()
    try SafePath.assertDescendant(temporaryURL, of: directories.exports)
    defer { try? fileManager.removeItem(at: temporaryURL) }

    let accessed = sourceURL.startAccessingSecurityScopedResource()
    defer {
      if accessed { sourceURL.stopAccessingSecurityScopedResource() }
    }

    try await encode(
      sourceURL: sourceURL,
      temporaryURL: temporaryURL,
      selection: selection,
      configuration: configuration
    )
    let temporaryVerification = try await ExportVerifier.verify(
      url: temporaryURL,
      expectedMaximumDuration: selection.duration,
      expectedSampleRate: configuration.sampleRate,
      expectedBitRate: configuration.bitRate,
      expectedChannelCount: configuration.channelCount
    )

    try Task.checkCancellation()
    let encodedData = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
    do {
      try encodedData.write(to: destinationURL, options: [.atomic])
    } catch {
      throw ExportError.atomicMoveFailed
    }

    // All cancellation-sensitive decoding and validation happens before the
    // atomic publication. The destination now contains the exact verified byte
    // sequence, so a late cancellation cannot leave an unverified replacement.
    let publishedValues = try destinationURL.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey,
    ])
    guard publishedValues.isRegularFile == true,
      publishedValues.fileSize == encodedData.count
    else {
      throw ExportError.atomicMoveFailed
    }
    return ExportVerification(
      url: destinationURL,
      duration: temporaryVerification.duration,
      formatDescription: temporaryVerification.formatDescription,
      sampleRate: temporaryVerification.sampleRate,
      channelCount: temporaryVerification.channelCount,
      bitRate: temporaryVerification.bitRate,
      fileSize: Int64(encodedData.count),
      isPlayable: temporaryVerification.isPlayable
    )
  }

  private func encode(
    sourceURL: URL,
    temporaryURL: URL,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) async throws {
    let asset = AVURLAsset(url: sourceURL)
    let protected = try await asset.load(.hasProtectedContent)
    guard !protected else { throw ExportError.protectedSource }
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard let track = tracks.first else { throw ExportError.selectionInvalid }

    let reader = try AVAssetReader(asset: asset)
    let writer = try AVAssetWriter(outputURL: temporaryURL, fileType: .m4a)
    let start = CMTime(seconds: selection.start, preferredTimescale: 600_000)
    let duration = CMTime(seconds: selection.duration, preferredTimescale: 600_000)
    reader.timeRange = CMTimeRange(start: start, duration: duration)

    let output = AVAssetReaderAudioMixOutput(
      audioTracks: [track],
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: configuration.sampleRate,
        AVNumberOfChannelsKey: configuration.channelCount,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
      ]
    )
    output.alwaysCopiesSampleData = false
    output.audioMix = makeAudioMix(track: track, selection: selection, configuration: configuration)
    guard reader.canAdd(output) else {
      throw ExportError.encodingFailed("Die Audiospur kann nicht gelesen werden.")
    }
    reader.add(output)

    let input = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: configuration.sampleRate,
        AVNumberOfChannelsKey: configuration.channelCount,
        AVEncoderBitRateKey: configuration.bitRate,
        AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
      ]
    )
    input.expectsMediaDataInRealTime = false
    guard writer.canAdd(input) else {
      throw ExportError.encodingFailed("Der AAC-Encoder akzeptiert die Ausgabeeinstellungen nicht.")
    }
    writer.add(input)

    guard writer.startWriting(), reader.startReading() else {
      reader.cancelReading()
      writer.cancelWriting()
      throw ExportError.encodingFailed(
        writer.error?.localizedDescription ?? reader.error?.localizedDescription
          ?? "Unbekannter Startfehler")
    }
    writer.startSession(atSourceTime: start)
    try await AssetWriterPump(
      reader: reader,
      output: output,
      writer: writer,
      input: input,
      endTime: start + duration,
      hooks: writerPumpHooks
    ).run()
  }

  private func makeAudioMix(
    track: AVAssetTrack,
    selection: TimeSelection,
    configuration: ExportConfiguration
  ) -> AVAudioMix {
    let parameters = AVMutableAudioMixInputParameters(track: track)
    let timescale: CMTimeScale = 600_000
    let selectionStart = CMTime(seconds: selection.start, preferredTimescale: timescale)
    let selectionEnd = CMTime(seconds: selection.end, preferredTimescale: timescale)
    let fadeIn = min(configuration.fadeInDuration, selection.duration / 2)
    let fadeOut = min(configuration.fadeOutDuration, selection.duration / 2)

    if fadeIn > 0 {
      parameters.setVolumeRamp(
        fromStartVolume: 0,
        toEndVolume: 1,
        timeRange: CMTimeRange(
          start: selectionStart,
          duration: CMTime(seconds: fadeIn, preferredTimescale: timescale)
        )
      )
    }
    if fadeOut > 0 {
      let fadeDuration = CMTime(seconds: fadeOut, preferredTimescale: timescale)
      parameters.setVolumeRamp(
        fromStartVolume: 1,
        toEndVolume: 0,
        timeRange: CMTimeRange(start: selectionEnd - fadeDuration, duration: fadeDuration)
      )
    }

    let mix = AVMutableAudioMix()
    mix.inputParameters = [parameters]
    return mix
  }
}

private final class AssetWriterPump: @unchecked Sendable {
  private let reader: AVAssetReader
  private let output: AVAssetReaderOutput
  private let writer: AVAssetWriter
  private let input: AVAssetWriterInput
  private let endTime: CMTime
  private let hooks: AssetWriterPumpHooks?
  private let queue = DispatchQueue(label: "de.vossmedien.ringtonestudio.export")
  private var continuation: CheckedContinuation<Void, any Error>?
  private var isFinishingWriter = false
  private var isFinished = false

  init(
    reader: AVAssetReader,
    output: AVAssetReaderOutput,
    writer: AVAssetWriter,
    input: AVAssetWriterInput,
    endTime: CMTime,
    hooks: AssetWriterPumpHooks?
  ) {
    self.reader = reader
    self.output = output
    self.writer = writer
    self.input = input
    self.endTime = endTime
    self.hooks = hooks
  }

  func run() async throws {
    try Task.checkCancellation()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        queue.async { [self] in
          guard !isFinished else {
            continuation.resume(throwing: CancellationError())
            return
          }
          self.continuation = continuation
          hooks?.didInstallContinuation()
          input.requestMediaDataWhenReady(on: queue) { [weak self] in
            self?.pumpWhenReady()
          }
        }
      }
    } onCancel: { [weak self] in
      self?.requestCancellation()
    }
  }

  private func requestCancellation() {
    queue.async { [weak self] in self?.cancelOnQueue() }
  }

  private func pumpWhenReady() {
    guard !isFinished, !isFinishingWriter else { return }
    while input.isReadyForMoreMediaData {
      if let sample = output.copyNextSampleBuffer() {
        guard input.append(sample) else {
          fail(
            ExportError.encodingFailed(
              writer.error?.localizedDescription ?? "Ein Audiobuffer wurde abgelehnt."
            ))
          return
        }
      } else {
        writer.endSession(atSourceTime: endTime)
        input.markAsFinished()
        guard reader.status == .completed else {
          fail(
            ExportError.encodingFailed(
              reader.error?.localizedDescription
                ?? "Die Quelle wurde nicht vollständig gelesen."
            ))
          return
        }
        isFinishingWriter = true
        writer.finishWriting { [weak self] in
          guard let self else { return }
          self.queue.async {
            if self.writer.status == .completed {
              self.complete()
            } else {
              self.fail(
                ExportError.encodingFailed(
                  self.writer.error?.localizedDescription
                    ?? "Die Zieldatei wurde nicht abgeschlossen."
                ))
            }
          }
        }
        return
      }
    }
  }

  private func cancelOnQueue() {
    guard !isFinished else { return }
    reader.cancelReading()
    writer.cancelWriting()
    finish(throwing: CancellationError())
  }

  private func fail(_ error: any Error) {
    reader.cancelReading()
    writer.cancelWriting()
    finish(throwing: error)
  }

  private func complete() {
    guard !isFinished else { return }
    isFinished = true
    let continuation = continuation
    self.continuation = nil
    if let continuation {
      hooks?.didResolveContinuation(reader.status, writer.status)
      continuation.resume()
    }
  }

  private func finish(throwing error: any Error) {
    guard !isFinished else { return }
    isFinished = true
    let continuation = continuation
    self.continuation = nil
    if let continuation {
      hooks?.didResolveContinuation(reader.status, writer.status)
      continuation.resume(throwing: error)
    }
  }
}
