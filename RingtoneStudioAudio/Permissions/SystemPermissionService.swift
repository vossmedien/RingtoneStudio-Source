@preconcurrency import AVFoundation
import AppKit
import Foundation
import RingtoneStudioCore

public actor SystemPermissionService: PermissionProviding {
  private let defaults: UserDefaults
  private let screenRequestKey = "didRequestScreenCapturePermission"

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func status(for kind: PermissionKind) async -> PermissionState {
    switch kind {
    case .microphone:
      switch AVAudioApplication.shared.recordPermission {
      case .granted: return PermissionState.granted
      case .undetermined: return PermissionState.notDetermined
      case .denied: return PermissionState.denied
      @unknown default: return PermissionState.restricted
      }
    case .screenCapture:
      return .pickerMediated
    }
  }

  public func request(_ kind: PermissionKind) async -> PermissionState {
    switch kind {
    case .microphone:
      let granted = await Self.requestMicrophoneAccess()
      return granted ? .granted : .denied
    case .screenCapture:
      defaults.set(true, forKey: screenRequestKey)
      return .pickerMediated
    }
  }

  public func openSystemSettings(for kind: PermissionKind) async {
    let path: String
    switch kind {
    case .microphone:
      path = "Privacy_Microphone"
    case .screenCapture:
      path = "Privacy_ScreenCapture"
    }
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(path)")
    else { return }
    _ = await MainActor.run {
      NSWorkspace.shared.open(url)
    }
  }

  @MainActor
  private static func requestMicrophoneAccess() async -> Bool {
    await AVAudioApplication.requestRecordPermission()
  }

}
