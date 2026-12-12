import AppKit
import SwiftUI

/// Configures the Editing Root, Final Root, and selects a shoot folder inside the Editing Root.
public struct FolderSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let editingRoot: URL?
    public let finalRoot: URL?
    public let currentShootFolder: URL?
    public let candidateShootFolders: [ShootFolderSummary]
    public let appearanceMode: AppAppearanceMode
    public let onSelectEditingRoot: (URL) -> Void
    public let onSelectFinalRoot: (URL) -> Void
    public let onOpenShootFolder: (URL) -> Void

    @ViewState private var searchText = ""

    public init(
        editingRoot: URL?,
        finalRoot: URL?,
        currentShootFolder: URL?,
        candidateShootFolders: [ShootFolderSummary],
        appearanceMode: AppAppearanceMode = .dark,
        onSelectEditingRoot: @escaping (URL) -> Void,
        onSelectFinalRoot: @escaping (URL) -> Void,
        onOpenShootFolder: @escaping (URL) -> Void
    ) {
        self.editingRoot = editingRoot
        self.finalRoot = finalRoot
        self.currentShootFolder = currentShootFolder
        self.candidateShootFolders = candidateShootFolders
        self.appearanceMode = appearanceMode
        self.onSelectEditingRoot = onSelectEditingRoot
        self.onSelectFinalRoot = onSelectFinalRoot
        self.onOpenShootFolder = onOpenShootFolder
    }

    private var filteredFolders: [ShootFolderSummary] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return candidateShootFolders
        }
        let needle = searchText.lowercased()
        return candidateShootFolders.filter { summary in
            summary.relativePath.lowercased().contains(needle)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Folders & Path Mirroring")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("Configure your Editing and Final roots. Any shoot folder selected inside Editing Root mirrors its exact relative path under Final Root.")
                        .font(.system(size: 12))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider().overlay(CullTheme.hairlineBorder)

            // Root directories section
            VStack(spacing: 12) {
                rootRow(
                    title: "Editing Root",
                    subtitle: "e.g. /Volumes/SSD/EDITING — source shoot folders containing RAW + JPEG",
                    url: editingRoot,
                    onChoose: {
                        if let picked = pickDirectory(title: "Select Editing Root Directory", startingAt: editingRoot) {
                            onSelectEditingRoot(picked)
                        }
                    }
                )

                rootRow(
                    title: "Final Root",
                    subtitle: "e.g. /Volumes/SSD/FINAL — mirrored destination for Keep JPEG Only shots",
                    url: finalRoot,
                    onChoose: {
                        if let picked = pickDirectory(title: "Select Final Root Directory", startingAt: finalRoot) {
                            onSelectFinalRoot(picked)
                        }
                    }
                )
            }

            // Preview active path mirroring
            if let editingRoot, let finalRoot, let currentShootFolder,
               let mirrored = try? PathMirrorService.mirroredFinalDirectory(
                   editingRoot: editingRoot,
                   finalRoot: finalRoot,
                   shootFolder: currentShootFolder
               ) {
                let rel = PathMirrorService.relativePath(from: editingRoot, to: currentShootFolder) ?? ""
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active Path Mirror Preview")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CullTheme.secondaryText)
                    HStack(spacing: 6) {
                        Text(rel.isEmpty ? "(Editing Root)" : rel)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10))
                            .foregroundStyle(CullTheme.mutedText)
                        Text(mirrored.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(CullTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
            }

            // Shoot folder selector
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Shoot Folders inside Editing Root")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("· Green = 0 JPEGs remaining")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(red: 138.0 / 255.0, green: 204.0 / 255.0, blue: 158.0 / 255.0))
                    Spacer()
                    if let editingRoot {
                        Button("All Editing Folders") {
                            onOpenShootFolder(editingRoot)
                            dismiss()
                        }
                        .controlSize(.small)
                    }
                    Button {
                        if let picked = pickDirectory(
                            title: "Select Shoot Folder Inside Editing Root",
                            startingAt: currentShootFolder ?? editingRoot
                        ) {
                            onOpenShootFolder(picked)
                            dismiss()
                        }
                    } label: {
                        Label("Browse Folder…", systemImage: "folder.badge.plus")
                            .font(.system(size: 12))
                    }
                    .disabled(editingRoot == nil)
                }

                if editingRoot == nil {
                    Text("Select an Editing Root above to list or open shoot folders.")
                        .font(.system(size: 12))
                        .foregroundStyle(CullTheme.mutedText)
                        .frame(maxWidth: .infinity, minHeight: 100)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(CullTheme.canvasBackground)
                        )
                } else {
                    TextField("Filter shoot folders…", text: $searchText)
                        .textFieldStyle(.roundedBorder)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if filteredFolders.isEmpty {
                                Text(candidateShootFolders.isEmpty
                                     ? "No subfolders found inside Editing Root. Click Browse Folder… to open the Editing Root directly."
                                     : "No folders matching \"\(searchText)\".")
                                    .font(.system(size: 12))
                                    .foregroundStyle(CullTheme.mutedText)
                                    .padding(12)
                            } else {
                                ForEach(filteredFolders) { summary in
                                    let folderURL = summary.url
                                    let isSelected = currentShootFolder.map {
                                        PathMirrorService.canonicalDirectoryURL($0) == PathMirrorService.canonicalDirectoryURL(folderURL)
                                    } ?? false
                                    let pastelSage = Color(red: 138.0 / 255.0, green: 204.0 / 255.0, blue: 158.0 / 255.0)
                                    let zeroJPEGs = summary.hasZeroJPEGs

                                    Button {
                                        onOpenShootFolder(folderURL)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: zeroJPEGs ? "checkmark.circle.fill" : "folder")
                                                .font(.system(size: 12))
                                                .foregroundStyle(zeroJPEGs ? pastelSage : (isSelected ? CullTheme.primaryText : CullTheme.secondaryText))

                                            Text(summary.relativePath)
                                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                                .foregroundStyle(CullTheme.primaryText)
                                                .lineLimit(1)
                                                .truncationMode(.middle)

                                            Spacer(minLength: 8)

                                            // Exact RAW & JPEG count badges
                                            HStack(spacing: 5) {
                                                Text("\(summary.rawCount) RAW")
                                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(summary.rawCount > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                            .fill(CullTheme.elevatedSurface)
                                                    )

                                                Text("\(summary.jpegCount) JPG")
                                                    .font(.system(size: 10, weight: zeroJPEGs ? .semibold : .medium, design: .monospaced))
                                                    .foregroundStyle(zeroJPEGs ? pastelSage : CullTheme.primaryText)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                            .fill(zeroJPEGs ? pastelSage.opacity(0.18) : CullTheme.elevatedSurface)
                                                            .overlay(
                                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                                    .stroke(zeroJPEGs ? pastelSage.opacity(0.45) : Color.clear, lineWidth: 0.75)
                                                            )
                                                    )

                                                if isSelected {
                                                    Text("Open")
                                                        .font(.system(size: 9.5, weight: .semibold))
                                                        .foregroundStyle(CullTheme.secondaryText)
                                                }
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(
                                                    isSelected
                                                        ? (zeroJPEGs ? pastelSage.opacity(0.22) : CullTheme.controlActive)
                                                        : (zeroJPEGs ? pastelSage.opacity(0.11) : Color.clear)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .stroke(
                                                            zeroJPEGs
                                                                ? pastelSage.opacity(isSelected ? 0.55 : 0.30)
                                                                : (isSelected ? CullTheme.strongBorder : Color.clear),
                                                            lineWidth: 1
                                                        )
                                                )
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(4)
                    }
                    .frame(height: 210)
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
        .padding(20)
        .frame(width: 620)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func rootRow(
        title: String,
        subtitle: String,
        url: URL?,
        onChoose: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text(url?.path ?? subtitle)
                    .font(.system(size: 11, design: url == nil ? .default : .monospaced))
                    .foregroundStyle(url == nil ? CullTheme.mutedText : CullTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(url == nil ? "Choose…" : "Change…", action: onChoose)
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

    private func pickDirectory(title: String, startingAt directory: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let directory, FileManager.default.fileExists(atPath: directory.path) {
            panel.directoryURL = directory
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
