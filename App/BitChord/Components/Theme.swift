import BitChordCore
import SwiftUI

// Ports ui/theme/Theme.kt. Android shipped SF Pro Display and hand-picked colours to look like
// Apple Music; on iOS the system font and semantic colours are that look already, so the palette
// only names the few values the app draws that iOS has no semantic colour for.

enum AppTheme {
    /// Apple Music's red, kept for the spots that want it whatever the theme (Replay's rank badge).
    static let accentRed = Color(red: 0xFA / 255, green: 0x2D / 255, blue: 0x48 / 255)

    /// Darker red for white text on filled controls.
    static let prominentAction = Color(red: 0.70, green: 0.03, blue: 0.16)

    /// The page gutter every shelf and row lines up on (Android's `PAGE_GUTTER`).
    static let gutter: CGFloat = 16
    /// Thumbnail corner shared by rows, the mini player and cards (Android's 8 dp).
    static let artCorner: CGFloat = 8
    /// The floating bars never run wider than this on an iPad or in landscape
    /// (Android's `FLOATING_BAR_MAX_WIDTH`).
    static let floatingBarMaxWidth: CGFloat = 640

    /// Scales muted foreground opacities up to at least `0.85` under Increase Contrast.
    static func foregroundOpacity(_ base: Double, contrast: ColorSchemeContrast) -> Double {
        contrast == .increased ? max(base, 0.85) : base
    }

    /// Returns a hairline border stroke suited to standard or increased-contrast mode.
    static func borderStroke(_ base: Color, contrast: ColorSchemeContrast) -> (color: Color, width: CGFloat) {
        contrast == .increased ? (Color.primary.opacity(0.45), 1.0) : (base, 0.5)
    }

    /// Dynamic-Type-backed typography — follows the user's preferred text size automatically.
    enum Typeface {
        static let display = Font.largeTitle.weight(.heavy)
        static let headlineLarge = Font.title.weight(.heavy)
        static let headline = Font.title2.weight(.bold)
        static let titleLarge = Font.title3.weight(.bold)
        static let title = Font.headline.weight(.semibold)
        static let body = Font.body
        static let bodySmall = Font.subheadline
        static let label = Font.caption.weight(.semibold)
        static let labelSmall = Font.caption2.weight(.semibold)
    }
}

extension ThemeMode {
    /// The colour scheme to force on the window: nil follows the system (Android's
    /// `isSystemInDarkTheme()` under `ThemeMode.SYSTEM`).
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// The UIKit style the same choice maps onto, for windows SwiftUI doesn't own (the sign-in
    /// web view, share sheets).
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}
