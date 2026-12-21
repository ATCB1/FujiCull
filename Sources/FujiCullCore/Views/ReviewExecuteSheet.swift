import SwiftUI

/// Confirmation, conflict-resolution, live-progress, and post-run summary sheet for single- or multi-folder batch execution.
public struct ReviewExecuteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var conflictStrategy: ConflictResolutionStrategy = .requireManualResolution
    @ViewState private var showOperationDetails: Bool = false
    @ViewState private var isShowingUndo: Bool = false

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isShowingUndo {
                UndoExecutionView(viewModel: viewModel, onClose: { dismiss() })
            } else if let result = viewModel.multiExecutionResult {
                postRunSummaryView(result: result)
            } else if viewModel.isExecutingBatch {
                executingProgressView
            } else if let plan = viewModel.activeMultiExecutionPlan {
                reviewPlanView(plan: plan)
            } else {
                Text("No execution plan available.")
                    .foregroundStyle(CullTheme.secondaryText)
            }
        }
        .padding(22)
        .frame(width: 680)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(viewModel.isExecutingBatch || viewModel.isUndoingExecution)
    }

    // MARK: - Phase 1: Confirmation & Pre-Flight Review (Single or Multi-Folder)

    @ViewBuilder
    private func reviewPlanView(plan: MultiFolderExecutionPlan) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.isMultiFolder
                     ? "Review & Execute Across \(plan.folderPlans.count) Shoot Folders"
                     : "Review & Execute Staged Actions")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Nothing has been moved or deleted yet. Verify every shoot folder's destination and counts below before executing.")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
            }
            Spacer()
        }

        Divider().overlay(CullTheme.hairlineBorder)

        // Exact Aggregate Operation Summary Cards
        let singlePlan = plan.folderPlans.count == 1 ? plan.folderPlans.first : nil
        VStack(spacing: 8) {
            summaryRow(
                icon: "arrow.right.doc.on.clipboard",
                accent: CullFlag.keepJPEG.badgeColor,
                title: "Move JPEGs to FINAL",
                count: plan.jpegsMovingToFinalCount,
                unit: plan.jpegsMovingToFinalCount == 1 ? "JPEG" : "JPEGs",
                pathDetail: singlePlan?.finalDestinationDirectory?.path
                    ?? (viewModel.finalRoot.map { "\($0.path)/<relativePath>/" } ?? "Final Root not configured")
            )

            summaryRow(
                icon: "tray.and.arrow.down",
                accent: CullFlag.keepJPEGMisc.badgeColor,
                title: "Export to FINAL/…/misc/ (JPEG Misc + RAW→JPEG)",
                count: plan.totalExportsToMiscCount,
                unit: miscCountDetail(plan: plan),
                pathDetail: singlePlan?.miscDestinationDirectory?.path
                    ?? (viewModel.finalRoot.map { "\($0.path)/<relativePath>/misc/" } ?? "Final Root not configured")
            )

            summaryRow(
                icon: "square.stack.3d.up",
                accent: CullFlag.keepBoth.badgeColor,
                title: plan.jpegsMovingToLocalJPEGCount > 0
                    ? "Keep Both (EDITING/jpegs/ · \(plan.jpegsMovingToLocalJPEGCount) legacy move)"
                    : "Keep Both (already in EDITING/jpegs/ — no move)",
                count: plan.keepBothTotalCount,
                unit: plan.keepBothTotalCount == 1 ? "pair" : "pairs",
                pathDetail: singlePlan?.localJPEGDirectory.path
                    ?? (viewModel.editingRoot.map { "\($0.path)/jpegs/<relativePath>/" } ?? "EDITING/jpegs/")
            )

            summaryRow(
                icon: "checkmark.shield",
                accent: CullFlag.keepRAW.badgeColor,
                title: "Keep RAWs in editing folders",
                count: plan.rawsStayingCount,
                unit: plan.rawsStayingCount == 1 ? "RAW" : "RAWs",
                pathDetail: singlePlan?.shootFolder.path ?? (viewModel.editingRoot?.path ?? "EDITING/")
            )

            summaryRow(
                icon: "trash",
                accent: CullFlag.discard.badgeColor,
                title: "Move files to macOS Trash (recoverable)",
                count: plan.totalFilesMovingToTrashCount,
                unit: plan.totalFilesMovingToTrashCount == 1 ? "file" : "files",
                pathDetail: trashBreakdownText(plan: plan)
            )
        }

        // Per-Shoot Folder Breakdown when staging spans multiple shoot folders
        if plan.isMultiFolder {
            VStack(alignment: .leading, spacing: 6) {
                Text("Per-Shoot Destination Breakdown (\(plan.folderPlans.count) folders)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)

                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(plan.folderPlans, id: \.shootFolder.path) { fPlan in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(fPlan.relativePath.isEmpty ? fPlan.shootFolder.lastPathComponent : fPlan.relativePath)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(CullTheme.primaryText)
                                    if let finalDest = fPlan.finalDestinationDirectory {
                                        Text("→ \(finalDest.path)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(CullTheme.secondaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer()
                                Text(perFolderCountSummary(fPlan))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(CullTheme.canvasBackground)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                        }
                    }
                }
                .frame(maxHeight: 135)
            }
        }

        // Blocking Errors (e.g., Final Root missing)
        if plan.hasBlockingErrors {
            VStack(alignment: .leading, spacing: 6) {
                Label("Action Required Before Execution", systemImage: "xmark.octagon.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullFlag.discard.badgeColor)

                ForEach(plan.blockingErrors, id: \.self) { err in
                    Text("• \(err)")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.primaryText)
                }

                Button("Configure Folders…") {
                    dismiss()
                    viewModel.showFolderSetupSheet = true
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CullFlag.discard.badgeColor.opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(CullFlag.discard.badgeColor.opacity(0.5), lineWidth: 1)
                    )
            )
        }

        // Filename Collision Warning & Explicit Strategy Selector
        if plan.hasConflicts {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    "\(plan.conflicts.count) Destination Filename Collision\(plan.conflicts.count == 1 ? "" : "s") Detected",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CullFlag.keepBoth.badgeColor)

                Text("FujiCull will never silently overwrite an existing file. Choose how to handle conflicts:")
                    .font(.system(size: 11))
                    .foregroundStyle(CullTheme.secondaryText)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(plan.conflicts) { conflict in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(conflict.destinationURL.path)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(CullTheme.primaryText)
                                Text("Safe suffix suggestion: \(conflict.suggestedSuffixedURL.lastPathComponent)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 84)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(CullTheme.canvasBackground)
                )

                Picker("Conflict Handling", selection: $conflictStrategy) {
                    ForEach(ConflictResolutionStrategy.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .font(.system(size: 11))
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CullFlag.keepBoth.badgeColor.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(CullFlag.keepBoth.badgeColor.opacity(0.5), lineWidth: 1)
                    )
            )
        }

        // Expandable Per-File Preview
        if !plan.operations.isEmpty {
            DisclosureGroup(
                "Inspect All File Operations (\(plan.operations.count))",
                isExpanded: $showOperationDetails
            ) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(plan.operations) { op in
                            Text(op.summaryLabel)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(CullTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(maxHeight: 120)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )
                )
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(CullTheme.secondaryText)
        }

        // Post-execution folder automation preview
        if viewModel.appendPassCounterOnExecute || viewModel.deleteEmptyEditingFolders {
            VStack(alignment: .leading, spacing: 3) {
                if viewModel.deleteEmptyEditingFolders {
                    Text("• Any editing folder with zero images remaining afterward will be moved to macOS Trash.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                if viewModel.appendPassCounterOnExecute {
                    if let single = singlePlan {
                        let nextPassName = PathMirrorService.incrementingPassSuffix(ofFolderName: single.shootFolder.lastPathComponent)
                        Text("• If images remain, this folder will be renamed to \"\(nextPassName)\" (toggleable in Settings).")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    } else {
                        Text("• Each affected shoot folder with remaining images will increment its pass counter (`1P`, `2P`, …).")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CullTheme.secondaryText)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(CullTheme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )
        }

        Divider().overlay(CullTheme.hairlineBorder)

        // Footer Action Buttons
        HStack {
            Text("All deletions use macOS Trash (`trashItem`). Missing subfolders are created automatically.")
                .font(.system(size: 10))
                .foregroundStyle(CullTheme.mutedText)
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Execute \(plan.stagedPairCount) Staged Shot\(plan.stagedPairCount == 1 ? "" : "s")") {
                viewModel.runBatchExecution(conflictStrategy: conflictStrategy)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canExecute(plan: plan))
        }
    }

    private func canExecute(plan: MultiFolderExecutionPlan) -> Bool {
        guard !plan.isEmpty, !plan.hasBlockingErrors else { return false }
        if plan.hasConflicts && conflictStrategy == .requireManualResolution {
            return false
        }
        return true
    }

    // MARK: - Phase 2: Off-Main-Thread Progress

    private var executingProgressView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Executing Staged Operations…")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)

            let progress = viewModel.executionProgress ?? ExecutionProgress(completed: 0, total: 1, currentFileName: "Preparing…")

            ProgressView(value: progress.fraction, total: 1.0)
                .progressViewStyle(.linear)

            HStack {
                Text(progress.currentFileName)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(progress.completed) / \(progress.total)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
            }
        }
        .padding(.vertical, 16)
    }

    // MARK: - Phase 3: Post-Run Summary

    @ViewBuilder
    private func postRunSummaryView(result: MultiFolderBatchExecutionResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: result.allSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 24))
                .foregroundStyle(result.allSucceeded ? CullFlag.keepJPEG.badgeColor : CullFlag.keepBoth.badgeColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.allSucceeded ? "Batch Execution Complete" : "Completed with Warnings or Errors")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text(result.allStateFilesRemoved
                     ? "Workspace refreshed and .cull_state.json files cleaned up."
                     : (result.allSucceeded
                        ? "Workspace refreshed. Confirmed Keep Both flags saved per folder."
                        : "Workspace refreshed. Unfinished items remain staged in .cull_state.json."))
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
            }
            Spacer()
        }

        Divider().overlay(CullTheme.hairlineBorder)

        VStack(spacing: 6) {
            resultMetricRow("JPEGs moved to FINAL", count: result.movedToFinalCount, accent: CullFlag.keepJPEG.badgeColor)
            resultMetricRow(
                miscResultSummaryLabel(result: result),
                count: result.exportedToMiscCount,
                accent: CullFlag.keepJPEGMisc.badgeColor
            )
            resultMetricRow(
                result.movedToLocalJPEGCount > 0
                    ? "Keep Both confirmed (\(result.movedToLocalJPEGCount) legacy moved to EDITING/jpegs/)"
                    : "Keep Both confirmed (in EDITING/jpegs/)",
                count: result.confirmedKeepBothCount,
                accent: CullFlag.keepBoth.badgeColor
            )
            resultMetricRow("RAWs kept in editing folders", count: result.rawsKeptInPlaceCount, accent: CullFlag.keepRAW.badgeColor)
            resultMetricRow("Files moved to macOS Trash", count: result.movedToTrashCount, accent: CullFlag.discard.badgeColor)
            if result.skippedCount > 0 {
                resultMetricRow("Skipped operations", count: result.skippedCount, accent: CullTheme.secondaryText)
            }
        }

        if !result.folderNotes.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(result.folderNotes.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.deletedEmpty ? "trash.circle.fill" : "folder.badge.gearshape")
                            .foregroundStyle(entry.deletedEmpty ? CullFlag.discard.badgeColor : CullFlag.keepRAW.badgeColor)
                        Text(entry.note)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CullTheme.primaryText)
                    }
                }
            }
            .padding(9)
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

        if !result.failures.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Per-File Errors (\(result.failures.count))")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullFlag.discard.badgeColor)

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(result.failures) { failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.fileName)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(CullTheme.primaryText)
                                Text(failure.message)
                                    .font(.system(size: 11))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(CullTheme.canvasBackground)
                            )
                        }
                    }
                }
                .frame(maxHeight: 150)
            }
        }

        Divider().overlay(CullTheme.hairlineBorder)

        HStack {
            if viewModel.canUndoExecution {
                Button("Undo…") {
                    isShowingUndo = true
                }
                Text("Also in the File menu, until your next run.")
                    .font(.system(size: 10))
                    .foregroundStyle(CullTheme.mutedText)
            }
            Spacer()
            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Helpers

    private func perFolderCountSummary(_ plan: ExecutionPlan) -> String {
        Self.perFolderCountSummary(plan)
    }

    internal nonisolated static func perFolderCountSummary(_ plan: ExecutionPlan) -> String {
        var parts: [String] = []
        if plan.jpegsMovingToFinalCount > 0 { parts.append("\(plan.jpegsMovingToFinalCount) final") }
        if plan.totalExportsToMiscCount > 0 { parts.append("\(plan.totalExportsToMiscCount) misc") }
        if !plan.keepBothPairIDs.isEmpty { parts.append("\(plan.keepBothPairIDs.count) both") }
        let rawOnlyCount = max(0, plan.rawsStayingCount - plan.keepBothPairIDs.count)
        if rawOnlyCount > 0 { parts.append("\(rawOnlyCount) raw") }
        if plan.totalFilesMovingToTrashCount > 0 { parts.append("\(plan.totalFilesMovingToTrashCount) trash") }
        return parts.joined(separator: " · ")
    }

    private func summaryRow(
        icon: String,
        accent: Color,
        title: String,
        count: Int,
        unit: String,
        pathDetail: String
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text(pathDetail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(CullTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text("\(count) \(unit)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(count > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(CullTheme.elevatedSurface)
                )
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

    private func resultMetricRow(_ label: String, count: Int, accent: Color) -> some View {
        HStack {
            Circle()
                .fill(accent)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(CullTheme.primaryText)
            Spacer()
            Text("\(count)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(CullTheme.primaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(CullTheme.canvasBackground)
        )
    }

    /// The words after the misc total: what kind of export it is, or a breakdown when there are several kinds.
    private func miscCountDetail(plan: MultiFolderExecutionPlan) -> String {
        let kinds = [
            (count: plan.jpegsMovingToMiscUntouchedCount, name: "direct"),
            (count: plan.jpegsCompressingToMiscCount, name: "JPEG→misc"),
            (count: plan.rawsConvertingToMiscCount, name: "RAW→misc")
        ].filter { $0.count > 0 }
        guard let first = kinds.first else { return "JPEGs" }
        guard kinds.count > 1 else { return first.name }
        return "(" + kinds.map { "\($0.count) \($0.name)" }.joined(separator: ", ") + ")"
    }

    private func miscResultSummaryLabel(result: MultiFolderBatchExecutionResult) -> String {
        var details: [String] = []
        if result.compressedToMiscCount > 0 {
            details.append("\(result.compressedToMiscCount) JPEG compressed")
        }
        if result.convertedRAWToMiscCount > 0 {
            details.append("\(result.convertedRAWToMiscCount) RAW converted")
        }
        if details.isEmpty {
            return "Exported to FINAL/…/misc/"
        }
        return "Exported to FINAL/…/misc/ (\(details.joined(separator: ", ")))"
    }

    private func trashBreakdownText(plan: MultiFolderExecutionPlan) -> String {
        if plan.totalFilesMovingToTrashCount == 0 {
            return "No files will be trashed"
        }
        let extraOrig = plan.jpegsCompressingToMiscCount > 0
            ? " + \(plan.jpegsCompressingToMiscCount) original Misc JPEG\(plan.jpegsCompressingToMiscCount == 1 ? "" : "s")"
            : ""
        return "\(plan.rawsMovingToTrashCount) RAW + \(plan.jpegsMovingToTrashCount) JPEG\(extraOrig) → macOS Trash"
    }
}
