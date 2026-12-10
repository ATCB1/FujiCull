import AppKit
import SwiftUI

/// Explicit property-wrapper alias to `SwiftUI.State<Value>` so standalone Command Line Tools
/// `swift build` compiles cleanly on macOS SDKs where the `@State` macro shadows the property wrapper.
public typealias ViewState<Value> = SwiftUI.State<Value>

/// Strictly neutral dark grey colour palette designed never to bias colour judgement.
public enum CullTheme {
    // Neutral surfaces (#1E1E1E canvas / #262626 chrome)
    public static let canvasBackgroundHex: UInt32 = 0x1E1E1E
    public static let surfaceBackgroundHex: UInt32 = 0x262626

    public static let canvasBackground = Color(red: 30.0 / 255.0, green: 30.0 / 255.0, blue: 30.0 / 255.0)
    public static let surfaceBackground = Color(red: 38.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
    public static let elevatedSurface = Color(red: 48.0 / 255.0, green: 48.0 / 255.0, blue: 48.0 / 255.0)
    public static let controlHover = Color(red: 58.0 / 255.0, green: 58.0 / 255.0, blue: 58.0 / 255.0)
    public static let controlActive = Color(red: 72.0 / 255.0, green: 72.0 / 255.0, blue: 72.0 / 255.0)
    public static let hairlineBorder = Color(red: 56.0 / 255.0, green: 56.0 / 255.0, blue: 56.0 / 255.0)
    public static let strongBorder = Color(red: 82.0 / 255.0, green: 82.0 / 255.0, blue: 82.0 / 255.0)

    public static let primaryText = Color(white: 0.90)
    public static let secondaryText = Color(white: 0.64)
    public static let mutedText = Color(white: 0.46)

    public static let nsCanvasBackground = NSColor(srgbRed: 30.0 / 255.0, green: 30.0 / 255.0, blue: 30.0 / 255.0, alpha: 1.0)
    public static let nsSurfaceBackground = NSColor(srgbRed: 38.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0)
}
