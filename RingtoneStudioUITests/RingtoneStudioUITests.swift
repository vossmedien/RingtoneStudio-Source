import XCTest

@MainActor
final class RingtoneStudioUITests: XCTestCase {
  nonisolated(unsafe) private var app: XCUIApplication!

  override nonisolated func setUpWithError() throws {
    continueAfterFailure = false
    app = MainActor.assumeIsolated {
      let application = XCUIApplication()
      application.launchArguments = Self.normalizedLaunchArguments(["--ui-testing"])
      return application
    }
  }

  override nonisolated func tearDownWithError() throws {
    guard let application = app else { return }
    MainActor.assumeIsolated { application.terminate() }
    app = nil
  }

  func testWelcomeScreenUsesContextualRecordingAuthorization() {
    launchApplication()
    let file = app.buttons["source.file"]
    XCTAssertTrue(file.waitForExistence(timeout: 5))
    XCTAssertEqual(file.label, "Datei, MP3, M4A, WAV, AIFF oder CAF")
    let systemAudio = app.buttons["source.system-audio"]
    XCTAssertTrue(systemAudio.isEnabled)
    XCTAssertTrue(app.descendants(matching: .any)["content-authorization-status"].exists)

    systemAudio.click()
    let authorization = app.descendants(matching: .any)["recording.authorization-sheet"]
    XCTAssertTrue(authorization.waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["Aufnahme freischalten"].exists)
    XCTAssertTrue(app.buttons["Bestätigen und Systemaudio wählen"].isHittable)
    app.buttons["Abbrechen"].click()
    XCTAssertTrue(systemAudio.waitForExistence(timeout: 3))
  }

  func testImportEditPlaybackAndVerifiedRingtoneExport() throws {
    launchApplication()
    let fixture = fixtureURL()
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path))
    openAudioFile(fixture)

    let duration = app.textFields["selection.duration"]
    XCTAssertTrue(duration.waitForExistence(timeout: 12))
    XCTAssertEqual(numericValue(duration), 30, accuracy: 0.01)
    let waveform = app.scrollViews["editor.waveform"]
    XCTAssertTrue(waveform.exists)
    let inspector = app.descendants(matching: .any)["editor.inspector"]
    XCTAssertTrue(inspector.exists, "The standard 1080-point window must use the right inspector")
    XCTAssertLessThanOrEqual(
      waveform.frame.maxX,
      inspector.frame.minX + 1,
      "The waveform and right inspector must not overlap"
    )
    assertInsideWindow(inspector)
    assertInsideWindow(app.buttons["export.iphone"])
    attachWindowScreenshot(named: "03-editor-62s-standard")

    setValue("00:05.00", in: app.textFields["selection.start"])
    setValue("00:25.00", in: app.textFields["selection.end"])
    XCTAssertEqual(numericValue(duration), 20, accuracy: 0.01)

    let playback = app.buttons["transport.play"]
    playback.click()
    waitForLabel("Pause", in: app.buttons["transport.play"])
    app.buttons["transport.play"].click()
    waitForLabel("Fortsetzen", in: app.buttons["transport.play"])
    app.scrollViews["editor.waveform"].click()
    app.typeKey(.space, modifierFlags: [])
    waitForLabel("Pause", in: app.buttons["transport.play"])
    app.typeKey(.space, modifierFlags: [])
    waitForLabel("Fortsetzen", in: app.buttons["transport.play"])

    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        ["RingtoneStudio-UITest", UUID().uuidString].joined(separator: "-") + ".m4r"
      )
    defer { try? FileManager.default.removeItem(at: destination) }
    exportRingtone(to: destination)

    XCTAssertTrue(app.groups["export.result"].waitForExistence(timeout: 15))
    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertGreaterThan(
      (try destination.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0, 1_000)

    XCTAssertTrue(app.buttons["export.reveal"].isHittable)
    let share = app.buttons["export.share"]
    XCTAssertTrue(share.isHittable)
    share.click()
    let airDrop = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "AirDrop"))
      .firstMatch
    XCTAssertTrue(airDrop.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
  }

  func testThirtySecondLimitAndKeyboardAccessibleControls() {
    launchApplication()
    openAudioFile(fixtureURL())
    let duration = app.textFields["selection.duration"]
    XCTAssertTrue(duration.waitForExistence(timeout: 12))
    setValue("00:31.00", in: duration)
    let durationValidation = app.descendants(matching: .any)["selection.duration.validation"]
    XCTAssertTrue(durationValidation.waitForExistence(timeout: 3))
    XCTAssertTrue(
      durationValidation.label.contains("höchstens 30 Sekunden")
        || (durationValidation.value as? String)?.contains("höchstens 30 Sekunden") == true
    )
    setValue("00:30.00", in: duration)
    XCTAssertEqual(numericValue(duration), 30, accuracy: 0.01)
    XCTAssertTrue(app.radioButtons["Start"].exists)
    XCTAssertTrue(app.radioButtons["Ende"].exists)
    XCTAssertTrue(app.checkBoxes["Fade-in"].exists)
    XCTAssertTrue(app.checkBoxes["Fade-out"].exists)

    app.radioButtons["Start"].click()
    let waveform = app.scrollViews["editor.waveform"]
    waveform.click()
    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertEqual(numericValue(app.textFields["selection.start"]), 0.1, accuracy: 0.01)
    app.typeKey(.rightArrow, modifierFlags: [.option])
    XCTAssertEqual(numericValue(app.textFields["selection.start"]), 0.11, accuracy: 0.01)
    app.typeKey(.rightArrow, modifierFlags: [.shift])
    XCTAssertEqual(numericValue(app.textFields["selection.start"]), 1.11, accuracy: 0.01)
  }

  func testIPhoneHandoffExplainsEveryRemainingStep() throws {
    launchApplication()
    openAudioFile(fixtureURL())
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 12))
    XCTAssertFalse(
      app.descendants(matching: .any)["export.iphone-guide"].exists,
      "The permanent three-step route stays hidden until an iPhone export succeeds"
    )

    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        ["RingtoneStudio-iPhone-UITest", UUID().uuidString].joined(separator: "-") + ".m4a"
      )
    defer { try? FileManager.default.removeItem(at: destination) }
    exportForIPhone(to: destination)

    XCTAssertTrue(app.groups["export.result"].waitForExistence(timeout: 15))
    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertTrue(
      app.descendants(matching: .any)["export.iphone-sheet"].waitForExistence(timeout: 3)
    )
    XCTAssertTrue(app.descendants(matching: .any)["export.iphone-guide"].exists)
    XCTAssertTrue(app.staticTexts["So wird daraus ein Klingelton"].exists)
    XCTAssertTrue(
      app.descendants(matching: .any)["export.iphone.step.garageband"].exists
    )
    XCTAssertTrue(
      app.descendants(matching: .any)["export.iphone.step.ringtone"].exists
    )
    XCTAssertTrue(app.buttons["export.share"].isHittable)

    let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    screenshot.name = "13-iphone-handoff-real-export"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testEditorNavigationAndRecordingAuthorizationAreSelfExplaining() throws {
    launchApplication()
    openAudioFile(fixtureURL())
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 12))

    let start = app.buttons["navigation.start"]
    XCTAssertTrue(start.isHittable)

    let systemAudio = app.buttons["toolbar.system-audio"]
    XCTAssertTrue(systemAudio.isHittable)
    XCTAssertTrue(app.buttons["toolbar.input-device"].isHittable)
    systemAudio.click()

    let authorization = app.descendants(matching: .any)["recording.authorization-sheet"]
    XCTAssertTrue(authorization.waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["Aufnahme freischalten"].exists)
    XCTAssertTrue(app.staticTexts["Ich nehme nur Inhalte auf, die ich verwenden darf."].exists)
    XCTAssertTrue(app.buttons["Bestätigen und Systemaudio wählen"].isHittable)
    app.buttons["Abbrechen"].click()

    start.click()
    XCTAssertTrue(app.buttons["source.file"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["welcome.hero"].exists)
  }

  func testMinimumWindowAccessibilityAndFallbackAppearance() throws {
    launchApplication(arguments: ["--ui-testing", "--ui-testing-minimum-window"])

    let window = app.windows.firstMatch
    XCTAssertTrue(window.waitForExistence(timeout: 5))
    let minimumFrame = NSPredicate { object, _ in
      guard let element = object as? XCUIElement else { return false }
      return element.frame.width <= 780 && element.frame.height <= 600
    }
    let minimumFrameExpectation = XCTNSPredicateExpectation(
      predicate: minimumFrame,
      object: window
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [minimumFrameExpectation], timeout: 3),
      .completed,
      "The UI-test minimum-window bridge did not settle at 760 x 540 content points"
    )
    XCTAssertLessThanOrEqual(window.frame.width, 780)
    XCTAssertLessThanOrEqual(window.frame.height, 600)
    XCTAssertTrue(app.buttons["source.file"].isHittable)
    XCTAssertTrue(
      app.descendants(matching: .any)["content-authorization-status"].exists)
    let inputDeviceMenu = app.menuButtons["source.input-device-menu"]
    if inputDeviceMenu.exists {
      XCTAssertTrue(inputDeviceMenu.isHittable)
    }
    try performProductAccessibilityAudit(in: window)

    openAudioFile(fixtureURL())
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 12))
    XCTAssertFalse(
      app.descendants(matching: .any)["editor.inspector"].exists,
      "The 760-point layout must move inspector controls below the waveform"
    )
    XCTAssertTrue(app.sliders["editor.zoom"].isHittable)
    XCTAssertTrue(app.buttons["transport.play"].isHittable)
    XCTAssertTrue(app.menuButtons["export.save"].isHittable)
    XCTAssertTrue(app.sliders["selection.start-handle"].exists)
    XCTAssertTrue(app.sliders["selection.end-handle"].exists)
    XCTAssertGreaterThanOrEqual(app.sliders["selection.start-handle"].frame.width, 28)
    XCTAssertGreaterThanOrEqual(app.sliders["selection.end-handle"].frame.width, 28)
    for identifier in ["selection.start.label", "selection.end.label", "selection.duration.label"] {
      let label = app.staticTexts[identifier]
      XCTAssertTrue(label.exists)
      XCTAssertLessThanOrEqual(label.frame.height, 20, "\(identifier) must stay on one line")
      assertInsideWindow(label)
    }
    XCTAssertTrue(app.buttons["export.iphone"].isHittable)
    assertInsideWindow(app.buttons["transport.play"])
    assertInsideWindow(app.buttons["export.iphone"])
    try performProductAccessibilityAudit(in: window)

    let screenshot = XCTAttachment(screenshot: window.screenshot())
    screenshot.name = "05-minimum-760x540"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testCommandWUsesThreeWayProjectCloseAndCancelKeepsWindowOpen() {
    launchApplication()
    openAudioFile(fixtureURL())
    let start = app.textFields["selection.start"]
    XCTAssertTrue(start.waitForExistence(timeout: 12))
    setValue("00:01.00", in: start)

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(app.buttons["Exportieren …"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["Änderungen verwerfen"].exists)
    let decisionSheet = app.sheets.firstMatch
    XCTAssertTrue(decisionSheet.waitForExistence(timeout: 3))
    let cancel = decisionSheet.buttons["Abbrechen"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 3))
    XCTAssertTrue(cancel.isHittable)
    cancel.click()

    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 3))
    XCTAssertTrue(app.textFields["selection.start"].exists)
    XCTAssertEqual(numericValue(app.textFields["selection.start"]), 1, accuracy: 0.01)
  }

  func testLargeSystemTextKeepsCoreWorkflowVisible() {
    launchApplication(arguments: ["--ui-testing", "--ui-testing-large-text"])

    openAudioFile(fixtureURL())
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 12))
    let waveform = app.scrollViews["editor.waveform"]
    let inspector = app.descendants(matching: .any)["editor.inspector"]
    XCTAssertTrue(waveform.exists)
    XCTAssertTrue(inspector.exists)
    XCTAssertLessThanOrEqual(waveform.frame.maxX, inspector.frame.minX + 1)
    assertInsideWindow(app.buttons["transport.play"])
    assertInsideWindow(app.buttons["export.iphone"])
  }

  func testVisualEvidenceWelcomeDarkAndLight() {
    relaunch(arguments: ["--ui-testing", "-AppleInterfaceStyle", "Dark"])
    XCTAssertTrue(app.buttons["source.file"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "01-welcome-dark")

    relaunch(arguments: ["--ui-testing", "-AppleInterfaceStyle", "Light"])
    XCTAssertTrue(app.buttons["source.file"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "02-welcome-light")
  }

  func testVisualEvidenceOneHourAndAnalysisStates() {
    relaunch(scenario: "editor-hour")
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 5))
    XCTAssertEqual(numericValue(app.textFields["selection.duration"]), 30, accuracy: 0.01)
    XCTAssertTrue(app.descendants(matching: .any)["editor.inspector"].exists)
    attachWindowScreenshot(named: "04-editor-one-hour-selection")

    relaunch(scenario: "analysis-loading")
    XCTAssertTrue(app.buttons["analysis.cancel"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.progressIndicators.firstMatch.exists)
    attachWindowScreenshot(named: "06-analysis-loading")

    relaunch(scenario: "analysis-error")
    XCTAssertTrue(app.buttons["analysis.retry-inline"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "07-analysis-error")
  }

  func testVisualEvidenceRecordingExportAndStaleStates() {
    relaunch(scenario: "recording")
    XCTAssertTrue(app.buttons["transport.stop-recording"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "08-recording")

    relaunch(scenario: "export-success")
    XCTAssertTrue(app.groups["export.result"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "09-export-success")
    app.buttons["export.iphone.show-guide"].click()
    XCTAssertTrue(app.descendants(matching: .any)["export.iphone-sheet"].waitForExistence(timeout: 3))
    attachWindowScreenshot(named: "11-iphone-handoff")

    relaunch(scenario: "export-stale")
    XCTAssertTrue(app.descendants(matching: .any)["export.stale"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "10-export-stale")
  }

  func testVisualEvidenceRecoveryPrompt() {
    relaunch(scenario: "recovery")
    XCTAssertTrue(app.buttons["Wiederherstellen"].waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label CONTAINS %@ OR value CONTAINS %@",
          "Ungesicherte Aufnahme",
          "Ungesicherte Aufnahme"
        )
      ).firstMatch.exists
    )
    attachWindowScreenshot(named: "12-recovery-prompt")
  }

  func testVisualEvidenceIncreasedContrastAndReducedTransparency() {
    relaunch(
      scenario: "editor-hour",
      arguments: ["--ui-testing", "--ui-testing-increased-contrast"]
    )
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "14-editor-increased-contrast")

    relaunch(
      scenario: "editor-hour",
      arguments: ["--ui-testing", "--ui-testing-reduce-transparency"]
    )
    XCTAssertTrue(app.textFields["selection.duration"].waitForExistence(timeout: 5))
    attachWindowScreenshot(named: "15-editor-reduced-transparency")
  }

  private func fixtureURL() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Tests/Fixtures/e2e-sine-62s.wav")
  }

  private func relaunch(
    scenario: String? = nil,
    arguments: [String] = ["--ui-testing"]
  ) {
    terminateApplicationForRelaunch()
    launchApplication(arguments: arguments, scenario: scenario)
  }

  private func launchApplication(
    arguments: [String] = ["--ui-testing"],
    scenario: String? = nil
  ) {
    var launchArguments = Self.normalizedLaunchArguments(arguments)
    if let scenario { launchArguments.append("--ui-testing-scenario=\(scenario)") }
    app.launchArguments = launchArguments
    app.launch()
    XCTAssertTrue(
      app.wait(for: .runningForeground, timeout: 5),
      "The app did not become foreground-active after launch"
    )
    XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
  }

  private func terminateApplicationForRelaunch() {
    if app.state != .notRunning {
      app.terminate()
    }
    let deadline = Date().addingTimeInterval(5)
    while app.state != .notRunning, Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    XCTAssertEqual(
      app.state,
      .notRunning,
      "The previous app process did not terminate before relaunch"
    )
  }

  private func attachWindowScreenshot(named name: String) {
    let window = app.windows.firstMatch
    XCTAssertTrue(window.waitForExistence(timeout: 5))
    waitForStableWindowFrame(window)
    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private nonisolated static func normalizedLaunchArguments(
    _ arguments: [String]
  ) -> [String] {
    var normalized = arguments
    if !normalized.contains("--ui-testing-standard-appearance") {
      normalized.append("--ui-testing-standard-appearance")
    }
    if !normalized.contains("--ui-testing-disable-animations") {
      normalized.append("--ui-testing-disable-animations")
    }
    if !normalized.contains("-ApplePersistenceIgnoreState") {
      normalized.append(contentsOf: ["-ApplePersistenceIgnoreState", "YES"])
    }
    if !normalized.contains("--ui-testing-minimum-window"),
      !normalized.contains("--ui-testing-standard-window")
    {
      normalized.append("--ui-testing-standard-window")
    }
    return normalized
  }

  private func waitForStableWindowFrame(_ window: XCUIElement) {
    var previousFrame = window.frame
    var stableReadings = 0
    let deadline = Date().addingTimeInterval(1)
    while Date() < deadline, stableReadings < 3 {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
      let frame = window.frame
      if frame == previousFrame {
        stableReadings += 1
      } else {
        previousFrame = frame
        stableReadings = 0
      }
    }
    XCTAssertGreaterThanOrEqual(stableReadings, 3, "Window frame did not stabilize before capture")
  }

  private func openAudioFile(_ url: URL) {
    app.activate()
    let sourceFile = app.buttons["source.file"]
    XCTAssertTrue(sourceFile.waitForExistence(timeout: 5))
    let sourceFileHittable = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "hittable == true"),
      object: sourceFile
    )
    XCTAssertEqual(XCTWaiter.wait(for: [sourceFileHittable], timeout: 3), .completed)
    sourceFile.click()
    let panel = app.sheets["open-panel"]
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    app.typeKey("g", modifierFlags: [.command, .shift])
    let pathField = app.textFields["PathTextField"]
    XCTAssertTrue(pathField.waitForExistence(timeout: 3))
    pathField.typeText(url.path)
    pathField.typeKey(.return, modifierFlags: [])
    let open = app.buttons["OKButton"]
    XCTAssertTrue(open.waitForExistence(timeout: 3))
    open.click()
  }

  private func setValue(_ value: String, in field: XCUIElement) {
    field.click()
    field.typeKey("a", modifierFlags: .command)
    field.typeText(value)
    field.typeKey(.return, modifierFlags: [])
  }

  private func assertInsideWindow(
    _ element: XCUIElement,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertTrue(element.exists, file: file, line: line)
    let windowFrame = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
    XCTAssertTrue(
      windowFrame.contains(element.frame),
      "\(element.identifier) is clipped by the window: \(element.frame) outside \(windowFrame)",
      file: file,
      line: line
    )
  }

  private func numericValue(_ field: XCUIElement) -> Double {
    let raw = (field.value as? String ?? "0").replacingOccurrences(of: ",", with: ".")
    let components = raw.split(separator: ":", omittingEmptySubsequences: false)
    if components.count == 2,
      let minutes = Double(components[0]),
      let seconds = Double(components[1])
    {
      return minutes * 60 + seconds
    }
    return Double(raw) ?? 0
  }

  private func waitForLabel(
    _ label: String,
    in element: XCUIElement,
    timeout: TimeInterval = 5
  ) {
    let predicate = NSPredicate(format: "label == %@", label)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed)
  }

  private func performProductAccessibilityAudit(in window: XCUIElement) throws {
    let accessibilityInspector = XCUIApplication(
      bundleIdentifier: "com.apple.AccessibilityInspector"
    )
    defer {
      if accessibilityInspector.state != .notRunning {
        accessibilityInspector.terminate()
      }
      app.activate()
    }

    let systemWindowControlIdentifiers = [
      "_XCUI:CloseWindow",
      "_XCUI:MinimizeWindow",
      "_XCUI:ZoomWindow",
    ]
    let systemWindowControlFrames = systemWindowControlIdentifiers.compactMap { identifier in
      let control = window.buttons[identifier]
      return control.exists ? control.frame : nil
    }

    try app.performAccessibilityAudit { issue in
      guard let element = issue.element else { return false }

      if issue.auditType == .sufficientElementDescription {
        if element.elementType == .touchBar { return true }
        return element.elementType == .group
          && element.identifier.isEmpty
          && element.frame == window.frame
      }

      if issue.auditType == .parentChild {
        if systemWindowControlIdentifiers.contains(element.identifier) { return true }
        return element.elementType == .group
          && element.frame.width <= 32
          && element.frame.height <= 32
          && systemWindowControlFrames.contains { $0.intersects(element.frame) }
      }

      if issue.auditType == .action {
        return element.elementType == .menuButton
          && ["export.save", "source.input-device-menu"].contains(element.identifier)
      }

      return false
    }
  }

  private func exportRingtone(to destination: URL) {
    let exportMenu = app.menuButtons["export.save"]
    XCTAssertTrue(exportMenu.exists)
    exportMenu.click()
    let ringtone = app.menuItems["Klingeltondatei (.m4r)"]
    XCTAssertTrue(ringtone.waitForExistence(timeout: 3))
    ringtone.click()
    completeSavePanel(destination: destination)
  }

  private func exportForIPhone(to destination: URL) {
    let prepare = app.buttons["export.iphone"]
    XCTAssertTrue(prepare.isHittable)
    prepare.click()
    completeSavePanel(destination: destination)
  }

  private func completeSavePanel(destination: URL) {
    XCTAssertTrue(app.sheets["save-panel"].waitForExistence(timeout: 4))
    app.typeKey("g", modifierFlags: [.command, .shift])
    let pathField = app.textFields["PathTextField"]
    XCTAssertTrue(pathField.waitForExistence(timeout: 3))
    pathField.typeText(destination.deletingLastPathComponent().path)
    pathField.typeKey(.return, modifierFlags: [])
    let name = app.textFields["saveAsNameTextField"]
    name.click()
    name.typeKey("a", modifierFlags: .command)
    name.typeText(destination.lastPathComponent)
    app.buttons["OKButton"].click()
  }
}
