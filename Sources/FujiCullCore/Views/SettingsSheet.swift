import SwiftUI

/// Comprehensive V3 Settings sheet covering Appearance (Light/Dark/System), Pass Counter & Empty Folder automation,
/// Culling Behaviour, Burst & Misc Export sizing, SD Card Importer preferences, and Preview Disk Cache management.
public struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var cacheStats = PreviewDiskCacheStats(fileCount: 0, totalBytes: 0)
    @ViewState private var hasLoadedCacheStats = false
    @ViewState private var cacheStatsTask: Task<Void, Never>?
    @ViewState private var justCleared = false

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(CullTheme.secondaryText)
                    Text("Settings")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Scrollable Settings Sections
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    appearanceSection
                    folderAutomationSection
                    cullingBehaviourSection
                    burstAndMiscSection
                    importFileNamingSection
                    importerSection
                    previewCacheSection
                }
                .padding(20)
            }
        }
        .frame(width: 600, height: 640)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .onAppear {
            refreshCacheStats()
        }
        .onDisappear {
            cacheStatsTask?.cancel()
            cacheStatsTask = nil
        }
    }

    // MARK: - 1. Appearance & Canvas

    private var appearanceSection: some View {
        settingsCard(title: "Appearance & Canvas", icon: "circle.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Theme")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Neutral greyscale UI chrome in both Dark and Light modes to keep colour judgement unbiased.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Appearance",
                        selection: Binding(
                            get: { viewModel.appearanceMode },
                            set: { viewModel.setAppearanceMode($0) }
                        )
                    ) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)
                }

                Divider().overlay(CullTheme.hairlineBorder)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Canvas Background Brightness")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Spacer()
                        let byte = min(max(Int(round(viewModel.canvasBackgroundLuminance * 255.0)), 0), 255)
                        Text(String(format: "#%02X%02X%02X", byte, byte, byte))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.secondaryText)
                        Button("Match Theme") {
                            viewModel.setCanvasBackgroundLuminance(
                                CullTheme.defaultCanvasLuminance(for: viewModel.appearanceMode)
                            )
                        }
                        .controlSize(.mini)
                    }

                    Slider(
                        value: Binding(
                            get: { viewModel.canvasBackgroundLuminance },
                            set: { viewModel.setCanvasBackgroundLuminance($0) }
                        ),
                        in: 0.0...1.0
                    )
                    .accessibilityLabel("Viewer background brightness")
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 2. Folder Automation & Pass Counter

    private var folderAutomationSection: some View {
        settingsCard(title: "Folder Automation & Culling Passes", icon: "folder.badge.gearshape") {
            VStack(alignment: .leading, spacing: 12) {
                toggleRow(
                    title: "Append Pass Counter to Editing Folders (1P, 2P, …)",
                    subtitle: "After executing a culling pass with remaining photos, appends or increments a pass tag (e.g., 10-12-26 → 10-12-26 1P → 10-12-26 2P). Exports to FINAL/ automatically strip the pass tag so images merge into one final folder.",
                    isOn: Binding(
                        get: { viewModel.appendPassCounterOnExecute },
                        set: { viewModel.setAppendPassCounterOnExecute($0) }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Delete Empty Editing Folders After Execution",
                    subtitle: "When no supported RAW or JPEG images remain in the culled editing folder (or its JPEG/ subfolder), moves the empty folder safely to macOS Trash. Never deletes your Editing Root.",
                    isOn: Binding(
                        get: { viewModel.deleteEmptyEditingFolders },
                        set: { viewModel.setDeleteEmptyEditingFolders($0) }
                    )
                )
            }
        }
    }

    // MARK: - 3. Culling Behaviour & Viewer Defaults

    private var cullingBehaviourSection: some View {
        settingsCard(title: "Culling Workflow & Viewer Defaults", icon: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 11) {
                toggleRow(
                    title: "Auto-Advance After Flagging",
                    subtitle: "Automatically move to the next shot whenever you press 1–6.",
                    isOn: Binding(
                        get: { viewModel.autoAdvanceOnFlag },
                        set: { if $0 != viewModel.autoAdvanceOnFlag { viewModel.toggleAutoAdvance() } }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Preserve Zoom & Pan Across Burst Frames",
                    subtitle: "Keep your exact 1:1 magnification and focal point when stepping between shots in the same burst; reset to Fit when leaving the burst.",
                    isOn: Binding(
                        get: { viewModel.preserveZoomAcrossBursts },
                        set: { viewModel.setPreserveZoomAcrossBursts($0) }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Sync / Mirror Zoom & Pan in Split View",
                    subtitle: "Zooming or panning either pane mirrors identically on the opposite pane.",
                    isOn: Binding(
                        get: { viewModel.isMirrorZoomPanEnabled },
                        set: { if $0 != viewModel.isMirrorZoomPanEnabled { viewModel.toggleMirrorZoomPan() } }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Enable Native RAW Lens Corrections",
                    subtitle: "Apply embedded Fujifilm lens distortion & chromatic aberration profiles via CIRAWFilter (toggle anytime with L).",
                    isOn: Binding(
                        get: { viewModel.lensCorrectionEnabled },
                        set: { if $0 != viewModel.lensCorrectionEnabled { viewModel.toggleLensCorrection() } }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Show Floating HUD Status Toasts",
                    subtitle: "Display brief confirmation pills at top-center when flagging or switching modes.",
                    isOn: Binding(
                        get: { viewModel.showHUDNotifications },
                        set: { viewModel.setShowHUDNotifications($0) }
                    )
                )

                Divider().overlay(CullTheme.hairlineBorder)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Launch View")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Initial viewer mode used when FujiCull launches.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Default Launch View",
                        selection: Binding(
                            get: { viewModel.defaultLaunchView },
                            set: { viewModel.setDefaultLaunchView($0) }
                        )
                    ) {
                        ForEach(DefaultLaunchView.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Split Orientation")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Initial split/wipe layout orientation when launching.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Default Split Orientation",
                        selection: Binding(
                            get: { viewModel.defaultSplitOrientation },
                            set: { viewModel.setDefaultSplitOrientation($0) }
                        )
                    ) {
                        ForEach(SplitOrientation.allCases) { orient in
                            Text(orient.title).tag(orient)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
            }
        }
    }

    // MARK: - 4. Burst Detection & Misc Export Compression

    private var burstAndMiscSection: some View {
        settingsCard(title: "Burst Detection & Misc Export", icon: "square.stack.3d.down.right") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Burst Grouping Fallback Threshold")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Spacer()
                        Text(String(format: "%.1f s", viewModel.burstThresholdSeconds))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.burstThresholdSeconds },
                            set: { viewModel.setBurstThresholdSeconds($0) }
                        ),
                        in: 0.3...5.0,
                        step: 0.1
                    )
                    .accessibilityLabel("Burst gap in seconds")
                    .controlSize(.small)
                    Text("Consecutive shots without Fujifilm sequence tags captured within this interval are grouped as one burst.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }

                Divider().overlay(CullTheme.hairlineBorder)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Misc Export Maximum File Size")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Spacer()
                        Text(String(format: "%.1f MB", viewModel.miscMaxFileSizeMB))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.miscMaxFileSizeMB },
                            set: { viewModel.setMiscMaxFileSizeMB($0) }
                        ),
                        in: 2.0...8.0,
                        step: 0.5
                    )
                    .accessibilityLabel("Largest misc export in megabytes")
                    .controlSize(.small)
                    Text("Target size ceiling for Keep JPEG Misc (5) and Keep RAW Misc (6). JPEGs already below this size move untouched with zero recompression.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }
            }
        }
    }

    // MARK: - 5. Import File Naming (Chronological Auto-Renaming)

    private var importFileNamingSection: some View {
        let livePreview = ImportNamingEngine.previewExample(
            folderName: "2026-12-10 - London Trip",
            sampleCount: 42,
            mode: viewModel.importRenameMode,
            zeroPad: viewModel.importZeroPadNumbers
        )

        return settingsCard(title: "Import File Naming", icon: "textformat.123") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rename Mode")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Sorts selected pairs chronologically within each shoot folder and assigns matching sequential names to RAW + JPEG pairs.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Rename Mode",
                        selection: Binding(
                            get: { viewModel.importRenameMode },
                            set: { viewModel.setImportRenameMode($0) }
                        )
                    ) {
                        ForEach(ImportRenameMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                }

                Divider().overlay(CullTheme.hairlineBorder)

                toggleRow(
                    title: "Zero-Pad Sequence Numbers",
                    subtitle: "Pads sequential numbers cleanly based on shoot count (e.g., 001 instead of 1). Disabled by default.",
                    isOn: Binding(
                        get: { viewModel.importZeroPadNumbers },
                        set: { viewModel.setImportZeroPadNumbers($0) }
                    )
                )
                .disabled(viewModel.importRenameMode == .keepOriginal)
                .opacity(viewModel.importRenameMode == .keepOriginal ? 0.45 : 1.0)

                Divider().overlay(CullTheme.hairlineBorder)

                HStack(spacing: 8) {
                    Text("Live Preview:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)
                    Text(livePreview)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.surfaceBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
            }
        }
    }

    // MARK: - 6. SD Card Importer

    private var importerSection: some View {
        settingsCard(title: "SD Card Importer", icon: "sdcard") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Late-Night Day Cutoff Hour")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Photos shot past midnight before this hour stay grouped with the previous night's shoot.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Day Cutoff",
                        selection: Binding(
                            get: { viewModel.importDayCutoffHour },
                            set: { viewModel.setImportDayCutoffHour($0) }
                        )
                    ) {
                        ForEach(0..<13, id: \.self) { hour in
                            Text(String(format: "%02d:00", hour)).tag(hour)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }

                Divider().overlay(CullTheme.hairlineBorder)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Scroll Date-Range Span")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Number of calendar days represented by each discrete scrollable card in the SD Card Importer.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Stepper(
                        value: Binding(
                            get: { viewModel.importScrollSpanDays },
                            set: { viewModel.setImportScrollSpanDays($0) }
                        ),
                        in: 1...30
                    ) {
                        Text("\(viewModel.importScrollSpanDays) day\(viewModel.importScrollSpanDays == 1 ? "" : "s")")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                            .frame(minWidth: 56, alignment: .trailing)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 6. Preview Disk Cache

    private var previewCacheSection: some View {
        settingsCard(title: "Preview Disk Cache", icon: "internaldrive") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            hasLoadedCacheStats
                                ? "\(cacheStats.formattedSize) · \(cacheStats.fileCount) cached proxy preview\(cacheStats.fileCount == 1 ? "" : "s")"
                                : "Calculating preview disk cache…"
                        )
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                        Text(viewModel.imagePipeline.diskCache.cacheDirectory.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(CullTheme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(justCleared && cacheStats.fileCount == 0 ? "Cleared" : "Clear Cache") {
                        viewModel.clearPreviewDiskCache()
                        cacheStats = PreviewDiskCacheStats(fileCount: 0, totalBytes: 0)
                        hasLoadedCacheStats = true
                        refreshCacheStats()
                        justCleared = true
                    }
                    .controlSize(.small)
                    .disabled(cacheStats.fileCount == 0)
                }

                Divider().overlay(CullTheme.hairlineBorder)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Maximum Preview Cache Size")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Oldest proxy files are trimmed automatically when the cache exceeds this limit.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                    Picker(
                        "Max Cache GB",
                        selection: Binding(
                            get: { viewModel.previewCacheMaxGB },
                            set: {
                                viewModel.setPreviewCacheMaxGB($0)
                                refreshCacheStats()
                            }
                        )
                    ) {
                        ForEach([1, 2, 4, 8, 16], id: \.self) { gb in
                            Text("\(gb) GB").tag(gb)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }
            }
        }
    }

    // MARK: - Reusable Layout Builders

    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(CullTheme.secondaryText)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(CullTheme.secondaryText)
            }

            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CullTheme.primaryText)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func refreshCacheStats() {
        cacheStatsTask?.cancel()
        let diskCache = viewModel.imagePipeline.diskCache
        cacheStatsTask = Task {
            let stats = await Task.detached(priority: .utility) {
                diskCache.stats()
            }.value
            guard !Task.isCancelled else { return }
            cacheStats = stats
            hasLoadedCacheStats = true
        }
    }
}
