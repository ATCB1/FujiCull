import SwiftUI

/// Confirmation, conflict-resolution, live-progress, and post-run summary sheet for batch execution.
public struct ReviewExecuteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var conflictStrategy: ConflictResolutionStrategy = .requireManualResolution
    @ViewState private var showOperationDetails: Bool = false

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result = viewModel.executionResult {
                postRunSummaryView(result: result)
            } else if viewModel.isExecutingBatch {
                executingProgressView
            } else if let plan = viewModel.activeExecutionPlan {
                reviewPlanView(plan: plan)
            } else {
                Text("No execution plan available.")
                    .foregroundStyle(CullTheme.secondaryText)
            }
        }
        .padding(22)
        .frame(width: 660)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(viewModel.isExecutingBatch)
    }

    // MARK: - Phase 1: Confirmation & Pre-Flight Review

    @ViewBuilder
    private func reviewPlanView(plan: ExecutionPlan) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Review & Execute Staged Actions")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text("Nothing has been moved or deleted yet. Verify the destinations and counts below before executing.")
                    .font(.system(size: 12))
                    .foregroundStyle(CullTheme.secondaryText)
            }
            Spacer()
        }

        Divider().overlay(CullTheme.hairlineBorder)

        // Exact Operation Summary Cards
        VStack(spacing: 8) {
            summaryRow(
                icon: "arrow.right.doc.on.clipboard",
                accent: CullFlag.keepJPEG.badgeColor,
                title: "Move JPEGs to FINAL",
                count: plan.jpegsMovingToFinalCount,
                unit: plan.jpegsMovingToFinalCount == 1 ? "JPEG" : "JPEGs",
                pathDetail: plan.finalDestinationDirectory?.path ?? "Final Root not configured"
            )

            summaryRow(
                icon: "tray.and.arrow.down",
                accent: CullFlag.keepJPEGMisc.badgeColor,
                title: "Export to FINAL/…/misc/ (JPEG Misc + RAW→JPEG 3–4 MB)",
                count: plan.totalExportsToMiscCount,
                unit: miscCountDetail(plan: plan),
                pathDetail: plan.miscDestinationDirectory?.path ?? "Final Root not configured"
            )

            summaryRow(
                icon: "square.stack.3d.up",
                accent: CullFlag.keepBoth.badgeColor,
                title: plan.jpegsMovingToLocalJPEGCount > 0
                    ? "Keep Both (EDITING/jpegs/ · \(plan.jpegsMovingToLocalJPEGCount) legacy move)"
                    : "Keep Both (already in EDITING/jpegs/ — no move)",
                count: plan.keepBothPairIDs.count,
                unit: plan.keepBothPairIDs.count == 1 ? "pair" : "pairs",
                pathDetail: plan.localJPEGDirectory.path
            )

            summaryRow(
                icon: "checkmark.shield",
                accent: CullFlag.keepRAW.badgeColor,
                title: "Keep RAWs in editing folder",
                count: plan.rawsStayingCount,
                unit: plan.rawsStayingCount == 1 ? "RAW" : "RAWs",
                pathDetail: plan.shootFolder.path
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
                .frame(maxHeight: 130)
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
            let nextPassName = PathMirrorService.incrementingPassSuffix(ofFolderName: plan.shootFolder.lastPathComponent)
            VStack(alignment: .leading, spacing: 3) {
                if viewModel.deleteEmptyEditingFolders {
                    Text("• If no images remain in this editing folder afterward, the empty folder will be moved to macOS Trash.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }
                if viewModel.appendPassCounterOnExecute {
                    Text("• If images remain, this folder will be renamed to \"\(nextPassName)\" (toggleable in Settings).")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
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

    private func canExecute(plan: ExecutionPlan) -> Bool {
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
    private func postRunSummaryView(result: BatchExecutionResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: result.allSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 24))
                .foregroundStyle(result.allSucceeded ? CullFlag.keepJPEG.badgeColor : CullFlag.keepBoth.badgeColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.allSucceeded ? "Batch Execution Complete" : "Completed with Warnings or Errors")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Text(result.stateFileRemoved
                     ? "Folder refreshed and .cull_state.json cleaned up."
                     : (result.allSucceeded
                        ? "Folder refreshed. Confirmed Keep Both flags saved in .cull_state.json."
                        : "Folder refreshed. Unfinished items remain staged in .cull_state.json."))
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
            resultMetricRow("RAWs kept in editing folder", count: result.rawsKeptInPlaceCount, accent: CullFlag.keepRAW.badgeColor)
            resultMetricRow("Files moved to macOS Trash", count: result.movedToTrashCount, accent: CullFlag.discard.badgeColor)
            if result.skippedCount > 0 {
                resultMetricRow("Skipped operations", count: result.skippedCount, accent: CullTheme.secondaryText)
            }
        }

        if let folderNote = result.folderPostActionNote {
            HStack(spacing: 8) {
                Image(systemName: result.deletedEmptyShootFolder ? "trash.circle.fill" : "folder.badge.gearshape")
                    .foregroundStyle(result.deletedEmptyShootFolder ? CullFlag.discard.badgeColor : CullFlag.keepRAW.badgeColor)
                Text(folderNote)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(CullTheme.primaryText)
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
            Spacer()
            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Helpers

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

    private func miscCountDetail(plan: ExecutionPlan) -> String {
        if plan.totalExportsToMiscCount == 0 { return "JPEGs" }
        var parts: [String] = []
        if plan.jpegsMovingToMiscUntouchedCount > 0 {
            parts.append("\(plan.jpegsMovingToMiscUntouchedCount) direct")
        }
        if plan.jpegsCompressingToMiscCount > 0 {
            parts.append("\(plan.jpegsCompressingToMiscCount) JPEG→3-4MB")
        }
        if plan.rawsConvertingToMiscCount > 0 {
            parts.append("\(plan.rawsConvertingToMiscCount) RAW→3-4MB")
        }
        return parts.joined(separator: ", ")
    }

    private func miscResultSummaryLabel(result: BatchExecutionResult) -> String {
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

    private func trashBreakdownText(plan: ExecutionPlan) -> String {
        if plan.totalFilesMovingToTrashCount == 0 {
            return "No files will be trashed"
        }
        let extraOrig = plan.jpegsCompressingToMiscCount > 0
            ? " + \(plan.jpegsCompressingToMiscCount) original >4 MB Misc JPEG\(plan.jpegsCompressingToMiscCount == 1 ? "" : "s")"
            : ""
        return "\(plan.rawsMovingToTrashCount) RAW + \(plan.jpegsMovingToTrashCount) JPEG\(extraOrig) → macOS Trash"
    }
}
