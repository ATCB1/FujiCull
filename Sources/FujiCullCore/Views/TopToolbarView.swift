import SwiftUI

/// How much of the toolbar's text has to give way so that every control stays on screen.
private enum ToolbarDensity: Int, CaseIterable, Comparable {
    case roomy, compact, tight

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

private struct ToolbarDensityKey: EnvironmentKey {
    static let defaultValue = ToolbarDensity.roomy
}

private extension EnvironmentValues {
    var toolbarDensity: ToolbarDensity {
        get { self[ToolbarDensityKey.self] }
        set { self[ToolbarDensityKey.self] = newValue }
    }
}

/// Part of the toolbar that disappears once space is as short as `density`.
private struct HiddenWhenToolbar<Content: View>: View {
    @Environment(\.toolbarDensity) private var current
    let density: ToolbarDensity
    @ViewBuilder let content: Content

    init(_ density: ToolbarDensity, @ViewBuilder content: () -> Content) {
        self.density = density
        self.content = content()
    }

    var body: some View {
        if current < density { content }
    }
}

public struct TopToolbarView: View {
    @ObservedObject public var viewModel: CullingViewModel

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // The full row is wider than many windows, so drop labels until it fits instead of clipping both ends.
            ViewThatFits(in: .horizontal) {
                ForEach(ToolbarDensity.allCases, id: \.self) { density in
                    controls.environment(\.toolbarDensity, density)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            // Non-blocking background "Build Previews" progress bar with Cancel button
            if viewModel.isBuildingPreviews, let progress = viewModel.previewBuildProgress {
                Rectangle()
                    .fill(CullTheme.hairlineBorder)
                    .frame(height: 1)

                HStack(spacing: 10) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(CullTheme.secondaryText)
                    Text("Building Previews:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)

                    ProgressView(value: progress.fraction, total: 1.0)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 240)

                    Text("\(progress.completed) / \(progress.total)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)

                    Text(progress.currentFileName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CullTheme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Button("Cancel") {
                        viewModel.cancelBuildingPreviews()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(CullTheme.canvasBackground)
            }
        }
        .background(CullTheme.surfaceBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            // Left: Sidebar toggle, Folder controls, SD Card Import, Workspace Switch & active shoot breadcrumb
            HStack(spacing: 6) {
                if !viewModel.isLibraryMode && viewModel.editingRoot != nil {
                    iconButton("sidebar.left", isActive: viewModel.showEditingFolderSidebar) {
                        viewModel.toggleEditingFolderSidebar()
                    }
                    .help("Toggle Editing Folders Sidebar")
                    .accessibilityLabel("Toggle Editing Folders Sidebar")
                }

                toolbarButton(
                    title: "Folders",
                    systemImage: "folder.badge.gearshape",
                    isActive: false
                ) {
                    viewModel.showFolderSetupSheet = true
                }
                .help("Configure Editing & Final Roots and browse folders (⇧⌘F)")

                toolbarButton(
                    title: "Import",
                    systemImage: "sdcard",
                    isActive: false
                ) {
                    viewModel.requestOpenImportWindow()
                }
                .help("Import photos from SD Card or Folder into EDITING/ (⌘I)")

                // Workspace Mode Switcher: Cull vs Final Photo Library (locked to 26pt height)
                HStack(spacing: 2) {
                    workspaceSwitchButton(
                        title: "Cull",
                        systemImage: "slider.horizontal.below.rectangle",
                        isActive: !viewModel.isLibraryMode
                    ) {
                        viewModel.setLibraryMode(false)
                    }
                    .help("Switch to Culling Workspace (⌘L)")

                    workspaceSwitchButton(
                        title: "Library",
                        systemImage: "photo.on.rectangle.angled",
                        isActive: viewModel.isLibraryMode
                    ) {
                        viewModel.setLibraryMode(true)
                    }
                    .help("Browse Final Photo Library chronologically (⌘L)")
                }
                .padding(2)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
                .fixedSize(horizontal: true, vertical: true)
                .layoutPriority(2)

                if viewModel.isLibraryMode {
                    if let finalRoot = viewModel.finalRoot {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Final Photo Library")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(CullTheme.primaryText)
                                .lineLimit(1)
                            Text("\(finalRoot.lastPathComponent) · \(viewModel.libraryViewModel.allItems.count) photos")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(CullTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(minWidth: 120, idealWidth: 160, maxWidth: 260, alignment: .leading)
                        .layoutPriority(-1)
                    } else {
                        Text("Final Root not configured")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.mutedText)
                            .lineLimit(1)
                    }
                } else if viewModel.editingRoot != nil || viewModel.currentShootFolder != nil {
                    let currentPair = viewModel.currentPair
                    VStack(alignment: .leading, spacing: 1) {
                        let headerTitle: String = {
                            if let pair = currentPair, !pair.relativeFolderPath.isEmpty {
                                return pair.relativeFolderPath
                            }
                            return viewModel.activeScopeLabel
                        }()

                        Text(headerTitle)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let pair = currentPair {
                            let positionText: String = {
                                if let fIdx = viewModel.currentFilteredIndex {
                                    return "\(fIdx + 1)/\(viewModel.filteredPairs.count)"
                                } else if let allIdx = viewModel.currentAllIndex {
                                    return "\(allIdx + 1)/\(viewModel.pairs.count)"
                                }
                                return "\(viewModel.pairs.count)"
                            }()

                            HStack(spacing: 4) {
                                Text("\(pair.baseName) · \(positionText) (\(pair.pairType.badgeLabel))")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(CullTheme.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if let flag = viewModel.currentFlag {
                                    let isConfirmed = viewModel.isConfirmedKeepBoth(pair.id)
                                    Text(isConfirmed ? "BOTH ✓" : flag.shortLabel)
                                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color.white)
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(flag.badgeColor.opacity(isConfirmed ? 0.78 : 0.9))
                                        )
                                }
                            }
                        } else {
                            Text("\(viewModel.activeScopeLabel) · \(viewModel.pairs.count) shots")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(CullTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .frame(minWidth: 72, idealWidth: 100, maxWidth: 180, alignment: .leading)
                    .layoutPriority(-1)
                } else {
                    Text("Configure EDITING root")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.mutedText)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
            }

            Spacer(minLength: 4)

            // Center: Culling Viewer Controls (hidden when browsing Final Photo Library)
            if !viewModel.isLibraryMode {
            HStack(spacing: 5) {
                // Lightweight Editing Media Filter (`All` vs `JPEGs` in EDITING/jpegs/)
                HStack(spacing: 2) {
                    ForEach(EditingMediaFilter.allCases) { mediaFilter in
                        let active = viewModel.editingMediaFilter == mediaFilter
                        Button {
                            viewModel.setEditingMediaFilter(mediaFilter)
                        } label: {
                            Text(mediaFilter.title)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: true)
                                .foregroundStyle(active ? CullTheme.primaryText : CullTheme.secondaryText)
                                .padding(.horizontal, 6)
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(active ? CullTheme.controlActive : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
                .fixedSize(horizontal: true, vertical: true)
                .help("Filter Editing workspace: show All shots or only shots with a companion JPEG in EDITING/jpegs/")

                toolbarButton(
                    title: "Gallery",
                    systemImage: "square.grid.2x2",
                    isActive: viewModel.isGalleryMode
                ) {
                    viewModel.toggleGalleryMode()
                }
                .help("Toggle Full-Window Gallery View (G)")

                // Uniform single-line segmented mode switcher (fixed height matching adjacent toolbar controls)
                HStack(spacing: 2) {
                    ForEach(ViewerMode.allCases) { mode in
                        let modeActive = !viewModel.isGalleryMode && viewModel.viewerMode == mode
                        Button {
                            if viewModel.isGalleryMode {
                                viewModel.isGalleryMode = false
                                viewModel.loadImagesForCurrentPair()
                            }
                            viewModel.setViewerMode(mode)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 10))
                                HiddenWhenToolbar(.tight) {
                                    Text(mode.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: true)
                            .foregroundStyle(modeActive ? CullTheme.primaryText : CullTheme.secondaryText)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(modeActive ? CullTheme.controlActive : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("\(mode.fullTitle) (\(mode.shortcutKey))")
                        .accessibilityLabel(mode.fullTitle)
                    }
                }
                .padding(2)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
                .fixedSize(horizontal: true, vertical: true)
                .layoutPriority(2)

                iconButton(viewModel.splitOrientation.symbolName) {
                    viewModel.toggleSplitOrientation()
                }
                .help("Toggle Split Orientation: \(viewModel.splitOrientation.title) (T)")
                .accessibilityLabel("Split orientation, \(viewModel.splitOrientation.title)")
                .disabled(viewModel.viewerMode != .split && viewModel.viewerMode != .wipe)
                .opacity((viewModel.viewerMode == .split || viewModel.viewerMode == .wipe) ? 1.0 : 0.45)

                toolbarButton(
                    title: "Sync",
                    systemImage: "link",
                    isActive: viewModel.isMirrorZoomPanEnabled
                ) {
                    viewModel.toggleMirrorZoomPan()
                }
                .help("Mirror / Sync Zoom & Pan across panes (M)")

                toolbarButton(
                    title: "Lens",
                    systemImage: "camera.metering.center.weighted",
                    isActive: viewModel.lensCorrectionEnabled
                ) {
                    viewModel.toggleLensCorrection()
                }
                .help(lensHelpText)

                iconButton("circle.lefthalf.filled", isActive: viewModel.showBackgroundPopover) {
                    viewModel.showBackgroundPopover.toggle()
                }
                .popover(isPresented: $viewModel.showBackgroundPopover, arrowEdge: .bottom) {
                    CanvasBackgroundPopoverView(
                        luminance: Binding(
                            get: { viewModel.canvasBackgroundLuminance },
                            set: { viewModel.setCanvasBackgroundLuminance($0) }
                        ),
                        appearanceMode: viewModel.appearanceMode
                    )
                }
                .help("Adjust Canvas Background Brightness (#000000 – #FFFFFF)")
                .accessibilityLabel("Viewer background brightness")

                // Zoom Controls
                HStack(spacing: 2) {
                    compactIconButton("minus") { viewModel.zoomOut() }
                        .help("Zoom Out (-, down to 50% of Fit)")
                        .accessibilityLabel("Zoom Out")

                    Button {
                        viewModel.toggleFitAndOneToOne()
                    } label: {
                        Text(viewModel.zoomDisplayLabel)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(CullTheme.primaryText)
                            .frame(minWidth: 32, minHeight: 26, maxHeight: 26)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(CullTheme.elevatedSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Fit / 100% 1:1 Pixel Zoom (Z)")

                    compactIconButton("plus") { viewModel.zoomIn() }
                        .help("Zoom In (+)")
                        .accessibilityLabel("Zoom In")
                }
                .fixedSize(horizontal: true, vertical: true)
            }
            .layoutPriority(1)
            }

            Spacer(minLength: 4)

            // Right: Build Previews, Metadata Inspector, Auto-Advance, Undo, Counts, Review & Execute, Settings
            HStack(spacing: 5) {
                if viewModel.isLibraryMode {
                    iconButton("circle.lefthalf.filled", isActive: viewModel.showBackgroundPopover) {
                        viewModel.showBackgroundPopover.toggle()
                    }
                    .popover(isPresented: $viewModel.showBackgroundPopover, arrowEdge: .bottom) {
                        CanvasBackgroundPopoverView(
                            luminance: Binding(
                                get: { viewModel.canvasBackgroundLuminance },
                                set: { viewModel.setCanvasBackgroundLuminance($0) }
                            ),
                            appearanceMode: viewModel.appearanceMode
                        )
                    }
                    .help("Adjust Canvas Background Brightness")
                    .accessibilityLabel("Viewer background brightness")
                }

                if !viewModel.isLibraryMode && !viewModel.pairs.isEmpty {
                    toolbarButton(
                        title: viewModel.isBuildingPreviews ? "Cancel" : "Previews",
                        systemImage: "bolt.circle",
                        isActive: viewModel.isBuildingPreviews
                    ) {
                        if viewModel.isBuildingPreviews {
                            viewModel.cancelBuildingPreviews()
                        } else {
                            viewModel.startBuildingPreviews()
                        }
                    }
                    .help(viewModel.isBuildingPreviews
                          ? "Click to cancel background preview building"
                          : "Pre-render screen-sized RAW & JPEG proxies to disk cache for instant scrubbing")
                }

                if !viewModel.isLibraryMode {
                    iconButton("info.circle", isActive: viewModel.showMetadataInspector) {
                        viewModel.toggleMetadataInspector()
                    }
                    .help("Toggle EXIF & Fujifilm Recipe Metadata Inspector (I)")
                    .accessibilityLabel("Toggle EXIF & Fujifilm Recipe Metadata Inspector")

                    toolbarButton(
                        title: "Auto",
                        systemImage: "arrow.right.to.line",
                        isActive: viewModel.autoAdvanceOnFlag
                    ) {
                        viewModel.toggleAutoAdvance()
                    }
                    .help("Auto-Advance on Flag (\(viewModel.autoAdvanceOnFlag ? "ON" : "OFF"))")

                    iconButton("arrow.uturn.backward") {
                        viewModel.undoLastFlag()
                    }
                    .disabled(!viewModel.canUndo)
                    .opacity(viewModel.canUndo ? 1.0 : 0.4)
                    .help("Undo last flag change (⌘Z)")
                    .accessibilityLabel("Undo last flag change")

                    HiddenWhenToolbar(.tight) { pendingCountsStrip }

                    let pendingCount = viewModel.pendingActionCount
                    let hasPendingActions = pendingCount > 0
                    Button {
                        viewModel.openReviewAndExecute()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 11, weight: .semibold))
                            Text(hasPendingActions
                                 ? "Review (\(pendingCount))"
                                 : "Review")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: true)
                        .foregroundStyle(hasPendingActions ? Color.white : CullTheme.mutedText)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hasPendingActions
                                      ? Color(white: 0.28)
                                      : CullTheme.elevatedSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(hasPendingActions
                                                ? Color(white: 0.50)
                                                : CullTheme.hairlineBorder,
                                                lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasPendingActions || (viewModel.editingRoot == nil && viewModel.currentShootFolder == nil))
                    .help("Review & Execute every staged file operation before touching disk")
                }

                // Refresh / Resync Folders & Library (⌘R)
                Button {
                    viewModel.refreshWorkspaceAndLibrary()
                } label: {
                    Group {
                        if viewModel.isRefreshingWorkspace || (viewModel.isLibraryMode && viewModel.libraryViewModel.isScanning) {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                    }
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(CullTheme.elevatedSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(viewModel.isRefreshingWorkspace)
                .help("Refresh Folders & Library (⌘R)")
                .accessibilityLabel("Refresh Folders & Library")

                // Two-Tier Full-Screen Controls (available in BOTH Cull and Library views)
                iconButton("arrow.up.left.and.arrow.down.right", isActive: viewModel.isMaximizedViewer) {
                    viewModel.toggleMaximizeViewer()
                }
                .help("Maximize Viewer in App — hides toolbar, inspector & filmstrip (F)")
                .accessibilityLabel("Maximize Viewer in App")

                iconButton("macwindow.on.rectangle", isActive: viewModel.isSystemFullScreen) {
                    viewModel.toggleSystemFullScreen()
                }
                .help("Full Screen on Mac — edge-to-edge native full screen (⇧F or ⌃⌘F)")
                .accessibilityLabel("Full screen")

                iconButton("gearshape") {
                    viewModel.showSettingsSheet = true
                }
                .help("Settings & Preferences (⌘,)")
                .accessibilityLabel("Settings")

                iconButton("questionmark.circle") {
                    viewModel.showShortcutsPopover.toggle()
                }
                .popover(isPresented: $viewModel.showShortcutsPopover, arrowEdge: .bottom) {
                    ShortcutsPopoverView(appearanceMode: viewModel.appearanceMode)
                }
                .help("Keyboard Shortcuts (?)")
                .accessibilityLabel("Keyboard shortcuts")
            }
            .layoutPriority(1)
        }
    }

    private var lensHelpText: String {
        if viewModel.rawLensCorrectionSupported == false {
            return "RAW Lens Corrections (L) — No embedded lens profile in this RAW file"
        }
        return "Toggle Native RAW Lens Corrections (L): \(viewModel.lensCorrectionEnabled ? "ON" : "OFF")"
    }

    private var pendingCountsStrip: some View {
        HStack(spacing: 5) {
            ForEach(CullFlag.allCases) { flag in
                let c = viewModel.count(for: flag)
                HStack(spacing: 2.5) {
                    Circle()
                        .fill(flag.badgeColor)
                        .frame(width: 6, height: 6)
                        .opacity(c > 0 ? 1.0 : 0.35)
                    Text("\(c)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(c > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                }
                .help("\(flag.title): \(c) staged")
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 26)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(CullTheme.canvasBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                )
        )
    }

    private func workspaceSwitchButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10))
                HiddenWhenToolbar(.tight) {
                    Text(title)
                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(isActive ? CullTheme.primaryText : CullTheme.secondaryText)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? CullTheme.controlActive : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func toolbarButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10))
                HiddenWhenToolbar(.compact) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(isActive ? CullTheme.primaryText : CullTheme.secondaryText)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? CullTheme.controlActive : CullTheme.elevatedSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isActive ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func iconButton(
        _ systemImage: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? CullTheme.primaryText : CullTheme.secondaryText)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? CullTheme.controlActive : CullTheme.elevatedSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(isActive ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func compactIconButton(
        _ systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CullTheme.secondaryText)
                .frame(width: 22, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(CullTheme.elevatedSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
