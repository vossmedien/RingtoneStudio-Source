import XCTest

final class RingtoneStudioIOSUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testSourceSelectionExposesFileAndRecordingEntry() {
    let app = XCUIApplication()
    app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "source-selection"
    app.launch()

    let fileSourceExists = app.buttons["ios.source.file"].waitForExistence(timeout: 8)
    let deviceAudioExists = app.buttons["ios.source.device-audio"].exists
    let authorizationExists = app.buttons["ios.source.authorization"].exists
    if !fileSourceExists {
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "source-selection-failure"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "source-selection-accessibility-hierarchy"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
    }
    XCTAssertTrue(fileSourceExists)
    XCTAssertTrue(deviceAudioExists)
    XCTAssertTrue(authorizationExists)
  }

  @MainActor
  func testRecordingFlowUsesVisibleSystemPickerAndExposesCaptureModes() {
    let app = XCUIApplication()
    app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "source-selection"
    app.launch()

    let authorization = app.buttons["ios.source.authorization"]
    XCTAssertTrue(authorization.waitForExistence(timeout: 8))
    authorization.tap()
    app.buttons["ios.source.device-audio"].tap()

    let captureScreenExists = app.navigationBars["Audio aufnehmen"].waitForExistence(timeout: 8)
    let identifiedPickerExists = app.descendants(matching: .any)["ios.capture.system-picker"]
      .exists
    let labeledPickerExists = app.buttons["iOS-Systemaufnahme starten oder stoppen"].exists
    XCTAssertTrue(captureScreenExists)
    XCTAssertTrue(identifiedPickerExists || labeledPickerExists)
    XCTAssertTrue(app.buttons["Gerät"].exists)
    XCTAssertTrue(app.buttons["Mikrofon"].exists)
    XCTAssertTrue(app.buttons["Beides"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["ios.capture.gain.device"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["ios.capture.gain.microphone"].exists)

    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "recording-flow-system-picker"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  @MainActor
  func testHardwareReplayKitToneToM4RShareSheet() throws {
    try runHardwareReplayKitJourney(mode: .deviceAudio)
  }

  @MainActor
  func testHardwareReplayKitCombinedToneAndMicrophoneToM4RShareSheet() throws {
    try runHardwareReplayKitJourney(mode: .combined)
  }

  @MainActor
  private func runHardwareReplayKitJourney(mode: HardwareCaptureMode) throws {
    #if targetEnvironment(simulator)
      throw XCTSkip("Requires an unlocked, signed physical iPhone.")
    #else
      let app = XCUIApplication()
      app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "source-selection"
      app.launchEnvironment["RINGTONE_STUDIO_IOS_QA_REFERENCE_TONE"] = "1"
      app.launch()

      let authorization = app.buttons["ios.source.authorization"]
      XCTAssertTrue(authorization.waitForExistence(timeout: 10))
      authorization.tap()
      app.buttons["ios.source.device-audio"].tap()

      let deviceMode = app.buttons["Gerät"]
      XCTAssertTrue(deviceMode.waitForExistence(timeout: 10))
      if mode == .combined {
        let permissionMonitor = addUIInterruptionMonitor(
          withDescription: "Mikrofonzugriff"
        ) { alert in
          for label in ["Erlauben", "Allow", "Beim Verwenden der App", "While Using App"] {
            let button = alert.buttons[label]
            if button.exists {
              button.tap()
              return true
            }
          }
          return false
        }
        app.buttons["Beides"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        app.tap()
        let combinedModeAppeared = app.staticTexts[mode.headerTitle]
          .waitForExistence(timeout: 10)
        removeUIInterruptionMonitor(permissionMonitor)
        XCTAssertTrue(combinedModeAppeared)
      } else {
        deviceMode.tap()
      }
      XCTAssertTrue(app.staticTexts[mode.headerTitle].waitForExistence(timeout: 10))
      XCTAssertTrue(app.staticTexts["Referenzton bereit"].waitForExistence(timeout: 10))

      let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      addTeardownBlock { @MainActor [weak self] in
        self?.stopBroadcastIfActive(app: app, springboard: springboard)
      }
      guard let picker = waitForSystemPicker(in: app, timeout: 10) else {
        attachHierarchy(app: app, springboard: springboard, name: "replaykit-system-picker")
        XCTFail("The ReplayKit system picker did not appear.")
        return
      }
      XCTAssertTrue(scrollToHittable(picker, in: app, timeout: 12))
      picker.tap()

      if mode == .combined {
        guard enableSystemMicrophone(in: [app, springboard], timeout: 5) else {
          attachHierarchy(app: app, springboard: springboard, name: "replaykit-microphone")
          XCTFail("The ReplayKit microphone control was not enabled in the Apple picker.")
          return
        }
      }

      if let startButton = waitForBroadcastButton(
        in: [app, springboard],
        labels: ["Broadcast starten", "Start Broadcast", "Übertragung starten"],
        timeout: 2
      ) {
        startButton.tap()
      }
      guard app.staticTexts["Aufnahme läuft"].waitForExistence(timeout: 300) else {
        attachHierarchy(app: app, springboard: springboard, name: "replaykit-manual-start")
        XCTFail("ReplayKit was not started through the protected physical confirmation.")
        return
      }

      let toneButton = app.buttons["ios.capture.qa-reference-tone"]
      guard toneButton.waitForExistence(timeout: 12) else {
        attachHierarchy(
          app: app,
          springboard: springboard,
          name: "replaykit-reference-tone"
        )
        XCTFail("The local unprotected reference-tone control did not appear.")
        return
      }
      toneButton.tap()
      XCTAssertTrue(app.staticTexts["Referenzton läuft"].waitForExistence(timeout: 5))
      RunLoop.current.run(until: Date().addingTimeInterval(6))
      toneButton.tap()
      XCTAssertTrue(app.staticTexts["Referenzton bereit"].waitForExistence(timeout: 5))

      guard let stopPicker = waitForSystemPicker(in: app, timeout: 10) else {
        attachHierarchy(app: app, springboard: springboard, name: "replaykit-stop-picker")
        XCTFail("The ReplayKit stop picker did not appear.")
        return
      }
      XCTAssertTrue(scrollToHittable(stopPicker, in: app, timeout: 12))
      stopPicker.tap()

      if let stopButton = waitForBroadcastButton(
        in: [app, springboard],
        labels: ["Broadcast stoppen", "Stop Broadcast", "Übertragung stoppen"],
        timeout: 2
      ) {
        stopButton.tap()
      }

      guard app.otherElements["ios.editor.waveform"].waitForExistence(timeout: 300) else {
        attachHierarchy(app: app, springboard: springboard, name: "replaykit-editor-import")
        XCTFail("The non-silent ReplayKit capture was not imported into the editor.")
        return
      }

      if mode == .combined {
        let deviceSolo = app.buttons["ios.mix.deviceAudio.solo"]
        let microphoneSolo = app.buttons["ios.mix.microphone.solo"]
        XCTAssertTrue(scrollToHittable(deviceSolo, in: app, timeout: 20))
        XCTAssertTrue(deviceSolo.isEnabled, "The device-audio source must contain signal.")
        XCTAssertTrue(microphoneSolo.exists)
        XCTAssertTrue(microphoneSolo.isEnabled, "The microphone source must contain signal.")
      }

      let previewButton = app.buttons["ios.transport.play"]
      XCTAssertTrue(scrollToHittable(previewButton, in: app, timeout: 20))
      previewButton.tap()
      XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
      RunLoop.current.run(until: Date().addingTimeInterval(1.5))
      app.buttons["Pause"].tap()

      let exportButton = app.buttons["ios.export.ringtone"]
      XCTAssertTrue(scrollToHittable(exportButton, in: app, timeout: 20))
      exportButton.tap()

      let exportResult = app.descendants(matching: .any)["ios.export.result"]
      XCTAssertTrue(exportResult.waitForExistence(timeout: 30))
      let shareButton = app.buttons["ios.export.share"]
      XCTAssertTrue(scrollToHittable(shareButton, in: app, timeout: 15))
      shareButton.tap()

      XCTAssertTrue(waitForShareSheet(in: app, springboard: springboard, timeout: 12))
      let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      screenshot.name = mode.screenshotName
      screenshot.lifetime = .keepAlways
      add(screenshot)
    #endif
  }

  @MainActor
  func testQAReferenceTonePreparesAndStartsWithoutBroadcast() {
    let app = XCUIApplication()
    app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "source-selection"
    app.launchEnvironment["RINGTONE_STUDIO_IOS_QA_REFERENCE_TONE"] = "1"
    app.launch()

    let authorization = app.buttons["ios.source.authorization"]
    XCTAssertTrue(authorization.waitForExistence(timeout: 8))
    authorization.tap()
    app.buttons["ios.source.device-audio"].tap()

    let toneButton = app.buttons["ios.capture.qa-reference-tone"]
    XCTAssertTrue(toneButton.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Referenzton bereit"].waitForExistence(timeout: 10))
    XCTAssertTrue(scrollToHittable(toneButton, in: app, timeout: 12))
    toneButton.tap()
    XCTAssertTrue(app.staticTexts["Referenzton läuft"].waitForExistence(timeout: 5))
    toneButton.tap()
    XCTAssertTrue(app.staticTexts["Referenzton bereit"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testDeterministicEditorShowsSelectionAndExportAction() {
    let app = XCUIApplication()
    app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "editor-standard"
    app.launch()

    let waveformExists = app.otherElements["ios.editor.waveform"].waitForExistence(timeout: 15)
    let timelineExists = app.otherElements["ios.editor.timeline-summary"].exists
    let playExists = app.buttons["ios.transport.play"].exists
    let exportExists = app.buttons["ios.export.ringtone"].exists
    XCTAssertTrue(waveformExists)
    XCTAssertTrue(timelineExists)
    XCTAssertTrue(playExists)
    XCTAssertTrue(exportExists)
  }

  @MainActor
  func testCaptureMixEditorExposesSeparateGainMuteAndSoloControls() {
    let app = XCUIApplication()
    app.launchEnvironment["RINGTONE_STUDIO_IOS_UI_SCENARIO"] = "editor-capture-mix"
    app.launch()

    XCTAssertTrue(app.otherElements["ios.editor.waveform"].waitForExistence(timeout: 15))
    let controls = app.descendants(matching: .any)["ios.mix.controls"]
    XCTAssertTrue(controls.waitForExistence(timeout: 8))
    XCTAssertTrue(app.sliders["ios.mix.deviceAudio.gain"].exists)
    XCTAssertTrue(app.sliders["ios.mix.microphone.gain"].exists)
    XCTAssertTrue(app.buttons["ios.mix.deviceAudio.mute"].exists)
    XCTAssertTrue(app.buttons["ios.mix.microphone.mute"].exists)
    XCTAssertTrue(app.buttons["ios.mix.deviceAudio.solo"].isEnabled)
    XCTAssertTrue(app.buttons["ios.mix.microphone.solo"].isEnabled)

    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "editor-capture-mix-controls"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  @MainActor
  private func waitForBroadcastButton(
    in applications: [XCUIApplication],
    labels: [String],
    timeout: TimeInterval
  ) -> XCUIElement? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      for application in applications {
        for label in labels {
          let button = application.buttons[label]
          if button.exists { return button }
        }
        let broadcastButton = application.buttons
          .matching(NSPredicate(format: "label CONTAINS[c] %@", "Broadcast"))
          .firstMatch
        if broadcastButton.exists { return broadcastButton }
        let transmissionButton = application.buttons
          .matching(NSPredicate(format: "label CONTAINS[c] %@", "Übertragung"))
          .firstMatch
        if transmissionButton.exists { return transmissionButton }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    } while Date() < deadline
    return nil
  }

  @MainActor
  private func enableSystemMicrophone(
    in applications: [XCUIApplication],
    timeout: TimeInterval
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      for application in applications {
        for button in application.buttons.allElementsBoundByIndex where button.isHittable {
          let value = button.value as? String ?? ""
          let description = "\(button.label) \(value)".lowercased()
          guard description.contains("mikrofon") || description.contains("microphone") else {
            continue
          }
          if description.contains(" aus") || description.contains(" off") {
            button.tap()
            return true
          }
          if description.contains(" ein") || description.contains(" on") {
            return true
          }
        }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    } while Date() < deadline
    return false
  }

  @MainActor
  private func waitForSystemPicker(
    in app: XCUIApplication,
    timeout: TimeInterval
  ) -> XCUIElement? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      let identifiedPicker = app.descendants(matching: .any)["ios.capture.system-picker"]
      if identifiedPicker.exists { return identifiedPicker }
      let labeledPicker = app.buttons["iOS-Systemaufnahme starten oder stoppen"]
      if labeledPicker.exists { return labeledPicker }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    } while Date() < deadline
    return nil
  }

  @MainActor
  private func scrollToHittable(
    _ element: XCUIElement,
    in app: XCUIApplication,
    timeout: TimeInterval
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      if element.exists, element.isHittable, element.isEnabled { return true }
      app.swipeUp()
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    } while Date() < deadline
    return element.exists && element.isHittable && element.isEnabled
  }

  @MainActor
  private func waitForShareSheet(
    in app: XCUIApplication,
    springboard: XCUIApplication,
    timeout: TimeInterval
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    let labels = ["AirDrop", "In Dateien sichern", "Save to Files", "Kopieren", "Copy"]
    repeat {
      if app.sheets.firstMatch.exists || springboard.sheets.firstMatch.exists { return true }
      for application in [app, springboard] {
        for label in labels where application.descendants(matching: .any)[label].exists {
          return true
        }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    } while Date() < deadline
    attachHierarchy(app: app, springboard: springboard, name: "m4r-share-sheet")
    return false
  }

  @MainActor
  private func stopBroadcastIfActive(
    app: XCUIApplication,
    springboard: XCUIApplication
  ) {
    guard app.staticTexts["Aufnahme läuft"].exists,
      let picker = waitForSystemPicker(in: app, timeout: 2),
      scrollToHittable(picker, in: app, timeout: 3)
    else {
      return
    }
    picker.tap()
    let stopButton = waitForBroadcastButton(
      in: [app, springboard],
      labels: ["Broadcast stoppen", "Stop Broadcast", "Übertragung stoppen"],
      timeout: 3
    )
    stopButton?.tap()
  }

  @MainActor
  private func attachHierarchy(
    app: XCUIApplication,
    springboard: XCUIApplication,
    name: String
  ) {
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)

    let hierarchy = XCTAttachment(
      string: "APP\n\(app.debugDescription)\n\nSPRINGBOARD\n\(springboard.debugDescription)"
    )
    hierarchy.name = "\(name)-accessibility-hierarchy"
    hierarchy.lifetime = .keepAlways
    add(hierarchy)
  }
}

private enum HardwareCaptureMode {
  case deviceAudio
  case combined

  var headerTitle: String {
    switch self {
    case .deviceAudio: "Was dein iPhone abspielt"
    case .combined: "Innen und außen gleichzeitig"
    }
  }

  var screenshotName: String {
    switch self {
    case .deviceAudio: "hardware-replaykit-m4r-share-sheet"
    case .combined: "hardware-replaykit-combined-m4r-share-sheet"
    }
  }
}
