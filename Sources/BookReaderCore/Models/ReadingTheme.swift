import SwiftUI

/// Explicit alias to `SwiftUI.State` property wrapper so the package builds cleanly
/// with both Xcode and standalone macOS Command Line Tools (which omit `SwiftUIMacros`).
typealias ViewState<Value> = SwiftUI.State<Value>

#if os(macOS)
import AppKit
public typealias PlatformColor = NSColor
public typealias PlatformImage = NSImage
#elseif os(iOS)
import UIKit
public typealias PlatformColor = UIColor
public typealias PlatformImage = UIImage
#endif

public enum ReadingTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case light
    case sepia
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .sepia: return "Sepia"
        case .dark: return "Dark"
        }
    }

    public var iconName: String {
        switch self {
        case .light: return "sun.max.fill"
        case .sepia: return "book.pages.fill"
        case .dark: return "moon.fill"
        }
    }

    public var preferredColorScheme: ColorScheme {
        switch self {
        case .light, .sepia: return .light
        case .dark: return .dark
        }
    }

    public var canvasBackgroundColor: Color {
        switch self {
        case .light: return Color(red: 0.94, green: 0.94, blue: 0.95)
        case .sepia: return Color(red: 0.91, green: 0.87, blue: 0.78)
        case .dark: return Color(red: 0.10, green: 0.10, blue: 0.12)
        }
    }

    public var chromeBackgroundColor: Color {
        switch self {
        case .light: return Color(red: 0.98, green: 0.98, blue: 0.99)
        case .sepia: return Color(red: 0.96, green: 0.93, blue: 0.86)
        case .dark: return Color(red: 0.13, green: 0.13, blue: 0.15)
        }
    }

    public var primaryTextColor: Color {
        switch self {
        case .light: return Color(red: 0.10, green: 0.10, blue: 0.12)
        case .sepia: return Color(red: 0.24, green: 0.18, blue: 0.12)
        case .dark: return Color(red: 0.93, green: 0.93, blue: 0.95)
        }
    }

    public var secondaryTextColor: Color {
        switch self {
        case .light: return Color(red: 0.42, green: 0.42, blue: 0.46)
        case .sepia: return Color(red: 0.46, green: 0.38, blue: 0.28)
        case .dark: return Color(red: 0.64, green: 0.64, blue: 0.69)
        }
    }

    public var accentColor: Color {
        switch self {
        case .light: return Color.accentColor
        case .sepia: return Color(red: 0.65, green: 0.36, blue: 0.16)
        case .dark: return Color(red: 0.42, green: 0.70, blue: 1.0)
        }
    }

    public var swatchColor: Color {
        switch self {
        case .light: return Color.white
        case .sepia: return Color(red: 0.95, green: 0.90, blue: 0.79)
        case .dark: return Color(red: 0.14, green: 0.14, blue: 0.17)
        }
    }

    public var pdfViewBackgroundPlatformColor: PlatformColor {
        switch self {
        case .light:
            return PlatformColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1.0)
        case .sepia:
            return PlatformColor(red: 0.91, green: 0.87, blue: 0.78, alpha: 1.0)
        case .dark:
            // When the PDF view is color-inverted in Dark mode, light gray inverts cleanly to dark charcoal.
            return PlatformColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
        }
    }

    public var pdfHighlightPlatformColor: PlatformColor {
        switch self {
        case .light:
            return PlatformColor(red: 1.0, green: 0.85, blue: 0.25, alpha: 0.42)
        case .sepia:
            return PlatformColor(red: 0.96, green: 0.70, blue: 0.25, alpha: 0.42)
        case .dark:
            return PlatformColor(red: 0.30, green: 0.65, blue: 1.0, alpha: 0.38)
        }
    }

    public var pdfInvertedDarkHighlightPlatformColor: PlatformColor {
        // After .colorInvert() + .hueRotation(180°), warm amber inverts cleanly to a readable blue/amber glow.
        return PlatformColor(red: 0.22, green: 0.50, blue: 0.95, alpha: 0.45)
    }
}
