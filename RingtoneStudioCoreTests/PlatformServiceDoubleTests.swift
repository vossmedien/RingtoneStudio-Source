import XCTest

@testable import RingtoneStudioCore

final class PlatformServiceDoubleTests: XCTestCase {
  func testPermissionDoubleCoversGrantAndDenialFlows() async {
    let permissions = PermissionDouble(states: [
      .microphone: .notDetermined,
      .screenCapture: .denied,
    ])
    let initialMicrophone = await permissions.status(for: .microphone)
    XCTAssertEqual(initialMicrophone, .notDetermined)
    await permissions.setRequestResult(.granted, for: .microphone)
    let requestedMicrophone = await permissions.request(.microphone)
    let updatedMicrophone = await permissions.status(for: .microphone)
    let requestedScreen = await permissions.request(.screenCapture)
    XCTAssertEqual(requestedMicrophone, .granted)
    XCTAssertEqual(updatedMicrophone, .granted)
    XCTAssertEqual(requestedScreen, .denied)
  }

  func testDeviceDoublePublishesHotPlugAndRemoval() async throws {
    let builtIn = AudioInputDevice(
      id: 1,
      name: "Built-in",
      isDefault: true,
      channelCount: 2,
      nominalSampleRate: 48_000
    )
    let usb = AudioInputDevice(
      id: 2,
      name: "USB",
      channelCount: 1,
      nominalSampleRate: 44_100
    )
    let provider = DeviceProviderDouble(initial: [builtIn])
    let initialDevices = try await provider.currentInputDevices()
    XCTAssertEqual(initialDevices, [builtIn])
    let stream = await provider.deviceUpdates()
    let updateTask = Task { () -> [[AudioInputDevice]] in
      var received: [[AudioInputDevice]] = []
      for await update in stream {
        received.append(update)
        if received.count == 2 { break }
      }
      return received
    }
    await provider.publish([builtIn, usb])
    await provider.publish([builtIn])
    let updates = await updateTask.value
    XCTAssertEqual(updates, [[builtIn, usb], [builtIn]])
  }

  func testPreferredInputUsesLiveDefaultThenPhysicalThenVirtualDevice() {
    let virtual = AudioInputDevice(
      id: 1,
      name: "Virtual",
      isVirtual: true,
      channelCount: 2,
      nominalSampleRate: 48_000
    )
    let physical = AudioInputDevice(
      id: 2,
      name: "Physical",
      channelCount: 1,
      nominalSampleRate: 48_000
    )
    let defaultDevice = AudioInputDevice(
      id: 3,
      name: "Default",
      isDefault: true,
      channelCount: 1,
      nominalSampleRate: 48_000
    )
    let deadDefault = AudioInputDevice(
      id: 4,
      name: "Dead default",
      isDefault: true,
      isAlive: false,
      channelCount: 1,
      nominalSampleRate: 48_000
    )

    XCTAssertEqual(
      AudioInputDevice.preferred(from: [virtual, physical, defaultDevice]),
      defaultDevice
    )
    XCTAssertEqual(AudioInputDevice.preferred(from: [deadDefault, virtual, physical]), physical)
    XCTAssertEqual(AudioInputDevice.preferred(from: [deadDefault, virtual]), virtual)
    XCTAssertNil(AudioInputDevice.preferred(from: [deadDefault]))
  }

  func testSystemAudioCaptureDoubleExercisesPickerContractWithoutCaptureKit() async throws {
    let factory = CaptureFactoryDouble()
    let session = try await factory.makeSession(for: .systemAudio, maximumDuration: 900)
    XCTAssertEqual(session.source, .systemAudio)
    try await session.start()
    let events = await factory.events()
    XCTAssertEqual(events, [.pickerPresented, .captureStarted])
    let result = try await session.stop()
    XCTAssertTrue(result.isTemporaryRecording)
    XCTAssertEqual(result.duration, 3)
    let completedEvents = await factory.events()
    XCTAssertEqual(completedEvents, [.pickerPresented, .captureStarted, .captureStopped])
  }
}

private actor PermissionDouble: PermissionProviding {
  private var states: [PermissionKind: PermissionState]
  private var requestResults: [PermissionKind: PermissionState] = [:]

  init(states: [PermissionKind: PermissionState]) {
    self.states = states
  }

  func status(for kind: PermissionKind) async -> PermissionState {
    states[kind] ?? .notDetermined
  }

  func request(_ kind: PermissionKind) async -> PermissionState {
    let result = requestResults[kind] ?? states[kind] ?? .denied
    states[kind] = result
    return result
  }

  func openSystemSettings(for kind: PermissionKind) async {}

  func setRequestResult(_ state: PermissionState, for kind: PermissionKind) {
    requestResults[kind] = state
  }
}

private actor DeviceProviderDouble: AudioDeviceProviding {
  private var devices: [AudioInputDevice]
  private var continuations: [UUID: AsyncStream<[AudioInputDevice]>.Continuation] = [:]

  init(initial: [AudioInputDevice]) {
    devices = initial
  }

  func currentInputDevices() async throws -> [AudioInputDevice] { devices }

  func deviceUpdates() async -> AsyncStream<[AudioInputDevice]> {
    let id = UUID()
    let pair = AsyncStream<[AudioInputDevice]>.makeStream(bufferingPolicy: .bufferingNewest(8))
    continuations[id] = pair.continuation
    pair.continuation.onTermination = { [weak self] _ in
      Task { await self?.removeContinuation(id) }
    }
    return pair.stream
  }

  func publish(_ update: [AudioInputDevice]) {
    devices = update
    for continuation in continuations.values {
      continuation.yield(update)
    }
  }

  private func removeContinuation(_ id: UUID) {
    continuations.removeValue(forKey: id)
  }
}

private enum CaptureFactoryEvent: Equatable, Sendable {
  case pickerPresented
  case captureStarted
  case captureStopped
}

private actor CaptureFactoryDouble: AudioCaptureSessionCreating {
  private var recordedEvents: [CaptureFactoryEvent] = []

  func makeSession(
    for source: AudioSource,
    maximumDuration: TimeInterval
  ) async throws -> any AudioCaptureSession {
    if source == .systemAudio { recordedEvents.append(.pickerPresented) }
    return CaptureSessionDouble(source: source, factory: self)
  }

  func append(_ event: CaptureFactoryEvent) {
    recordedEvents.append(event)
  }

  func events() -> [CaptureFactoryEvent] { recordedEvents }
}

private actor CaptureSessionDouble: AudioCaptureSession {
  nonisolated let source: AudioSource
  nonisolated let progress: AsyncStream<CaptureProgress>
  private let factory: CaptureFactoryDouble

  init(source: AudioSource, factory: CaptureFactoryDouble) {
    self.source = source
    self.factory = factory
    progress = AsyncStream { continuation in
      continuation.yield(
        CaptureProgress(
          elapsed: 1,
          level: 0.5,
          waveformSamples: [WaveformSample(peak: 0.5, rms: 0.3)]
        ))
      continuation.finish()
    }
  }

  func start() async throws {
    await factory.append(.captureStarted)
  }

  func stop() async throws -> AudioDocument {
    await factory.append(.captureStopped)
    return AudioDocument(
      url: URL(fileURLWithPath: "/tmp/system-audio.m4a"),
      displayName: "Systemaudio",
      duration: 3,
      sampleRate: 48_000,
      channelCount: 2,
      isTemporaryRecording: true
    )
  }

  func cancel() async {}
}
