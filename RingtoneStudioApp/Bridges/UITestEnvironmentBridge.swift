import AppKit
import SwiftUI

enum UITestEnvironmentFlags {
  private static var arguments: [String] { ProcessInfo.processInfo.arguments }

  static var minimumWindow: Bool {
    #if DEBUG
      arguments.contains("--ui-testing-minimum-window")
    #else
      false
    #endif
  }

  static var standardWindow: Bool {
    #if DEBUG
      arguments.contains("--ui-testing-standard-window")
    #else
      false
    #endif
  }

  /// UI-Tests dürfen kein echtes AirDrop-Fenster öffnen.
  static var simulatesAirDrop: Bool {
    #if DEBUG
      arguments.contains("--ui-testing")
    #else
      false
    #endif
  }

  static var largeText: Bool {
    #if DEBUG
      arguments.contains("--ui-testing-large-text")
    #else
      false
    #endif
  }

  static var disableAnimations: Bool {
    #if DEBUG
      arguments.contains("--ui-testing-disable-animations")
    #else
      false
    #endif
  }

  static var requestedDarkAppearance: Bool? {
    #if DEBUG
      if arguments.contains("--ui-testing-dark-appearance") { return true }
      if arguments.contains("--ui-testing-light-appearance") { return false }
      guard let optionIndex = arguments.firstIndex(of: "-AppleInterfaceStyle"),
        arguments.indices.contains(optionIndex + 1)
      else { return nil }
      switch arguments[optionIndex + 1].lowercased() {
      case "dark": return true
      case "light": return false
      default: return nil
      }
    #else
      return nil
    #endif
  }

  static var preferredColorScheme: ColorScheme? {
    requestedDarkAppearance.map { $0 ? .dark : .light }
  }

  static func usesIncreasedContrast(systemValue: ColorSchemeContrast) -> Bool {
    #if DEBUG
      if arguments.contains("--ui-testing-increased-contrast") { return true }
      if arguments.contains("--ui-testing-standard-appearance") { return false }
      return systemValue == .increased
    #else
      return systemValue == .increased
    #endif
  }

  static func usesReducedTransparency(systemValue: Bool) -> Bool {
    #if DEBUG
      if arguments.contains("--ui-testing-reduce-transparency") { return true }
      if arguments.contains("--ui-testing-standard-appearance") { return false }
      return systemValue
    #else
      return systemValue
    #endif
  }
}

struct UITestEnvironmentModifier: ViewModifier {
  func body(content: Content) -> some View {
    content
      .modifier(UITestColorSchemeModifier(scheme: UITestEnvironmentFlags.preferredColorScheme))
      .modifier(UITestLargeTextModifier(enabled: UITestEnvironmentFlags.largeText))
      .modifier(
        UITestWindowSizeModifier(
          enabled: UITestEnvironmentFlags.minimumWindow
            || UITestEnvironmentFlags.standardWindow
        )
      )
      .modifier(UITestAnimationModifier(enabled: UITestEnvironmentFlags.disableAnimations))
  }
}

private struct UITestColorSchemeModifier: ViewModifier {
  let scheme: ColorScheme?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let scheme {
      content
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)
    } else {
      content
    }
  }
}

private struct UITestAnimationModifier: ViewModifier {
  let enabled: Bool

  func body(content: Content) -> some View {
    content.transaction { transaction in
      guard enabled else { return }
      transaction.animation = nil
      transaction.disablesAnimations = true
    }
  }
}

private struct UITestLargeTextModifier: ViewModifier {
  let enabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if enabled { content.environment(\.dynamicTypeSize, .accessibility2) } else { content }
  }
}

private struct UITestWindowSizeModifier: ViewModifier {
  let enabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    #if DEBUG
      if enabled { content.background(UITestWindowSizeBridge()) } else { content }
    #else
      content
    #endif
  }
}

#if DEBUG
  private struct UITestWindowSizeBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
      UITestWindowSizeView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
      (nsView as? UITestWindowSizeView)?.applyRequestedSize()
    }
  }

  private final class UITestWindowSizeView: NSView {
    private var resizeScheduled = false
    private var appliedRequestedSize: NSSize?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleRequestedSize()
    }

    override func layout() {
      super.layout()
      scheduleRequestedSize()
    }

    func scheduleRequestedSize() {
      guard window != nil, !resizeScheduled else { return }
      resizeScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.resizeScheduled = false
        self.applyRequestedSize()
      }
    }

    func applyRequestedSize() {
      guard let window else { return }
      let requestedSize =
        UITestEnvironmentFlags.minimumWindow
        ? NSSize(width: 760, height: 540)
        : NSSize(width: 1_080, height: 720)
      guard appliedRequestedSize != requestedSize else { return }
      appliedRequestedSize = requestedSize
      let currentSize = window.contentView?.bounds.size ?? .zero
      guard
        abs(currentSize.width - requestedSize.width) > 0.5
          || abs(currentSize.height - requestedSize.height) > 0.5
      else { return }
      window.setContentSize(requestedSize)
    }
  }
#endif
