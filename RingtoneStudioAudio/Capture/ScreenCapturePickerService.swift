import Foundation
@preconcurrency import ScreenCaptureKit

@MainActor
public final class ScreenCapturePickerService: NSObject, SCContentSharingPickerObserver,
  @unchecked Sendable
{
  private var continuation: CheckedContinuation<SCContentFilter, Error>?

  public override init() {
    super.init()
    let picker = SCContentSharingPicker.shared
    var configuration = SCContentSharingPickerConfiguration()
    configuration.allowedPickerModes = [.singleDisplay]
    configuration.allowsChangingSelectedContent = false
    configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
    picker.defaultConfiguration = configuration
    picker.add(self)
  }

  public func chooseDisplay() async throws -> SCContentFilter {
    guard continuation == nil else { throw CaptureError.alreadyRunning }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        let picker = SCContentSharingPicker.shared
        picker.isActive = true
        picker.present(using: .display)
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.finish(throwing: CancellationError())
      }
    }
  }

  nonisolated public func contentSharingPicker(
    _ picker: SCContentSharingPicker,
    didCancelFor stream: SCStream?
  ) {
    Task { @MainActor [weak self] in
      self?.finish(throwing: CancellationError())
    }
  }

  nonisolated public func contentSharingPicker(
    _ picker: SCContentSharingPicker,
    didUpdateWith filter: SCContentFilter,
    for stream: SCStream?
  ) {
    Task { @MainActor [weak self] in
      self?.finish(returning: filter)
    }
  }

  nonisolated public func contentSharingPickerStartDidFailWithError(_ error: any Error) {
    let message = error.localizedDescription
    Task { @MainActor [weak self] in
      self?.finish(throwing: CaptureError.screenCapture(message))
    }
  }

  private func finish(returning filter: SCContentFilter) {
    guard let continuation else { return }
    self.continuation = nil
    SCContentSharingPicker.shared.isActive = false
    continuation.resume(returning: filter)
  }

  private func finish(throwing error: any Error) {
    guard let continuation else { return }
    self.continuation = nil
    SCContentSharingPicker.shared.isActive = false
    continuation.resume(throwing: error)
  }
}
