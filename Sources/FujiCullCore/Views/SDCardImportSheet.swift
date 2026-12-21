import AppKit
import CoreGraphics
import SwiftUI

/// Full resizable SD Card / Folder Importer window with:
/// - Strict image-only allowlist (`.RAF`, `.CR2`, `.CR3`, `.ARW`, `.NEF`, `.DNG`, `.JPG`, `.JPEG`)
/// - Auto-detected removable DCIM volumes + manual folder picker
/// - Two-mode Date Selector: Vertical scrolling Date Roller (`▶ [ Date ] ◀` + click-to-expand month calendar)
///   and single-calendar custom Date Range with continuous connecting band & photo day dots
/// - Dynamic thumbnail-size slider, un-dimmed thumbnails, and global "Clear Selected" control
/// - Interactive Sectioned Gallery with collapsible groups, draggable horizontal separators, inline mid-row splitting,
///   chronological auto-renaming preview, and safe copy-only import into `EDITING/<folder>/` + `EDITING/jpegs/<folder>/`.
public struct SDCardImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var importVM: SDCardImportViewModel

    public let liveEditingRoot: URL?
    public let liveFinalRoot: URL?
    public let liveRenameMode: ImportRenameMode
    public let liveZeroPadNumbers: Bool
    public let openRequestCount: Int
    public let appearanceMode: AppAppearanceMode
    public let onWindowSizeChanged: (CGSize) -> Void
    public let onOpenImportedFolder: (URL) -> Void
    public let onConfigureEditingRoot: () -> Void

    public init(
        editingRoot: URL?,
        finalRoot: URL? = nil,
        dayCutoffHour: Int,
        scrollSpanDays: Int,
        thumbnailWidth: Double,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool,
        openRequestCount: Int = 0,
        appearanceMode: AppAppearanceMode,
        imagePipeline: ImageCachePipeline,
        onDayCutoffChanged: @escaping (Int) -> Void,
        onScrollSpanChanged: @escaping (Int) -> Void,
        onThumbnailWidthChanged: @escaping (Double) -> Void,
        onWindowSizeChanged: @escaping (CGSize) -> Void = { _ in },
        onOpenImportedFolder: @escaping (URL) -> Void,
        onConfigureEditingRoot: @escaping () -> Void
    ) {
        self._importVM = StateObject(
            wrappedValue: SDCardImportViewModel(
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                dayCutoffHour: dayCutoffHour,
                scrollSpanDays: scrollSpanDays,
                thumbnailWidth: thumbnailWidth,
                renameMode: renameMode,
                zeroPadNumbers: zeroPadNumbers,
                imagePipeline: imagePipeline,
                onDayCutoffChanged: onDayCutoffChanged,
                onScrollSpanChanged: onScrollSpanChanged,
                onThumbnailWidthChanged: onThumbnailWidthChanged
            )
        )
        self.liveEditingRoot = editingRoot
        self.liveFinalRoot = finalRoot
        self.liveRenameMode = renameMode
        self.liveZeroPadNumbers = zeroPadNumbers
        self.openRequestCount = openRequestCount
        self.appearanceMode = appearanceMode
        self.onWindowSizeChanged = onWindowSizeChanged
        self.onOpenImportedFolder = onOpenImportedFolder
        self.onConfigureEditingRoot = onConfigureEditingRoot
    }

    public var body: some View {
        VStack(spacing: 0) {
            sheetHeader

            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)

            Group {
                switch importVM.step {
                case .selectPhotos:
                    step1SelectPhotosView
                case .organizeGroups:
                    step2OrganizeGroupsView
                case .importing:
                    step3ImportingView
                case .summary:
                    step4SummaryView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, minHeight: 600)
        .background(
            ImportWindowConfigurator(
                minSize: NSSize(width: 860, height: 600),
                appearanceMode: appearanceMode,
                onSizeChanged: onWindowSizeChanged,
                onClosed: { importVM.handleWindowClosed() }
            )
        )
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(importVM.step == .importing)
        .onChange(of: liveEditingRoot) { _, newRoot in
            importVM.editingRoot = newRoot
        }
        .onChange(of: liveFinalRoot) { _, newRoot in
            importVM.finalRoot = newRoot
        }
        .onChange(of: liveRenameMode) { _, newMode in
            importVM.renameMode = newMode
        }
        .onChange(of: liveZeroPadNumbers) { _, newPad in
            importVM.zeroPadNumbers = newPad
        }
        // The view outlives its window, so `onAppear` only covers the first time the importer is opened.
        .onChange(of: openRequestCount) {
            importVM.handleVolumesChanged()
        }
        .onAppear {
            importVM.editingRoot = liveEditingRoot
            importVM.finalRoot = liveFinalRoot
            importVM.renameMode = liveRenameMode
            importVM.zeroPadNumbers = liveZeroPadNumbers
            importVM.handleVolumesChanged()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            importVM.handleVolumesChanged()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            importVM.handleVolumesChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FujiCullRefreshImporterWindow"))) { _ in
            importVM.refreshMountedCardsAndActiveSource()
        }
        .sheet(isPresented: $importVM.showOverlapConfirmationSheet) {
            ImportOverlapConfirmationSheet(
                matches: importVM.pendingOverlapMatches,
                resolutions: $importVM.overlapResolutions,
                appearanceMode: appearanceMode,
                onConfirm: { importVM.confirmOverlapsAndStartImport() },
                onCancel: { importVM.showOverlapConfirmationSheet = false }
            )
        }
    }

    // MARK: - Top Header

    private var sheetHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "sdcard")
                .font(.system(size: 16))
                .foregroundStyle(CullTheme.primaryText)

            VStack(alignment: .leading, spacing: 2) {
                Text("Import from SD Card / Folder")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Copy-only · RAWs → EDITING/<shoot>/ · JPEGs → EDITING/jpegs/<shoot>/ · Images only")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.secondaryText)
            }

            Spacer()

            // Thumbnail-size slider available right in the header during photo selection
            if importVM.step == .selectPhotos && !importVM.allScannedItems.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "photo")
                        .font(.system(size: 9))
                        .foregroundStyle(CullTheme.mutedText)
                    Slider(
                        value: Binding(
                            get: { importVM.thumbnailWidth },
                            set: { importVM.updateThumbnailWidth($0) }
                        ),
                        in: 100...300
                    )
                    .accessibilityLabel("Thumbnail size")
                    .controlSize(.mini)
                    .frame(width: 96)
                    Image(systemName: "photo")
                        .font(.system(size: 12.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                .help("Resize Importer Thumbnails")
            }

            if importVM.step == .selectPhotos || importVM.step == .organizeGroups {
                HStack(spacing: 4) {
                    stepChip("1. Select Photos", active: importVM.step == .selectPhotos) {
                        importVM.step = .selectPhotos
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9))
                        .foregroundStyle(CullTheme.mutedText)
                    stepChip("2. Group & Import", active: importVM.step == .organizeGroups) {
                        if !importVM.selectedItemIDs.isEmpty {
                            importVM.proceedToGrouping()
                        }
                    }
                    .disabled(importVM.selectedItemIDs.isEmpty)
                    .opacity(importVM.selectedItemIDs.isEmpty ? 0.45 : 1.0)
                }
            }

            if importVM.step != .importing {
                Button("Close") {
                    importVM.cancelScan()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(CullTheme.surfaceBackground)
    }

    private func stepChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? CullTheme.primaryText : CullTheme.secondaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(active ? CullTheme.controlActive : CullTheme.canvasBackground)
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(active ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 1: Source Detection, Vertical Date Roller & Single-Calendar Date Range

    private var step1SelectPhotosView: some View {
        VStack(spacing: 0) {
            // Source selector bar
            HStack(spacing: 10) {
                Text("Sources:")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CullTheme.secondaryText)

                if importVM.detectedCards.isEmpty {
                    Text("No DCIM cards detected in /Volumes")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.mutedText)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(importVM.detectedCards) { card in
                                let isActive = importVM.selectedSourceURL == card.dcimURL
                                Button {
                                    importVM.selectSDCard(card)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "sdcard.fill")
                                            .font(.system(size: 11))
                                        Text(card.name)
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundStyle(isActive ? CullTheme.primaryText : CullTheme.secondaryText)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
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
                            }
                        }
                    }
                }

                Spacer()

                Button {
                    importVM.refreshDetectedCards()
                } label: {
                    Label("Refresh Cards", systemImage: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .controlSize(.small)

                Button {
                    importVM.chooseManualSourceFolder()
                } label: {
                    Label("Choose Folder…", systemImage: "folder")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(CullTheme.canvasBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // V3.1 Overhauled Two-Mode Date Selector Panel (Date Roller + Single-Calendar Date Range)
            if !importVM.allScannedItems.isEmpty {
                dateSelectorPanel
                Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)
            }

            // Main selection grid or empty/scanning state
            if importVM.isScanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning photos in \(importVM.selectedSourceName ?? "source")…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("\(importVM.scannedRawFileCount) image file\(importVM.scannedRawFileCount == 1 ? "" : "s") discovered (strict image-only allowlist)")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CullTheme.canvasBackground)
            } else if importVM.selectedSourceURL == nil {
                VStack(spacing: 12) {
                    Image(systemName: "sdcard")
                        .font(.system(size: 38, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                    Text("Select a Detected SD Card or Choose a Source Folder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("FujiCull scans strictly allowlisted RAW & JPEG images, mirrors JPEGs into EDITING/jpegs/, and never imports videos or sidecars.")
                        .font(.system(size: 12))
                        .foregroundStyle(CullTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button("Choose Source Folder…") {
                        importVM.chooseManualSourceFolder()
                    }
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CullTheme.canvasBackground)
            } else if importVM.allScannedItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 32, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                    Text("No Supported RAW or JPEG Photos Found")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("Checked: \(importVM.selectedSourceURL?.path ?? "")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CullTheme.canvasBackground)
            } else if importVM.filteredStep1Items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 30, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                    Text("No Photos on Selected Date / Range")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Button("Show All Scanned Photos") {
                        importVM.dateFilterMode = .dateRoller
                        importVM.setRollerDateID(nil, immediate: true)
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CullTheme.canvasBackground)
            } else {
                GeometryReader { geo in
                    let spacing: CGFloat = 10
                    let padding: CGFloat = 14
                    let usableW = max(180, geo.size.width - padding * 2)
                    let colCount = max(2, Int((usableW + spacing) / (CGFloat(importVM.thumbnailWidth) + spacing)))
                    let columns = Array(repeating: GridItem(.flexible(minimum: 95), spacing: spacing, alignment: .top), count: colCount)
                    let thumbHeight = max(72, CGFloat(importVM.thumbnailWidth) * 0.66)

                    ScrollView {
                        LazyVGrid(columns: columns, spacing: spacing) {
                            ForEach(importVM.filteredStep1Items) { item in
                                ImportSelectableTile(
                                    item: item,
                                    isSelected: importVM.selectedItemIDs.contains(item.id),
                                    wasImportedBefore: importVM.previouslyImportedIDs.contains(item.id),
                                    thumbnailHeight: thumbHeight,
                                    dayLabel: ImportGroupingEngine.shootingDayString(
                                        for: item.captureDate,
                                        cutoffHour: importVM.dayCutoffHour
                                    ),
                                    imagePipeline: importVM.imagePipeline,
                                    onTap: {
                                        let flags = NSApp?.currentEvent?.modifierFlags ?? []
                                        importVM.handleItemClick(
                                            item,
                                            isShiftHeld: flags.contains(.shift),
                                            isCommandHeld: flags.contains(.command)
                                        )
                                    }
                                )
                            }
                        }
                        .padding(padding)
                    }
                    .background(CullTheme.canvasBackground)
                }
            }

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Footer bar
            HStack {
                Text("Click to toggle · Shift+Click for range selection")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.mutedText)
                Spacer()
                if !importVM.previouslyImportedIDs.isEmpty {
                    let importedCount = importVM.previouslyImportedIDs.count
                    Text(importedCount == importVM.allScannedItems.count
                        ? "All of these have been imported before"
                        : "\(importedCount) imported before")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                if !importVM.allScannedItems.isEmpty {
                    Text("\(importVM.selectedItemIDs.count) of \(importVM.allScannedItems.count) shots selected (\(PhotoMetadata.formatBytes(importVM.selectedTotalBytes)))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                }
                Button("Continue to Grouping →") {
                    importVM.proceedToGrouping()
                }
                .buttonStyle(.borderedProminent)
                .disabled(importVM.selectedItemIDs.isEmpty || importVM.isScanning)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(CullTheme.surfaceBackground)
        }
    }

    // MARK: - V3.1 Date Selector Panel (Vertical Date Roller + Single-Calendar Date Range)

    private var dateSelectorPanel: some View {
        let rollerSlots = buildRollerSlots()

        return HStack(alignment: .center, spacing: 14) {
            // Left Column: Two-mode switcher + Mode-specific controls
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Filter Mode", selection: $importVM.dateFilterMode) {
                        ForEach(ImportDateFilterMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)

                    if importVM.dateFilterMode == .dateRoller {
                        HStack(spacing: 5) {
                            Text("Step Span:")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(CullTheme.secondaryText)

                            ForEach([1, 3, 7, 14], id: \.self) { days in
                                Button("\(days)d") {
                                    importVM.updateScrollSpanDays(days)
                                }
                                .font(.system(size: 10, weight: importVM.scrollSpanDays == days ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(importVM.scrollSpanDays == days ? CullTheme.primaryText : CullTheme.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(importVM.scrollSpanDays == days ? CullTheme.controlActive : CullTheme.canvasBackground)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                        )
                                )
                                .buttonStyle(.plain)
                            }

                            Stepper(
                                value: Binding(
                                    get: { importVM.scrollSpanDays },
                                    set: { importVM.updateScrollSpanDays($0) }
                                ),
                                in: 1...30
                            ) {
                                Text("\(importVM.scrollSpanDays)d")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(CullTheme.primaryText)
                                    .frame(minWidth: 26, alignment: .trailing)
                            }
                            .controlSize(.small)
                        }
                    } else {
                        // Date Range mode: Shared Fluid Custom Calendar + Plain Backspace-Editable Start/End Fields
                        EditableDateRangeControl(
                            startDate: $importVM.customRangeStart,
                            endDate: $importVM.customRangeEnd,
                            photoCountByDayKey: importVM.photoCountByDayKey,
                            appearanceMode: appearanceMode
                        )
                    }
                }

                // Selection helper controls (including global "Clear Selected")
                HStack(spacing: 6) {
                    Text("\(importVM.filteredStep1Items.count) shown · \(importVM.selectedItemIDs.count) selected")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)

                    Divider().frame(height: 12)

                    Button("Select Shown") { importVM.selectAllVisible() }
                        .controlSize(.small)
                    Button("Only Shown") { importVM.selectOnlyVisible() }
                        .controlSize(.small)
                        .help("Select ONLY the photos in the current date view and deselect all others")
                    Button("Deselect Shown") { importVM.deselectAllVisible() }
                        .controlSize(.small)
                    if !importVM.previouslyImportedIDs.isEmpty {
                        Button("Only New") { importVM.selectOnlyNew() }
                            .controlSize(.small)
                            .help("Select every photo on this card that has not been imported before")
                    }
                    Button("Clear Selected") { importVM.clearAllSelected() }
                        .controlSize(.small)
                        .disabled(importVM.selectedItemIDs.isEmpty)
                        .help("Clear EVERY selected photo across all dates in this import session")
                }
            }

            Spacer(minLength: 8)

            // Right Side: Vertical Scrolling Date Roller (shown in Date Roller mode)
            if importVM.dateFilterMode == .dateRoller {
                VerticalDateRollerView(
                    slots: rollerSlots,
                    rollerDateID: importVM.rollerDateID,
                    isSettling: importVM.rollerDateID != importVM.committedDateID,
                    photoCountByDayKey: importVM.photoCountByDayKey,
                    appearanceMode: appearanceMode,
                    onRollerDateChanged: { newID, immediate in
                        importVM.setRollerDateID(newID, immediate: immediate)
                    },
                    onJumpToDayKey: { dayKey in
                        importVM.jumpRollerToDayKey(dayKey)
                    }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(CullTheme.surfaceBackground)
    }

    private func buildRollerSlots() -> [VerticalDateRollerView.RollerSlot] {
        var slots: [VerticalDateRollerView.RollerSlot] = [
            VerticalDateRollerView.RollerSlot(
                id: "ALL_DATES",
                bucketID: nil,
                title: "All Dates",
                subtitle: "\(importVM.allScannedItems.count) shots · \(importVM.availableShootingDays.count)d",
                startDayKey: nil,
                endDayKey: nil
            )
        ]
        for bucket in importVM.scrollBuckets {
            slots.append(
                VerticalDateRollerView.RollerSlot(
                    id: bucket.id,
                    bucketID: bucket.id,
                    title: bucket.displayLabel,
                    subtitle: "\(bucket.itemCount) shot\(bucket.itemCount == 1 ? "" : "s") · \(bucket.yearLabel)",
                    startDayKey: bucket.startDayKey,
                    endDayKey: bucket.endDayKey
                )
            )
        }
        return slots
    }

    // MARK: - Step 2: Sectioned Gallery with Collapsible Groups, Draggable Separators & Naming Preview

    private var step2OrganizeGroupsView: some View {
        let groups = importVM.currentGroups
        let columnsPerRow = 5

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("← Back to Selection") {
                    importVM.step = .selectPhotos
                }
                .controlSize(.small)

                Divider().frame(height: 16)

                HStack(spacing: 5) {
                    Text("Day Cutoff:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)
                    Picker(
                        "Day Cutoff",
                        selection: Binding(
                            get: { importVM.dayCutoffHour },
                            set: { importVM.updateDayCutoffHour($0) }
                        )
                    ) {
                        ForEach(0..<13, id: \.self) { hour in
                            Text(String(format: "%02d:00 %@", hour == 0 ? 12 : hour, hour == 12 ? "PM" : "AM")).tag(hour)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 100)
                }
                .help("Shots taken past midnight before this hour stay grouped with the previous night's shoot")

                Button("Reset Auto Groups") {
                    importVM.rebuildDefaultGroupsFromSelection()
                }
                .controlSize(.small)

                if groups.count > 1 {
                    Button(importVM.collapsedGroupIDs.isEmpty ? "Collapse All" : "Expand All") {
                        if importVM.collapsedGroupIDs.isEmpty {
                            importVM.collapseAllGroups()
                        } else {
                            importVM.expandAllGroups()
                        }
                    }
                    .controlSize(.small)
                }

                Spacer()

                // Compact live naming mode badge
                Text("Naming: \(importVM.renameMode.shortTitle)\(importVM.zeroPadNumbers && importVM.renameMode != .keepOriginal ? " · Zero-Padded" : "")")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(CullTheme.canvasBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                            )
                    )
                    .help("Configure Import File Naming in Settings (⌘,)")

                Toggle(
                    "Auto-suffix (_1) on conflict",
                    isOn: $importVM.appendSuffixOnDifferentConflict
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(CullTheme.secondaryText)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(CullTheme.surfaceBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            if importVM.editingRoot == nil {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(CullFlag.keepBoth.badgeColor)
                    Text("Configure your Editing Root folder before importing.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)
                    Spacer()
                    Button("Configure Folders…") {
                        dismiss()
                        onConfigureEditingRoot()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(CullFlag.keepBoth.badgeColor.opacity(0.14))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        ImportGroupSectionCard(
                            group: group,
                            editingRoot: importVM.editingRoot,
                            columnsPerRow: columnsPerRow,
                            isCollapsed: importVM.collapsedGroupIDs.contains(group.id),
                            renameMode: importVM.renameMode,
                            zeroPadNumbers: importVM.zeroPadNumbers,
                            imagePipeline: importVM.imagePipeline,
                            descriptionBinding: Binding(
                                get: { importVM.description(forGroupID: group.id) },
                                set: { importVM.setDescription($0, forGroupID: group.id) }
                            ),
                            onToggleCollapse: {
                                importVM.toggleGroupCollapsed(group.id)
                            },
                            onSplitBeforeGlobalIndex: { globalIdx in
                                importVM.splitBefore(globalItemIndex: globalIdx)
                            }
                        )

                        if group.groupIndex < groups.count - 1 {
                            DraggableGroupSeparatorBar(
                                separatorIndex: group.groupIndex,
                                currentSplitIndex: importVM.splitIndices[group.groupIndex],
                                columnsPerRow: columnsPerRow,
                                onMoveToGlobalIndex: { newIdx in
                                    importVM.moveSeparator(at: group.groupIndex, toGlobalIndex: newIdx)
                                },
                                onNudge: { delta in
                                    importVM.nudgeSeparator(at: group.groupIndex, by: delta)
                                },
                                onMergeWithAbove: {
                                    importVM.mergeSeparator(at: group.groupIndex)
                                }
                            )
                        }
                    }
                }
                .padding(16)
            }
            .background(CullTheme.canvasBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            HStack {
                if let shortfall = importVM.spaceShortfallBytes {
                    Label("These may not fit: free up about \(PhotoMetadata.formatBytes(shortfall)) first.", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CullFlag.keepBoth.badgeColor)
                        .help("If the disk fills up, the import stops and keeps what it has copied so far")
                } else {
                    Text("Drag any divider bar up/down across rows, hover between thumbnails to split mid-row, or click Merge with above.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.mutedText)
                }
                Spacer()
                Text("\(groups.count) folder\(groups.count == 1 ? "" : "s") · \(importVM.selectedTotalFiles) files (\(PhotoMetadata.formatBytes(importVM.selectedTotalBytes)))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)

                Button("Copy \(importVM.selectedTotalFiles) Files to EDITING") {
                    importVM.requestStartCopyImport()
                }
                .buttonStyle(.borderedProminent)
                .disabled(importVM.editingRoot == nil || groups.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(CullTheme.surfaceBackground)
        }
    }

    // MARK: - Step 3: Live Copy Progress

    private var step3ImportingView: some View {
        let progress = importVM.copyProgress ?? ImportCopyProgress(
            completedFiles: 0,
            totalFiles: 1,
            currentFileName: "Starting copy…",
            currentDestinationFolderName: ""
        )

        return VStack(spacing: 16) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(CullTheme.primaryText)
            Text("Copying Photos into EDITING/ & EDITING/jpegs/…")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)
            Text("Every copy is checked against the original. Nothing on the card is moved or deleted.")
                .font(.system(size: 12))
                .foregroundStyle(CullTheme.secondaryText)

            VStack(spacing: 8) {
                ProgressView(value: progress.fraction, total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(width: 440)

                HStack {
                    Text(progress.currentFileName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                    Spacer()
                    Text("\(progress.completedFiles) / \(progress.totalFiles)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                }
                .frame(width: 440)

                if !progress.currentDestinationFolderName.isEmpty {
                    Text("→ EDITING/\(progress.currentDestinationFolderName)/ (+ EDITING/jpegs/\(progress.currentDestinationFolderName)/)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.mutedText)
                }
            }

            Button(importVM.isStoppingImport ? "Stopping…" : "Stop Import") {
                importVM.stopImport()
            }
            .disabled(importVM.isStoppingImport)
            .help("Finishes the photo being copied, then stops. Photos already copied are kept.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CullTheme.canvasBackground)
    }

    // MARK: - Step 4: Post-Import Summary

    @ViewBuilder
    private var step4SummaryView: some View {
        if let result = importVM.importResult {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: result.allSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(result.allSucceeded ? CullFlag.keepJPEG.badgeColor : CullFlag.keepBoth.badgeColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.wasCancelled ? "Import Stopped" : result.allSucceeded ? "Import Complete" : "Import Completed with Warnings")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(CullTheme.primaryText)
                        Text("Copied \(result.copiedFilesCount) file\(result.copiedFilesCount == 1 ? "" : "s") · Skipped \(result.skippedIdenticalCount) identical · \(result.failures.count) error\(result.failures.count == 1 ? "" : "s")")
                            .font(.system(size: 12))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                    Spacer()
                }

                Divider().overlay(CullTheme.hairlineBorder)

                Text("Imported Shoot Folders")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(result.importedFolders) { folder in
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(CullTheme.secondaryText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.folderName)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(CullTheme.primaryText)
                                    Text("\(folder.copiedFilesCount) copied\(folder.skippedIdenticalCount > 0 ? " · \(folder.skippedIdenticalCount) already existed identically" : "")")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(CullTheme.secondaryText)
                                }
                                Spacer()
                                Button("Open in FujiCull") {
                                    let url = folder.folderURL
                                    dismiss()
                                    onOpenImportedFolder(url)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(CullTheme.canvasBackground)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                        }
                    }
                }
                .frame(maxHeight: 280)

                if !result.failures.isEmpty {
                    Text("Errors / Skipped Conflicts (\(result.failures.count))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CullFlag.discard.badgeColor)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(result.failures) { err in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(err.fileName)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(CullTheme.primaryText)
                                    Text(err.message)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(CullTheme.secondaryText)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.canvasBackground))
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                }

                Spacer()

                HStack {
                    if importVM.isEjecting {
                        ProgressView().controlSize(.small)
                        Text("Ejecting…")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.secondaryText)
                    } else {
                        if let card = importVM.ejectableCard {
                            Button("Eject \"\(card.name)\"") { importVM.ejectCard() }
                        }
                        if let message = importVM.ejectMessage {
                            Text(message)
                                .font(.system(size: 11))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                    }
                    Spacer()
                    Button("Done") {
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
        }
    }
}

// MARK: - Subviews for SD Card Importer

private struct ImportSelectableTile: View {
    let item: ImportPhotoItem
    let isSelected: Bool
    let wasImportedBefore: Bool
    let thumbnailHeight: CGFloat
    let dayLabel: String
    let imagePipeline: ImageCachePipeline
    let onTap: () -> Void

    @ViewState private var thumb: CGImage?

    private var requestPx: Int {
        thumbnailHeight > 140 ? 480 : 280
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                CullTheme.surfaceBackground

                if let cg = resolvedThumb {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: thumbnailHeight)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                // Selection checkmark badge + Pair type badge (full brightness, NEVER dimmed when unselected)
                VStack {
                    HStack {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isSelected ? CullFlag.keepJPEG.badgeColor : Color.white.opacity(0.85))
                            .shadow(color: .black.opacity(0.65), radius: 2)
                        Spacer()
                        Text(item.pairType.badgeLabel)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.10, opacity: 0.80)))
                    }
                    Spacer()
                    if wasImportedBefore {
                        HStack {
                            Label("Imported", systemImage: "checkmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.10, opacity: 0.80)))
                            Spacer()
                        }
                    }
                }
                .padding(6)
            }
            .frame(height: thumbnailHeight)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(
                        isSelected ? CullFlag.keepJPEG.badgeColor : CullTheme.hairlineBorder,
                        lineWidth: isSelected ? 2.5 : 1
                    )
            )

            HStack(spacing: 4) {
                Text(item.baseName)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(dayLabel)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
            }
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? CullTheme.elevatedSurface : CullTheme.surfaceBackground.opacity(0.55))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.baseName), \(item.pairType.badgeLabel), \(dayLabel)\(wasImportedBefore ? ", imported before" : "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onTap)
        .task(id: "\(item.thumbnailSourceURL?.path ?? "")-\(requestPx)") {
            guard let url = item.thumbnailSourceURL else {
                thumb = nil
                return
            }
            if let cached = imagePipeline.cachedThumbnail(for: url, maxPixelSize: requestPx) {
                thumb = cached
                return
            }
            thumb = nil
            let loaded = await imagePipeline.loadThumbnail(for: url, maxPixelSize: requestPx)
            if !Task.isCancelled { thumb = loaded }
        }
    }

    private var resolvedThumb: CGImage? {
        if let thumb { return thumb }
        if let url = item.thumbnailSourceURL {
            return imagePipeline.cachedThumbnail(for: url, maxPixelSize: requestPx)
        }
        return nil
    }
}

private struct ImportGroupSectionCard: View {
    let group: ImportGroupSection
    let editingRoot: URL?
    let columnsPerRow: Int
    let isCollapsed: Bool
    let renameMode: ImportRenameMode
    let zeroPadNumbers: Bool
    let imagePipeline: ImageCachePipeline
    @Binding var descriptionBinding: String
    let onToggleCollapse: () -> Void
    let onSplitBeforeGlobalIndex: (Int) -> Void

    private var chunkedRows: [[(globalIndex: Int, item: ImportPhotoItem)]] {
        let indexed = group.items.enumerated().map { (group.startIndex + $0.offset, $0.element) }
        var rows: [[(Int, ImportPhotoItem)]] = []
        var idx = 0
        while idx < indexed.count {
            let end = min(idx + columnsPerRow, indexed.count)
            rows.append(Array(indexed[idx..<end]))
            idx = end
        }
        return rows
    }

    var body: some View {
        let previewName = ImportNamingEngine.previewExample(
            folderName: group.computedFolderName,
            sampleCount: group.items.count,
            mode: renameMode,
            zeroPad: zeroPadNumbers
        )

        VStack(alignment: .leading, spacing: isCollapsed ? 0 : 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button(action: onToggleCollapse) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(CullTheme.secondaryText)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help(isCollapsed ? "Expand group thumbnails" : "Collapse group thumbnails")
                    .accessibilityLabel(isCollapsed ? "Expand group thumbnails" : "Collapse group thumbnails")

                    Text(group.dateRangeLabel)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)

                    Text("\(group.items.count) shot\(group.items.count == 1 ? "" : "s") · \(group.totalFileCount) files · \(PhotoMetadata.formatBytes(group.totalBytes))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)

                    Spacer()

                    TextField("Optional custom description (e.g. London Trip)…", text: $descriptionBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .frame(width: 280)
                }

                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 10))
                        .foregroundStyle(CullFlag.keepJPEG.badgeColor)
                    Text("\(editingRoot?.lastPathComponent ?? "EDITING")/\(group.computedFolderName)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("·")
                        .foregroundStyle(CullTheme.mutedText)

                    Text("Example: \(previewName)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.leading, 26)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CullTheme.surfaceBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )

            if !isCollapsed {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(chunkedRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 0) {
                            ForEach(row, id: \.item.id) { entry in
                                if entry.globalIndex > group.startIndex {
                                    InlineSplitAffordance(
                                        onSplit: { onSplitBeforeGlobalIndex(entry.globalIndex) }
                                    )
                                } else {
                                    Color.clear.frame(width: 6)
                                }

                                ImportGroupThumbnailCell(
                                    item: entry.item,
                                    imagePipeline: imagePipeline
                                )
                                .frame(maxWidth: .infinity)
                            }

                            if row.count < columnsPerRow {
                                ForEach(0..<(columnsPerRow - row.count), id: \.self) { _ in
                                    Color.clear.frame(width: 14)
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CullTheme.elevatedSurface.opacity(0.45))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                )
        )
    }
}

private struct InlineSplitAffordance: View {
    let onSplit: () -> Void
    @ViewState private var isHovering = false

    var body: some View {
        Button(action: onSplit) {
            ZStack {
                Rectangle()
                    .fill(isHovering ? CullFlag.keepBoth.badgeColor : Color.clear)
                    .frame(width: isHovering ? 2.5 : 1)
                    .frame(height: 92)

                if isHovering {
                    Image(systemName: "scissors")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.black)
                        .padding(3)
                        .background(Circle().fill(CullFlag.keepBoth.badgeColor))
                }
            }
            .frame(width: 14, height: 108)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Split group here")
        .accessibilityLabel("Split group here")
    }
}

private struct ImportGroupThumbnailCell: View {
    let item: ImportPhotoItem
    let imagePipeline: ImageCachePipeline
    @ViewState private var thumb: CGImage?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                CullTheme.surfaceBackground
                if let cg = resolvedThumb {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 88)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                VStack {
                    Spacer()
                    HStack {
                        Text(item.pairType.badgeLabel)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.10, opacity: 0.80)))
                        Spacer()
                    }
                }
                .padding(4)
            }
            .frame(height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(CullTheme.hairlineBorder, lineWidth: 1)
            )

            HStack {
                Text(item.baseName)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .lineLimit(1)
                Spacer()
                Text(Self.timeFormatter.string(from: item.captureDate))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(CullTheme.mutedText)
            }
        }
        .task(id: item.thumbnailSourceURL) {
            guard let url = item.thumbnailSourceURL else {
                thumb = nil
                return
            }
            if let cached = imagePipeline.cachedThumbnail(for: url, maxPixelSize: 240) {
                thumb = cached
                return
            }
            thumb = nil
            let loaded = await imagePipeline.loadThumbnail(for: url, maxPixelSize: 240)
            if !Task.isCancelled { thumb = loaded }
        }
    }

    private var resolvedThumb: CGImage? {
        if let thumb { return thumb }
        if let url = item.thumbnailSourceURL {
            return imagePipeline.cachedThumbnail(for: url, maxPixelSize: 240)
        }
        return nil
    }
}

private struct DraggableGroupSeparatorBar: View {
    let separatorIndex: Int
    let currentSplitIndex: Int
    let columnsPerRow: Int
    let onMoveToGlobalIndex: (Int) -> Void
    let onNudge: (Int) -> Void
    let onMergeWithAbove: () -> Void

    @ViewState private var isHovering = false
    @ViewState private var didPushCursor = false
    @ViewState private var dragStartSplit: Int?
    @ViewState private var dragDeltaItems: Int = 0

    private let estimatedRowHeight: CGFloat = 114.0

    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(isHovering || dragStartSplit != nil ? CullFlag.keepBoth.badgeColor : CullTheme.strongBorder)
                .frame(height: isHovering || dragStartSplit != nil ? 2 : 1)

            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                Text(dragStatusLabel)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(isHovering || dragStartSplit != nil ? Color.black : CullTheme.primaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(isHovering || dragStartSplit != nil ? CullFlag.keepBoth.badgeColor : CullTheme.elevatedSurface)
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(isHovering || dragStartSplit != nil ? CullFlag.keepBoth.badgeColor : CullTheme.strongBorder, lineWidth: 1)
                    )
            )
            .contentShape(Capsule())
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    if !didPushCursor {
                        NSCursor.resizeUpDown.push()
                        didPushCursor = true
                    }
                } else {
                    if didPushCursor {
                        NSCursor.pop()
                        didPushCursor = false
                    }
                }
            }
            .onDisappear {
                if didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
                isHovering = false
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartSplit == nil {
                            dragStartSplit = currentSplitIndex
                        }
                        guard let start = dragStartSplit else { return }
                        let rowShift = Int(round(value.translation.height / estimatedRowHeight))
                        let fineShift = rowShift * columnsPerRow
                        dragDeltaItems = fineShift
                        onMoveToGlobalIndex(start + fineShift)
                    }
                    .onEnded { _ in
                        dragStartSplit = nil
                        dragDeltaItems = 0
                    }
            )
            .help("Drag up or down across rows to shift the boundary between these two groups")

            HStack(spacing: 2) {
                Button {
                    onNudge(-1)
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 9.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                .help("Move last photo of upper group into lower group")
                .accessibilityLabel("Move last photo of upper group into lower group")

                Button {
                    onNudge(1)
                } label: {
                    Image(systemName: "arrow.up.to.line")
                        .font(.system(size: 9.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                .help("Move first photo of lower group into upper group")
                .accessibilityLabel("Move first photo of lower group into upper group")
            }

            Button(action: onMergeWithAbove) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.and.down.and.sparkles")
                        .font(.system(size: 9.5))
                    Text("Merge with above")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(CullTheme.primaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(CullTheme.elevatedSurface)
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
            }
            .buttonStyle(.plain)
            .help("Combine this group with the group directly above")

            Rectangle()
                .fill(isHovering || dragStartSplit != nil ? CullFlag.keepBoth.badgeColor : CullTheme.strongBorder)
                .frame(height: isHovering || dragStartSplit != nil ? 2 : 1)
        }
        .padding(.vertical, 10)
    }

    private var dragStatusLabel: String {
        if dragStartSplit != nil {
            if dragDeltaItems < 0 {
                return "Shifting \(abs(dragDeltaItems)) shot\(abs(dragDeltaItems) == 1 ? "" : "s") down"
            } else if dragDeltaItems > 0 {
                return "Shifting \(dragDeltaItems) shot\(dragDeltaItems == 1 ? "" : "s") up"
            }
            return "Dragging boundary…"
        }
        return "Drag Divider"
    }
}

// MARK: - Overlapping Dates Confirmation Sheet (Section 6)

private struct ImportOverlapConfirmationSheet: View {
    let matches: [ImportOverlapMatch]
    @Binding var resolutions: [UUID: ImportOverlapChoice]
    let appearanceMode: AppAppearanceMode
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 22))
                    .foregroundStyle(CullFlag.keepBoth.badgeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Overlapping Dates Detected")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("\(matches.count) import group\(matches.count == 1 ? "" : "s") overlap\(matches.count == 1 ? "s" : "") existing shoot folder\(matches.count == 1 ? "" : "s") in EDITING/.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
            }

            Divider().overlay(CullTheme.hairlineBorder)

            Text("Merging inherits the existing folder's custom description, extends its compact date range across EDITING/, EDITING/jpegs/, and FINAL/ if needed, skips exact duplicates, and continues numbering from max + 1.")
                .font(.system(size: 11))
                .foregroundStyle(CullTheme.secondaryText)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(matches) { match in
                        overlapCard(match: match)
                    }
                }
            }
            .frame(maxHeight: 340)

            Divider().overlay(CullTheme.hairlineBorder)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Proceed with Import", action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 580)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func overlapCard(match: ImportOverlapMatch) -> some View {
        let groupID = match.group.id
        let defaultTarget = match.overlappingExistingFolders.first?.url
        let currentChoice = resolutions[groupID] ?? (defaultTarget.map { .mergeIntoExisting(targetFolderURL: $0) } ?? .createSeparateFolder)
        let isMergeSelected: Bool = {
            if case .mergeIntoExisting = currentChoice { return true }
            return false
        }()
        let selectedTargetURL: URL? = {
            if case .mergeIntoExisting(let url) = currentChoice { return url }
            return defaultTarget
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.secondaryText)
                Text(match.group.computedFolderName)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                Spacer()
                Text("\(match.group.items.count) shot\(match.group.items.count == 1 ? "" : "s") · \(match.group.totalFileCount) files")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
            }

            VStack(alignment: .leading, spacing: 6) {
                // Option 1 (Default): Merge into existing folder
                HStack(spacing: 8) {
                    Button {
                        if let url = selectedTargetURL ?? defaultTarget {
                            resolutions[groupID] = .mergeIntoExisting(targetFolderURL: url)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isMergeSelected ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(isMergeSelected ? CullFlag.keepRAW.badgeColor : CullTheme.mutedText)
                            Text("Merge into existing folder:")
                                .font(.system(size: 11.5, weight: isMergeSelected ? .semibold : .regular))
                                .foregroundStyle(CullTheme.primaryText)
                        }
                    }
                    .buttonStyle(.plain)

                    if match.overlappingExistingFolders.count > 1 {
                        Picker(
                            "Target Folder",
                            selection: Binding<URL>(
                                get: { selectedTargetURL ?? match.overlappingExistingFolders[0].url },
                                set: { resolutions[groupID] = .mergeIntoExisting(targetFolderURL: $0) }
                            )
                        ) {
                            ForEach(match.overlappingExistingFolders) { existing in
                                Text("\(existing.relativePath) (\(existing.rawCount) RAW, \(existing.jpegCount) JPG)")
                                    .tag(existing.url)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    } else if let only = match.overlappingExistingFolders.first {
                        HStack(spacing: 5) {
                            Text(only.relativePath)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(CullTheme.primaryText)
                            Text("(\(only.rawCount) RAW · \(only.jpegCount) JPG)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                    }
                }

                // Option 2: Create a separate folder
                Button {
                    resolutions[groupID] = .createSeparateFolder
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: !isMergeSelected ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 12))
                            .foregroundStyle(!isMergeSelected ? CullFlag.keepRAW.badgeColor : CullTheme.mutedText)
                        Text("Create a separate folder instead")
                            .font(.system(size: 11.5, weight: !isMergeSelected ? .semibold : .regular))
                            .foregroundStyle(CullTheme.primaryText)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 4)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(CullTheme.canvasBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                )
        )
    }
}
