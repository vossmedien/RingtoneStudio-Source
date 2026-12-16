@preconcurrency import CoreAudio
import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class CoreAudioDeviceProviderTests: XCTestCase {
  func testInjectedReaderMakesCurrentDevicesHardwareIndependent() async throws {
    let expected = [makeDevice(id: 7, name: "Deterministic input")]
    let provider = CoreAudioDeviceProvider(deviceReader: { expected })

    let devices = try await provider.currentInputDevices()
    XCTAssertEqual(devices, expected)
  }

  func testUpdateStreamBuffersOnlyNewestSnapshotForEverySubscriber() async throws {
    let initial = [makeDevice(id: 1, name: "Initial")]
    let middle = [makeDevice(id: 2, name: "Middle")]
    let newest = [makeDevice(id: 3, name: "Newest")]
    let state = LockedDeviceSnapshot(initial)
    let provider = CoreAudioDeviceProvider(deviceReader: { state.value })

    let firstStream = await provider.deviceUpdates()
    let secondStream = await provider.deviceUpdates()
    var firstIterator = firstStream.makeAsyncIterator()
    var secondIterator = secondStream.makeAsyncIterator()
    let firstInitial = await firstIterator.next()
    let secondInitial = await secondIterator.next()
    XCTAssertEqual(firstInitial, initial)
    XCTAssertEqual(secondInitial, initial)

    state.value = middle
    await provider.refreshDevices()
    state.value = newest
    await provider.refreshDevices()

    let firstNewest = await firstIterator.next()
    let secondNewest = await secondIterator.next()
    XCTAssertEqual(firstNewest, newest)
    XCTAssertEqual(secondNewest, newest)
  }

  func testReaderErrorIsPropagatedWithoutConsultingCoreAudioHardware() async {
    let provider = CoreAudioDeviceProvider(deviceReader: {
      throw CoreAudioDeviceError(status: kAudio_ParamError)
    })

    do {
      _ = try await provider.currentInputDevices()
      XCTFail("The injected CoreAudio failure must be surfaced")
    } catch let error as CoreAudioDeviceError {
      XCTAssertEqual(error.status, kAudio_ParamError)
      XCTAssertTrue(error.localizedDescription.contains("\(kAudio_ParamError)"))
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  private func makeDevice(id: UInt32, name: String) -> AudioInputDevice {
    AudioInputDevice(
      id: id,
      name: name,
      channelCount: 2,
      nominalSampleRate: 48_000
    )
  }
}

private final class LockedDeviceSnapshot: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [AudioInputDevice]

  init(_ value: [AudioInputDevice]) {
    storage = value
  }

  var value: [AudioInputDevice] {
    get {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }
    set {
      lock.lock()
      storage = newValue
      lock.unlock()
    }
  }
}
