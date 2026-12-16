import XCTest

@testable import RingtoneStudioCore

final class TimeSelectionTests: XCTestCase {
  func testInitialSelectionCapsAtThirtySeconds() throws {
    let short = try TimeSelection.initial(for: 12)
    XCTAssertEqual(short.start, 0)
    XCTAssertEqual(short.end, 12)

    let long = try TimeSelection.initial(for: 120)
    XCTAssertEqual(long.duration, 30)
  }

  func testRejectsInvalidBoundsAndDurations() throws {
    XCTAssertThrowsError(try TimeSelection(start: 0, end: 0.5, sourceDuration: 10)) {
      XCTAssertEqual($0 as? TimeSelectionError, .tooShort)
    }
    XCTAssertThrowsError(try TimeSelection(start: 0, end: 31, sourceDuration: 60)) {
      XCTAssertEqual($0 as? TimeSelectionError, .tooLong)
    }
    XCTAssertThrowsError(try TimeSelection(start: -1, end: 2, sourceDuration: 10)) {
      XCTAssertEqual($0 as? TimeSelectionError, .outOfBounds)
    }
    XCTAssertThrowsError(try TimeSelection(start: 0, end: .infinity, sourceDuration: 10)) {
      XCTAssertEqual($0 as? TimeSelectionError, .nonFinite)
    }
  }

  func testAcceptsRoundedOneAndThirtySecondBoundaries() throws {
    let oneSecond = try TimeSelection(start: 0.13, end: 1.13, sourceDuration: 5)
    XCTAssertEqual(oneSecond.duration, 1, accuracy: 0.000_001)

    let thirtySeconds = try TimeSelection(start: 2.02, end: 32.02, sourceDuration: 40)
    XCTAssertEqual(thirtySeconds.duration, 30, accuracy: 0.000_001)
  }

  func testHandlesStayWithinSourceAndThirtySecondLimit() throws {
    var selection = try TimeSelection(start: 5, end: 20, sourceDuration: 50)
    selection.moveEnd(to: 50)
    XCTAssertEqual(selection.start, 20)
    XCTAssertEqual(selection.end, 50)

    selection.moveStart(to: 49.8)
    XCTAssertEqual(selection.start, 49)
    XCTAssertEqual(selection.duration, 1)

    selection.moveStart(to: -500)
    XCTAssertEqual(selection.start, 0)
    XCTAssertLessThanOrEqual(selection.duration, 30)
  }

  func testKeyboardStepsAreExact() {
    XCTAssertEqual(KeyboardStep.fine.seconds, 0.01)
    XCTAssertEqual(KeyboardStep.normal.seconds, 0.1)
    XCTAssertEqual(KeyboardStep.coarse.seconds, 1)
  }

  func testNudgingSelectedBoundaries() throws {
    var selection = try TimeSelection(start: 5, end: 10, sourceDuration: 20)
    selection.nudge(.start, by: KeyboardStep.normal.seconds)
    XCTAssertEqual(selection.start, 5.1, accuracy: 0.000_001)
    selection.nudge(.end, by: -KeyboardStep.fine.seconds)
    XCTAssertEqual(selection.end, 9.99, accuracy: 0.000_001)
  }
}
