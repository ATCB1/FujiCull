import AppKit
import CoreGraphics
import SwiftUI

public struct FilmstripView: View {
    @ObservedObject public var viewModel: CullingViewModel

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)

            headerBar

            if viewModel.isFilmstripExpanded {
                Rectangle()
                    .fill(CullTheme.hairlineBorder)
                    .frame(height: 1)

                stripContent
                    .frame(height: 130)
                    .background(CullTheme.canvasBackground)
            }
        }
        .background(CullTheme.surfaceBackground)
    }

    // MARK: - Header Bar (Filters + Quick Flag Controls)

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.toggleFilmstrip()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.isFilmstripExpanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Filmstrip")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(CullTheme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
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
            .help("Toggle Filmstrip (B)")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(FilmstripFilter.allCases) { filter in
                        filterPill(for: filter)
                    }
                }
            }

            Spacer(minLength: 6)

            // Current-shot Flag Controls (1, 2, 3, 4, 5, 0)
            if let pair = viewModel.currentPair {
                HStack(spacing: 3.5) {
                    ForEach(CullFlag.allCases) { flag in
                        flagActionButton(flag: flag, pair: pair)
                    }

                    Button {
                        viewModel.clearCurrentFlag()
                    } label: {
                        HStack(spacing: 3) {
                            Text("0")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(CullTheme.mutedText)
                            Text("Clear")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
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
                    .disabled(viewModel.currentFlag == nil)
                    .opacity(viewModel.currentFlag == nil ? 0.4 : 1.0)
                    .help("Clear staged flag back to Unreviewed (0 or Delete)")
                }
                // The filters beside these can scroll, so they are the ones to give way in a narrow window.
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func filterPill(for filter: FilmstripFilter) -> some View {
        let isSelected = viewModel.activeFilter == filter
        let itemCount = viewModel.count(for: filter)

        return Button {
            viewModel.setFilter(filter)
        } label: {
            HStack(spacing: 4) {
                if let accentFlag = filter.associatedFlag {
                    Circle()
                        .fill(accentFlag.badgeColor)
                        .frame(width: 6, height: 6)
                }
                Text(filter.title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                Text("\(itemCount)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.mutedText)
            }
            .padding(.horizontal, 7)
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

    private func flagActionButton(flag: CullFlag, pair: PhotoPair) -> some View {
        let isValid = flag.isValid(for: pair)
        let isCurrent = viewModel.currentFlag == flag
        let helpText = flag.incompatibilityReason(for: pair) ?? "\(flag.title) (\(flag.shortcutKey)) — \(flag.actionDescription)"

        return Button {
            viewModel.stageFlag(flag)
        } label: {
            HStack(spacing: 3.5) {
                Text(flag.shortcutKey)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(isCurrent ? Color.white : flag.badgeColor)
                Text(flag.shortLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isCurrent ? Color.white : CullTheme.primaryText)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isCurrent ? flag.badgeColor.opacity(0.85) : CullTheme.elevatedSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(
                                isCurrent ? flag.badgeColor : (isValid ? flag.badgeColor.opacity(0.45) : CullTheme.hairlineBorder),
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(!isValid)
        .opacity(isValid ? 1.0 : 0.30)
        .help(helpText)
    }

    // MARK: - Scrollable Thumbnail Strip with Burst Group Connectors

    @ViewBuilder
    private var stripContent: some View {
        let visible = viewModel.filteredPairs
        if visible.isEmpty {
            HStack {
                Spacer()
                Text(viewModel.pairs.isEmpty
                     ? "Open a shoot folder to view thumbnails"
                     : "No shots match the \"\(viewModel.activeFilter.title)\" filter")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.mutedText)
                Spacer()
            }
            .frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 6) {
                        ForEach(visible) { pair in
                            let burst = viewModel.burstGroup(for: pair.id)
                            FilmstripItemView(
                                pair: pair,
                                flag: viewModel.flag(for: pair),
                                isConfirmedKeepBoth: viewModel.isConfirmedKeepBoth(pair.id),
                                burstGroup: burst,
                                isSelected: viewModel.selectedPairID == pair.id,
                                cacheGeneration: viewModel.cacheGeneration,
                                imagePipeline: viewModel.imagePipeline
                            )
                            .id(pair.id)
                            .onTapGesture {
                                viewModel.resignTextInputFocus()
                                viewModel.selectPair(id: pair.id)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(pair.spokenDescription(flag: viewModel.flag(for: pair)))
                            .accessibilityAddTraits(viewModel.selectedPairID == pair.id ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { viewModel.selectPair(id: pair.id) }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .onChange(of: viewModel.selectedPairID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
                .onChange(of: visible.count) { _, _ in
                    guard let currentID = viewModel.selectedPairID else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(currentID, anchor: .center)
                    }
                }
                .onAppear {
                    if let selectedID = viewModel.selectedPairID {
                        proxy.scrollTo(selectedID, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct FilmstripItemView: View {
    let pair: PhotoPair
    let flag: CullFlag?
    let isConfirmedKeepBoth: Bool
    let burstGroup: BurstGroup?
    let isSelected: Bool
    let cacheGeneration: Int
    let imagePipeline: ImageCachePipeline

    @ViewState private var thumbnail: CGImage?

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                CullTheme.surfaceBackground

                if let cgImage = resolvedThumbnail {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 108, height: 74)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .ultraLight))
                        .foregroundStyle(CullTheme.mutedText)
                }

                // Overlay badges: Burst position (top-left), Flag badge (top-right), Pair type (bottom-left)
                VStack {
                    HStack(spacing: 3) {
                        if let burst = burstGroup, let pos = burst.position(of: pair.id) {
                            HStack(spacing: 2) {
                                Image(systemName: "square.stack")
                                    .font(.system(size: 7.5))
                                Text("\(pos + 1)/\(burst.count)")
                                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            }
                            .foregroundStyle(Color.white.opacity(0.92))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color(white: 0.10, opacity: 0.84))
                            )
                        }

                        Spacer()

                        if let flag {
                            Text(isConfirmedKeepBoth ? "BOTH ✓" : flag.shortLabel)
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(flag.badgeColor.opacity(isConfirmedKeepBoth ? 0.78 : 0.92))
                                )
                        }
                    }
                    Spacer()
                    HStack {
                        Text(pair.pairType.badgeLabel)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color(white: 0.10, opacity: 0.80))
                            )
                        Spacer()
                    }
                }
                .padding(4)
            }
            .frame(width: 108, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(borderColor, lineWidth: borderWidth)
            )

            Text(pair.baseName)
                .font(.system(size: 10, weight: isSelected ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? CullTheme.primaryText : CullTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 108)

            // Subtle connected bracket bar underneath burst members
            if let burst = burstGroup {
                let isFirst = burst.isFirst(pair.id)
                let isLast = burst.isLast(pair.id)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color(white: 0.62))
                    .frame(height: 2.5)
                    .padding(.leading, isFirst ? 6 : 0)
                    .padding(.trailing, isLast ? 6 : 0)
            } else {
                Color.clear.frame(height: 2.5)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? CullTheme.elevatedSurface : (burstGroup != nil ? CullTheme.surfaceBackground : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isSelected ? CullTheme.primaryText.opacity(0.8) : Color.clear, lineWidth: 1.5)
                )
        )
        .task(id: "\(pair.thumbnailSourceURL?.path ?? "")-\(cacheGeneration)") {
            guard let sourceURL = pair.thumbnailSourceURL else {
                thumbnail = nil
                return
            }
            if let cached = imagePipeline.cachedThumbnail(for: sourceURL, maxPixelSize: 240) {
                thumbnail = cached
                return
            }
            thumbnail = nil
            let loaded = await imagePipeline.loadThumbnail(for: sourceURL, maxPixelSize: 240)
            if !Task.isCancelled {
                thumbnail = loaded
            }
        }
    }

    private var resolvedThumbnail: CGImage? {
        if let thumbnail { return thumbnail }
        if let url = pair.thumbnailSourceURL {
            return imagePipeline.cachedThumbnail(for: url, maxPixelSize: 240)
        }
        return nil
    }

    private var borderColor: Color {
        if let flag { return flag.badgeColor }
        return isSelected ? Color(white: 0.60) : CullTheme.hairlineBorder
    }

    private var borderWidth: CGFloat {
        flag != nil ? 2.2 : 1.0
    }
}
