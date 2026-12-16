import XCTest

@testable import RingtoneStudioAudio
@testable import RingtoneStudioCore

final class SelectionPreviewPlayerTests: XCTestCase {
  func testFailedPlayCleansStateAndSecurityScopeBeforeReturning() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let unreadable = root.appendingPathComponent("broken.wav")
    try Data(repeating: 0xCC, count: 1_024).write(to: unreadable)
    let selection = try TimeSelection(start: 0, end: 1, sourceDuration: 2)
    let player = SelectionPreviewPlayer()

    do {
      try await player.play(url: unreadable, selection: selection, loop: false)
      XCTFail("Unreadable audio unexpectedly started")
    } catch {
      // Expected: the important assertion is that no partially initialized player remains.
    }
    let timeAfterFailure = await player.currentTime()
    XCTAssertNil(timeAfterFailure)
    do {
      try await player.resume()
      XCTFail("Resume must fail after play initialization failed")
    } catch {
      XCTAssertEqual(error as? AudioDocumentError, .invalidDuration)
    }
  }

  func testConcretePlayerUsesSampleTimeAcrossPauseResumeAndStop() async throws {
    let root = try AudioTestSupport.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("preview.wav")
    try AudioTestSupport.makePCMFile(
      at: source,
      duration: 2,
      sampleRate: 44_100,
      channels: 2,
      kind: .sine(frequency: 440, amplitude: 0.3)
    )
    let player = SelectionPreviewPlayer()
    let selection = try TimeSelection(start: 0.2, end: 1.5, sourceDuration: 2)

    do {
      try await player.play(
        url: source,
        selection: selection,
        loop: false,
        fadeInDuration: 0.05,
        fadeOutDuration: 0.05
      )
    } catch {
      throw XCTSkip("No usable CoreAudio output is available for the concrete player: \(error)")
    }

    try await Task.sleep(for: .milliseconds(100))
    let currentPlayingTime = await player.currentTime()
    guard let playingTime = currentPlayingTime else {
      await player.stop()
      throw XCTSkip(
        "CoreAudio accepted the graph but supplied no render sample time in this headless test session."
      )
    }
    XCTAssertGreaterThan(playingTime, selection.start)

    await player.pause()
    let currentPausedTime = await player.currentTime()
    let pausedTime = try XCTUnwrap(currentPausedTime)
    try await Task.sleep(for: .milliseconds(120))
    let currentStillPausedTime = await player.currentTime()
    let stillPausedTime = try XCTUnwrap(currentStillPausedTime)
    XCTAssertEqual(stillPausedTime, pausedTime, accuracy: 0.03)

    try await player.resume()
    try await Task.sleep(for: .milliseconds(100))
    let currentResumedTime = await player.currentTime()
    let resumedTime = try XCTUnwrap(currentResumedTime)
    XCTAssertGreaterThan(resumedTime, stillPausedTime + 0.04)

    await player.stop()
    let timeAfterStop = await player.currentTime()
    XCTAssertNil(timeAfterStop)
  }

  func testFadeEnvelopeCoversBothEdgesAndUsesFullGainAtTheSelectionCenter() throws {
    let selection = try TimeSelection(start: 1, end: 5, sourceDuration: 6)

    XCTAssertEqual(
      SelectionPreviewFadeEnvelope.gain(
        at: 1,
        selection: selection,
        fadeInDuration: 1,
        fadeOutDuration: 0.5
      ),
      0,
      accuracy: 0.000_1
    )
    XCTAssertEqual(
      SelectionPreviewFadeEnvelope.gain(
        at: 1.25,
        selection: selection,
        fadeInDuration: 1,
        fadeOutDuration: 0.5
      ),
      0.25,
      accuracy: 0.000_1
    )
    XCTAssertEqual(
      SelectionPreviewFadeEnvelope.gain(
        at: 3,
        selection: selection,
        fadeInDuration: 99,
        fadeOutDuration: 99
      ),
      1,
      accuracy: 0.000_1
    )
    XCTAssertEqual(
      SelectionPreviewFadeEnvelope.gain(
        at: 4.75,
        selection: selection,
        fadeInDuration: 1,
        fadeOutDuration: 0.5
      ),
      0.5,
      accuracy: 0.000_1
    )
    XCTAssertEqual(
      SelectionPreviewFadeEnvelope.gain(
        at: 5,
        selection: selection,
        fadeInDuration: 1,
        fadeOutDuration: 0.5
      ),
      0,
      accuracy: 0.000_1
    )
  }
}
