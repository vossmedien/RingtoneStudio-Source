import SwiftUI

@main
struct RingtoneStudioIOSApp: App {
  @State private var container = IOSAppContainer()
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      Group {
        if let model = container.model {
          RingtoneStudioRootView(model: model)
            .task { await model.bootstrapIfNeeded() }
        } else {
          ContentUnavailableView(
            "Ringtone Studio konnte nicht starten",
            systemImage: "exclamationmark.triangle",
            description: Text(container.startupError ?? "Unbekannter Startfehler")
          )
        }
      }
      .tint(.ringtoneCoral)
      .onChange(of: scenePhase) { _, phase in
        guard let model = container.model else { return }
        switch phase {
        case .active:
          Task { await model.refreshDeviceCapture() }
        case .background:
          model.persistRecoveryNow()
        case .inactive:
          break
        @unknown default:
          break
        }
      }
    }
  }
}
