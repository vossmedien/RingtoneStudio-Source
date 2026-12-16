#if DEBUG
  import Foundation
  import RingtoneStudioCore

  /// Deterministic visual states used only by the UI evidence suite. They render
  /// through the production SwiftUI hierarchy while keeping hardware, panels,
  /// and timing out of screenshot comparisons.
  @MainActor
  enum UITestScenario: String {
    case editorStandard = "editor-standard"
    case editorHour = "editor-hour"
    case analysisLoading = "analysis-loading"
    case analysisError = "analysis-error"
    case recording
    case exportSuccess = "export-success"
    case exportStale = "export-stale"
    case recovery

    static var requested: Self? {
      let prefix = "--ui-testing-scenario="
      guard
        let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) })
      else { return nil }
      return Self(rawValue: String(argument.dropFirst(prefix.count)))
    }
  }

  extension EditorViewModel {
    /// Returns true when normal asynchronous bootstrap should be skipped.
    func applyUITestScenarioIfRequested() -> Bool {
      guard let scenario = UITestScenario.requested else { return false }
      isContentAuthorized = true
      inputDevices = [
        AudioInputDevice(
          id: 7,
          name: "Studio-Mikrofon",
          isDefault: true,
          channelCount: 2,
          nominalSampleRate: 48_000
        )
      ]
      selectedInputDeviceID = 7

      switch scenario {
      case .editorStandard:
        installVisualDocument(name: "e2e-sine-62s.wav", duration: 62.07, start: 0)
        playhead = 18.24
      case .editorHour:
        installVisualDocument(name: "Live-Set – 1 Stunde.m4a", duration: 3_600, start: 1_245)
      case .analysisLoading:
        installVisualDocument(name: "Interview – 5 Minuten.m4a", duration: 300, start: 42)
        envelope = visualEnvelope(duration: 96, sampleCount: 900)
        isAnalyzing = true
        analysisProgress = 0.32
      case .analysisError:
        installVisualDocument(name: "Beschädigte Aufnahme.m4a", duration: 184, start: 0)
        envelope = .empty
        analysisErrorMessage =
          "Die Audiodaten konnten nicht vollständig gelesen werden. Wähle die Datei erneut oder versuche es noch einmal."
      case .recording:
        let source = AudioSource.inputDevice(inputDevices[0])
        recordingState = .recording(
          RecordingSession(source: source, maximumDuration: 15 * 60)
        )
        recordingElapsed = 12.48
        liveLevel = 0.68
        liveSamples = visualSamples(count: 460)
      case .exportSuccess:
        installVisualDocument(name: "Refrain.wav", duration: 62, start: 18)
        let url = URL(fileURLWithPath: "/tmp/Refrain-iPhone.m4a")
        lastExport = ExportVerification(
          url: url,
          duration: 30,
          formatDescription: "AAC-LC / MPEG-4",
          sampleRate: 44_100,
          channelCount: 2,
          bitRate: 256_000,
          fileSize: 968_344,
          isPlayable: true
        )
        lastExportRevision = currentProjectRevision
      case .exportStale:
        installVisualDocument(name: "Refrain.wav", duration: 62, start: 18)
        lastExportIsStale = true
      case .recovery:
        let recoveredSelection = try? TimeSelection(
          start: 18,
          end: 44.5,
          sourceDuration: 62
        )
        if let recoveredSelection {
          pendingRecovery = ProjectSnapshot(
            sourceBookmark: nil,
            temporaryRecordingRelativePath: "Ungesicherte Aufnahme.caf",
            displayName: "Ungesicherte Aufnahme",
            sourceDuration: 62,
            selection: recoveredSelection,
            exportConfiguration: .standard,
            loopEnabled: true,
            savedAt: Date(timeIntervalSince1970: 1_787_900_400)
          )
          showsRecoveryPrompt = true
        }
      }
      return true
    }

    private func installVisualDocument(
      name: String,
      duration: TimeInterval,
      start: TimeInterval
    ) {
      document = AudioDocument(
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        displayName: name,
        duration: duration,
        sampleRate: 44_100,
        channelCount: 2,
        isTemporaryRecording: false
      )
      selection = try? TimeSelection(
        start: start,
        end: min(duration, start + TimeSelection.maximumDuration),
        sourceDuration: duration
      )
      playhead = selection?.start ?? 0
      envelope = visualEnvelope(duration: duration, sampleCount: 4_800)
      analysisProgress = 1
      dirtyState.markChanged()
      dirtyState.markPersisted()
    }

    private func visualEnvelope(
      duration: TimeInterval,
      sampleCount: Int
    ) -> WaveformEnvelope {
      WaveformEnvelope(
        samples: visualSamples(count: sampleCount),
        duration: duration,
        sampleRate: 44_100,
        sourceFrameCount: Int64(duration * 44_100)
      )
    }

    private func visualSamples(count: Int) -> [WaveformSample] {
      (0..<count).map { index in
        let phase = Double(index) * 0.071
        let phrase = 0.48 + 0.28 * sin(Double(index) * 0.009)
        let transient = index.isMultiple(of: 41) ? 0.25 : 0
        let peak = Float(min(0.96, 0.12 + abs(sin(phase)) * phrase + transient))
        return WaveformSample(peak: peak, rms: peak * 0.62)
      }
    }
  }
#endif
