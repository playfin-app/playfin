import AppKit
import SwiftUI

/// User-selectable interface appearance for Playfin (applied live across browsing and settings windows).
enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return tr("System")
        case .light: return tr("Light")
        case .dark: return tr("Dark")
        }
    }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Cinema Pure design system: a single source for adaptive Dark (OLED) and Light (Daylight Glass)
/// surfaces, Liquid Glass tokens, spacing, radii and animations so every screen stays visually coherent.
enum Theme {
    enum Colors {
        /// Dynamic window & page canvas color matching the active appearance.
        static let backgroundNS = dynamicNSColor(
            light: NSColor(red: 0.961, green: 0.961, blue: 0.969, alpha: 1),
            dark: NSColor(red: 0.031, green: 0.031, blue: 0.039, alpha: 1)
        )

        /// Primary canvas shared by all screens (OLED black in Dark mode, Apple neutral light in Light mode).
        static let background = Color(nsColor: backgroundNS)
        /// Subtle elevated surface for cards, fields and resting pills.
        static let surface = adaptive(
            light: NSColor.black.withAlphaComponent(0.055),
            dark: NSColor.white.withAlphaComponent(0.06)
        )
        /// Soft hovered surface fill.
        static let surfaceHover = adaptive(
            light: NSColor.black.withAlphaComponent(0.095),
            dark: NSColor.white.withAlphaComponent(0.11)
        )
        /// Active selection fill inside floating nav pills and filter toolbars.
        static let surfaceSelected = adaptive(
            light: NSColor.white.withAlphaComponent(0.95),
            dark: NSColor.white.withAlphaComponent(0.22)
        )
        /// Subtle translucent tint layered over `.ultraThinMaterial` for luminous Liquid Glass controls.
        static let glassTint = adaptive(
            light: NSColor.white.withAlphaComponent(0.55),
            dark: NSColor.white.withAlphaComponent(0.06)
        )
        /// Specular top-lit border around frosted glass capsules, circles and panels.
        static let glassBorder = adaptive(
            light: NSColor.black.withAlphaComponent(0.12),
            dark: NSColor.white.withAlphaComponent(0.22)
        )
        /// Subtle hairline border for resting non-glass cards.
        static let hairline = adaptive(
            light: NSColor.black.withAlphaComponent(0.10),
            dark: NSColor.white.withAlphaComponent(0.08)
        )
        /// Monochrome primary accent (prominent buttons, active indicators, selection).
        static let accent = adaptive(
            light: NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1),
            dark: NSColor.white
        )
        /// Contrasting foreground drawn on top of `accent`.
        static let accentForeground = adaptive(
            light: NSColor.white,
            dark: NSColor.black
        )
        /// Kept for subtle secondary highlights when needed.
        static let accentSecondary = adaptive(
            light: NSColor.black.withAlphaComponent(0.68),
            dark: NSColor.white.withAlphaComponent(0.72)
        )
        /// Users' rating star (restrained warm gold on detail pages).
        static let rating = adaptive(
            light: NSColor(red: 0.82, green: 0.56, blue: 0.04, alpha: 1),
            dark: NSColor(red: 1.0, green: 0.80, blue: 0.30, alpha: 1)
        )
        static let textPrimary = adaptive(
            light: NSColor(red: 0.086, green: 0.086, blue: 0.094, alpha: 1),
            dark: NSColor.white
        )
        static let textSecondary = adaptive(
            light: NSColor.black.withAlphaComponent(0.56),
            dark: NSColor.white.withAlphaComponent(0.65)
        )
        static let textTertiary = adaptive(
            light: NSColor.black.withAlphaComponent(0.38),
            dark: NSColor.white.withAlphaComponent(0.42)
        )
        static let watched = accent
        static let favorite = adaptive(
            light: NSColor(red: 0.92, green: 0.22, blue: 0.38, alpha: 1),
            dark: NSColor(red: 1.0, green: 0.32, blue: 0.48, alpha: 1)
        )
        static let error = adaptive(
            light: NSColor(red: 0.84, green: 0.20, blue: 0.20, alpha: 1),
            dark: NSColor(red: 1.0, green: 0.34, blue: 0.34, alpha: 1)
        )
        static let warning = adaptive(
            light: NSColor(red: 0.82, green: 0.48, blue: 0.06, alpha: 1),
            dark: NSColor(red: 1.0, green: 0.68, blue: 0.28, alpha: 1)
        )
        static let reachable = adaptive(
            light: NSColor(red: 0.14, green: 0.64, blue: 0.32, alpha: 1),
            dark: NSColor(red: 0.28, green: 0.84, blue: 0.48, alpha: 1)
        )
        static let unreachable = error
        static let checking = adaptive(
            light: NSColor.black.withAlphaComponent(0.35),
            dark: NSColor.white.withAlphaComponent(0.45)
        )

        private static func dynamicNSColor(light: NSColor, dark: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            }
        }

        private static func adaptive(light: NSColor, dark: NSColor) -> Color {
            Color(nsColor: dynamicNSColor(light: light, dark: dark))
        }
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 16
        static let lg: CGFloat = 24
        static let xl: CGFloat = 40
        /// Horizontal margin of the main screens.
        static let screenMargin: CGFloat = 48
        /// Top clearance beneath the floating Liquid Glass navigation pill.
        static let floatingNavTopInset: CGFloat = 82
        /// Generous top clearance for SearchView so the search bar sits cleanly beneath the nav pill.
        static let searchBarTopInset: CGFloat = 94
    }

    enum Typography {
        /// Title of the large home visual (when there is no logo).
        static let hero = Font.system(size: 42, weight: .bold)
        /// Title of a detail page.
        static let detail = Font.system(size: 42, weight: .bold)
        /// Title of a row or a section (Apple TV proportion).
        static let section = Font.system(size: 17.5, weight: .semibold)
    }

    /// Card sizes calibrated to Apple TV macOS proportions (2:3 posters, 16:9 thumbnails).
    enum Layout {
        static let posterWidth: CGFloat = 178
        static let continueWidth: CGFloat = 300
    }

    enum Radius {
        static let small: CGFloat = 8
        static let card: CGFloat = 12
        static let panel: CGFloat = 22
    }

    /// Shared durations and curves: the same gestures feel the same everywhere.
    ///
    /// Springs, as in Apple's apps: they start fast, settle softly, and an interrupted animation (hovering
    /// across several cards, a quick second click) carries on from its current speed instead of jumping.
    /// With "Reduce motion" (System Settings › Accessibility › Display), every one becomes a short fade
    /// curve, and the panels only fade (no zoom).
    @MainActor
    enum Motion {
        /// Card and button reactions under the pointer.
        static var hover: Animation { reduced(0.15) ?? .snappy(duration: 0.2) }
        /// Most changes of state: pages of a menu, rows, filters, banners.
        static var standard: Animation { reduced(0.2) ?? .smooth(duration: 0.3) }
        /// Page changes in the main window: a page opening or closing, another section.
        static var page: Animation { reduced(0.2) ?? .smooth(duration: 0.3) }
        /// Images that arrive (cross-fade from the BlurHash).
        static var fade: Animation { reduced(0.2) ?? .smooth(duration: 0.35) }
        /// Slow changes of the home banner.
        static var hero: Animation { reduced(0.3) ?? .smooth(duration: 0.8) }
        /// Player controls appearing or hiding.
        static var controls: Animation { reduced(0.15) ?? .smooth(duration: 0.25) }
        /// Panels that open over the player ("Stream details", subtitle settings).
        static var panel: Animation { reduced(0.15) ?? .snappy(duration: 0.3) }
        /// Centre icon of the player (play, pause, jump): quick in, softer out.
        static var splashIn: Animation { reduced(0.1) ?? .snappy(duration: 0.15) }
        static var splashOut: Animation { reduced(0.2) ?? .smooth(duration: 0.35) }

        /// Panels grow slightly while they appear, like Apple's popovers and sheets.
        static var panelTransition: AnyTransition {
            reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
        }

        /// Duration of the window fades (picture in picture, player closing).
        static var windowFade: TimeInterval { reduceMotion ? 0.1 : 0.25 }
        /// The window gliding into or out of picture in picture.
        static var pictureInPictureResize: TimeInterval { 0.4 }
        /// The video fading in once its first frame is decoded (black before: no sudden picture during the opening).
        static var videoReveal: TimeInterval { reduceMotion ? 0.15 : 0.35 }
        /// Player opening: a plain fade, a little slower than the closing one.
        static var windowOpenFade: TimeInterval { reduceMotion ? 0.15 : 0.4 }

        static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

        private static func reduced(_ duration: Double) -> Animation? {
            reduceMotion ? .easeInOut(duration: duration) : nil
        }

        static let controlsHideDelay: Duration = .seconds(3)
    }
}
