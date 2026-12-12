import AppKit
import SwiftUI

/// Collapsible left sidebar for the unified `EDITING/` workspace.
/// Lists "All Editing Folders" at the top followed by every shoot folder under `EDITING/` (excluding `EDITING/jpegs/`)
/// with exact RAW/JPEG counts, subtle pastel sage green tint for 0-JPEG folders, and single / ⌘-click multi-selection.
public struct EditingFolderSidebarView: View {
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var searchText: String = ""
    @ViewState private var lastClickedFolderPath: String? = nil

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

    private var totalRAWs: Int {
        viewModel.candidateShootSummaries.reduce(0) { $0 + $1.rawCount }
    }

    private var totalJPEGs: Int {
        viewModel.candidateShootSummaries.reduce(0) { $0 + $1.jpegCount }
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
                    viewModel.rescanCurrentFolder()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CullTheme.secondaryText)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.elevatedSurface))
                }
                .buttonStyle(.plain)
                .help("Rescan all Editing folders (⌘R)")

                Button {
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(CullTheme.surfaceBackground)

            Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)

            // Quick filter input when many folders exist
            if viewModel.candidateShootSummaries.count > 6 {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5))
                        .foregroundStyle(CullTheme.mutedText)
                    TextField("Filter shoots…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(CullTheme.mutedText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(CullTheme.canvasBackground)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(CullTheme.hairlineBorder).frame(height: 1)
                }
            }

            // Folder list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // Top anchor: "All Editing Folders"
                    allFoldersRow

                    if !filteredSummaries.isEmpty {
                        HStack {
                            Text("SHOOTS (\(filteredSummaries.count))")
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

                        ForEach(filteredSummaries) { summary in
                            shootFolderRow(summary: summary)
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
    }

    private var allFoldersRow: some View {
        let isAllActive = viewModel.selectedFolderPaths.isEmpty
        let totalStaged = viewModel.decisions.count

        return Button {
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
                    countBadge("\(totalRAWs) RAW", muted: totalRAWs == 0, pastelGreen: false)
                    countBadge("\(totalJPEGs) JPG", muted: totalJPEGs == 0, pastelGreen: totalJPEGs == 0 && totalRAWs > 0)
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

    private func shootFolderRow(summary: ShootFolderSummary) -> some View {
        let isSelected = viewModel.selectedFolderPaths.contains(summary.relativePath)
        let zeroJPEGs = summary.hasZeroJPEGs
        let stagedInFolder = viewModel.pendingActionCount(inRelativeFolder: summary.relativePath)

        return Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift),
               let anchor = lastClickedFolderPath,
               let startIdx = filteredSummaries.firstIndex(where: { $0.relativePath == anchor }),
               let endIdx = filteredSummaries.firstIndex(where: { $0.relativePath == summary.relativePath }) {
                let lo = min(startIdx, endIdx)
                let hi = max(startIdx, endIdx)
                let rangePaths = Set(filteredSummaries[lo...hi].map(\.relativePath))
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

                    Spacer(minLength: 4)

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
        .help("\(summary.relativePath) — \(summary.rawCount) RAW, \(summary.jpegCount) JPEG\(zeroJPEGs ? " (0 JPEGs remaining)" : ""). Click to focus, ⌘-click to multi-select.")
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
