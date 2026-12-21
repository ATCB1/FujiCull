import CoreGraphics
import SwiftUI

/// Represents one cell in Gallery View: either a single shot (standalone or expanded burst member)
/// or a collapsed burst stack represented by its lead frame.
public struct GalleryDisplayItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let pair: PhotoPair
    public let burstGroup: BurstGroup?
    public let isCollapsedBurstStack: Bool
    public let burstPositionIndex: Int? // 0-based index within the burst

    public init(
        pair: PhotoPair,
        burstGroup: BurstGroup?,
        isCollapsedBurstStack: Bool,
        burstPositionIndex: Int?
    ) {
        self.id = pair.id
        self.pair = pair
        self.burstGroup = burstGroup
        self.isCollapsedBurstStack = isCollapsedBurstStack
        self.burstPositionIndex = burstPositionIndex
    }
}

/// Full-window responsive thumbnail grid (toggled via `G`) supporting direct flagging (`1`–`5`, `0`),
/// filtering, burst stack expand/collapse, thumbnail size adjustment, and Enter / double-click to inspect.
public struct GalleryView: View {
    @ObservedObject public var viewModel: CullingViewModel
    @ViewState private var thumbnailWidth: Double = 210

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            galleryControlBar

            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)

            GeometryReader { geo in
                let spacing: CGFloat = 12
                let horizontalPadding: CGFloat = 16
                let usableW = max(160, geo.size.width - horizontalPadding * 2)
                let colCount = max(1, Int((usableW + spacing) / (CGFloat(thumbnailWidth) + spacing)))
                let columns = Array(repeating: GridItem(.flexible(minimum: 120), spacing: spacing, alignment: .top), count: colCount)
                let displayItems = viewModel.galleryDisplayItems

                Group {
                    if displayItems.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 32, weight: .ultraLight))
                                .foregroundStyle(CullTheme.mutedText)
                            Text("No Shots in \"\(viewModel.activeFilter.title)\"")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(CullTheme.primaryText)
                            if viewModel.activeFilter != .all {
                                Button("Show All Shots") {
                                    viewModel.setFilter(.all)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        let folderSections = groupByShootFolder(displayItems)
                        let showFolderHeaders = folderSections.count > 1 || viewModel.selectedFolderPaths.isEmpty
                        let summaryByPath: [String: ShootFolderSummary] = showFolderHeaders
                            ? Dictionary(viewModel.candidateShootSummaries.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
                            : [:]

                        ScrollViewReader { proxy in
                            ScrollView {
                                if showFolderHeaders {
                                    LazyVStack(alignment: .leading, spacing: 20) {
                                        ForEach(folderSections) { section in
                                            VStack(alignment: .leading, spacing: 10) {
                                                shootFolderHeader(section: section, summary: summaryByPath[section.relativePath])

                                                LazyVGrid(columns: columns, spacing: 14) {
                                                    ForEach(section.items) { item in
                                                        galleryTile(for: item)
                                                            .id(item.id)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .padding(.horizontal, horizontalPadding)
                                    .padding(.vertical, 14)
                                } else {
                                    LazyVGrid(columns: columns, spacing: 14) {
                                        ForEach(displayItems) { item in
                                            galleryTile(for: item)
                                                .id(item.id)
                                        }
                                    }
                                    .padding(.horizontal, horizontalPadding)
                                    .padding(.vertical, 14)
                                }
                            }
                            .onChange(of: viewModel.selectedPairID) { _, newID in
                                guard let newID else { return }
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                            .onChange(of: viewModel.filteredPairs.count) { _, _ in
                                guard let currentID = viewModel.selectedPairID else { return }
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(currentID, anchor: .center)
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    viewModel.galleryColumnCount = colCount
                }
                .onChange(of: colCount) { _, updated in
                    viewModel.galleryColumnCount = updated
                }
            }
            .background(viewModel.canvasBackgroundColor)
        }
    }

    private struct GalleryFolderSection: Identifiable {
        let id: String
        let relativePath: String
        let items: [GalleryDisplayItem]
    }

    private func groupByShootFolder(_ items: [GalleryDisplayItem]) -> [GalleryFolderSection] {
        var sections: [GalleryFolderSection] = []
        var currentKey: String?
        var currentItems: [GalleryDisplayItem] = []

        func flush() {
            guard let key = currentKey, !currentItems.isEmpty else { return }
            sections.append(GalleryFolderSection(id: key, relativePath: key, items: currentItems))
        }

        for item in items {
            let folderKey = item.pair.relativeFolderPath.isEmpty
                ? (viewModel.editingRoot?.lastPathComponent ?? "Editing Root")
                : item.pair.relativeFolderPath
            if folderKey == currentKey {
                currentItems.append(item)
            } else {
                flush()
                currentKey = folderKey
                currentItems = [item]
            }
        }
        flush()
        return sections
    }

    private func shootFolderHeader(section: GalleryFolderSection, summary: ShootFolderSummary?) -> some View {
        let zeroJPEGs = summary?.hasZeroJPEGs ?? false
        let pastelSage = Color(red: 138.0 / 255.0, green: 204.0 / 255.0, blue: 158.0 / 255.0)

        return HStack(spacing: 8) {
            Image(systemName: zeroJPEGs ? "checkmark.circle.fill" : "folder.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(zeroJPEGs ? pastelSage : CullTheme.secondaryText)

            Text(section.relativePath)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(CullTheme.primaryText)

            Text("\(section.items.count) shot\(section.items.count == 1 ? "" : "s")")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(CullTheme.secondaryText)

            if let summary {
                Text("\(summary.rawCount) RAW · \(summary.jpegCount) JPG")
                    .font(.system(size: 10, weight: zeroJPEGs ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(zeroJPEGs ? pastelSage : CullTheme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(zeroJPEGs ? pastelSage.opacity(0.16) : CullTheme.surfaceBackground)
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(zeroJPEGs ? pastelSage.opacity(0.4) : CullTheme.hairlineBorder, lineWidth: 0.75)
                            )
                    )
            }

            Spacer()

            if viewModel.selectedFolderPaths != [section.relativePath], summary != nil {
                Button("Focus Folder") {
                    viewModel.selectSingleFolder(relativePath: section.relativePath)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CullTheme.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(CullTheme.surfaceBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(zeroJPEGs ? pastelSage.opacity(0.09) : CullTheme.surfaceBackground.opacity(0.75))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(zeroJPEGs ? pastelSage.opacity(0.28) : CullTheme.hairlineBorder, lineWidth: 0.75)
                )
        )
    }

    private func galleryTile(for item: GalleryDisplayItem) -> some View {
        GalleryTileView(
            item: item,
            flag: viewModel.flag(for: item.pair),
            isConfirmedKeepBoth: viewModel.isConfirmedKeepBoth(item.pair.id),
            isSelected: viewModel.selectedPairID == item.pair.id,
            thumbnailHeight: CGFloat(thumbnailWidth) * 0.70,
            cacheGeneration: viewModel.cacheGeneration,
            imagePipeline: viewModel.imagePipeline,
            onSelect: {
                viewModel.resignTextInputFocus()
                viewModel.selectPair(id: item.pair.id)
            },
            onOpenInViewer: {
                viewModel.resignTextInputFocus()
                viewModel.openPairInDetailedViewer(id: item.pair.id)
            },
            onToggleBurstCollapse: {
                viewModel.resignTextInputFocus()
                if let burst = item.burstGroup {
                    viewModel.toggleBurstCollapsed(burst.id)
                }
            }
        )
    }

    private var galleryControlBar: some View {
        HStack(spacing: 10) {
            // Filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(FilmstripFilter.allCases) { filter in
                        let isSelected = viewModel.activeFilter == filter
                        let itemCount = viewModel.count(for: filter)

                        Button {
                            viewModel.setFilter(filter)
                        } label: {
                            HStack(spacing: 4) {
                                if let accentFlag = filter.associatedFlag {
                                    Circle()
                                        .fill(accentFlag.badgeColor)
                                        .frame(width: 6, height: 6)
                                }
                                Text(filter.title)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                                Text("\(itemCount)")
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.mutedText)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? CullTheme.controlActive : CullTheme.canvasBackground)
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(isSelected ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            // Burst stack expand/collapse controls (shown when bursts exist)
            if !viewModel.burstGroups.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right")
                        .font(.system(size: 10))
                        .foregroundStyle(CullTheme.secondaryText)
                    Text("\(viewModel.burstGroups.count) burst\(viewModel.burstGroups.count == 1 ? "" : "s")")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)

                    Button(viewModel.collapsedBurstIDs.isEmpty ? "Collapse Stacks" : "Expand All") {
                        if viewModel.collapsedBurstIDs.isEmpty {
                            viewModel.collapseAllBursts()
                        } else {
                            viewModel.expandAllBursts()
                        }
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(CullTheme.primaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(CullTheme.elevatedSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                            )
                    )
                    .buttonStyle(.plain)
                }
            }

            // Thumbnail size slider
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 9))
                    .foregroundStyle(CullTheme.mutedText)
                Slider(value: $thumbnailWidth, in: 140...340)
                    .accessibilityLabel("Thumbnail size")
                    .controlSize(.mini)
                    .frame(width: 100)
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundStyle(CullTheme.secondaryText)
            }
            .help("Adjust Gallery Thumbnail Size")

            // Direct flag buttons for selected item
            if let pair = viewModel.currentPair {
                HStack(spacing: 3) {
                    ForEach(CullFlag.allCases) { flag in
                        let valid = flag.isValid(for: pair)
                        let active = viewModel.currentFlag == flag
                        Button {
                            viewModel.stageFlag(flag)
                        } label: {
                            HStack(spacing: 3) {
                                Text(flag.shortcutKey)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(active ? Color.white : flag.badgeColor)
                                Text(flag.shortLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(active ? Color.white : CullTheme.primaryText)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(active ? flag.badgeColor.opacity(0.85) : CullTheme.elevatedSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .stroke(active ? flag.badgeColor : CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!valid)
                        .opacity(valid ? 1.0 : 0.3)
                        .help(flag.incompatibilityReason(for: pair) ?? "\(flag.title) (\(flag.shortcutKey))")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(CullTheme.surfaceBackground)
    }
}

private struct GalleryTileView: View {
    let item: GalleryDisplayItem
    let flag: CullFlag?
    let isConfirmedKeepBoth: Bool
    let isSelected: Bool
    let thumbnailHeight: CGFloat
    let cacheGeneration: Int
    let imagePipeline: ImageCachePipeline
    let onSelect: () -> Void
    let onOpenInViewer: () -> Void
    let onToggleBurstCollapse: () -> Void

    @ViewState private var thumbnail: CGImage?

    private var requestPixelSize: Int {
        thumbnailHeight > 170 ? 520 : 360
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                // Subtle stacked-card silhouette behind collapsed burst stacks
                if item.isCollapsedBurstStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.elevatedSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.strongBorder, lineWidth: 1)
                        )
                        .offset(x: 4, y: -4)
                }

                ZStack {
                    CullTheme.surfaceBackground

                    if let cg = resolvedThumbnail {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 22, weight: .ultraLight))
                            .foregroundStyle(CullTheme.mutedText)
                    }

                    // Overlay Badges
                    VStack {
                        HStack(spacing: 4) {
                            if let burst = item.burstGroup {
                                Button(action: onToggleBurstCollapse) {
                                    HStack(spacing: 3) {
                                        Image(systemName: item.isCollapsedBurstStack ? "square.stack.3d.up.fill" : "square.stack")
                                            .font(.system(size: 9))
                                        if item.isCollapsedBurstStack {
                                            Text("Stack · \(burst.count)")
                                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                        } else if let pos = item.burstPositionIndex {
                                            Text("\(pos + 1)/\(burst.count)")
                                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        }
                                    }
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(Color(white: 0.10, opacity: 0.85))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .stroke(Color(white: 0.55, opacity: 0.6), lineWidth: 0.5)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .help(item.isCollapsedBurstStack ? "Expand burst stack" : "Collapse burst stack")
                            }

                            Spacer()

                            if let flag {
                                Text(isConfirmedKeepBoth ? "BOTH ✓" : flag.shortLabel)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(flag.badgeColor.opacity(isConfirmedKeepBoth ? 0.78 : 0.92))
                                    )
                            }
                        }
                        Spacer()
                        HStack {
                            Text(item.pair.pairType.badgeLabel)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(Color(white: 0.10, opacity: 0.80))
                                )
                            Spacer()
                        }
                    }
                    .padding(6)
                }
                .frame(height: thumbnailHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(flagBorderColor, lineWidth: flag != nil ? 2.4 : 1.0)
                )
            }

            // Filename + subtle connected burst bracket bar
            HStack(spacing: 6) {
                Text(item.pair.baseName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if item.burstGroup != nil {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(white: 0.62))
                        .frame(width: 14, height: 3)
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? CullTheme.elevatedSurface : CullTheme.surfaceBackground.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            isSelected ? CullTheme.primaryText.opacity(0.85) : (item.burstGroup != nil ? CullTheme.strongBorder : CullTheme.hairlineBorder),
                            lineWidth: isSelected ? 1.8 : 1.0
                        )
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpenInViewer()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.pair.spokenDescription(flag: flag))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onSelect)
        .accessibilityAction(named: "Open in Viewer", onOpenInViewer)
        .accessibilityActions {
            if item.burstGroup != nil {
                Button(item.isCollapsedBurstStack ? "Expand burst stack" : "Collapse burst stack", action: onToggleBurstCollapse)
            }
        }
        .task(id: "\(item.pair.thumbnailSourceURL?.path ?? "")-\(requestPixelSize)-\(cacheGeneration)") {
            guard let sourceURL = item.pair.thumbnailSourceURL else {
                thumbnail = nil
                return
            }
            if let cached = imagePipeline.cachedThumbnail(for: sourceURL, maxPixelSize: requestPixelSize) {
                thumbnail = cached
                return
            }
            thumbnail = nil
            let loaded = await imagePipeline.loadThumbnail(for: sourceURL, maxPixelSize: requestPixelSize)
            if !Task.isCancelled {
                thumbnail = loaded
            }
        }
    }

    private var resolvedThumbnail: CGImage? {
        if let thumbnail { return thumbnail }
        if let url = item.pair.thumbnailSourceURL {
            return imagePipeline.cachedThumbnail(for: url, maxPixelSize: requestPixelSize)
        }
        return nil
    }

    private var flagBorderColor: Color {
        if let flag { return flag.badgeColor }
        return isSelected ? Color(white: 0.65) : CullTheme.hairlineBorder
    }
}
