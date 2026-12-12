import AppKit
import CoreGraphics
import SwiftUI

/// Full SD Card / Folder Importer sheet with:
/// - Auto-detected removable DCIM volumes + manual folder picker
/// - Photo-only recursive scan (all video files ignored)
/// - V3 Scrollable Discrete Date-Range Selector (customizable 1–30 day buckets), Single Date picker, and Custom Date Range picker
/// - Late-night day-cutoff chronological grouping
/// - Interactive Sectioned Gallery with collapsible groups, draggable horizontal separators, inline mid-row "Split here",
///   "Merge with above", custom descriptions, and live `EDITING/<folderName>` previews
/// - Safe copy-only import execution with identical-file deduplication and post-import folder launcher.
public struct SDCardImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var importVM: SDCardImportViewModel

    public let appearanceMode: AppAppearanceMode
    public let onOpenImportedFolder: (URL) -> Void
    public let onConfigureEditingRoot: () -> Void

    public init(
        editingRoot: URL?,
        dayCutoffHour: Int,
        scrollSpanDays: Int,
        appearanceMode: AppAppearanceMode,
        imagePipeline: ImageCachePipeline,
        onDayCutoffChanged: @escaping (Int) -> Void,
        onScrollSpanChanged: @escaping (Int) -> Void,
        onOpenImportedFolder: @escaping (URL) -> Void,
        onConfigureEditingRoot: @escaping () -> Void
    ) {
        self._importVM = StateObject(
            wrappedValue: SDCardImportViewModel(
                editingRoot: editingRoot,
                dayCutoffHour: dayCutoffHour,
                scrollSpanDays: scrollSpanDays,
                imagePipeline: imagePipeline,
                onDayCutoffChanged: onDayCutoffChanged,
                onScrollSpanChanged: onScrollSpanChanged
            )
        )
        self.appearanceMode = appearanceMode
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
        .frame(width: 1000, height: 720)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(importVM.step == .importing)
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
                Text("Copy-only import into EDITING/ · Pairs RAW+JPEG · Ignores all video files")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.secondaryText)
            }

            Spacer()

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
        .padding(.vertical, 12)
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

    // MARK: - Step 1: Source Detection & Scrollable Date-Range Selector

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

            // V3 Compact Date Selector (Scroll Ranges / Single Date / Custom Date Range)
            if !importVM.allScannedItems.isEmpty {
                dateRangeSelectorPanel
                Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)
            }

            // Main selection grid or empty/scanning state
            if importVM.isScanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning photos in \(importVM.selectedSourceName ?? "source")…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("\(importVM.scannedRawFileCount) image file\(importVM.scannedRawFileCount == 1 ? "" : "s") discovered (video files ignored)")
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
                    Text("FujiCull recursively pairs RAW + JPEG photos chronologically and ignores all .MOV / .MP4 video files.")
                        .font(.system(size: 12))
                        .foregroundStyle(CullTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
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
                        importVM.dateFilterMode = .scrollBuckets
                        importVM.selectedBucketID = nil
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CullTheme.canvasBackground)
            } else {
                ScrollView {
                    let columns = Array(repeating: GridItem(.flexible(minimum: 135), spacing: 10), count: 6)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(importVM.filteredStep1Items) { item in
                            ImportSelectableTile(
                                item: item,
                                isSelected: importVM.selectedItemIDs.contains(item.id),
                                dayLabel: ImportGroupingEngine.shootingDayString(
                                    for: item.captureDate,
                                    cutoffHour: importVM.dayCutoffHour
                                ),
                                imagePipeline: importVM.imagePipeline,
                                onTap: {
                                    let flags = NSApp.currentEvent?.modifierFlags ?? []
                                    importVM.handleItemClick(
                                        item,
                                        isShiftHeld: flags.contains(.shift),
                                        isCommandHeld: flags.contains(.command)
                                    )
                                }
                            )
                        }
                    }
                    .padding(14)
                }
                .background(CullTheme.canvasBackground)
            }

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Footer bar
            HStack {
                Text("Click to toggle · Shift+Click for range selection")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.mutedText)
                Spacer()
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

    // MARK: - V3 Scrollable Date-Range Selector Panel

    private var dateRangeSelectorPanel: some View {
        VStack(spacing: 8) {
            // Row 1: Mode switcher + Mode-specific date controls + Bulk selection actions
            HStack(spacing: 10) {
                Picker("Filter Mode", selection: $importVM.dateFilterMode) {
                    ForEach(ImportDateFilterMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)

                if importVM.dateFilterMode == .scrollBuckets {
                    HStack(spacing: 6) {
                        Text("Step Span:")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CullTheme.secondaryText)

                        // Quick presets + custom 1–30 day stepper
                        ForEach([1, 3, 7, 14], id: \.self) { days in
                            Button("\(days)d") {
                                importVM.updateScrollSpanDays(days)
                            }
                            .font(.system(size: 10.5, weight: importVM.scrollSpanDays == days ? .semibold : .regular, design: .monospaced))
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
                            Text("\(importVM.scrollSpanDays) day\(importVM.scrollSpanDays == 1 ? "" : "s")")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(CullTheme.primaryText)
                                .frame(minWidth: 50, alignment: .trailing)
                        }
                        .controlSize(.small)
                    }
                } else if importVM.dateFilterMode == .singleDate {
                    HStack(spacing: 6) {
                        Button {
                            importVM.stepSingleShootingDay(delta: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                        }
                        .buttonStyle(.plain)
                        .help("Previous shooting day with photos")

                        DatePicker(
                            "Date",
                            selection: $importVM.customSingleDate,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)

                        Button {
                            importVM.stepSingleShootingDay(delta: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                        }
                        .buttonStyle(.plain)
                        .help("Next shooting day with photos")
                    }
                } else if importVM.dateFilterMode == .customRange {
                    HStack(spacing: 6) {
                        DatePicker("From", selection: $importVM.customRangeStart, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                        Text("to")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.mutedText)
                        DatePicker("To", selection: $importVM.customRangeEnd, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                    }
                }

                Spacer(minLength: 6)

                // Selection helpers for the currently filtered date window
                HStack(spacing: 6) {
                    Text("\(importVM.filteredStep1Items.count) shown")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)

                    Button("Select Shown") { importVM.selectAllVisible() }
                        .controlSize(.small)
                    Button("Only Shown") { importVM.selectOnlyVisible() }
                        .controlSize(.small)
                        .help("Select ONLY the photos in this date window and deselect others")
                    Button("Deselect Shown") { importVM.deselectAllVisible() }
                        .controlSize(.small)
                }
            }

            // Row 2 (in Scroll Ranges mode): Discrete Scrollable N-Day Range Scroller Carousel
            if importVM.dateFilterMode == .scrollBuckets {
                let buckets = importVM.scrollBuckets
                HStack(spacing: 6) {
                    Button {
                        importVM.stepScrollBucket(delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CullTheme.secondaryText)
                            .frame(width: 24, height: 42)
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
                    .help("Previous \(importVM.scrollSpanDays)-day window")

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: true) {
                            LazyHStack(spacing: 6) {
                                // "All Dates" anchor card
                                bucketCard(
                                    title: "All Dates",
                                    subtitle: "\(importVM.allScannedItems.count) shots · \(importVM.availableShootingDays.count)d",
                                    isSelected: importVM.selectedBucketID == nil
                                ) {
                                    importVM.selectedBucketID = nil
                                }
                                .id("ALL_DATES")

                                ForEach(buckets) { bucket in
                                    bucketCard(
                                        title: bucket.displayLabel,
                                        subtitle: "\(bucket.itemCount) shot\(bucket.itemCount == 1 ? "" : "s") · \(bucket.yearLabel)",
                                        isSelected: importVM.selectedBucketID == bucket.id
                                    ) {
                                        importVM.selectedBucketID = bucket.id
                                    }
                                    .id(bucket.id)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .frame(height: 46)
                        .onChange(of: importVM.selectedBucketID) { _, newID in
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo(newID ?? "ALL_DATES", anchor: .center)
                            }
                        }
                    }

                    Button {
                        importVM.stepScrollBucket(delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CullTheme.secondaryText)
                            .frame(width: 24, height: 42)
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
                    .help("Next \(importVM.scrollSpanDays)-day window")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(CullTheme.surfaceBackground)
    }

    private func bucketCard(
        title: String,
        subtitle: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(isSelected ? CullTheme.secondaryText : CullTheme.mutedText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? CullTheme.controlActive : CullTheme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isSelected ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: isSelected ? 1.5 : 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 2: Sectioned Gallery with Collapsible Groups, Draggable Separators & Custom Folder Naming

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
                            Text(String(format: "%02d:00 AM", hour == 0 ? 12 : hour)).tag(hour)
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
                    Button(importVM.collapsedGroupIndices.isEmpty ? "Collapse All" : "Expand All") {
                        if importVM.collapsedGroupIndices.isEmpty {
                            importVM.collapseAllGroups()
                        } else {
                            importVM.expandAllGroups()
                        }
                    }
                    .controlSize(.small)
                }

                Spacer()

                Toggle(
                    "Auto-suffix (_1) if a different file exists",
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
                            isCollapsed: importVM.collapsedGroupIndices.contains(group.groupIndex),
                            imagePipeline: importVM.imagePipeline,
                            descriptionBinding: Binding(
                                get: {
                                    group.groupIndex < importVM.groupDescriptions.count
                                        ? importVM.groupDescriptions[group.groupIndex]
                                        : ""
                                },
                                set: { importVM.setDescription($0, forGroupIndex: group.groupIndex) }
                            ),
                            onToggleCollapse: {
                                importVM.toggleGroupCollapsed(group.groupIndex)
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
                Text("Drag any divider bar up/down across rows, hover between thumbnails to split mid-row, or click Merge with above.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.mutedText)
                Spacer()
                Text("\(groups.count) folder\(groups.count == 1 ? "" : "s") · \(importVM.selectedTotalFiles) files (\(PhotoMetadata.formatBytes(importVM.selectedTotalBytes)))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)

                Button("Copy \(importVM.selectedTotalFiles) Files to EDITING") {
                    importVM.startCopyImport()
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
            Text("Copying Photos into EDITING/…")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)
            Text("Source files on the SD card are never moved or deleted.")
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
                    Text("→ EDITING/\(progress.currentDestinationFolderName)/")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.mutedText)
                }
            }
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
                        Text(result.allSucceeded ? "Import Complete" : "Import Completed with Warnings")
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
                .frame(maxHeight: 260)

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
    let dayLabel: String
    let imagePipeline: ImageCachePipeline
    let onTap: () -> Void

    @ViewState private var thumb: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                CullTheme.surfaceBackground

                if let cg = resolvedThumb {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 92)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                VStack {
                    HStack {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 15))
                            .foregroundStyle(isSelected ? CullFlag.keepJPEG.badgeColor : Color(white: 0.75, opacity: 0.8))
                            .shadow(color: .black.opacity(0.6), radius: 2)
                        Spacer()
                        Text(item.pairType.badgeLabel)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.10, opacity: 0.80)))
                    }
                    Spacer()
                }
                .padding(5)
            }
            .frame(height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(isSelected ? CullFlag.keepJPEG.badgeColor : CullTheme.hairlineBorder, lineWidth: isSelected ? 2 : 1)
            )
            .opacity(isSelected ? 1.0 : 0.45)

            Text(item.baseName)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.mutedText)
                .lineLimit(1)
            Text(dayLabel)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(CullTheme.mutedText)
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? CullTheme.elevatedSurface.opacity(0.8) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .task(id: item.thumbnailSourceURL) {
            guard let url = item.thumbnailSourceURL else { return }
            if let cached = imagePipeline.cachedThumbnail(for: url, maxPixelSize: 240) {
                thumb = cached
                return
            }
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

private struct ImportGroupSectionCard: View {
    let group: ImportGroupSection
    let editingRoot: URL?
    let columnsPerRow: Int
    let isCollapsed: Bool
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

                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 10))
                        .foregroundStyle(CullFlag.keepJPEG.badgeColor)
                    Text("Target:")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)
                    Text("\(editingRoot?.lastPathComponent ?? "EDITING")/\(group.computedFolderName)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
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
            guard let url = item.thumbnailSourceURL else { return }
            if let cached = imagePipeline.cachedThumbnail(for: url, maxPixelSize: 240) {
                thumb = cached
                return
            }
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
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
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
