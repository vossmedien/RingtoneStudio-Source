#if DEBUG
  @preconcurrency import AVFoundation
  import AppKit
  import Foundation
  import RingtoneStudioAudio
  import RingtoneStudioCore

  @MainActor
  enum HardwareProbe {
    private static let microphoneFlag = "--hardware-probe-microphone"
    private static let systemAudioFlag = "--hardware-probe-system-audio"
    private static var hasStarted = false

    static func runIfRequested() async {
      guard let kind = requestedKind(), !hasStarted else { return }
      hasStarted = true

      do {
        let report: AudioProbeReport
        switch kind {
        case .microphone:
          report = try await recordMicrophone()
        case .systemAudio:
          report = try await recordSystemAudio()
        }
        emit(ProbeEnvelope(status: "passed", report: report, error: nil))
        Darwin.exit(EXIT_SUCCESS)
      } catch {
        emit(ProbeEnvelope(status: "failed", report: nil, error: error.localizedDescription))
        Darwin.exit(EXIT_FAILURE)
      }
    }

    private static func recordMicrophone() async throws -> AudioProbeReport {
      let requestedDuration = durationArgument()
      let permissionService = SystemPermissionService()
      var permission = await permissionService.status(for: .microphone)
      if permission == .notDetermined {
        permission = await permissionService.request(.microphone)
      }
      guard permission == .granted else {
        throw ProbeError.permissionNotGranted(permission.rawValue)
      }

      let devices = try await CoreAudioDeviceProvider().currentInputDevices()
      guard
        let device =
          selectedDevice(from: devices)
          ?? AudioInputDevice.preferred(from: devices)
      else {
        throw ProbeError.noInputDevice
      }

      let directories = try AppDirectories()
      let maximumDuration = min(15 * 60, requestedDuration + 2)
      let capture = MicrophoneCaptureSession(
        device: device,
        maximumDuration: maximumDuration,
        directories: directories
      )
      return try await executeCapture(
        capture,
        kind: .microphone,
        device: device,
        requestedDuration: requestedDuration,
        durationTolerance: 0.5
      )
    }

    private static func recordSystemAudio() async throws -> AudioProbeReport {
      let requestedDuration = durationArgument()
      let directories = try AppDirectories()
      let capture = try SystemAudioCaptureSession(
        maximumDuration: min(15 * 60, requestedDuration + 2),
        directories: directories,
        picker: ScreenCapturePickerService()
      )
      return try await executeCapture(
        capture,
        kind: .systemAudio,
        device: nil,
        requestedDuration: requestedDuration,
        durationTolerance: 0.75
      )
    }

    private static func executeCapture(
      _ capture: any AudioCaptureSession,
      kind: ProbeKind,
      device: AudioInputDevice?,
      requestedDuration: TimeInterval,
      durationTolerance: TimeInterval
    ) async throws -> AudioProbeReport {
      let progressTask = Task {
        var sampleCount = 0
        var maximumLevel: Float = 0
        var lastElapsed: TimeInterval = 0
        for await progress in capture.progress {
          sampleCount += progress.waveformSamples.count
          maximumLevel = max(maximumLevel, progress.level)
          lastElapsed = progress.elapsed
        }
        return ProgressSummary(
          updateSampleCount: sampleCount,
          maximumLevel: maximumLevel,
          lastElapsed: lastElapsed
        )
      }

      let clock = ContinuousClock()
      do {
        try await capture.start()
        let startedAt = clock.now
        try await clock.sleep(for: .seconds(requestedDuration))
        let document = try await capture.stop()
        let wallDuration = durationInSeconds(startedAt.duration(to: clock.now))
        let progress = await progressTask.value
        return try await makeReport(
          document: document,
          kind: kind,
          device: device,
          requestedDuration: requestedDuration,
          wallDuration: wallDuration,
          durationTolerance: durationTolerance,
          progress: progress
        )
      } catch {
        await capture.cancel()
        progressTask.cancel()
        _ = await progressTask.result
        throw error
      }
    }

    private static func makeReport(
      document: AudioDocument,
      kind: ProbeKind,
      device: AudioInputDevice?,
      requestedDuration: TimeInterval,
      wallDuration: TimeInterval,
      durationTolerance: TimeInterval,
      progress: ProgressSummary
    ) async throws -> AudioProbeReport {
      let file = try AVAudioFile(forReading: document.url)
      let envelope = try await WaveformAnalyzer().analyze(
        url: document.url,
        maximumSampleCount: 24_000
      )
      let maximumPeak = envelope.samples.map(\.peak).max() ?? 0
      let maximumRMS = envelope.samples.map(\.rms).max() ?? 0
      let fileSize =
        try document.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        ?? 0
      let minimumExpectedDuration = requestedDuration - durationTolerance

      guard document.duration >= minimumExpectedDuration else {
        throw ProbeError.captureTooShort(
          expected: minimumExpectedDuration,
          actual: document.duration
        )
      }
      guard maximumPeak > 0.000_1, maximumRMS > 0.000_01 else {
        throw ProbeError.silentCapture(peak: maximumPeak, rms: maximumRMS)
      }

      return AudioProbeReport(
        source: kind.rawValue,
        requestedDuration: requestedDuration,
        wallDuration: wallDuration,
        fileDuration: document.duration,
        fileURL: document.url.path,
        fileSize: fileSize,
        frameCount: file.length,
        sampleRate: file.processingFormat.sampleRate,
        channelCount: Int(file.processingFormat.channelCount),
        maximumPeak: maximumPeak,
        maximumRMS: maximumRMS,
        progressUpdateSampleCount: progress.updateSampleCount,
        progressMaximumLevel: progress.maximumLevel,
        progressLastElapsed: progress.lastElapsed,
        device: device
      )
    }

    private static func requestedKind() -> ProbeKind? {
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains(microphoneFlag) { return .microphone }
      if arguments.contains(systemAudioFlag) { return .systemAudio }
      return nil
    }

    private static func durationArgument() -> TimeInterval {
      let prefix = "--hardware-probe-duration="
      guard
        let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
        let duration = TimeInterval(raw.dropFirst(prefix.count))
      else {
        return 5
      }
      return min(max(duration, 1), 15 * 60)
    }

    private static func selectedDevice(from devices: [AudioInputDevice]) -> AudioInputDevice? {
      let prefix = "--hardware-probe-device-id="
      guard
        let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
        let identifier = UInt32(raw.dropFirst(prefix.count))
      else {
        return nil
      }
      return devices.first { $0.id == identifier && $0.isAlive }
    }

    private static func durationInSeconds(_ duration: Duration) -> TimeInterval {
      let components = duration.components
      return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private static func emit(_ envelope: ProbeEnvelope) {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      guard var data = try? encoder.encode(envelope) else { return }
      data.append(0x0A)
      FileHandle.standardOutput.write(data)
      try? FileHandle.standardOutput.synchronize()
    }
  }

  private struct ProgressSummary: Sendable {
    let updateSampleCount: Int
    let maximumLevel: Float
    let lastElapsed: TimeInterval
  }

  private struct ProbeEnvelope: Encodable {
    let status: String
    let report: AudioProbeReport?
    let error: String?
  }

  private struct AudioProbeReport: Encodable {
    let source: String
    let requestedDuration: TimeInterval
    let wallDuration: TimeInterval
    let fileDuration: TimeInterval
    let fileURL: String
    let fileSize: Int
    let frameCount: AVAudioFramePosition
    let sampleRate: Double
    let channelCount: Int
    let maximumPeak: Float
    let maximumRMS: Float
    let progressUpdateSampleCount: Int
    let progressMaximumLevel: Float
    let progressLastElapsed: TimeInterval
    let device: AudioInputDevice?
  }

  private enum ProbeKind: String, Sendable {
    case microphone
    case systemAudio = "system-audio"
  }

  private enum ProbeError: LocalizedError {
    case permissionNotGranted(String)
    case noInputDevice
    case captureTooShort(expected: TimeInterval, actual: TimeInterval)
    case silentCapture(peak: Float, rms: Float)

    var errorDescription: String? {
      switch self {
      case .permissionNotGranted(let state):
        "Mikrofonfreigabe ist nicht erteilt (Status: \(state))."
      case .noInputDevice:
        "Kein aktiver CoreAudio-Eingang wurde gefunden."
      case .captureTooShort(let expected, let actual):
        "Die Aufnahme ist zu kurz: erwartet mindestens \(expected) s, erhalten \(actual) s."
      case .silentCapture(let peak, let rms):
        "Die Aufnahme enthält kein nachweisbares Signal (Peak \(peak), RMS \(rms))."
      }
    }
  }
#endif
