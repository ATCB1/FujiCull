import SwiftUI

public struct ShortcutsPopoverView: View {
    public let appearanceMode: AppAppearanceMode

    public init(appearanceMode: AppAppearanceMode = .dark) {
        self.appearanceMode = appearanceMode
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard Shortcuts")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)

            shortcutSection("Staged Flagging (No Disk Writes)", items: [
                ("1", "Keep RAW Only (trash JPEG on execute)"),
                ("2", "Keep JPEG Final (move to FINAL, trash RAW)"),
                ("3", "Keep Both (keep RAW + mirrored EDITING/jpegs/ copy)"),
                ("4", "Discard Shot (trash both RAW & JPEG)"),
                ("5", "Keep JPEG Misc (3–4 MB smart export to misc/)"),
                ("6", "Keep RAW Misc (convert RAW → 3–4 MB JPEG in misc/)"),
                ("0 / Delete", "Clear Flag (reset to Unreviewed)"),
                ("⌘Z / ⇧⌘Z", "Undo / Redo last flag change"),
                ("⌥⌘Z", "Undo the last Execute (puts files back)")
            ])

            shortcutSection("Viewer, Gallery & Compare Modes", items: [
                ("G", "Toggle Full-Window Gallery View"),
                ("Enter", "Open selected Gallery photo in Viewer"),
                ("Q / W / E / R", "RAW Only / JPEG Only / Split / Wipe"),
                ("V", "Cycle viewer modes"),
                ("T", "Toggle Side-by-Side / Top-Bottom split"),
                ("M", "Toggle Mirror / Sync Zoom & Pan"),
                ("L", "Toggle Native RAW Lens Corrections"),
                ("I", "Toggle EXIF & Fujifilm Metadata Inspector"),
                ("B", "Toggle Bottom Filmstrip (Cull & Library)"),
                ("F", "Maximize Viewer in App (hides all chrome)"),
                ("⇧F / ⌃⌘F", "Full Screen on Mac (native edge-to-edge)")
            ])

            shortcutSection("Navigation & Zoom", items: [
                ("← / →", "Previous / Next photo"),
                ("Z / Double-Click", "Toggle Fit-to-View ↔ 100% (1:1)"),
                ("+ / -", "Zoom in / out"),
                ("Pinch / ⌥+Scroll", "Smooth zoom toward cursor"),
                ("Click-Drag / Scroll", "Pan when zoomed in"),
                ("⌘L", "Switch between Culling & Final Photo Library"),
                ("⌘R", "Refresh Folders & Library (or SD Cards in Importer)"),
                ("Esc", "Exit Search Focus / Full Screen / Lightbox"),
                ("⌘I", "Import from SD Card / Folder (Resizable Window)"),
                ("⌘O / ⌘,", "Open shoot folder / Settings & Preferences")
            ])
        }
        .padding(16)
        .frame(width: 370)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func shortcutSection(_ title: String, items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CullTheme.secondaryText)

            ForEach(items, id: \.0) { key, desc in
                HStack(spacing: 8) {
                    Text(key)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(minWidth: 88, alignment: .center)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(CullTheme.canvasBackground)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                )
                        )

                    Text(desc)
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                    Spacer()
                }
            }
        }
    }
}
