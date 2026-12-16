@preconcurrency import AVFoundation
import AudioToolbox
import CryptoKit
import Foundation

enum TestAudioKind {
  case sine(frequency: Double, amplitude: Float)
  case silence
  case impulse(frame: Int, amplitude: Float)
}

enum AudioTestSupport {
  static func temporaryDirectory(_ name: String = #function) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        ["RingtoneStudioTests", name, UUID().uuidString].joined(separator: "-"),
        isDirectory: true
      )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  static func makePCMFile(
    at url: URL,
    duration: TimeInterval,
    sampleRate: Double,
    channels: AVAudioChannelCount,
    kind: TestAudioKind
  ) throws {
    guard
      let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: channels,
        interleaved: false
      )
    else { throw CocoaError(.fileWriteUnknown) }

    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let totalFrames = AVAudioFrameCount(duration * sampleRate)
    let chunkSize: AVAudioFrameCount = 8_192
    var offset: AVAudioFrameCount = 0
    while offset < totalFrames {
      let count = min(chunkSize, totalFrames - offset)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
        let data = buffer.floatChannelData
      else {
        throw CocoaError(.fileWriteUnknown)
      }
      buffer.frameLength = count
      for channel in 0..<Int(channels) {
        for localFrame in 0..<Int(count) {
          let absoluteFrame = Int(offset) + localFrame
          switch kind {
          case .sine(let frequency, let amplitude):
            let phase = 2 * Double.pi * frequency * Double(absoluteFrame) / sampleRate
            data[channel][localFrame] = amplitude * Float(sin(phase))
          case .silence:
            data[channel][localFrame] = 0
          case .impulse(let frame, let amplitude):
            data[channel][localFrame] = absoluteFrame == frame ? amplitude : 0
          }
        }
      }
      try file.write(from: buffer)
      offset += count
    }
  }

  /// Writes AAC-LC from a reusable non-silent stereo/mono PCM pattern. Fixture creation is
  /// intentionally separate from all timed regions in the performance tests.
  static func makeAACFile(
    at url: URL,
    duration: TimeInterval,
    sampleRate: Double = 44_100,
    channels: AVAudioChannelCount = 2,
    bitRate: Int = 256_000
  ) throws {
    precondition(duration > 0)
    precondition(sampleRate > 0)
    precondition(channels > 0)

    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: sampleRate,
      AVNumberOfChannelsKey: channels,
      AVEncoderBitRateKey: bitRate,
      AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
    ]
    let file = try AVAudioFile(
      forWriting: url,
      settings: settings,
      commonFormat: .pcmFormatFloat32,
      interleaved: false
    )
    let format = file.processingFormat
    // AVAudioFile has meaningful per-write overhead for compressed output. A
    // larger reusable buffer keeps the one-hour performance fixture practical
    // without changing its signal, codec, duration, or the measured region.
    let chunkCapacity: AVAudioFrameCount = duration >= 60 ? 1_048_576 : 32_768
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCapacity),
      let samples = buffer.floatChannelData
    else {
      throw CocoaError(.fileWriteUnknown)
    }

    for channel in 0..<Int(channels) {
      let baseFrequency = channel.isMultiple(of: 2) ? 311.0 : 443.0
      let overtone = channel.isMultiple(of: 2) ? 997.0 : 1_201.0
      for frame in 0..<Int(chunkCapacity) {
        let time = Double(frame) / sampleRate
        let fundamental = 0.34 * sin(2 * Double.pi * baseFrequency * time)
        let harmonic = 0.12 * sin(2 * Double.pi * overtone * time)
        samples[channel][frame] = Float(fundamental + harmonic)
      }
    }

    let totalFrames = AVAudioFramePosition((duration * sampleRate).rounded())
    var framesWritten: AVAudioFramePosition = 0
    while framesWritten < totalFrames {
      let count = AVAudioFrameCount(
        min(AVAudioFramePosition(chunkCapacity), totalFrames - framesWritten))
      buffer.frameLength = count
      try file.write(from: buffer)
      framesWritten += AVAudioFramePosition(count)
    }
  }

  static func elapsedSeconds<T>(
    _ operation: () async throws -> T
  ) async rethrows -> (value: T, elapsed: Double) {
    let clock = ContinuousClock()
    let started = clock.now
    let value = try await operation()
    return (value, seconds(started.duration(to: clock.now)))
  }

  static func seconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) + Double(components.attoseconds) / 1e18
  }

  static func environmentInteger(_ name: String, default defaultValue: Int) -> Int {
    guard let raw = ProcessInfo.processInfo.environment[name], let value = Int(raw), value > 0 else {
      return defaultValue
    }
    return value
  }

  static func environmentDouble(_ name: String, default defaultValue: Double) -> Double {
    guard let raw = ProcessInfo.processInfo.environment[name], let value = Double(raw), value > 0
    else {
      return defaultValue
    }
    return value
  }

  static func performanceEnvironmentDescription() -> String {
    let environment = ProcessInfo.processInfo.environment
    return [
      "hardware: \(environment["RINGTONE_STUDIO_HARDWARE"] ?? "not supplied")",
      "OS: \(environment["RINGTONE_STUDIO_OS"] ?? ProcessInfo.processInfo.operatingSystemVersionString)",
      "Xcode: \(environment["RINGTONE_STUDIO_XCODE"] ?? "not supplied")",
      "configuration: Release",
      "coverage: disabled",
    ].joined(separator: "\n")
  }

  static func digest(of url: URL) throws -> SHA256.Digest {
    SHA256.hash(data: try Data(contentsOf: url))
  }

  static func averageAbsoluteAmplitude(url: URL, frameRange: Range<AVAudioFramePosition>) throws
    -> Float
  {
    let file = try AVAudioFile(forReading: url)
    file.framePosition = max(0, frameRange.lowerBound)
    let available = max(0, min(file.length, frameRange.upperBound) - file.framePosition)
    guard available > 0,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat,
        frameCapacity: AVAudioFrameCount(available)
      )
    else { return 0 }
    try file.read(into: buffer)
    guard let channels = buffer.floatChannelData else { return 0 }
    var sum: Float = 0
    var count = 0
    for channel in 0..<Int(buffer.format.channelCount) {
      for frame in 0..<Int(buffer.frameLength) {
        sum += abs(channels[channel][frame])
        count += 1
      }
    }
    return count > 0 ? sum / Float(count) : 0
  }
}

struct PerformanceStatistics: Sendable {
  let samples: [Double]

  init(_ samples: [Double]) {
    precondition(!samples.isEmpty)
    self.samples = samples.sorted()
  }

  var minimum: Double { samples[0] }
  var median: Double { percentile(0.5) }
  var p95: Double { percentile(0.95) }
  var maximum: Double { samples[samples.count - 1] }

  private func percentile(_ percentile: Double) -> Double {
    let rank = max(0, min(samples.count - 1, Int(ceil(percentile * Double(samples.count))) - 1))
    return samples[rank]
  }

  var description: String {
    let raw = samples.map { String(format: "%.6f", $0) }.joined(separator: ", ")
    return [
      "samples: [\(raw)] s",
      "minimum: \(String(format: "%.6f", minimum)) s",
      "median: \(String(format: "%.6f", median)) s",
      "p95: \(String(format: "%.6f", p95)) s",
      "maximum: \(String(format: "%.6f", maximum)) s",
    ].joined(separator: "\n")
  }
}
