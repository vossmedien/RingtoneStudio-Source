import AppKit
import RingtoneStudioCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var model: EditorViewModel? {
    didSet { ProjectLifecycleCoordinator.shared.model = model }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    #if DEBUG
      if let dark = UITestEnvironmentFlags.requestedDarkAppearance {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApplication.shared.appearance = appearance
        NSApplication.shared.windows.forEach { $0.appearance = appearance }
      }
    #endif
    NSWorkspace.shared.notificationCenter.addObserver(
      self,
      selector: #selector(workspaceWillSleep),
      name: NSWorkspace.willSleepNotification,
      object: nil
    )
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return .terminateNow }
    #endif
    return ProjectLifecycleCoordinator.shared.applicationShouldTerminate(sender)
  }

  func applicationWillTerminate(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }

  @objc private func workspaceWillSleep() {
    model?.suspendActiveRecording(
      reason:
        "Der Mac wechselt in den Ruhezustand. Bereits aufgezeichnetes Material bleibt erhalten."
    )
  }
}

enum ProjectLifecycleDestination: Sendable {
  case closeWindow
  case terminateApplication
}

enum ProjectLifecycleDecision: Sendable {
  case export
  case discard
  case cancel
}

/// Serializes every destructive window/application transition through one
/// exactly-once decision and completion path.
@MainActor
final class ProjectLifecycleCoordinator {
  typealias DecisionProvider = @MainActor (NSWindow?) async -> ProjectLifecycleDecision
  typealias DestinationProvider = @MainActor (ExportFileType, String) async -> URL?

  static let shared = ProjectLifecycleCoordinator()

  weak var model: EditorViewModel?

  private let decisionProvider: DecisionProvider
  private let destinationProvider: DestinationProvider
  private var activeTask: Task<Void, Never>?
  private weak var pendingWindow: NSWindow?
  private weak var pendingApplication: NSApplication?
  private var windowCloseBypass: Set<ObjectIdentifier> = []
  private var applicationTerminationBypass = false

  init(
    decisionProvider: @escaping DecisionProvider = ProjectLifecycleCoordinator.presentDecision,
    destinationProvider: @escaping DestinationProvider = { fileType, suggestedName in
      await SavePanelBridge.chooseDestination(fileType: fileType, suggestedName: suggestedName)
    }
  ) {
    self.decisionProvider = decisionProvider
    self.destinationProvider = destinationProvider
  }

  func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
    if applicationTerminationBypass { return .terminateNow }
    guard let model, model.requiresApplicationTerminationCoordination else {
      return .terminateNow
    }
    pendingApplication = application
    beginCoordination(
      for: model,
      presentingWindow: application.keyWindow ?? application.windows.first(where: \.isVisible)
    )
    return .terminateLater
  }

  func windowShouldClose(_ window: NSWindow) -> Bool {
    if applicationTerminationBypass { return true }
    let identifier = ObjectIdentifier(window)
    if windowCloseBypass.remove(identifier) != nil { return true }
    guard let model, model.requiresWindowCloseCoordination else { return true }
    pendingWindow = window
    beginCoordination(for: model, presentingWindow: window)
    return false
  }

  /// Exposed internally so app-hosted tests can exercise the exact production
  /// decision flow without showing AppKit panels.
  func resolveTransition(
    for model: EditorViewModel,
    destination: ProjectLifecycleDestination,
    presentingWindow: NSWindow? = nil
  ) async -> Bool {
    model.cancelPendingProjectAction()

    if !model.requiresLifecycleDecision {
      switch destination {
      case .closeWindow:
        return await model.discardProjectForLifecycleTransition()
      case .terminateApplication:
        await model.cancelTransientWorkForTermination()
        return true
      }
    }

    switch await decisionProvider(presentingWindow) {
    case .cancel:
      return false
    case .discard:
      return await model.discardProjectForLifecycleTransition()
    case .export:
      let exported: Bool
      if model.isExporting {
        exported = await model.waitForCurrentExportForLifecycle()
      } else if model.isLastExportCurrent, !model.dirtyState.isDirty, !model.hasActiveRecordingWork {
        exported = true
      } else {
        guard await model.prepareCurrentMaterialForLifecycleExport() else { return false }
        guard
          let url = await destinationProvider(.ringtone, model.suggestedExportName)
        else { return false }
        exported = await model.exportAndWaitForLifecycle(to: url, as: .ringtone)
      }
      guard exported else { return false }
      if destination == .closeWindow {
        return await model.discardProjectForLifecycleTransition()
      }
      await model.cancelTransientWorkForTermination()
      return true
    }
  }

  private func beginCoordination(
    for model: EditorViewModel,
    presentingWindow: NSWindow?
  ) {
    guard activeTask == nil else { return }
    let initialDestination: ProjectLifecycleDestination =
      pendingApplication == nil ? .closeWindow : .terminateApplication
    activeTask = Task { [self, model, weak presentingWindow] in
      let succeeded = await resolveTransition(
        for: model,
        destination: initialDestination,
        presentingWindow: presentingWindow
      )
      finishCoordination(succeeded: succeeded)
    }
  }

  private func finishCoordination(succeeded: Bool) {
    activeTask = nil
    let application = pendingApplication
    let window = pendingWindow
    pendingApplication = nil
    pendingWindow = nil

    if let application {
      applicationTerminationBypass = succeeded
      application.reply(toApplicationShouldTerminate: succeeded)
      return
    }
    guard succeeded, let window else { return }
    windowCloseBypass.insert(ObjectIdentifier(window))
    window.performClose(nil)
  }

  private static func presentDecision(
    presentingWindow: NSWindow?
  ) async -> ProjectLifecycleDecision {
    let alert = NSAlert()
    alert.messageText = "Ungesicherte Änderungen"
    alert.informativeText =
      "Die aktuelle Auswahl wurde seit dem letzten Export geändert. Exportiere sie, verwirf die Änderungen oder bleibe im Projekt."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Exportieren …")
    alert.addButton(withTitle: "Änderungen verwerfen")
    alert.addButton(withTitle: "Abbrechen")
    alert.buttons[1].hasDestructiveAction = true

    let response: NSApplication.ModalResponse
    if let presentingWindow, presentingWindow.attachedSheet == nil {
      response = await withCheckedContinuation { continuation in
        alert.beginSheetModal(for: presentingWindow) { continuation.resume(returning: $0) }
      }
    } else {
      response = alert.runModal()
    }
    switch response {
    case .alertFirstButtonReturn: return .export
    case .alertSecondButtonReturn: return .discard
    default: return .cancel
    }
  }
}
