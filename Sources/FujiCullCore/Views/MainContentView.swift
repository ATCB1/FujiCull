import AppKit
import SwiftUI

/// Registers the primary FujiCull `NSWindow` with `CullingViewModel` so Tier-2 native macOS
/// full-screen (`toggleFullScreen`) and keyboard focus checks always target the main window.
private struct PrimaryWindowTracker: NSViewRepresentable {
    let onWindowResolved: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window {
                onWindowResolved(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let window = nsView?.window {
                onWindowResolved(window)
            }
        }
    }
}

public struct MainContentView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var isHoveringFullScreenExitZone: Bool = false

    public static let importerWindowID = "sd-card-importer"

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let hideChrome = viewModel.isFullCanvasChromeHidden

        ZStack {
            VStack(spacing: 0) {
                if !hideChrome {
                    TopToolbarView(viewModel: viewModel)
                        .simultaneousGesture(TapGesture().onEnded {
                            viewModel.resignTextInputFocus()
                        })
                }

                if viewModel.isLibraryMode {
                    FinalLibraryView(
                        libraryVM: viewModel.libraryViewModel,
                        mainVM: viewModel
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        // Collapsible Shoot Folder Sidebar (Unified EDITING/ Root Workspace)
                        if !hideChrome && viewModel.showEditingFolderSidebar && viewModel.editingRoot != nil {
                            EditingFolderSidebarView(viewModel: viewModel)
                        }

                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                ZStack {
                                    viewModel.canvasBackgroundColor

                                    if !viewModel.pairs.isEmpty && viewModel.isGalleryMode {
                                        GalleryView(viewModel: viewModel)
                                    } else if let pair = viewModel.currentPair {
                                        ViewerCanvasView(
                                            pair: pair,
                                            viewerMode: viewModel.viewerMode,
                                            splitOrientation: viewModel.splitOrientation,
                                            splitRatio: $viewModel.splitRatio,
                                            wipeFraction: $viewModel.wipeFraction,
                                            rawDecoded: viewModel.currentRAWDecoded,
                                            jpegDecoded: viewModel.currentJPEGDecoded,
                                            isLoadingRAW: viewModel.isLoadingRAW,
                                            isLoadingJPEG: viewModel.isLoadingJPEG,
                                            isUpgradingRAWFullRes: viewModel.isUpgradingRAWFullRes,
                                            isUpgradingJPEGFullRes: viewModel.isUpgradingJPEGFullRes,
                                            rawError: viewModel.rawLoadError,
                                            jpegError: viewModel.jpegLoadError,
                                            lensCorrectionEnabled: viewModel.lensCorrectionEnabled,
                                            canvasBackgroundColor: viewModel.canvasBackgroundColor,
                                            nsCanvasBackgroundColor: viewModel.nsCanvasBackgroundColor,
                                            rawTransform: viewModel.rawTransform,
                                            jpegTransform: viewModel.jpegTransform,
                                            isMirrorEnabled: viewModel.isMirrorZoomPanEnabled,
                                            onRAWTransformChange: { viewModel.updateRAWTransform($0) },
                                            onJPEGTransformChange: { viewModel.updateJPEGTransform($0) },
                                            onFitScaleMeasured: { viewModel.activeFitScale = $0 },
                                            onRetryRAWDecode: { viewModel.retryCurrentRAWDecode() },
                                            onRetryJPEGDecode: { viewModel.retryCurrentJPEGDecode() }
                                        )
                                    } else {
                                        emptyStateView
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                                // Toggleable EXIF & Fujifilm Recipe Metadata Inspector (hidden in Maximize / Full-Screen)
                                if !hideChrome, viewModel.showMetadataInspector, let pair = viewModel.currentPair {
                                    MetadataInspectorView(
                                        pair: pair,
                                        metadata: viewModel.currentMetadata,
                                        isLoading: viewModel.isLoadingMetadata,
                                        rawLensProfileSupported: viewModel.rawLensCorrectionSupported,
                                        visibleFields: viewModel.visibleMetadataFields,
                                        appearanceMode: viewModel.appearanceMode,
                                        onToggleField: { viewModel.toggleMetadataField($0) },
                                        onApplyFieldPreset: { viewModel.applyMetadataFieldPreset($0) },
                                        onClose: { viewModel.toggleMetadataInspector() }
                                    )
                                }
                            }

                            // Collapsible Bottom Filmstrip (hidden while Gallery View or Full-Screen chrome-hide is active)
                            if !hideChrome && !viewModel.isGalleryMode && !viewModel.pairs.isEmpty {
                                FilmstripView(viewModel: viewModel)
                                    .simultaneousGesture(TapGesture().onEnded {
                                        viewModel.resignTextInputFocus()
                                    })
                            }
                        }
                    }
                }
            }

            // Lightweight transient HUD toast (top-center, works in normal and full-screen views)
            if let hud = viewModel.hudMessage {
                VStack {
                    Text(hud)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(CullTheme.surfaceBackground.opacity(0.94))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(CullTheme.strongBorder, lineWidth: 1)
                                )
                                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        )
                        .padding(.top, hideChrome ? 18 : 56)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Hover-revealed exit button in top-right corner during Maximize Viewer (F) or Mac Full Screen (⇧F)
            if hideChrome {
                VStack {
                    HStack {
                        Spacer()
                        ZStack(alignment: .topTrailing) {
                            // Generous invisible hover target in the top-right corner
                            Color.clear
                                .frame(width: 240, height: 68)
                                .contentShape(Rectangle())

                            HStack(spacing: 6) {
                                if !viewModel.isSystemFullScreen {
                                    Button {
                                        viewModel.toggleSystemFullScreen()
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "macwindow.on.rectangle")
                                                .font(.system(size: 10.5, weight: .semibold))
                                            Text("Full Screen (⇧F)")
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                        .foregroundStyle(Color.white.opacity(0.92))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(Color(white: 0.12, opacity: 0.86))
                                                .overlay(
                                                    Capsule(style: .continuous)
                                                        .stroke(Color.white.opacity(0.24), lineWidth: 1)
                                                )
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    viewModel.exitAnyFullScreenMode()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text(viewModel.isSystemFullScreen
                                             ? "Exit Full Screen (Esc)"
                                             : "Restore Chrome (F / Esc)")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundStyle(Color.white.opacity(0.95))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color(white: 0.12, opacity: 0.90))
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .stroke(Color.white.opacity(0.30), lineWidth: 1)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 14)
                            .padding(.trailing, 14)
                            .opacity(isHoveringFullScreenExitZone ? 1.0 : 0.0)
                            .allowsHitTesting(isHoveringFullScreenExitZone)
                            .animation(.easeInOut(duration: 0.16), value: isHoveringFullScreenExitZone)
                        }
                        .onHover { hovering in
                            isHoveringFullScreenExitZone = hovering
                        }
                    }
                    Spacer()
                }
            }
        }
        .background(
            PrimaryWindowTracker { window in
                viewModel.registerPrimaryWindow(window)
            }
        )
        .background(viewModel.canvasBackgroundColor)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .onAppear {
            viewModel.applyAppearanceToWindows()
            viewModel.installKeyboardMonitor()
        }
        .onChange(of: viewModel.appearanceMode) { _, _ in
            viewModel.applyAppearanceToWindows()
        }
        .onChange(of: viewModel.importWindowRequestCounter) { _, _ in
            openWindow(id: Self.importerWindowID)
        }
        .onChange(of: viewModel.showImportSheet) { _, requested in
            if requested {
                viewModel.showImportSheet = false
                openWindow(id: Self.importerWindowID)
            }
        }
        .onDisappear {
            viewModel.removeKeyboardMonitor()
        }
        .sheet(isPresented: $viewModel.showFolderSetupSheet) {
            FolderSetupSheet(
                editingRoot: viewModel.editingRoot,
                finalRoot: viewModel.finalRoot,
                currentShootFolder: viewModel.currentShootFolder,
                candidateShootFolders: viewModel.candidateShootSummaries,
                appearanceMode: viewModel.appearanceMode,
                onSelectEditingRoot: { viewModel.setEditingRoot($0) },
                onSelectFinalRoot: { viewModel.setFinalRoot($0) },
                onOpenShootFolder: { viewModel.openShootFolder($0) }
            )
            .onAppear {
                viewModel.refreshCandidateShootFolders()
            }
        }
        .sheet(isPresented: $viewModel.showReviewSheet) {
            ReviewExecuteSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showUndoExecutionSheet) {
            UndoExecutionSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsSheet(viewModel: viewModel)
        }
        .sheet(item: $viewModel.renameTargetSummary) { summary in
            if let editingRoot = viewModel.editingRoot {
                RenameShootFolderSheet(
                    summary: summary,
                    editingRoot: editingRoot,
                    finalRoot: viewModel.finalRoot,
                    renameMode: viewModel.importRenameMode,
                    zeroPadNumbers: viewModel.importZeroPadNumbers,
                    defaultRenameFilesInside: viewModel.renameTargetUsesAutoNaming,
                    appearanceMode: viewModel.appearanceMode,
                    onConfirmRename: { newName, renameFiles in
                        await viewModel.performRenameShootFolder(
                            summary,
                            newFolderName: newName,
                            renameFilesInside: renameFiles
                        )
                    }
                )
            }
        }
        .sheet(isPresented: $viewModel.showMergeFoldersSheet) {
            if let editingRoot = viewModel.editingRoot {
                MergeShootFoldersSheet(
                    sourceSummaries: viewModel.mergeTargetSummaries,
                    suggestedDateRange: viewModel.mergeSuggestedDateRange,
                    editingRoot: editingRoot,
                    finalRoot: viewModel.finalRoot,
                    renameMode: viewModel.importRenameMode,
                    zeroPadNumbers: viewModel.importZeroPadNumbers,
                    appearanceMode: viewModel.appearanceMode,
                    onConfirmMerge: { mergedName, renumber in
                        await viewModel.performMergeShootFolders(
                            viewModel.mergeTargetSummaries,
                            mergedFolderName: mergedName,
                            renumberChronologically: renumber
                        )
                    }
                )
            }
        }
        .alert(
            "Notice",
            isPresented: Binding(
                get: { viewModel.alertMessage != nil },
                set: { if !$0 { viewModel.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.alertMessage = nil
            }
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 42, weight: .ultraLight))
                .foregroundStyle(CullTheme.mutedText)

            if viewModel.editingRoot == nil || viewModel.finalRoot == nil {
                Text("Configure Editing & Final Folders")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Set your Editing Root (e.g. /Volumes/SSD/EDITING) and Final Root (e.g. /Volumes/SSD/FINAL) to begin culling Fujifilm RAW+JPEG shoots.")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                HStack(spacing: 10) {
                    Button("Configure Folders…") {
                        viewModel.showFolderSetupSheet = true
                    }
                    .controlSize(.large)

                    Button("Import from SD Card…") {
                        viewModel.requestOpenImportWindow()
                    }
                    .controlSize(.large)
                }
            } else if viewModel.editingMediaFilter == .jpegsOnly && !viewModel.allWorkspacePairs.isEmpty {
                Text("No JPEGs in Current Selection")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("None of the shots in \"\(viewModel.activeScopeLabel)\" have a companion JPEG in EDITING/jpegs/.")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
                HStack(spacing: 10) {
                    Button("Show All (RAW + JPEG)") {
                        viewModel.setEditingMediaFilter(.all)
                    }
                    .controlSize(.large)
                    if !viewModel.selectedFolderPaths.isEmpty {
                        Button("View All Editing Folders") {
                            viewModel.selectAllEditingFolders()
                        }
                        .controlSize(.large)
                    }
                }
            } else if !viewModel.pairs.isEmpty && viewModel.filteredPairs.isEmpty {
                Text("No Shots in \"\(viewModel.activeFilter.title)\"")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Switch the filmstrip filter back to All to view all \(viewModel.pairs.count) shots in this view.")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
                Button("Show All Shots") {
                    viewModel.setFilter(.all)
                }
                .controlSize(.large)
            } else {
                Text("No Supported RAW or JPEG Photos Found")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Editing Root: \(viewModel.editingRoot?.path ?? "")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                HStack(spacing: 10) {
                    Button("Import from SD Card…") {
                        viewModel.requestOpenImportWindow()
                    }
                    .controlSize(.large)
                    if !viewModel.selectedFolderPaths.isEmpty {
                        Button("Show All Editing Folders") {
                            viewModel.selectAllEditingFolders()
                        }
                        .controlSize(.large)
                    }
                    if viewModel.finalRoot != nil {
                        Button("Browse Final Library") {
                            viewModel.setLibraryMode(true)
                        }
                        .controlSize(.large)
                    }
                }
            }
        }
        .padding(32)
    }
}
