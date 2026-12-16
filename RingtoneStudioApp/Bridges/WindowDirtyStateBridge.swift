import AppKit
import SwiftUI

struct WindowDirtyStateBridge: NSViewRepresentable {
  let isDirty: Bool

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSView {
    let view = NSView(frame: .zero)
    DispatchQueue.main.async {
      guard let window = view.window else { return }
      context.coordinator.attach(to: window)
      window.isDocumentEdited = isDirty
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async {
      guard let window = nsView.window else { return }
      context.coordinator.attach(to: window)
      window.isDocumentEdited = isDirty
    }
  }

  static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
    coordinator.detach()
  }

  @MainActor
  final class Coordinator: NSObject, NSWindowDelegate {
    private weak var window: NSWindow?
    // NSObject message forwarding is declared nonisolated. AppKit invokes window
    // delegates on the main thread; the unsafe annotation bridges only that
    // Objective-C dispatch surface while all mutation remains MainActor-bound.
    nonisolated(unsafe) private weak var forwardedDelegate: (any NSWindowDelegate)?

    func attach(to window: NSWindow) {
      guard self.window !== window || window.delegate !== self else { return }
      detach()
      self.window = window
      forwardedDelegate = window.delegate
      window.delegate = self
    }

    func detach() {
      guard let window else { return }
      if window.delegate === self {
        window.delegate = forwardedDelegate
      }
      self.window = nil
      forwardedDelegate = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
      guard ProjectLifecycleCoordinator.shared.windowShouldClose(sender) else { return false }
      return forwardedDelegate?.windowShouldClose?(sender) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
      if selector == #selector(NSWindowDelegate.windowShouldClose(_:)) { return true }
      return super.responds(to: selector) || forwardedDelegate?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
      if forwardedDelegate?.responds(to: selector) == true { return forwardedDelegate }
      return super.forwardingTarget(for: selector)
    }
  }
}
