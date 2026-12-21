import SwiftUI

/// Compact toolbar popover to adjust the neutral greyscale canvas background behind images
/// from pure black (#000000) through neutral greys to white (#FFFFFF) in both Light & Dark modes.
public struct CanvasBackgroundPopoverView: View {
    @Binding public var luminance: Double
    public let appearanceMode: AppAppearanceMode

    private struct Preset: Identifiable {
        let id: String
        let label: String
        let value: Double
    }

    private let presets: [Preset] = [
        Preset(id: "black", label: "Black", value: 0.0),
        Preset(id: "dark", label: "Dark", value: 30.0 / 255.0),
        Preset(id: "mid", label: "Mid Grey", value: 128.0 / 255.0),
        Preset(id: "light", label: "Light", value: 228.0 / 255.0),
        Preset(id: "white", label: "White", value: 1.0)
    ]

    public init(luminance: Binding<Double>, appearanceMode: AppAppearanceMode = .dark) {
        self._luminance = luminance
        self.appearanceMode = appearanceMode
    }

    private var hexLabel: String {
        let byte = min(max(Int(round(luminance * 255.0)), 0), 255)
        return String(format: "#%02X%02X%02X", byte, byte, byte)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Canvas Background")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Spacer()
                Text(hexLabel)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
            }

            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black)
                    .frame(width: 14, height: 14)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(CullTheme.hairlineBorder, lineWidth: 1))

                Slider(value: $luminance, in: 0.0...1.0)
                    .accessibilityLabel("Viewer background brightness")
                    .controlSize(.small)

                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(CullTheme.hairlineBorder, lineWidth: 1))
            }

            HStack(spacing: 5) {
                ForEach(presets) { preset in
                    let isActive = abs(luminance - preset.value) < 0.02
                    Button {
                        luminance = preset.value
                    } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color(white: preset.value))
                                .frame(height: 18)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(isActive ? CullTheme.primaryText : CullTheme.hairlineBorder, lineWidth: isActive ? 1.5 : 1)
                                )
                            Text(preset.label)
                                .font(.system(size: 9, weight: isActive ? .semibold : .regular))
                                .foregroundStyle(isActive ? CullTheme.primaryText : CullTheme.secondaryText)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }
}
