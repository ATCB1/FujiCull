import AppKit
import SwiftUI

// MARK: - Post-Import Rename / Edit Custom Description Sheet

public struct RenameShootFolderSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let summary: ShootFolderSummary
    public let editingRoot: URL
    public let finalRoot: URL?
    public let renameMode: ImportRenameMode
    public let zeroPadNumbers: Bool
    public let defaultRenameFilesInside: Bool
    public let appearanceMode: AppAppearanceMode
    public let onConfirmRename: (String, Bool) async -> String?

    @ViewState private var editFullName: Bool
    @ViewState private var customDescription: String
    @ViewState private var fullFolderName: String
    @ViewState private var renameFilesInside: Bool
    @ViewState private var isWorking: Bool = false
    @ViewState private var errorMessage: String?

    private let parsed: ParsedShootFolderName?

    public init(
        summary: ShootFolderSummary,
        editingRoot: URL,
        finalRoot: URL?,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool,
        defaultRenameFilesInside: Bool,
        appearanceMode: AppAppearanceMode,
        onConfirmRename: @escaping (String, Bool) async -> String?
    ) {
        self.summary = summary
        self.editingRoot = editingRoot
        self.finalRoot = finalRoot
        self.renameMode = renameMode
        self.zeroPadNumbers = zeroPadNumbers
        self.defaultRenameFilesInside = defaultRenameFilesInside
        self.appearanceMode = appearanceMode
        self.onConfirmRename = onConfirmRename

        let leafName = summary.url.lastPathComponent
        let parsedName = ShootDateRangeFormatter.parse(folderName: leafName)
        self.parsed = parsedName
        self._editFullName = ViewState(initialValue: parsedName == nil)
        self._customDescription = ViewState(initialValue: parsedName?.customDescription ?? "")
        self._fullFolderName = ViewState(initialValue: leafName)
        self._renameFilesInside = ViewState(initialValue: defaultRenameFilesInside)
    }

    private var computedLeafFolderName: String {
        if editFullName || parsed == nil {
            return ImportGroupingEngine.sanitizeFolderDescription(fullFolderName)
        }
        guard let parsed else { return fullFolderName }
        return ShootDateRangeFormatter.buildFolderName(
            startDayKey: parsed.startDayKey,
            endDayKey: parsed.endDayKey,
            customDescription: customDescription,
            passCount: parsed.passCount
        )
    }

    private var computedRelativePath: String {
        let components = summary.relativePath.split(separator: "/").map(String.init)
        guard components.count > 1 else { return computedLeafFolderName }
        return (components.dropLast() + [computedLeafFolderName]).joined(separator: "/")
    }

    private var previewFileName: String {
        let effectiveMode: ImportRenameMode = (renameMode == .keepOriginal) ? .numberFirst : renameMode
        let cleanLabel = PathMirrorService.strippingPassSuffix(fromFolderName: computedLeafFolderName)
        return ImportNamingEngine.previewExample(
            folderName: cleanLabel.isEmpty ? "2026-10-01" : cleanLabel,
            sampleCount: max(1, summary.rawCount, summary.jpegCount),
            mode: effectiveMode,
            zeroPad: zeroPadNumbers
        )
    }

    private var canSubmit: Bool {
        let leaf = computedLeafFolderName
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { return false }
        let unchangedName = (leaf == summary.url.lastPathComponent)
        return !isWorking && (!unchangedName || renameFilesInside)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "pencil.and.list.clipboard")
                    .font(.system(size: 18))
                    .foregroundStyle(CullTheme.primaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rename Shoot Folder")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("\(summary.relativePath) · \(summary.rawCount) RAW · \(summary.jpegCount) JPG")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
            }

            Divider().overlay(CullTheme.hairlineBorder)

            if let parsed {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Parsed Date Range")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(CullTheme.secondaryText)
                        HStack(spacing: 6) {
                            Text(parsed.compactDateLabel)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(CullTheme.primaryText)
                            if parsed.passCount > 0 {
                                Text("\(parsed.passCount)P preserved")
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(CullTheme.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(CullTheme.elevatedSurface))
                            }
                        }
                    }

                    Spacer()

                    Toggle("Edit full folder name", isOn: $editFullName)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                        .onChange(of: editFullName) { _, isFull in
                            if isFull {
                                fullFolderName = ShootDateRangeFormatter.buildFolderName(
                                    startDayKey: parsed.startDayKey,
                                    endDayKey: parsed.endDayKey,
                                    customDescription: customDescription,
                                    passCount: parsed.passCount
                                )
                            }
                        }
                }
            }

            if !editFullName && parsed != nil {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Custom Description")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    TextField("Optional description (e.g. London Trip, Street Walk)…", text: $customDescription)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Folder Name")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    TextField("Enter folder name…", text: $fullFolderName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
            }

            // Live synchronized preview card
            VStack(alignment: .leading, spacing: 5) {
                Text("Resulting Synchronized Paths")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(CullTheme.secondaryText)

                pathRow(label: "EDITING", value: "\(editingRoot.lastPathComponent)/\(computedRelativePath)")
                pathRow(label: "JPEGS", value: "\(editingRoot.lastPathComponent)/jpegs/\(computedRelativePath)")
                if let finalRoot {
                    let finalClean = computedRelativePath
                        .split(separator: "/")
                        .map { PathMirrorService.strippingPassSuffix(fromFolderName: String($0)) }
                        .joined(separator: "/")
                    pathRow(label: "FINAL", value: "\(finalRoot.lastPathComponent)/\(finalClean) (if present)")
                }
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

            // Also rename files inside toggle
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Also rename files inside to match new folder name", isOn: $renameFilesInside)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CullTheme.primaryText)

                if renameFilesInside {
                    Text("Example: \(previewFileName) — keeps RAW+JPEG pairing, FINAL/ matches, and .cull_state.json aligned.")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                        .padding(.leading, 20)
                }

                Text("Note: Renaming RAW files or folders after importing into Lightroom Classic will require relinking them in Lightroom.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.mutedText)
                    .padding(.leading, 20)
            }

            if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(CullFlag.discard.badgeColor)
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(CullTheme.primaryText)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullFlag.discard.badgeColor.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullFlag.discard.badgeColor.opacity(0.45), lineWidth: 1)
                        )
                )
            }

            Divider().overlay(CullTheme.hairlineBorder)

            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text("Renaming synchronized folders…")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)

                Button("Rename Folder") {
                    isWorking = true
                    errorMessage = nil
                    let targetLeaf = computedLeafFolderName
                    let shouldRenameFiles = renameFilesInside
                    Task {
                        let err = await onConfirmRename(targetLeaf, shouldRenameFiles)
                        isWorking = false
                        if let err {
                            errorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func pathRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(CullTheme.mutedText)
                .frame(width: 54, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(CullTheme.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Post-Import Merge Selected Shoot Folders Sheet

public struct MergeShootFoldersSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let sourceSummaries: [ShootFolderSummary]
    public let suggestedDateRange: (start: String, end: String)?
    public let editingRoot: URL
    public let finalRoot: URL?
    public let renameMode: ImportRenameMode
    public let zeroPadNumbers: Bool
    public let appearanceMode: AppAppearanceMode
    public let onConfirmMerge: (String, Bool) async -> String?

    @ViewState private var editFullName: Bool
    @ViewState private var customDescription: String
    @ViewState private var fullMergedName: String
    @ViewState private var renumberChronologically: Bool = true
    @ViewState private var isWorking: Bool = false
    @ViewState private var errorMessage: String?

    public init(
        sourceSummaries: [ShootFolderSummary],
        suggestedDateRange: (start: String, end: String)?,
        editingRoot: URL,
        finalRoot: URL?,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool,
        appearanceMode: AppAppearanceMode,
        onConfirmMerge: @escaping (String, Bool) async -> String?
    ) {
        self.sourceSummaries = sourceSummaries
        self.suggestedDateRange = suggestedDateRange
        self.editingRoot = editingRoot
        self.finalRoot = finalRoot
        self.renameMode = renameMode
        self.zeroPadNumbers = zeroPadNumbers
        self.appearanceMode = appearanceMode
        self.onConfirmMerge = onConfirmMerge

        // Pre-fill custom description if any source folder already had one
        let firstDesc = sourceSummaries
            .compactMap { ShootDateRangeFormatter.parse(folderName: $0.url.lastPathComponent)?.customDescription }
            .first(where: { !$0.isEmpty }) ?? ""

        let initialDateLabel = suggestedDateRange.map {
            ShootDateRangeFormatter.format(startDayKey: $0.start, endDayKey: $0.end)
        }

        self._editFullName = ViewState(initialValue: initialDateLabel == nil)
        self._customDescription = ViewState(initialValue: firstDesc)
        self._fullMergedName = ViewState(
            initialValue: initialDateLabel.map { firstDesc.isEmpty ? $0 : "\($0) - \(firstDesc)" }
                ?? (sourceSummaries.first?.url.lastPathComponent ?? "Merged Shoot")
        )
    }

    private var totalRAWs: Int {
        sourceSummaries.reduce(0) { $0 + $1.rawCount }
    }

    private var totalJPEGs: Int {
        sourceSummaries.reduce(0) { $0 + $1.jpegCount }
    }

    private var computedMergedName: String {
        if editFullName || suggestedDateRange == nil {
            return ImportGroupingEngine.sanitizeFolderDescription(fullMergedName)
        }
        guard let range = suggestedDateRange else { return fullMergedName }
        return ShootDateRangeFormatter.buildFolderName(
            startDayKey: range.start,
            endDayKey: range.end,
            customDescription: customDescription,
            passCount: 0
        )
    }

    private var sampleRenumberedName: String {
        let effectiveMode: ImportRenameMode = (renameMode == .keepOriginal) ? .numberFirst : renameMode
        return ImportNamingEngine.previewExample(
            folderName: computedMergedName.isEmpty ? "Merged Shoot" : computedMergedName,
            sampleCount: max(1, totalRAWs, totalJPEGs),
            mode: effectiveMode,
            zeroPad: zeroPadNumbers
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.system(size: 18))
                    .foregroundStyle(CullTheme.primaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Merge \(sourceSummaries.count) Shoot Folders")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text("Combined total: \(totalRAWs) RAW · \(totalJPEGs) JPG across EDITING/, EDITING/jpegs/, and FINAL/")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
            }

            Divider().overlay(CullTheme.hairlineBorder)

            // Source folders list
            VStack(alignment: .leading, spacing: 5) {
                Text("Source Folders to Merge")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CullTheme.secondaryText)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(sourceSummaries) { summary in
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(CullTheme.secondaryText)
                                Text(summary.relativePath)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(CullTheme.primaryText)
                                Spacer()
                                Text("\(summary.rawCount) RAW · \(summary.jpegCount) JPG")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 4).fill(CullTheme.canvasBackground))
                        }
                    }
                }
                .frame(maxHeight: 130)
            }

            if let range = suggestedDateRange {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Compact Date Range")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(CullTheme.secondaryText)
                        Text(ShootDateRangeFormatter.format(startDayKey: range.start, endDayKey: range.end))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                    }
                    Spacer()
                    Toggle("Edit full folder name", isOn: $editFullName)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                        .onChange(of: editFullName) { _, isFull in
                            if isFull {
                                fullMergedName = ShootDateRangeFormatter.buildFolderName(
                                    startDayKey: range.start,
                                    endDayKey: range.end,
                                    customDescription: customDescription
                                )
                            }
                        }
                }
            }

            if !editFullName && suggestedDateRange != nil {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Custom Description")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    TextField("Optional custom description (e.g. Kyoto Weekend)…", text: $customDescription)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Merged Folder Name")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    TextField("Merged folder name…", text: $fullMergedName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
            }

            // Live merged folder preview
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(CullFlag.keepJPEG.badgeColor)
                Text("\(editingRoot.lastPathComponent)/\(computedMergedName)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CullTheme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )

            // Re-number chronologically toggle
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Re-number all photos chronologically (1 - <Merged Name>)", isOn: $renumberChronologically)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CullTheme.primaryText)

                Text(renumberChronologically
                     ? "Preview: \(sampleRenumberedName) — merges .cull_state.json flags and remaps filename keys automatically."
                     : "Keeps existing filenames intact; appends a safe _1 suffix only if two source folders share an identical filename.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.secondaryText)
                    .padding(.leading, 20)
            }

            if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(CullFlag.discard.badgeColor)
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(CullTheme.primaryText)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(CullFlag.discard.badgeColor.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(CullFlag.discard.badgeColor.opacity(0.45), lineWidth: 1)
                        )
                )
            }

            Divider().overlay(CullTheme.hairlineBorder)

            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text("Merging shoot folders…")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)

                Button("Merge \(sourceSummaries.count) Folders") {
                    isWorking = true
                    errorMessage = nil
                    let targetName = computedMergedName
                    let renumber = renumberChronologically
                    Task {
                        let err = await onConfirmMerge(targetName, renumber)
                        isWorking = false
                        if let err {
                            errorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isWorking || computedMergedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }
}
