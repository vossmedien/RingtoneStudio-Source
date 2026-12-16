import SwiftUI
import UIKit

extension Color {
  static let ringtoneCoral = Color(red: 1.0, green: 0.34, blue: 0.37)
  static let ringtoneCanvas = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.055, green: 0.058, blue: 0.062, alpha: 1)
        : UIColor.systemGroupedBackground
    }
  )
  static let ringtoneSurface = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(white: 0.115, alpha: 1)
        : UIColor.secondarySystemGroupedBackground
    }
  )
  static let ringtoneOpaqueSurface = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(white: 0.13, alpha: 1)
        : UIColor.secondarySystemBackground
    }
  )
  static let ringtoneWaveformCanvas = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(white: 0.025, alpha: 1)
        : UIColor(white: 0.965, alpha: 1)
    }
  )
  static let ringtoneWaveform = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(white: 1, alpha: 0.58)
        : UIColor(white: 0, alpha: 0.46)
    }
  )
}

struct RingtoneSurfaceModifier: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    content
      .background(
        reduceTransparency ? Color.ringtoneOpaqueSurface : .ringtoneSurface,
        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .stroke(
            Color.primary.opacity(contrast == .increased ? 0.34 : 0.11),
            lineWidth: contrast == .increased ? 2 : 1
          )
      }
  }
}

extension View {
  func ringtoneSurface() -> some View {
    modifier(RingtoneSurfaceModifier())
  }
}
