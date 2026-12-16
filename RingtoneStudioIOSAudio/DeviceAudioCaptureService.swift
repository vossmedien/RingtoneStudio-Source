@preconcurrency import AVFoundation
import Foundation
import RingtoneStudioCore

public actor DeviceAudioCaptureService {
  private let directories: AppDirectories
  private let store: DeviceAudioCaptureManifestStore
  private let inspector: AudioFileImporter
  private let mixer: DeviceAudioTrackMixer
  private let fileManager: FileManager
  private static let recordingHeartbeatGrace: TimeInterval = 10

  public init(
    directories: AppDirectories,
    store: DeviceAudioCaptureManifestStore,
    inspector: AudioFileImporter = AudioFileImporter(),
    fileManager: FileManager = .default
  ) {
    self.directories = directories
    self.store = store
    self.inspector = inspector
    mixer = DeviceAudioTrackMixer()
    self.fileManager = fileManager
  }

  public init(directories: AppDirectories) throws {
    self.directories = directories
    store = try DeviceAudioCaptureManifestStore()
    inspector = AudioFileImporter()
    mixer = DeviceAudioTrackMixer()
    fileManager = .default
  }

  public func snapshot() throws -> DeviceAudioCaptureManifest? {
    try loadManifestRecoveringFromCorruption()
  }

  public func captureRequest() throws -> DeviceAudioCaptureRequest {
    do {
      return try store.loadRequest() ?? DeviceAudioCaptureRequest()
    } catch  where isPersistedStateCorruption(error) {
      try store.resetRequest()
      return DeviceAudioCaptureRequest()
    }
  }

  public func prepareForNewCapture(
    request: DeviceAudioCaptureRequest = DeviceAudioCaptureRequest()
  ) throws {
    if let manifest = try loadManifestRecoveringFromCorruption() {
      switch manifest.phase {
      case .recording, .paused, .finished:
        // A completed ReplayKit capture is the user's only copy until it has
        // been imported or explicitly discarded. Starting the picker again
        // must never erase it.
        return
      case .idle, .failed, .consumed:
        break
      }
    }
    try store.resetCapture()
    try store.saveRequest(request)
  }

  public func updateCaptureRequest(_ request: DeviceAudioCaptureRequest) throws {
    if let manifest = try loadManifestRecoveringFromCorruption(),
      manifest.phase == .recording || manifest.phase == .paused
    {
      throw DeviceAudioCaptureStoreError.captureInProgress
    }
    try store.saveRequest(request)
  }

  public func consumeFinishedCapture() async throws -> DeviceAudioCaptureImport {
    guard let manifest = try store.load(), manifest.phase == .finished else {
      throw DeviceAudioCaptureStoreError.noFinishedCapture
    }
    let tracks = manifest.usableTracks
    guard !tracks.isEmpty else {
      throw DeviceAudioCaptureStoreError.silentCapture
    }

    let destinationURL = directories.newRecordingURL(
      prefix: destinationPrefix(for: manifest.mode),
      pathExtension: "caf"
    )
    try SafePath.assertDescendant(destinationURL, of: directories.recordings)
    var managedSourceURLs: [URL] = []
    do {
      let mixSession: DeviceAudioCaptureMixSession?
      if manifest.mode.includesMicrophone {
        let managed = try makeManagedMixSession(
          manifest: manifest,
          masterURL: destinationURL
        )
        mixSession = managed.session
        managedSourceURLs = managed.copiedURLs
      } else {
        mixSession = nil
      }

      let inputs: [DeviceAudioMixInput]
      if let mixSession {
        inputs = try mixInputs(for: mixSession)
      } else {
        inputs = try tracks.map { track in
          DeviceAudioMixInput(
            url: try store.audioURL(fileName: track.audioFileName),
            firstTimestamp: track.firstTimestamp,
            gain: manifest.request.gain(for: track.source)
          )
        }
      }
      try render(inputs: inputs, destinationURL: destinationURL)
      let inspected = try await inspector.inspect(url: destinationURL)
      let document = AudioDocument(
        url: inspected.url,
        displayName: captureDisplayName(for: manifest),
        duration: inspected.duration,
        sampleRate: inspected.sampleRate,
        channelCount: inspected.channelCount,
        isTemporaryRecording: true,
        createdAt: manifest.startedAt
      )

      // Keep the shared capture intact until the editor has atomically saved
      // its recovery snapshot. An interruption during waveform analysis can
      // then re-import the original capture instead of losing the only copy.
      return DeviceAudioCaptureImport(
        sessionID: manifest.sessionID,
        document: document,
        mixSession: mixSession
      )
    } catch {
      try? fileManager.removeItem(at: destinationURL)
      for url in managedSourceURLs {
        try? fileManager.removeItem(at: url)
      }
      throw error
    }
  }

  public func acknowledgeImportedCapture(sessionID: UUID) throws {
    guard var manifest = try store.load(),
      manifest.sessionID == sessionID,
      manifest.phase == .finished
    else {
      return
    }
    let tracks = manifest.tracks
    manifest.phase = .consumed
    manifest.tracks.removeAll()
    manifest.message = "Die lokale Aufnahme wurde in den Editor übernommen."
    try store.save(manifest)
    for track in tracks {
      try? store.removeAudioFile(named: track.audioFileName)
    }
  }

  public func remixCapture(_ session: DeviceAudioCaptureMixSession) async throws
    -> AudioDocument
  {
    try SafePath.assertDescendant(session.masterURL, of: directories.recordings)
    let inputs = try mixInputs(for: session)
    let renderedURL = directories.newRecordingURL(prefix: "capture-remix", pathExtension: "caf")
    try SafePath.assertDescendant(renderedURL, of: directories.recordings)
    do {
      try render(inputs: inputs, destinationURL: renderedURL)
      _ = try await inspector.inspect(url: renderedURL)
      if fileManager.fileExists(atPath: session.masterURL.path) {
        _ = try fileManager.replaceItemAt(session.masterURL, withItemAt: renderedURL)
      } else {
        try fileManager.moveItem(at: renderedURL, to: session.masterURL)
      }
      let inspected = try await inspector.inspect(url: session.masterURL)
      return AudioDocument(
        url: inspected.url,
        displayName: session.displayName,
        duration: inspected.duration,
        sampleRate: inspected.sampleRate,
        channelCount: inspected.channelCount,
        isTemporaryRecording: true,
        createdAt: session.startedAt
      )
    } catch {
      try? fileManager.removeItem(at: renderedURL)
      throw error
    }
  }

  public func removeManagedMixSources(_ session: DeviceAudioCaptureMixSession) throws {
    for source in session.sources {
      guard let url = source.audioURL else { continue }
      try SafePath.assertDescendant(url, of: directories.recordings)
      if fileManager.fileExists(atPath: url.path) {
        try fileManager.removeItem(at: url)
      }
    }
  }

  public func clearFinishedOrFailedCapture() throws {
    guard let manifest = try loadManifestRecoveringFromCorruption() else { return }
    guard manifest.phase != .recording, manifest.phase != .paused else { return }
    try store.resetCapture()
  }

  private func loadManifestRecoveringFromCorruption() throws
    -> DeviceAudioCaptureManifest?
  {
    do {
      guard let manifest = try store.load() else { return nil }
      return try recoverInterruptedCapture(manifest)
    } catch  where isPersistedStateCorruption(error) {
      try store.resetCapture()
      return nil
    }
  }

  private func recoverInterruptedCapture(
    _ manifest: DeviceAudioCaptureManifest
  ) throws -> DeviceAudioCaptureManifest {
    guard manifest.phase == .recording,
      Date().timeIntervalSince(manifest.updatedAt) > Self.recordingHeartbeatGrace
    else {
      return manifest
    }

    var recovered = manifest
    for track in recovered.tracks {
      try? store.removeAudioFile(named: track.audioFileName)
    }
    recovered.tracks.removeAll()
    recovered.phase = .failed
    recovered.message =
      "Die vorherige Systemaufnahme wurde unerwartet beendet. Du kannst eine neue Aufnahme starten."
    try store.save(recovered)
    return recovered
  }

  private func isPersistedStateCorruption(_ error: any Error) -> Bool {
    if let storeError = error as? DeviceAudioCaptureStoreError {
      return storeError == .invalidManifest || storeError == .unsafeFileName
    }
    return error is DecodingError
  }

  private func destinationPrefix(for mode: DeviceAudioCaptureMode) -> String {
    switch mode {
    case .deviceAudio: "device"
    case .microphone: "microphone"
    case .combined: "device-microphone"
    }
  }

  private func captureDisplayName(for manifest: DeviceAudioCaptureManifest) -> String {
    let source =
      switch manifest.mode {
      case .deviceAudio: "Geräteaudio"
      case .microphone: "Mikrofonaufnahme"
      case .combined: "Geräteaudio + Mikrofon"
      }
    return "\(source) \(manifest.startedAt.formatted(date: .abbreviated, time: .shortened))"
  }

  private func makeManagedMixSession(
    manifest: DeviceAudioCaptureManifest,
    masterURL: URL
  ) throws -> (session: DeviceAudioCaptureMixSession, copiedURLs: [URL]) {
    let requestedSources: [DeviceAudioCaptureSource] =
      switch manifest.mode {
      case .deviceAudio: [.deviceAudio]
      case .microphone: [.microphone]
      case .combined: [.deviceAudio, .microphone]
      }
    var copiedURLs: [URL] = []
    do {
      let sources = try requestedSources.map { source in
        guard let track = manifest.track(for: source) else {
          return DeviceAudioCaptureMixSource(
            source: source,
            audioURL: nil,
            firstTimestamp: 0,
            gain: manifest.request.gain(for: source)
          )
        }
        let sourceURL = try store.audioURL(fileName: track.audioFileName)
        let prefix = source == .deviceAudio ? "capture-device-source" : "capture-mic-source"
        let managedURL = directories.newRecordingURL(prefix: prefix, pathExtension: "caf")
        try SafePath.assertDescendant(managedURL, of: directories.recordings)
        try fileManager.copyItem(at: sourceURL, to: managedURL)
        copiedURLs.append(managedURL)
        return DeviceAudioCaptureMixSource(
          source: source,
          audioURL: managedURL,
          firstTimestamp: track.firstTimestamp,
          gain: manifest.request.gain(for: source)
        )
      }
      return (
        DeviceAudioCaptureMixSession(
          mode: manifest.mode,
          masterURL: masterURL,
          displayName: captureDisplayName(for: manifest),
          startedAt: manifest.startedAt,
          sources: sources
        ),
        copiedURLs
      )
    } catch {
      for url in copiedURLs {
        try? fileManager.removeItem(at: url)
      }
      throw error
    }
  }

  private func mixInputs(for session: DeviceAudioCaptureMixSession) throws
    -> [DeviceAudioMixInput]
  {
    let inputs = try session.sources.compactMap { source -> DeviceAudioMixInput? in
      guard let url = source.audioURL else { return nil }
      try SafePath.assertDescendant(url, of: directories.recordings)
      return DeviceAudioMixInput(
        url: url,
        firstTimestamp: source.firstTimestamp,
        gain: session.effectiveGain(for: source)
      )
    }
    guard !inputs.isEmpty else { throw DeviceAudioTrackMixerError.noTracks }
    return inputs
  }

  private func render(inputs: [DeviceAudioMixInput], destinationURL: URL) throws {
    if inputs.count == 1, let input = inputs.first, input.gain >= 0.999_999 {
      try fileManager.copyItem(at: input.url, to: destinationURL)
    } else {
      try mixer.mix(inputs: inputs, destinationURL: destinationURL)
    }
  }
}
