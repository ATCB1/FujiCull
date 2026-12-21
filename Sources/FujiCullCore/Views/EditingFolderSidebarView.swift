import AppKit
import SwiftUI

/// Collapsible left sidebar for the unified `EDITING/` workspace.
/// Lists "All Editing Folders" at the top followed by every shoot folder under `EDITING/` (excluding `EDITING/jpegs/`)
/// with exact RAW/JPEG counts, subtle pastel sage green tint for 0-JPEG folders, single / ⌘-click multi-selection,
/// post-import Rename & Merge controls, and a focus-safe quick search box.
public struct EditingFolderSidebarView: View {
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var searchText: String = ""
    @ViewState private var lastClickedFolderPath: String? = nil
    @ViewState private var hoveredFolderPath: String? = nil
    @FocusState private var isSearchFocused: Bool

    private let pastelSage = Color(red: 138.0 / 255.0, green: 204.0 / 255.0, blue: 158.0 / 255.0)

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    private var filteredSummaries: [ShootFolderSummary] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return viewModel.candidateShootSummaries }
        let needle = trimmed.lowercased()
        return viewModel.candidateShootSummaries.filter {
            $0.relativePath.lowercased().contains(needle)
        }
    }

    private var canMergeSelected: Bool {
        viewModel.selectedFolderPaths.count >= 2
    }

    private func resignSearchFocus() {
        isSearchFocused = false
        NSApp?.keyWindow?.makeFirstResponder(nil)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Sidebar header
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Editing Folders")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    if let rootName = viewModel.editingRoot?.lastPathComponent {
                        Text(rootName)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(CullTheme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer()

                Button {
                    resignSearchFocus()
                    viewModel.rescanCurrentFolder()
                } label: {
                    Group {
                        if viewModel.isRefreshingWorkspace {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isRefreshingWorkspace)
                .help("Refresh Folders & Library (⌘R)")
                .accessibilityLabel("Refresh Folders & Library")

                Button {
                    resignSearchFocus()
                    viewModel.toggleEditingFolderSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                }
                .buttonStyle(.plain)
                .help("Hide Editing Folders Sidebar")
                .accessibilityLabel("Hide Editing Folders Sidebar")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(CullTheme.surfaceBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Quick filter input (Esc / Return / × / clicking outside immediately drops focus without closing sidebar)
            if !viewModel.candidateShootSummaries.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5))
                        .foregroundStyle(isSearchFocused ? CullTheme.primaryText : CullTheme.mutedText)

                    TextField("Filter shoots…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($isSearchFocused)
                        .onSubmit {
                            // Keep current filter query & release focus so culling shortcuts work immediately
                            resignSearchFocus()
                        }
                        .onExitCommand {
                            // Esc immediately drops focus without closing the sidebar
                            resignSearchFocus()
                        }

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                            resignSearchFocus()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(CullTheme.mutedText)
                        }
                        .buttonStyle(.plain)
                        .help("Clear filter & return focus to viewer")
                        .accessibilityLabel("Clear filter & return focus to viewer")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(CullTheme.canvasBackground)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(isSearchFocused ? CullTheme.strongBorder : CullTheme.hairlineBorder)
                        .frame(height: 1)
                }
            }

            // Contextual Merge bar when 2+ folders are multi-selected
            if canMergeSelected {
                HStack(spacing: 6) {
                    Button {
                        resignSearchFocus()
                        viewModel.presentMergeSelectedFoldersSheet()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.merge")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Merge \(viewModel.selectedFolderPaths.count) Selected…")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(CullTheme.primaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(CullTheme.controlActive)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(CullTheme.strongBorder, lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Merge the \(viewModel.selectedFolderPaths.count) selected shoot folders across EDITING/, EDITING/jpegs/, and FINAL/")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(CullTheme.surfaceBackground)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)
                }
            }

            // Folder list
            let visibleSummaries = filteredSummaries
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // Top anchor: "All Editing Folders"
                    allFoldersRow

                    if !visibleSummaries.isEmpty {
                        HStack {
                            Text("SHOOTS (\(visibleSummaries.count))")
                                .font(.system(size: 9, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(CullTheme.mutedText)
                            Spacer()
                            if !viewModel.selectedFolderPaths.isEmpty {
                                Text("\(viewModel.selectedFolderPaths.count) selected")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 8)
                        .padding(.bottom, 2)

                        ForEach(visibleSummaries) { summary in
                            shootFolderRow(summary: summary, visibleSummaries: visibleSummaries)
                        }
                    } else if viewModel.candidateShootSummaries.isEmpty {
                        Text("No shoot subfolders found inside \(viewModel.editingRoot?.lastPathComponent ?? "EDITING").")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.mutedText)
                            .padding(10)
                    } else {
                        Text("No shoots matching \"\(searchText)\".")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.mutedText)
                            .padding(10)
                    }
                }
                .padding(8)
            }
            .background(CullTheme.surfaceBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Footer: multi-select tip + folder setup shortcut
            HStack(spacing: 6) {
                Text("⌘-click to multi-select")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CullTheme.mutedText)
                Spacer()
                Button("Roots…") {
                    resignSearchFocus()
                    viewModel.showFolderSetupSheet = true
                }
                .font(.system(size: 10, weight: .medium))
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(CullTheme.surfaceBackground)
        }
        .frame(width: 248)
        .background(CullTheme.surfaceBackground)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(width: 1)
        }
        .onChange(of: viewModel.focusResignCounter) { _, _ in
            isSearchFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FujiCullResignTextInputFocus"))) { _ in
            isSearchFocused = false
        }
    }

    private var allFoldersRow: some View {
        let isAllActive = viewModel.selectedFolderPaths.isEmpty
        let totalStaged = viewModel.decisions.count
        var rawTotal = 0
        var jpegTotal = 0
        for summary in viewModel.candidateShootSummaries {
            rawTotal += summary.rawCount
            jpegTotal += summary.jpegCount
        }

        return Button {
            resignSearchFocus()
            viewModel.selectAllEditingFolders()
            lastClickedFolderPath = nil
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(isAllActive ? CullTheme.primaryText : CullTheme.secondaryText)
                    Text("All Editing Folders")
                        .font(.system(size: 11.5, weight: isAllActive ? .semibold : .medium))
                        .foregroundStyle(CullTheme.primaryText)
                        .lineLimit(1)
                    Spacer()
                    if totalStaged > 0 {
                        Text("\(totalStaged)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(CullFlag.keepRAW.badgeColor.opacity(0.9)))
                    }
                }

                HStack(spacing: 5) {
                    countBadge("\(rawTotal) RAW", muted: rawTotal == 0, pastelGreen: false)
                    countBadge("\(jpegTotal) JPG", muted: jpegTotal == 0, pastelGreen: jpegTotal == 0 && rawTotal > 0)
                    Spacer()
                    Text("\(viewModel.allWorkspacePairs.count) shots")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(CullTheme.mutedText)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isAllActive ? CullTheme.controlActive : CullTheme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isAllActive ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shootFolderRow(summary: ShootFolderSummary, visibleSummaries: [ShootFolderSummary]) -> some View {
        let isSelected = viewModel.selectedFolderPaths.contains(summary.relativePath)
        let zeroJPEGs = summary.hasZeroJPEGs
        let stagedInFolder = viewModel.pendingActionCount(inRelativeFolder: summary.relativePath)
        let isHovered = hoveredFolderPath == summary.relativePath

        return ZStack(alignment: .topTrailing) {
            Button {
                resignSearchFocus()
                let flags = NSApp?.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift),
                   let anchor = lastClickedFolderPath,
                   let startIdx = visibleSummaries.firstIndex(where: { $0.relativePath == anchor }),
                   let endIdx = visibleSummaries.firstIndex(where: { $0.relativePath == summary.relativePath }) {
                    let lo = min(startIdx, endIdx)
                    let hi = max(startIdx, endIdx)
                    let rangePaths = Set(visibleSummaries[lo...hi].map(\.relativePath))
                    viewModel.setSelectedFolderPaths(rangePaths)
                } else if flags.contains(.command) {
                    viewModel.toggleFolderSelection(relativePath: summary.relativePath)
                } else {
                    viewModel.selectSingleFolder(relativePath: summary.relativePath)
                }
                lastClickedFolderPath = summary.relativePath
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: zeroJPEGs ? "checkmark.circle.fill" : "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(zeroJPEGs ? pastelSage : (isSelected ? CullTheme.primaryText : CullTheme.secondaryText))

                        Text(summary.relativePath)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: isHovered ? 22 : 4)

                        if stagedInFolder > 0 {
                            Text("\(stagedInFolder)")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(CullFlag.keepBoth.badgeColor.opacity(0.92)))
                        }
                    }

                    HStack(spacing: 5) {
                        countBadge("\(summary.rawCount) RAW", muted: summary.rawCount == 0, pastelGreen: false)
                        countBadge("\(summary.jpegCount) JPG", muted: false, pastelGreen: zeroJPEGs)
                        Spacer()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isSelected
                                ? (zeroJPEGs ? pastelSage.opacity(0.24) : CullTheme.controlActive)
                                : (zeroJPEGs ? pastelSage.opacity(0.11) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    isSelected
                                        ? (zeroJPEGs ? pastelSage.opacity(0.65) : CullTheme.strongBorder)
                                        : (zeroJPEGs ? pastelSage.opacity(0.28) : Color.clear),
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Subtle hover-revealed Rename / Edit Description button
            if isHovered {
                Button {
                    viewModel.presentRenameSheet(for: summary)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(CullTheme.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(CullTheme.elevatedSurface.opacity(0.95))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(CullTheme.hairlineBorder, lineWidth: 0.75)
                                )
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
                .padding(.trailing, 5)
                .help("Rename / Edit Description…")
                .accessibilityLabel("Rename / Edit Description")
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredFolderPath = summary.relativePath
            } else if hoveredFolderPath == summary.relativePath {
                hoveredFolderPath = nil
            }
        }
        .contextMenu {
            Button("Rename / Edit Description…") {
                viewModel.presentRenameSheet(for: summary)
            }

            if viewModel.selectedFolderPaths.count >= 2 {
                Divider()
                Button("Merge \(viewModel.selectedFolderPaths.count) Selected Folders…") {
                    viewModel.presentMergeSelectedFoldersSheet()
                }
            }

            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([summary.url])
            }
        }
        .help("\(summary.relativePath) — \(summary.rawCount) RAW, \(summary.jpegCount) JPEG\(zeroJPEGs ? " (0 JPEGs remaining)" : ""). Click to focus, ⌘-click to multi-select, right-click to rename or merge.")
    }

    private func countBadge(_ text: String, muted: Bool, pastelGreen: Bool) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: pastelGreen ? .semibold : .medium, design: .monospaced))
            .foregroundStyle(
                pastelGreen
                    ? pastelSage
                    : (muted ? CullTheme.mutedText : CullTheme.secondaryText)
            )
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(pastelGreen ? pastelSage.opacity(0.18) : CullTheme.elevatedSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .stroke(pastelGreen ? pastelSage.opacity(0.45) : Color.clear, lineWidth: 0.75)
                    )
            )
    }
}
