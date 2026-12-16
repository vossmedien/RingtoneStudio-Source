@preconcurrency import AVFoundation
import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class MicrophoneCaptureSessionTests: XCTestCase {
  func testUnavailableDeviceFailsBeforeOpeningHardwareAndStopIsDeterministic() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let device = makeDevice(isAlive: false)
    let session = MicrophoneCaptureSession(
      device: device,
      maximumDuration: 30,
      directories: try AppDirectories(baseURL: root)
    )

    XCTAssertEqual(session.source, .inputDevice(device))
    let startOutcome = await captureOutcome { try await session.start() }
    XCTAssertEqual(startOutcome, .deviceUnavailable)

    async let first = captureOutcome { _ = try await session.stop() }
    async let second = captureOutcome { _ = try await session.stop() }
    let firstOutcome = await first
    let secondOutcome = await second
    XCTAssertEqual([firstOutcome, secondOutcome], [.notRunning, .notRunning])
    let diagnostics = await session.diagnostics()
    XCTAssertEqual(diagnostics, .empty)
  }

  func testCancelBeforeStartIsIdempotentConsumesOneShotSessionAndFinishesProgress() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directories = try AppDirectories(baseURL: root)
    let session = MicrophoneCaptureSession(
      device: makeDevice(isAlive: false),
      maximumDuration: 30,
      directories: directories
    )
    var progress = session.progress.makeAsyncIterator()

    await session.cancel()
    await session.cancel()

    let terminalProgress = await progress.next()
    XCTAssertNil(terminalProgress)
    let startOutcome = await captureOutcome { try await session.start() }
    XCTAssertEqual(startOutcome, .alreadyRunning)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: directories.recordings.path),
      []
    )
  }

  func testCallbackDiagnosticsAreThreadSafeAndPromoteLossToTerminalFailure() async {
    let diagnostics = CaptureCallbackDiagnostics()
    let workerCount = 8
    let eventsPerWorker = 1_000

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<workerCount {
        group.addTask {
          for _ in 0..<eventsPerWorker {
            diagnostics.recordCallback()
            diagnostics.recordEnqueued()
          }
        }
      }
    }
    diagnostics.recordCallback()
    diagnostics.recordDrop()
    diagnostics.recordCallback()
    diagnostics.recordCopyFailure()

    XCTAssertEqual(
      diagnostics.snapshot(),
      CaptureDiagnostics(
        callbacksReceived: UInt64(workerCount * eventsPerWorker + 2),
        buffersEnqueued: UInt64(workerCount * eventsPerWorker),
        buffersDropped: 1,
        bufferCopyFailures: 1
      )
    )
    guard case .bufferCopyFailed? = diagnostics.terminalFailure() else {
      XCTFail("A copy failure must take precedence as the terminal diagnostic")
      return
    }

    let overflowOnly = CaptureCallbackDiagnostics()
    overflowOnly.recordDrop()
    guard case .bufferOverflow? = overflowOnly.terminalFailure() else {
      XCTFail("A dropped callback buffer must surface as an explicit overflow")
      return
    }
  }

  func testActualBoundedCallbackQueueSaturationCountsOverflowAndRecyclesDroppedBuffer()
    async throws
  {
    let format = try XCTUnwrap(
      AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        channels: 2,
        interleaved: false
      ))
    let pool = try XCTUnwrap(PCMBufferPool(format: format, frameCapacity: 512, count: 3))
    let pair = AsyncStream<PCMBufferBox>.makeStream(bufferingPolicy: .bufferingOldest(2))
    let diagnostics = CaptureCallbackDiagnostics()
    let first = try XCTUnwrap(pool.checkout())
    let second = try XCTUnwrap(pool.checkout())
    let overflow = try XCTUnwrap(pool.checkout())

    for box in [first, second, overflow] {
      diagnostics.recordCallback()
      diagnostics.recordBufferYield(
        pair.continuation.yield(box),
        submitted: box,
        recyclingWith: pool
      )
    }

    XCTAssertEqual(
      diagnostics.snapshot(),
      CaptureDiagnostics(
        callbacksReceived: 3,
        buffersEnqueued: 2,
        buffersDropped: 1,
        bufferCopyFailures: 0
      ))
    guard case .bufferOverflow? = diagnostics.terminalFailure() else {
      XCTFail("A saturated callback queue must become an explicit overflow failure")
      return
    }
    let recycledOverflow = try XCTUnwrap(pool.checkout())
    XCTAssertTrue(recycledOverflow === overflow)
    pool.recycle(recycledOverflow)

    pair.continuation.finish()
    var iterator = pair.stream.makeAsyncIterator()
    let firstValue = await iterator.next()
    let secondValue = await iterator.next()
    let queuedFirst = try XCTUnwrap(firstValue)
    let queuedSecond = try XCTUnwrap(secondValue)
    XCTAssertTrue(queuedFirst === first)
    XCTAssertTrue(queuedSecond === second)
    let terminalValue = await iterator.next()
    XCTAssertNil(terminalValue)
    pool.recycle(queuedFirst)
    pool.recycle(queuedSecond)
  }

  private func makeDevice(isAlive: Bool) -> AudioInputDevice {
    AudioInputDevice(
      id: 99_999,
      name: "Hardware-free test input",
      isAlive: isAlive,
      channelCount: 2,
      nominalSampleRate: 48_000
    )
  }
}

enum CaptureOutcome: Equatable, Sendable {
  case success
  case alreadyRunning
  case notRunning
  case deviceUnavailable
  case pickerCancelled
  case cancelled
  case other(String)
}

func captureOutcome(
  _ operation: @escaping @Sendable () async throws -> Void
) async -> CaptureOutcome {
  do {
    try await operation()
    return .success
  } catch is CancellationError {
    return .cancelled
  } catch let error as CaptureError {
    switch error {
    case .alreadyRunning: return .alreadyRunning
    case .notRunning: return .notRunning
    case .deviceUnavailable: return .deviceUnavailable
    case .pickerCancelled: return .pickerCancelled
    default: return .other(error.localizedDescription)
    }
  } catch {
    return .other(error.localizedDescription)
  }
}
