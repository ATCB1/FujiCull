import SwiftUI

/// Lightweight Settings sheet for Preview Disk Cache management, burst detection threshold, and import cutoff hour.
public struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var viewModel: CullingViewModel

    @ViewState private var cacheStats = PreviewDiskCacheStats(fileCount: 0, totalBytes: 0)
    @ViewState private var justCleared = false

    public init(viewModel: CullingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Settings")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider().overlay(CullTheme.hairlineBorder)

            // Preview Disk Cache Section
            VStack(alignment: .leading, spacing: 8) {
                Text("Preview Disk Cache")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(cacheStats.formattedSize) · \(cacheStats.fileCount) cached proxy preview\(cacheStats.fileCount == 1 ? "" : "s")")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CullTheme.primaryText)
                        Text(viewModel.imagePipeline.diskCache.cacheDirectory.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(CullTheme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(justCleared ? "Cleared" : "Clear Preview Cache") {
                        viewModel.clearPreviewDiskCache()
                        refreshCacheStats()
                        justCleared = true
                    }
                    .controlSize(.small)
                    .disabled(cacheStats.fileCount == 0)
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

            // Burst Detection Threshold (used in Phase 2 burst grouping)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Burst Grouping Fallback Threshold")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Spacer()
                    Text(String(format: "%.1f s", viewModel.burstThresholdSeconds))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                }

                Slider(
                    value: Binding(
                        get: { viewModel.burstThresholdSeconds },
                        set: { viewModel.setBurstThresholdSeconds($0) }
                    ),
                    in: 0.3...5.0,
                    step: 0.1
                )
                .controlSize(.small)

                Text("Consecutive shots without Fujifilm sequence tags that fall within this interval are grouped into the same burst.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.secondaryText)
            }

            // SD Card Import Day-Cutoff Hour (used in Phase 3 importer)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Import Late-Night Day Cutoff")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Spacer()
                    Picker(
                        "Day Cutoff",
                        selection: Binding(
                            get: { viewModel.importDayCutoffHour },
                            set: { viewModel.setImportDayCutoffHour($0) }
                        )
                    ) {
                        ForEach(0..<13, id: \.self) { hour in
                            Text(String(format: "%02d:00", hour)).tag(hour)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }

                Text("Photos captured before this hour (default 04:00) stay grouped with the previous night's shooting date during SD card import.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CullTheme.secondaryText)
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(.dark)
        .onAppear {
            refreshCacheStats()
        }
    }

    private func refreshCacheStats() {
        cacheStats = viewModel.imagePipeline.diskCache.stats()
    }
}
