import SwiftUI

public struct MainContentView: View {
    @ObservedObject public var viewModel: CullingViewModel

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            TopToolbarView(viewModel: viewModel)

            if viewModel.isLibraryMode {
                FinalLibraryView(
                    libraryVM: viewModel.libraryViewModel,
                    mainVM: viewModel
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ZStack {
                        viewModel.canvasBackgroundColor

                        if viewModel.currentShootFolder != nil && !viewModel.pairs.isEmpty && viewModel.isGalleryMode {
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
                                onFitScaleMeasured: { viewModel.activeFitScale = $0 }
                            )
                        } else {
                            emptyStateView
                        }

                        // Lightweight transient HUD toast (top-center)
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
                                    .padding(.top, 14)
                                Spacer()
                            }
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Toggleable EXIF & Fujifilm Recipe Metadata Inspector
                    if viewModel.showMetadataInspector, let pair = viewModel.currentPair {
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

                // Collapsible Bottom Filmstrip (hidden while full-window Gallery View is active)
                if viewModel.currentShootFolder != nil && !viewModel.isGalleryMode {
                    FilmstripView(viewModel: viewModel)
                }
            }
        }
        .background(viewModel.canvasBackgroundColor)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .onAppear {
            viewModel.applyAppearanceToWindows()
            viewModel.installKeyboardMonitor()
        }
        .onChange(of: viewModel.appearanceMode) { _, _ in
            viewModel.applyAppearanceToWindows()
        }
        .onDisappear {
            viewModel.removeKeyboardMonitor()
        }
        .sheet(isPresented: $viewModel.showFolderSetupSheet) {
            FolderSetupSheet(
                editingRoot: viewModel.editingRoot,
                finalRoot: viewModel.finalRoot,
                currentShootFolder: viewModel.currentShootFolder,
                candidateShootFolders: viewModel.candidateShootFolders,
                appearanceMode: viewModel.appearanceMode,
                onSelectEditingRoot: { viewModel.setEditingRoot($0) },
                onSelectFinalRoot: { viewModel.setFinalRoot($0) },
                onOpenShootFolder: { viewModel.openShootFolder($0) }
            )
        }
        .sheet(isPresented: $viewModel.showReviewSheet) {
            ReviewExecuteSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showImportSheet) {
            SDCardImportSheet(
                editingRoot: viewModel.editingRoot,
                dayCutoffHour: viewModel.importDayCutoffHour,
                scrollSpanDays: viewModel.importScrollSpanDays,
                appearanceMode: viewModel.appearanceMode,
                imagePipeline: viewModel.imagePipeline,
                onDayCutoffChanged: { viewModel.setImportDayCutoffHour($0) },
                onScrollSpanChanged: { viewModel.setImportScrollSpanDays($0) },
                onOpenImportedFolder: { importedURL in
                    viewModel.refreshCandidateShootFolders()
                    viewModel.openShootFolder(importedURL)
                },
                onConfigureEditingRoot: {
                    viewModel.showFolderSetupSheet = true
                }
            )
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
                        viewModel.showImportSheet = true
                    }
                    .controlSize(.large)
                }
            } else if viewModel.currentShootFolder == nil {
                Text("Select a Shoot Folder to Cull")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Editing Root: \(viewModel.editingRoot?.path ?? "")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                HStack(spacing: 10) {
                    Button("Open Shoot Folder…") {
                        viewModel.promptAndOpenShootFolder()
                    }
                    .controlSize(.large)

                    Button("Import from SD Card…") {
                        viewModel.showImportSheet = true
                    }
                    .controlSize(.large)

                    Button("Browse Roots & Folders…") {
                        viewModel.showFolderSetupSheet = true
                    }
                    .controlSize(.large)

                    if viewModel.finalRoot != nil {
                        Button("Browse Final Library") {
                            viewModel.setLibraryMode(true)
                        }
                        .controlSize(.large)
                    }
                }
            } else if !viewModel.pairs.isEmpty && viewModel.filteredPairs.isEmpty {
                Text("No Shots in \"\(viewModel.activeFilter.title)\"")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Switch the filmstrip filter back to All to view all \(viewModel.pairs.count) shots in this folder.")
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
                Text("Folder: \(viewModel.currentShootFolder?.path ?? "")")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                Button("Choose Another Shoot Folder…") {
                    viewModel.showFolderSetupSheet = true
                }
                .controlSize(.large)
            }
        }
        .padding(32)
    }
}
