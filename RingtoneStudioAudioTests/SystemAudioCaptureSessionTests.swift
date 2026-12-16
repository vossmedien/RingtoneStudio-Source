import XCTest
@preconcurrency import ScreenCaptureKit

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class SystemAudioCaptureSessionTests: XCTestCase {
  func testStopBeforeStartIsRepeatablyNotRunningWithoutInvokingPicker() async throws {
    let picker = await MainActor.run { FailingScreenCapturePicker() }
    let fixture = try await makeFixture(picker: picker)

    async let first = captureOutcome { _ = try await fixture.session.stop() }
    async let second = captureOutcome { _ = try await fixture.session.stop() }
    let firstOutcome = await first
    let secondOutcome = await second

    XCTAssertEqual(fixture.session.source, .systemAudio)
    XCTAssertEqual([firstOutcome, secondOutcome], [.notRunning, .notRunning])
    let pickerCalls = await fixture.picker.callCount
    XCTAssertEqual(pickerCalls, 0)
    try? FileManager.default.removeItem(at: fixture.root)
  }

  func testPickerFailureCompletesEveryStartAndDoesNotCreateRecording() async throws {
    let picker = await MainActor.run { FailingScreenCapturePicker() }
    let fixture = try await makeFixture(picker: picker)
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let firstOutcome = await captureOutcome { try await fixture.session.start() }
    let secondOutcome = await captureOutcome { try await fixture.session.start() }
    let pickerCalls = await fixture.picker.callCount
    XCTAssertEqual(firstOutcome, .pickerCancelled)
    XCTAssertEqual(secondOutcome, .pickerCancelled)
    XCTAssertEqual(pickerCalls, 2)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.directories.recordings.path),
      []
    )
  }

  func testConcurrentStartIsRejectedAndCancelResumesPendingPickerExactlyOnce() async throws {
    let picker = await MainActor.run { SuspendingScreenCapturePicker() }
    let fixture = try await makeFixture(picker: picker)
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let first = Task { await captureOutcome { try await fixture.session.start() } }
    guard await waitUntilPickerIsPending(picker) else {
      first.cancel()
      _ = await first.value
      XCTFail("The picker did not enter its pending state")
      return
    }

    let overlapping = await captureOutcome { try await fixture.session.start() }
    XCTAssertEqual(overlapping, .alreadyRunning)
    await fixture.session.cancel()
    let firstOutcome = await first.value

    XCTAssertEqual(firstOutcome, .cancelled)
    let pickerCalls = await picker.callCount
    let pickerResumes = await picker.resumeCount
    let restartOutcome = await captureOutcome { try await fixture.session.start() }
    XCTAssertEqual(pickerCalls, 1)
    XCTAssertEqual(pickerResumes, 1)
    XCTAssertEqual(restartOutcome, .alreadyRunning)

    var progress = fixture.session.progress.makeAsyncIterator()
    let terminalProgress = await progress.next()
    XCTAssertNil(terminalProgress)
  }

  func testCancelBeforeStartIsIdempotentAndNeverPresentsPicker() async throws {
    let picker = await MainActor.run { FailingScreenCapturePicker() }
    let fixture = try await makeFixture(picker: picker)
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    await fixture.session.cancel()
    await fixture.session.cancel()

    let pickerCalls = await fixture.picker.callCount
    let startOutcome = await captureOutcome { try await fixture.session.start() }
    XCTAssertEqual(pickerCalls, 0)
    XCTAssertEqual(startOutcome, .alreadyRunning)
  }

  private func makeFixture<Picker: ScreenCapturePicking>(
    picker: Picker
  ) async throws -> (
    root: URL,
    directories: AppDirectories,
    session: SystemAudioCaptureSession,
    picker: Picker
  ) {
    let root = try AudioTestSupport.temporaryDirectory()
    let directories = try AppDirectories(baseURL: root)
    do {
      let session = try SystemAudioCaptureSession(
        maximumDuration: 30,
        directories: directories,
        pickerForTesting: picker
      )
      return (root, directories, session, picker)
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw error
    }
  }

  private func waitUntilPickerIsPending(_ picker: SuspendingScreenCapturePicker) async -> Bool {
    for _ in 0..<1_000 {
      if await picker.isPending { return true }
      try? await Task.sleep(for: .milliseconds(1))
    }
    return false
  }
}

@MainActor
private final class FailingScreenCapturePicker: ScreenCapturePicking, @unchecked Sendable {
  private(set) var callCount = 0

  func chooseDisplay() async throws -> SCContentFilter {
    callCount += 1
    throw CaptureError.pickerCancelled
  }
}

@MainActor
private final class SuspendingScreenCapturePicker: ScreenCapturePicking, @unchecked Sendable {
  private(set) var callCount = 0
  private(set) var resumeCount = 0
  private var continuation: CheckedContinuation<SCContentFilter, any Error>?
  private var cancellationRequested = false
  var isPending: Bool { continuation != nil }

  func chooseDisplay() async throws -> SCContentFilter {
    callCount += 1
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if cancellationRequested || Task.isCancelled {
          resumeCount += 1
          continuation.resume(throwing: CancellationError())
        } else {
          self.continuation = continuation
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.resumeWithCancellation()
      }
    }
  }

  private func resumeWithCancellation() {
    cancellationRequested = true
    guard let continuation else { return }
    self.continuation = nil
    resumeCount += 1
    continuation.resume(throwing: CancellationError())
  }
}
