import SwiftUI

@main
@MainActor
struct RingtoneStudioApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let container = AppContainer()

  var body: some Scene {
    Window("Ringtone Studio", id: "editor") {
      if let model = container.model {
        EditorWindowView(model: model)
          .task {
            appDelegate.model = model
            #if DEBUG
              await HardwareProbe.runIfRequested()
            #endif
          }
      } else {
        StartupFailureView(message: container.startupError ?? "Unbekannter Startfehler")
      }
    }
    .defaultSize(width: 1_080, height: 720)
    .windowResizability(.contentMinSize)
    .windowToolbarStyle(.unified)
    .commands {
      if let model = container.model {
        RingtoneStudioCommands(model: model)
      }
    }
  }
}

private struct StartupFailureView: View {
  let message: String

  var body: some View {
    ContentUnavailableView(
      "Ringtone Studio konnte nicht starten",
      systemImage: "exclamationmark.triangle",
      description: Text(message)
    )
    .frame(minWidth: 620, minHeight: 420)
  }
}
