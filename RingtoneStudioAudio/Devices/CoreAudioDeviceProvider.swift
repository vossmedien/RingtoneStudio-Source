@preconcurrency import CoreAudio
import Foundation
import RingtoneStudioCore

public actor CoreAudioDeviceProvider: AudioDeviceProviding {
  typealias DeviceReader = @Sendable () throws -> [AudioInputDevice]

  private var continuations: [UUID: AsyncStream<[AudioInputDevice]>.Continuation] = [:]
  private var isListening = false
  private let deviceReader: DeviceReader
  private let listensForSystemChanges: Bool
  private let listenerQueue = DispatchQueue(label: "de.vossmedien.ringtonestudio.devices")
  private nonisolated(unsafe) var propertyListener: AudioObjectPropertyListenerBlock?

  public init() {
    deviceReader = { try Self.readInputDevices() }
    listensForSystemChanges = true
  }

  init(
    deviceReader: @escaping DeviceReader,
    listensForSystemChanges: Bool = false
  ) {
    self.deviceReader = deviceReader
    self.listensForSystemChanges = listensForSystemChanges
  }

  deinit {
    guard let listener = propertyListener else { return }
    for originalAddress in Self.systemListenerAddresses {
      var address = originalAddress
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        listenerQueue,
        listener
      )
    }
  }

  public func currentInputDevices() async throws -> [AudioInputDevice] {
    try deviceReader()
  }

  public func deviceUpdates() async -> AsyncStream<[AudioInputDevice]> {
    if listensForSystemChanges { ensureListening() }
    let identifier = UUID()
    let pair = AsyncStream<[AudioInputDevice]>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuations[identifier] = pair.continuation
    pair.continuation.onTermination = { [weak self] _ in
      Task { await self?.removeContinuation(identifier) }
    }
    if let devices = try? deviceReader() {
      pair.continuation.yield(devices)
    }
    return pair.stream
  }

  private func removeContinuation(_ id: UUID) {
    continuations.removeValue(forKey: id)
  }

  private func ensureListening() {
    guard !isListening else { return }
    isListening = true
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { await self?.refreshDevices() }
    }
    propertyListener = listener
    for originalAddress in Self.systemListenerAddresses {
      var address = originalAddress
      AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        listenerQueue,
        listener
      )
    }
  }

  func refreshDevices() {
    guard let devices = try? deviceReader() else { return }
    for continuation in continuations.values {
      continuation.yield(devices)
    }
  }

  private static var devicesAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  private static var defaultInputAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  private static var systemListenerAddresses: [AudioObjectPropertyAddress] {
    [devicesAddress, defaultInputAddress]
  }

  private static func readInputDevices() throws -> [AudioInputDevice] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var devicesAddress = devicesAddress
    let ids = try readDeviceIDs(object: system, address: &devicesAddress)
    var defaultAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let defaultInput =
      (try? audioObjectIDProperty(object: system, address: &defaultAddress))
      ?? AudioObjectID(kAudioObjectUnknown)

    return ids.compactMap { id in
      guard let channelCount = try? inputChannelCount(for: id), channelCount > 0 else { return nil }
      let name = (try? stringProperty(kAudioObjectPropertyName, object: id)) ?? "Audioeingang \(id)"
      let manufacturer = try? stringProperty(kAudioObjectPropertyManufacturer, object: id)
      let alive = (try? uint32Property(kAudioDevicePropertyDeviceIsAlive, object: id)) != 0
      let running =
        (try? uint32Property(kAudioDevicePropertyDeviceIsRunningSomewhere, object: id)) != 0
      let transport = (try? uint32Property(kAudioDevicePropertyTransportType, object: id)) ?? 0
      let sampleRate = (try? doubleProperty(kAudioDevicePropertyNominalSampleRate, object: id)) ?? 0

      return AudioInputDevice(
        id: id,
        name: name,
        manufacturer: manufacturer,
        isDefault: id == defaultInput,
        isAlive: alive,
        isRunning: running,
        isVirtual: transport == kAudioDeviceTransportTypeVirtual,
        channelCount: channelCount,
        nominalSampleRate: sampleRate
      )
    }.sorted {
      if $0.isDefault != $1.isDefault { return $0.isDefault }
      return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }

  private static func inputChannelCount(for object: AudioObjectID) throws -> Int {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain
    )
    var byteCount: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &byteCount))
    let pointer = UnsafeMutableRawPointer.allocate(
      byteCount: Int(byteCount),
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { pointer.deallocate() }
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &byteCount, pointer))
    let list = UnsafeMutableAudioBufferListPointer(
      pointer.assumingMemoryBound(to: AudioBufferList.self))
    return list.reduce(0) { $0 + Int($1.mNumberChannels) }
  }

  private static func stringProperty(_ selector: AudioObjectPropertySelector, object: AudioObjectID)
    throws -> String
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value))
    guard let value else { throw CoreAudioDeviceError(status: kAudio_ParamError) }
    return value.takeUnretainedValue() as String
  }

  private static func uint32Property(_ selector: AudioObjectPropertySelector, object: AudioObjectID)
    throws -> UInt32
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    return try readValue(object: object, address: &address)
  }

  private static func doubleProperty(_ selector: AudioObjectPropertySelector, object: AudioObjectID)
    throws -> Double
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    return try readValue(object: object, address: &address)
  }

  private static func readValue<T>(
    object: AudioObjectID,
    address: inout AudioObjectPropertyAddress
  ) throws -> T {
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer))
    return pointer.move()
  }

  private static func readDeviceIDs(
    object: AudioObjectID,
    address: inout AudioObjectPropertyAddress
  ) throws -> [AudioObjectID] {
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size))
    let count = Int(size) / MemoryLayout<AudioObjectID>.stride
    guard count > 0 else { return [] }
    var values = Array(repeating: AudioObjectID(0), count: count)
    let status = values.withUnsafeMutableBufferPointer { buffer in
      AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
    }
    try check(status)
    return values
  }

  private static func audioObjectIDProperty(
    object: AudioObjectID,
    address: inout AudioObjectPropertyAddress
  ) throws -> AudioObjectID {
    var value = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value))
    return value
  }

  private static func check(_ status: OSStatus) throws {
    guard status == noErr else { throw CoreAudioDeviceError(status: status) }
  }
}

public struct CoreAudioDeviceError: LocalizedError, Sendable {
  public let status: OSStatus

  public var errorDescription: String? {
    "CoreAudio-Geräte konnten nicht gelesen werden (OSStatus \(status))."
  }
}
