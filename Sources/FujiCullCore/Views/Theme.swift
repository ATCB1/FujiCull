import AppKit
import SwiftUI

/// Explicit property-wrapper alias to `SwiftUI.State<Value>` so standalone Command Line Tools
/// `swift build` compiles cleanly on macOS SDKs where the `@State` macro shadows the property wrapper.
public typealias ViewState<Value> = SwiftUI.State<Value>

public enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case dark
    case light
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }
}

public enum DefaultLaunchView: String, CaseIterable, Identifiable, Codable, Sendable {
    case split
    case wipe
    case rawOnly
    case jpegOnly
    case gallery

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .split: return "Split View"
        case .wipe: return "Continuous Wipe"
        case .rawOnly: return "RAW Only"
        case .jpegOnly: return "JPEG Only"
        case .gallery: return "Gallery View"
        }
    }
}

/// Adaptive strictly-neutral greyscale colour palette (Light & Dark modes) designed never to bias colour judgement.
public enum CullTheme {
    private static func dynamicNSColor(darkWhite: CGFloat, lightWhite: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let v = isDark ? darkWhite : lightWhite
            return NSColor(srgbRed: v, green: v, blue: v, alpha: 1.0)
        }
    }

    private static func dynamicColor(darkWhite: CGFloat, lightWhite: CGFloat) -> Color {
        Color(nsColor: dynamicNSColor(darkWhite: darkWhite, lightWhite: lightWhite))
    }

    // Strictly neutral greyscale surfaces
    // Dark: #1E1E1E canvas / #262626 chrome; Light: #E4E4E4 canvas / #F2F2F2 chrome
    public static let canvasBackground = dynamicColor(darkWhite: 30.0 / 255.0, lightWhite: 228.0 / 255.0)
    public static let surfaceBackground = dynamicColor(darkWhite: 38.0 / 255.0, lightWhite: 242.0 / 255.0)
    public static let elevatedSurface = dynamicColor(darkWhite: 48.0 / 255.0, lightWhite: 232.0 / 255.0)
    public static let controlHover = dynamicColor(darkWhite: 58.0 / 255.0, lightWhite: 220.0 / 255.0)
    public static let controlActive = dynamicColor(darkWhite: 72.0 / 255.0, lightWhite: 204.0 / 255.0)
    public static let hairlineBorder = dynamicColor(darkWhite: 56.0 / 255.0, lightWhite: 206.0 / 255.0)
    public static let strongBorder = dynamicColor(darkWhite: 86.0 / 255.0, lightWhite: 168.0 / 255.0)

    public static let primaryText = dynamicColor(darkWhite: 0.90, lightWhite: 0.11)
    public static let secondaryText = dynamicColor(darkWhite: 0.64, lightWhite: 0.36)
    public static let mutedText = dynamicColor(darkWhite: 0.46, lightWhite: 0.52)

    public static let nsCanvasBackground = dynamicNSColor(darkWhite: 30.0 / 255.0, lightWhite: 228.0 / 255.0)
    public static let nsSurfaceBackground = dynamicNSColor(darkWhite: 38.0 / 255.0, lightWhite: 242.0 / 255.0)

    @MainActor
    public static func defaultCanvasLuminance(for mode: AppAppearanceMode) -> Double {
        switch mode {
        case .dark: return 30.0 / 255.0
        case .light: return 228.0 / 255.0
        case .system:
            let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? (30.0 / 255.0) : (228.0 / 255.0)
        }
    }
}
