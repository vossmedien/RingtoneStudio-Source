import XCTest

@testable import RingtoneStudioCore

final class RecordingStateMachineTests: XCTestCase {
  private let source = AudioSource.systemAudio

  func testHappyPathUsesExplicitStates() throws {
    var machine = RecordingStateMachine()
    XCTAssertEqual(try machine.handle(.startRequested(source)), .requestingPermission(source))
    XCTAssertEqual(try machine.handle(.permissionGranted), .preparing(source))

    let session = RecordingSession(source: source)
    XCTAssertEqual(try machine.handle(.prepared(session)), .recording(session))
    XCTAssertEqual(try machine.handle(.stopRequested), .stopping(session))

    let document = makeDocument()
    XCTAssertEqual(
      try machine.handle(.finished(document)),
      .completed(RecordingResult(session: session, document: document))
    )
    XCTAssertEqual(try machine.handle(.reset), .idle)
  }

  func testPermissionDenialAndRetry() throws {
    var machine = RecordingStateMachine()
    _ = try machine.handle(.startRequested(source))
    let failed = try machine.handle(.permissionDenied(message: "denied"))
    guard case .failed(let failure) = failed else { return XCTFail("Expected failed state") }
    XCTAssertEqual(failure.message, "denied")
    XCTAssertNotNil(failure.recoverySuggestion)
    XCTAssertEqual(try machine.handle(.startRequested(source)), .requestingPermission(source))
  }

  func testCancellationFromEveryActiveStage() throws {
    var requesting = RecordingStateMachine(state: .requestingPermission(source))
    XCTAssertEqual(try requesting.handle(.cancelRequested), .cancelled(source))

    var preparing = RecordingStateMachine(state: .preparing(source))
    XCTAssertEqual(try preparing.handle(.cancelRequested), .cancelled(source))

    let session = RecordingSession(source: source)
    var recording = RecordingStateMachine(state: .recording(session))
    XCTAssertEqual(try recording.handle(.cancelRequested), .cancelled(source))

    var stopping = RecordingStateMachine(state: .stopping(session))
    XCTAssertEqual(try stopping.handle(.cancelRequested), .cancelled(source))
  }

  func testInvalidTransitionAndSourceMismatchAreRejected() throws {
    var idle = RecordingStateMachine()
    XCTAssertThrowsError(try idle.handle(.stopRequested))

    var preparing = RecordingStateMachine(state: .preparing(.systemAudio))
    let other = AudioInputDevice(id: 8, name: "Test", channelCount: 2, nominalSampleRate: 48_000)
    XCTAssertThrowsError(
      try preparing.handle(.prepared(RecordingSession(source: .inputDevice(other))))
    ) {
      XCTAssertEqual($0 as? RecordingTransitionError, .sourceMismatch)
    }
  }

  func testDirtyStateTracksPersistence() {
    var dirty = DirtyState()
    XCTAssertFalse(dirty.isDirty)
    dirty.markChanged()
    XCTAssertTrue(dirty.isDirty)
    dirty.markPersisted()
    XCTAssertFalse(dirty.isDirty)
    dirty.markChanged()
    dirty.reset()
    XCTAssertFalse(dirty.isDirty)
  }

  func testSessionOnlyChangesDoNotMakeExportDirty() {
    var dirty = DirtyState()
    dirty.markSessionChanged()

    XCTAssertFalse(dirty.isDirty)
    XCTAssertEqual(dirty.currentRevision, 0)
    XCTAssertEqual(dirty.sessionRevision, 1)
  }

  func testProjectRevisionTokenIncludesDocumentIdentityAndExportRevision() {
    let documentID = UUID()
    let initial = ProjectRevisionToken(documentID: documentID, exportRevision: 2)
    let same = ProjectRevisionToken(documentID: documentID, exportRevision: 2)
    let edited = ProjectRevisionToken(documentID: documentID, exportRevision: 3)
    let replacement = ProjectRevisionToken(documentID: UUID(), exportRevision: 2)

    XCTAssertEqual(initial, same)
    XCTAssertNotEqual(initial, edited)
    XCTAssertNotEqual(initial, replacement)
  }

  private func makeDocument() -> AudioDocument {
    AudioDocument(
      url: URL(fileURLWithPath: "/tmp/test.caf"),
      displayName: "test",
      duration: 4,
      sampleRate: 48_000,
      channelCount: 2,
      isTemporaryRecording: true
    )
  }
}
