@preconcurrency import AVFoundation
import Foundation
import RingtoneStudioCore

public actor SelectionPreviewPlayer: AudioPreviewing {
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private var currentURL: URL?
  private var currentSelection: TimeSelection?
  private var loops = false
  private var fadeInDuration: TimeInterval = 0
  private var fadeOutDuration: TimeInterval = 0
  private var scheduledStartTime: TimeInterval = 0
  private var pausedPlaybackTime: TimeInterval?
  private var lastReportedPlaybackTime: TimeInterval?
  private var fadeTask: Task<Void, Never>?
  private var playbackGeneration: UUID?
  private var securityScopedURL: URL?

  public init() {
    engine.attach(player)
  }

  deinit {
    player.stop()
    engine.stop()
    fadeTask?.cancel()
    securityScopedURL?.stopAccessingSecurityScopedResource()
  }

  public func play(url: URL, selection: TimeSelection, loop: Bool) async throws {
    try await play(
      url: url,
      selection: selection,
      loop: loop,
      fadeInDuration: 0.02,
      fadeOutDuration: 0.02
    )
  }

  public func play(
    url: URL,
    selection: TimeSelection,
    loop: Bool,
    fadeInDuration: TimeInterval,
    fadeOutDuration: TimeInterval
  ) async throws {
    stopInternal()
    if url.startAccessingSecurityScopedResource() {
      securityScopedURL = url
    }
    currentURL = url
    currentSelection = selection
    loops = loop
    self.fadeInDuration = min(max(0, fadeInDuration), selection.duration / 2)
    self.fadeOutDuration = min(max(0, fadeOutDuration), selection.duration / 2)
    do {
      try scheduleAndPlay(
        url: url,
        selection: selection,
        from: selection.start,
        startsPlayback: true
      )
    } catch {
      stopInternal()
      throw error
    }
  }

  public func pause() async {
    fadeTask?.cancel()
    fadeTask = nil
    let pauseTime = currentPlaybackTime()
    player.pause()
    pausedPlaybackTime = pauseTime ?? lastReportedPlaybackTime
  }

  public func resume() async throws {
    guard currentURL != nil, currentSelection != nil else {
      throw AudioDocumentError.invalidDuration
    }
    if !engine.isRunning {
      try engine.start()
    }
    pausedPlaybackTime = nil
    player.play()
    startFadeUpdates()
  }

  public func seek(to time: TimeInterval) async throws {
    guard let url = currentURL, let selection = currentSelection else {
      throw AudioDocumentError.invalidDuration
    }
    let wasPlaying = player.isPlaying
    let target = min(max(time, selection.start), selection.end - 0.001)
    fadeTask?.cancel()
    fadeTask = nil
    player.stop()
    try scheduleAndPlay(
      url: url,
      selection: selection,
      from: target,
      startsPlayback: wasPlaying
    )
    if !wasPlaying { updateFadeGain() }
  }

  public func currentTime() async -> TimeInterval? {
    currentPlaybackTime()
  }

  public func stop() async {
    stopInternal()
  }

  public func currentPlaybackTime() -> TimeInterval? {
    guard let selection = currentSelection else { return nil }
    if let pausedPlaybackTime { return pausedPlaybackTime }
    guard let relativeTime = relativePlaybackTime() else {
      return lastReportedPlaybackTime
    }
    let value = min(selection.end, scheduledStartTime + max(0, relativeTime))
    lastReportedPlaybackTime = value
    return value
  }

  private func scheduleAndPlay(
    url: URL,
    selection: TimeSelection,
    from startTime: TimeInterval,
    startsPlayback: Bool
  ) throws {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let boundedStart = min(max(startTime, selection.start), selection.end)
    let startFrame = AVAudioFramePosition(boundedStart * format.sampleRate)
    let requestedFrames = AVAudioFramePosition((selection.end - boundedStart) * format.sampleRate)
    let availableFrames = max(0, file.length - startFrame)
    let frameCount = AVAudioFrameCount(min(requestedFrames, availableFrames))
    guard frameCount > 0 else { throw AudioDocumentError.invalidDuration }
    scheduledStartTime = boundedStart
    pausedPlaybackTime = startsPlayback ? nil : boundedStart
    lastReportedPlaybackTime = boundedStart
    let generation = UUID()
    playbackGeneration = generation

    if engine.isRunning { engine.stop() }
    engine.disconnectNodeOutput(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    player.scheduleSegment(
      file,
      startingFrame: startFrame,
      frameCount: frameCount,
      at: nil,
      completionCallbackType: .dataPlayedBack
    ) { [weak self] _ in
      Task { await self?.selectionFinished(generation: generation) }
    }
    engine.prepare()
    try engine.start()
    player.volume = SelectionPreviewFadeEnvelope.gain(
      at: boundedStart,
      selection: selection,
      fadeInDuration: fadeInDuration,
      fadeOutDuration: fadeOutDuration
    )
    if startsPlayback {
      player.play()
      startFadeUpdates()
    }
  }

  private func selectionFinished(generation: UUID) {
    guard playbackGeneration == generation else { return }
    guard loops, let url = currentURL, let selection = currentSelection else {
      stopInternal()
      return
    }
    do {
      try scheduleAndPlay(
        url: url,
        selection: selection,
        from: selection.start,
        startsPlayback: true
      )
    } catch {
      stopInternal()
    }
  }

  private func stopInternal() {
    fadeTask?.cancel()
    fadeTask = nil
    player.stop()
    player.volume = 1
    engine.stop()
    currentURL = nil
    currentSelection = nil
    loops = false
    fadeInDuration = 0
    fadeOutDuration = 0
    scheduledStartTime = 0
    pausedPlaybackTime = nil
    lastReportedPlaybackTime = nil
    playbackGeneration = nil
    securityScopedURL?.stopAccessingSecurityScopedResource()
    securityScopedURL = nil
  }

  private func startFadeUpdates() {
    fadeTask?.cancel()
    guard fadeInDuration > 0 || fadeOutDuration > 0 else {
      player.volume = 1
      return
    }
    fadeTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.updateFadeGain()
        try? await Task.sleep(for: .milliseconds(5))
      }
    }
  }

  private func updateFadeGain() {
    guard let selection = currentSelection, let elapsed = relativePlaybackTime() else { return }
    let absoluteTime = scheduledStartTime + elapsed
    player.volume = SelectionPreviewFadeEnvelope.gain(
      at: absoluteTime,
      selection: selection,
      fadeInDuration: fadeInDuration,
      fadeOutDuration: fadeOutDuration
    )
  }

  private func relativePlaybackTime() -> TimeInterval? {
    guard let renderTime = player.lastRenderTime,
      let playerTime = player.playerTime(forNodeTime: renderTime),
      playerTime.sampleRate > 0
    else {
      return nil
    }
    return Double(playerTime.sampleTime) / playerTime.sampleRate
  }
}

enum SelectionPreviewFadeEnvelope {
  static func gain(
    at time: TimeInterval,
    selection: TimeSelection,
    fadeInDuration: TimeInterval,
    fadeOutDuration: TimeInterval
  ) -> Float {
    let boundedTime = min(max(time, selection.start), selection.end)
    let maximumFadeDuration = selection.duration / 2
    let fadeIn = min(max(0, fadeInDuration), maximumFadeDuration)
    let fadeOut = min(max(0, fadeOutDuration), maximumFadeDuration)
    let fadeInGain = fadeIn > 0 ? min(1, (boundedTime - selection.start) / fadeIn) : 1
    let fadeOutGain = fadeOut > 0 ? min(1, (selection.end - boundedTime) / fadeOut) : 1
    return Float(min(fadeInGain, fadeOutGain))
  }
}
