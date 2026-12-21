import AppKit
import CoreGraphics
import SwiftUI

/// Chronological Photo Library browsing everything inside the configured `FINAL/` root,
/// with Final/Misc filtering, date range presets & custom date pickers, search, and a full lightbox inspector.
public struct FinalLibraryView: View {
    @ObservedObject public var libraryVM: FinalLibraryViewModel
    @ObservedObject public var mainVM: CullingViewModel

    public init(libraryVM: FinalLibraryViewModel, mainVM: CullingViewModel) {
        self.libraryVM = libraryVM
        self.mainVM = mainVM
    }

    public var body: some View {
        let hideChrome = mainVM.isFullCanvasChromeHidden

        ZStack {
            mainVM.canvasBackgroundColor

            if mainVM.finalRoot == nil {
                unconfiguredFinalRootView
            } else {
                let filtered = libraryVM.filteredItems
                if let lightboxItem = libraryVM.currentLightboxItem {
                    lightboxOverlay(item: lightboxItem, hideChrome: hideChrome, filteredItems: filtered)
                } else {
                    libraryGridContent(hideChrome: hideChrome, filteredItems: filtered)
                }
            }
        }
        .onAppear {
            libraryVM.loadIfNeeded(finalRoot: mainVM.finalRoot)
        }
        .onChange(of: mainVM.finalRoot) { _, newRoot in
            libraryVM.refresh(finalRoot: newRoot)
        }
    }

    // MARK: - Main Chronological Grid View

    private func libraryGridContent(hideChrome: Bool, filteredItems: [LibraryPhotoItem]) -> some View {
        VStack(spacing: 0) {
            if !hideChrome {
                filterControlBar(shownCount: filteredItems.count)

                Rectangle()
                    .fill(CullTheme.hairlineBorder)
                    .frame(height: 1)
            }

            if libraryVM.isScanning && libraryVM.allItems.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning Final Photo Library…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CullTheme.primaryText)
                    if libraryVM.discoveredCount > 0 {
                        Text("\(libraryVM.discoveredCount) photos indexed")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 36, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                    Text(libraryVM.allItems.isEmpty
                         ? "No Photos in Final Root Yet"
                         : "No Photos Match Current Filters")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    if libraryVM.allItems.isEmpty {
                        Text("Final Root: \(mainVM.finalRoot?.path ?? "")")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(CullTheme.secondaryText)
                    } else {
                        Button("Reset Filters") {
                            libraryVM.resetFilters()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    let spacing: CGFloat = 12
                    let horizontalPadding: CGFloat = 18
                    let usableW = max(200, geo.size.width - horizontalPadding * 2)
                    let colCount = max(1, Int((usableW + spacing) / (CGFloat(libraryVM.thumbnailWidth) + spacing)))
                    let columns = Array(repeating: GridItem(.flexible(minimum: 110), spacing: spacing, alignment: .top), count: colCount)
                    let sections = libraryVM.groupedSections

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(sections) { section in
                                VStack(alignment: .leading, spacing: 10) {
                                    // Date Section Header
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(section.displayTitle)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(CullTheme.primaryText)

                                        Text("\(section.items.count) photo\(section.items.count == 1 ? "" : "s")")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(CullTheme.secondaryText)

                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(section.shootNames, id: \.self) { shoot in
                                                    Text(shoot)
                                                        .font(.system(size: 10, design: .monospaced))
                                                        .foregroundStyle(CullTheme.secondaryText)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(
                                                            Capsule(style: .continuous)
                                                                .fill(CullTheme.surfaceBackground)
                                                                .overlay(
                                                                    Capsule(style: .continuous)
                                                                        .stroke(CullTheme.hairlineBorder, lineWidth: 0.75)
                                                                )
                                                        )
                                                }
                                            }
                                        }

                                        Spacer()
                                    }

                                    LazyVGrid(columns: columns, spacing: 12) {
                                        ForEach(section.items) { item in
                                            LibraryPhotoCard(
                                                item: item,
                                                thumbnailHeight: CGFloat(libraryVM.thumbnailWidth) * 0.72,
                                                cacheGeneration: mainVM.cacheGeneration,
                                                imagePipeline: libraryVM.imagePipeline,
                                                onOpen: { libraryVM.openLightbox(for: item) },
                                                onRevealInFinder: { libraryVM.revealInFinder(item.url) }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, 16)
                    }
                }
            }

            // Optional collapsible bottom filmstrip in Library View (toggled via Filmstrip button or B)
            if !hideChrome && libraryVM.isFilmstripVisible && !filteredItems.isEmpty {
                libraryFilmstripView(items: filteredItems)
            }
        }
    }

    // MARK: - Top Filter Bar

    private func filterControlBar(shownCount: Int) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Misc Filter Segmented Control (All / Final Only / Misc Only)
                HStack(spacing: 2) {
                    ForEach(LibraryMiscFilter.allCases) { filter in
                        let active = libraryVM.miscFilter == filter
                        let countLabel: Int = {
                            switch filter {
                            case .all: return libraryVM.allItems.count
                            case .finalOnly: return libraryVM.totalFinalOnlyCount
                            case .miscOnly: return libraryVM.totalMiscOnlyCount
                            }
                        }()

                        Button {
                            libraryVM.miscFilter = filter
                        } label: {
                            HStack(spacing: 4) {
                                if filter == .miscOnly {
                                    Circle()
                                        .fill(CullFlag.keepJPEGMisc.badgeColor)
                                        .frame(width: 6, height: 6)
                                } else if filter == .finalOnly {
                                    Circle()
                                        .fill(CullFlag.keepJPEG.badgeColor)
                                        .frame(width: 6, height: 6)
                                }
                                Text(filter.title)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                                Text("\(countLabel)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(active ? CullTheme.primaryText : CullTheme.mutedText)
                            }
                            .fixedSize()
                            .foregroundStyle(active ? CullTheme.primaryText : CullTheme.secondaryText)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(active ? CullTheme.controlActive : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )

                // Date Preset Picker
                Picker("Date Range", selection: $libraryVM.datePreset) {
                    ForEach(LibraryDatePreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 122)

                // Shared Fluid Custom Calendar + Backspace-Editable Start/End Date Range Control
                if libraryVM.datePreset == .customRange {
                    EditableDateRangeControl(
                        startDate: $libraryVM.customStartDate,
                        endDate: $libraryVM.customEndDate,
                        photoCountByDayKey: libraryVM.photoCountByDayKey,
                        appearanceMode: mainVM.appearanceMode
                    )
                }

                // Search input
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(CullTheme.mutedText)
                    TextField("Search filename or shoot…", text: $libraryVM.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: 155)
                        .onSubmit {
                            mainVM.resignTextInputFocus()
                        }
                        .onExitCommand {
                            mainVM.resignTextInputFocus()
                        }
                    if !libraryVM.searchQuery.isEmpty {
                        Button {
                            libraryVM.searchQuery = ""
                            mainVM.resignTextInputFocus()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(CullTheme.mutedText)
                        }
                        .buttonStyle(.plain)
                        .help("Clear search")
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )

                Spacer(minLength: 6)

                // Showing count
                Text("\(shownCount) shown")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                    .fixedSize()

                // Sort Direction Toggle
                Button {
                    libraryVM.sortNewestFirst.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: libraryVM.sortNewestFirst ? "arrow.down" : "arrow.up")
                            .font(.system(size: 9.5))
                        Text(libraryVM.sortNewestFirst ? "Newest" : "Oldest")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(CullTheme.secondaryText)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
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
                .help("Toggle Chronological Sort Order")

                // Thumbnail Size Slider
                HStack(spacing: 5) {
                    Image(systemName: "photo")
                        .font(.system(size: 9))
                        .foregroundStyle(CullTheme.mutedText)
                    Slider(value: $libraryVM.thumbnailWidth, in: 130...320)
                        .accessibilityLabel("Thumbnail size")
                        .controlSize(.mini)
                        .frame(width: 84)
                    Image(systemName: "photo")
                        .font(.system(size: 12))
                        .foregroundStyle(CullTheme.secondaryText)
                }

                // Filmstrip Toggle Button (matches Cull view filmstrip controls)
                Button {
                    libraryVM.toggleFilmstrip()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: libraryVM.isFilmstripVisible ? "rectangle.bottomthird.inset.filled" : "rectangle")
                            .font(.system(size: 10))
                        Text("Filmstrip")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(libraryVM.isFilmstripVisible ? CullTheme.primaryText : CullTheme.secondaryText)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(libraryVM.isFilmstripVisible ? CullTheme.controlActive : CullTheme.elevatedSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(libraryVM.isFilmstripVisible ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
                .help("Toggle Bottom Filmstrip (B)")

                // Refresh Library & Workspace (⌘R)
                Button {
                    mainVM.refreshWorkspaceAndLibrary()
                } label: {
                    Group {
                        if libraryVM.isScanning || mainVM.isRefreshingWorkspace {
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
                .disabled(libraryVM.isScanning || mainVM.isRefreshingWorkspace)
                .help("Refresh Folders & Library (⌘R)")
                .accessibilityLabel("Refresh Folders & Library")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(CullTheme.surfaceBackground)
        }
    }

    // MARK: - Full-Size Lightbox Inspector

    private func lightboxOverlay(item: LibraryPhotoItem, hideChrome: Bool, filteredItems: [LibraryPhotoItem]) -> some View {
        VStack(spacing: 0) {
            if !hideChrome {
                // Lightbox Top Bar
                HStack(spacing: 10) {
                    Button {
                        libraryVM.closeLightbox()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Back to Library")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(CullTheme.primaryText)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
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

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(item.fileName)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(CullTheme.primaryText)
                            if item.isMisc {
                                Text("MISC")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(CullFlag.keepJPEGMisc.badgeColor))
                            }
                        }
                        Text("\(item.shootFolderLabel) · \(PhotoMetadata.formatBytes(item.fileSizeBytes))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(CullTheme.secondaryText)
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        Button {
                            libraryVM.selectPreviousLightbox()
                        } label: {
                            Image(systemName: "chevron.left")
                                .frame(width: 26, height: 26)
                                .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface))
                        }
                        .buttonStyle(.plain)
                        .help("Previous photo (←)")
                        .accessibilityLabel("Previous photo")

                        Button {
                            libraryVM.selectNextLightbox()
                        } label: {
                            Image(systemName: "chevron.right")
                                .frame(width: 26, height: 26)
                                .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface))
                        }
                        .buttonStyle(.plain)
                        .help("Next photo (→)")
                        .accessibilityLabel("Next photo")
                    }

                    // Library Zoom Controls (- / Fit / +) matching Cull viewer
                    HStack(spacing: 2) {
                        Button {
                            libraryVM.zoomOutLightbox()
                        } label: {
                            Image(systemName: "minus")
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
                        .help("Zoom Out (-, down to 50% of Fit)")
                        .accessibilityLabel("Zoom Out")

                        Button {
                            libraryVM.toggleLightboxFitAndOneToOne()
                        } label: {
                            Text(libraryVM.lightboxZoomDisplayLabel)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(CullTheme.primaryText)
                                .frame(minWidth: 38, minHeight: 26, maxHeight: 26)
                                .padding(.horizontal, 5)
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
                        .help("Toggle Fit-to-View / 100% 1:1 Pixel Zoom (Z)")

                        Button {
                            libraryVM.zoomInLightbox()
                        } label: {
                            Image(systemName: "plus")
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
                        .help("Zoom In (+)")
                        .accessibilityLabel("Zoom In")
                    }

                    Button {
                        libraryVM.toggleFilmstrip()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: libraryVM.isFilmstripVisible ? "rectangle.bottomthird.inset.filled" : "rectangle")
                                .font(.system(size: 10))
                            Text("Filmstrip")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(libraryVM.isFilmstripVisible ? CullTheme.primaryText : CullTheme.secondaryText)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(libraryVM.isFilmstripVisible ? CullTheme.controlActive : CullTheme.elevatedSurface)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Bottom Filmstrip (B)")

                    Button {
                        libraryVM.revealInFinder(item.url)
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)

                    Button {
                        libraryVM.showLightboxInspector.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(libraryVM.showLightboxInspector ? CullTheme.primaryText : CullTheme.secondaryText)
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(libraryVM.showLightboxInspector ? CullTheme.controlActive : CullTheme.elevatedSurface)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Metadata Inspector (I)")
                    .accessibilityLabel("Toggle Metadata Inspector")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(CullTheme.surfaceBackground)

                Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)
            }

            HStack(spacing: 0) {
                ZStack {
                    mainVM.canvasBackgroundColor

                    PhotoViewportRepresentable(
                        content: .single(decoded: libraryVM.lightboxDecodedImage),
                        transform: libraryVM.lightboxTransform,
                        backgroundColor: mainVM.nsCanvasBackgroundColor,
                        onTransformChange: { libraryVM.updateLightboxTransform($0) },
                        onFitScaleMeasured: { libraryVM.activeLightboxFitScale = $0 }
                    )

                    if libraryVM.isLoadingLightboxImage && libraryVM.lightboxDecodedImage == nil {
                        ProgressView()
                    }

                    if !libraryVM.lightboxTransform.isFitToView || libraryVM.isUpgradingLightboxFullRes {
                        VStack {
                            HStack {
                                HStack(spacing: 6) {
                                    Text(libraryVM.lightboxZoomDisplayLabel)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color.white.opacity(0.92))
                                    if libraryVM.isUpgradingLightboxFullRes {
                                        Text("· Loading 1:1…")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(Color.white.opacity(0.75))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color(white: 0.10, opacity: 0.80))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .stroke(Color.white.opacity(0.25), lineWidth: 0.5)
                                        )
                                )
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(10)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !hideChrome && libraryVM.showLightboxInspector {
                    MetadataInspectorView(
                        pair: PhotoPair(
                            id: item.id,
                            baseName: item.baseName,
                            rawURL: item.imageRole == .raw ? item.url : nil,
                            jpegURL: item.imageRole == .jpeg ? item.url : nil
                        ),
                        metadata: libraryVM.lightboxMetadata,
                        isLoading: libraryVM.lightboxMetadata == nil,
                        rawLensProfileSupported: nil,
                        visibleFields: mainVM.visibleMetadataFields,
                        appearanceMode: mainVM.appearanceMode,
                        onToggleField: { mainVM.toggleMetadataField($0) },
                        onApplyFieldPreset: { mainVM.applyMetadataFieldPreset($0) },
                        onClose: { libraryVM.showLightboxInspector = false }
                    )
                }
            }

            if !hideChrome && libraryVM.isFilmstripVisible && !filteredItems.isEmpty {
                libraryFilmstripView(items: filteredItems)
            }
        }
    }

    // MARK: - Collapsible Bottom Filmstrip for Library View

    private func libraryFilmstripView(items: [LibraryPhotoItem]) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 6) {
                        ForEach(items) { item in
                            LibraryFilmstripThumb(
                                item: item,
                                isSelected: libraryVM.lightboxItemID == item.id,
                                cacheGeneration: mainVM.cacheGeneration,
                                imagePipeline: libraryVM.imagePipeline,
                                onSelect: {
                                    libraryVM.openLightbox(for: item)
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
                .frame(height: 108)
                .background(CullTheme.canvasBackground)
                .onChange(of: libraryVM.lightboxItemID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
                .onAppear {
                    if let currentID = libraryVM.lightboxItemID {
                        proxy.scrollTo(currentID, anchor: .center)
                    }
                }
            }
        }
        .background(CullTheme.surfaceBackground)
    }

    private var unconfiguredFinalRootView: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(CullTheme.mutedText)
            Text("Configure Your Final Root Folder")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)
            Text("Set your Final Root directory (e.g. /Volumes/SSD/FINAL) to browse your completed photo library chronologically.")
                .font(.system(size: 12))
                .foregroundStyle(CullTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Button("Configure Folders…") {
                mainVM.showFolderSetupSheet = true
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LibraryPhotoCard: View {
    let item: LibraryPhotoItem
    let thumbnailHeight: CGFloat
    let cacheGeneration: Int
    let imagePipeline: ImageCachePipeline
    let onOpen: () -> Void
    let onRevealInFinder: () -> Void

    @ViewState private var thumb: CGImage?
    @ViewState private var isHovering = false

    private var requestPx: Int {
        thumbnailHeight > 170 ? 520 : 360
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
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
                        .font(.system(size: 20, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                VStack {
                    HStack {
                        Spacer()
                        if item.isMisc {
                            Text("MISC")
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(CullFlag.keepJPEGMisc.badgeColor.opacity(0.92))
                                )
                        }
                    }
                    Spacer()
                }
                .padding(6)
            }
            .frame(height: thumbnailHeight)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isHovering ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: isHovering ? 1.5 : 1)
            )

            HStack(spacing: 4) {
                Text(item.baseName)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(PhotoMetadata.formatBytes(item.fileSizeBytes))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(CullTheme.mutedText)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovering ? CullTheme.elevatedSurface : CullTheme.surfaceBackground.opacity(0.7))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.baseName), \(item.shootFolderLabel)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
        .contextMenu {
            Button("Open Full View", action: onOpen)
            Button("Reveal in Finder", action: onRevealInFinder)
        }
        .task(id: "\(item.url.path)-\(requestPx)-\(cacheGeneration)") {
            if let cached = imagePipeline.cachedThumbnail(for: item.url, maxPixelSize: requestPx) {
                thumb = cached
                return
            }
            thumb = nil
            let loaded = await imagePipeline.loadThumbnail(for: item.url, maxPixelSize: requestPx)
            if !Task.isCancelled { thumb = loaded }
        }
    }

    private var resolvedThumb: CGImage? {
        if let thumb { return thumb }
        return imagePipeline.cachedThumbnail(for: item.url, maxPixelSize: requestPx)
    }
}

private struct LibraryFilmstripThumb: View {
    let item: LibraryPhotoItem
    let isSelected: Bool
    let cacheGeneration: Int
    let imagePipeline: ImageCachePipeline
    let onSelect: () -> Void

    @ViewState private var thumb: CGImage?

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                CullTheme.surfaceBackground
                if let cg = resolvedThumb {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 96, height: 66)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                if item.isMisc {
                    VStack {
                        HStack {
                            Spacer()
                            Text("MISC")
                                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 2.5).fill(CullFlag.keepJPEGMisc.badgeColor.opacity(0.92)))
                        }
                        Spacer()
                    }
                    .padding(3)
                }
            }
            .frame(width: 96, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .stroke(isSelected ? CullFlag.keepJPEG.badgeColor : CullTheme.hairlineBorder, lineWidth: isSelected ? 2 : 1)
            )

            Text(item.baseName)
                .font(.system(size: 9, weight: isSelected ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 96)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? CullTheme.elevatedSurface : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.baseName)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onSelect)
        .task(id: "\(item.url.path)-\(cacheGeneration)") {
            if let cached = imagePipeline.cachedThumbnail(for: item.url, maxPixelSize: 220) {
                thumb = cached
                return
            }
            thumb = nil
            let loaded = await imagePipeline.loadThumbnail(for: item.url, maxPixelSize: 220)
            if !Task.isCancelled { thumb = loaded }
        }
    }

    private var resolvedThumb: CGImage? {
        if let thumb { return thumb }
        return imagePipeline.cachedThumbnail(for: item.url, maxPixelSize: 220)
    }
}
