import SwiftUI

/// Confirms, runs, and reports on reversing the most recent Review & Execute run.
struct UndoExecutionView: View {
    @ObservedObject var viewModel: CullingViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result = viewModel.executionUndoResult {
                resultView(result)
            } else if viewModel.isUndoingExecution {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Putting your photos back…")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                }
                .padding(.vertical, 16)
            } else if let journal = viewModel.lastExecutionJournal {
                confirmationView(journal)
            } else {
                Text("There is no culling run to undo.")
                    .foregroundStyle(CullTheme.secondaryText)
                footer { doneButton }
            }
        }
    }

    private func confirmationView(_ journal: ExecutionJournal) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(
                "Undo Last Execute?",
                detail: "\(shots(journal.shotCount)) in \(journal.folders.count == 1 ? "1 folder" : "\(journal.folders.count) folders"), run \(journal.executedAt.formatted(date: .abbreviated, time: .shortened))"
            )
            Text("Files come back from the Trash and FINAL, folder names are restored, and the shots are flagged as they were. Converted or compressed copies in misc go to the Trash.")
                .font(.system(size: 12))
                .foregroundStyle(CullTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            footer {
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Undo") {
                    Task { await viewModel.undoLastExecution() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func resultView(_ result: ExecutionUndoResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(
                result.allSucceeded ? "Undone" : "Undone, with Some Problems",
                detail: "\(shots(result.restoredShotCount)) flagged as before · \(result.restoredFileCount) file\(result.restoredFileCount == 1 ? "" : "s") put back"
            )
            if !result.failures.isEmpty {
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
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 180)
                .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.canvasBackground))
            }
            footer { doneButton }
        }
    }

    private var doneButton: some View {
        Button("Done", action: onClose)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CullTheme.primaryText)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(CullTheme.secondaryText)
        }
    }

    private func footer(@ViewBuilder buttons: () -> some View) -> some View {
        HStack {
            Spacer()
            buttons()
        }
    }

    private func shots(_ count: Int) -> String {
        count == 1 ? "1 shot" : "\(count) shots"
    }
}

/// Standalone sheet used by the File menu's Undo Last Execute command.
struct UndoExecutionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: CullingViewModel

    var body: some View {
        UndoExecutionView(viewModel: viewModel, onClose: { dismiss() })
            .padding(22)
            .frame(width: 480)
            .background(CullTheme.surfaceBackground)
            .preferredColorScheme(viewModel.appearanceMode.preferredColorScheme)
            .interactiveDismissDisabled(viewModel.isUndoingExecution)
    }
}
