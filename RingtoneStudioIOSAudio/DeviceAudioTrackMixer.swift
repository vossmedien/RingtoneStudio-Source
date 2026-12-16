@preconcurrency import AVFoundation
import Foundation

enum DeviceAudioTrackMixerError: LocalizedError {
  case noTracks
  case invalidAudioFormat
  case couldNotCreateBuffer
  case renderingStalled
  case renderingFailed

  var errorDescription: String? {
    switch self {
    case .noTracks:
      "Es gibt keine verwendbare Audiospur für den Mix."
    case .invalidAudioFormat:
      "Eine aufgenommene Audiospur hat ein nicht unterstütztes Format."
    case .couldNotCreateBuffer:
      "Der Audiopuffer für den lokalen Mix konnte nicht erstellt werden."
    case .renderingStalled:
      "Der lokale Audiomix konnte nicht fortgesetzt werden."
    case .renderingFailed:
      "Der lokale Audiomix ist fehlgeschlagen."
    }
  }
}

struct DeviceAudioMixInput {
  let url: URL
  let firstTimestamp: TimeInterval
  let gain: Float
}

struct DeviceAudioTrackMixer {
  private static let maximumFrameCount: AVAudioFrameCount = 4_096

  func mix(
    inputs: [DeviceAudioMixInput],
    destinationURL: URL
  ) throws {
    guard !inputs.isEmpty else { throw DeviceAudioTrackMixerError.noTracks }

    let files = try inputs.map { try AVAudioFile(forReading: $0.url) }
    guard
      files.allSatisfy({
        $0.processingFormat.sampleRate > 0 && $0.processingFormat.channelCount > 0
          && $0.length > 0
      })
    else {
      throw DeviceAudioTrackMixerError.invalidAudioFormat
    }

    let sampleRate = min(
      48_000,
      max(44_100, files.map(\.processingFormat.sampleRate).max() ?? 44_100)
    )
    let channelCount = min(
      AVAudioChannelCount(2),
      max(AVAudioChannelCount(1), files.map(\.processingFormat.channelCount).max() ?? 1)
    )
    guard
      let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: channelCount,
        interleaved: false
      )
    else {
      throw DeviceAudioTrackMixerError.invalidAudioFormat
    }

    let finiteTimestamps = inputs.map(\.firstTimestamp).filter(\.isFinite)
    let firstTimestamp = finiteTimestamps.min() ?? 0
    let offsets = inputs.map { input in
      max(0, input.firstTimestamp.isFinite ? input.firstTimestamp - firstTimestamp : 0)
    }
    let durations = zip(files, offsets).map { file, offset in
      offset + Double(file.length) / file.processingFormat.sampleRate
    }
    let totalFrameCount = AVAudioFramePosition(
      ceil((durations.max() ?? 0) * outputFormat.sampleRate)
    )
    guard totalFrameCount > 0 else { throw DeviceAudioTrackMixerError.invalidAudioFormat }

    let engine = AVAudioEngine()
    let players = files.map { _ in AVAudioPlayerNode() }
    for (index, player) in players.enumerated() {
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: files[index].processingFormat)
      player.volume = min(max(inputs[index].gain, 0), 1)
    }

    try engine.enableManualRenderingMode(
      .offline,
      format: outputFormat,
      maximumFrameCount: Self.maximumFrameCount
    )
    try engine.start()
    defer {
      for player in players {
        player.stop()
      }
      engine.stop()
      engine.disableManualRenderingMode()
    }

    for (index, player) in players.enumerated() {
      let offsetFrames = AVAudioFramePosition(
        (offsets[index] * outputFormat.sampleRate).rounded()
      )
      let startTime = AVAudioTime(sampleTime: offsetFrames, atRate: outputFormat.sampleRate)
      player.scheduleFile(files[index], at: startTime)
      player.play()
    }

    let outputFile = try AVAudioFile(
      forWriting: destinationURL,
      settings: outputFormat.settings,
      commonFormat: outputFormat.commonFormat,
      interleaved: outputFormat.isInterleaved
    )
    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: engine.manualRenderingFormat,
        frameCapacity: engine.manualRenderingMaximumFrameCount
      )
    else {
      throw DeviceAudioTrackMixerError.couldNotCreateBuffer
    }

    var stalledRenderCount = 0
    while engine.manualRenderingSampleTime < totalFrameCount {
      try Task.checkCancellation()
      let remaining = totalFrameCount - engine.manualRenderingSampleTime
      let requestedFrames = min(
        engine.manualRenderingMaximumFrameCount,
        AVAudioFrameCount(remaining)
      )
      let status = try engine.renderOffline(requestedFrames, to: buffer)
      switch status {
      case .success:
        try outputFile.write(from: buffer)
        stalledRenderCount = 0
      case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
        stalledRenderCount += 1
        guard stalledRenderCount < 100 else {
          throw DeviceAudioTrackMixerError.renderingStalled
        }
      case .error:
        throw DeviceAudioTrackMixerError.renderingFailed
      @unknown default:
        throw DeviceAudioTrackMixerError.renderingFailed
      }
    }
  }
}
