import CryptoKit
import Foundation

/// Safe **copy-only** SD card importer.
///
/// Guarantees:
/// - NEVER moves, trashes, or deletes any file on the SD card / source volume (`copyItem` only).
/// - Automatically creates target `EDITING/<groupFolderName>/` folders.
/// - Detects existing files at the destination: skips identical files cleanly (verified by size + SHA-256)
///   and never silently overwrites non-identical files.
public struct SDCardImportEngine: Sendable {
    public init() {}

    public func executeCopyImport(
        groups: [ImportGroupSection],
        editingRoot: URL,
        appendSuffixOnDifferentConflict: Bool = false,
        onProgress: @escaping @Sendable (ImportCopyProgress) -> Void
    ) async -> ImportExecutionResult {
        await Task.detached(priority: .userInitiated) { () -> ImportExecutionResult in
            let fm = FileManager.default
            let canonicalEditing = PathMirrorService.canonicalDirectoryURL(editingRoot)
            let totalFiles = groups.reduce(0) { $0 + $1.totalFileCount }

            var completedFiles = 0
            var totalCopied = 0
            var totalSkippedIdentical = 0
            var totalSkippedConflict = 0
            var folderSummaries: [ImportedFolderSummary] = []
            var failures: [ImportCopyFailure] = []

            for group in groups {
                let destDir = canonicalEditing.appendingPathComponent(group.computedFolderName, isDirectory: true)
                var groupCopied = 0
                var groupSkippedIdentical = 0

                do {
                    if !fm.fileExists(atPath: destDir.path) {
                        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                    }
                } catch {
                    failures.append(
                        ImportCopyFailure(
                            fileName: group.computedFolderName,
                            message: "Could not create destination folder: \(error.localizedDescription)"
                        )
                    )
                    completedFiles += group.totalFileCount
                    continue
                }

                for item in group.items {
                    for sourceURL in item.allSourceURLs {
                        onProgress(
                            ImportCopyProgress(
                                completedFiles: completedFiles,
                                totalFiles: totalFiles,
                                currentFileName: sourceURL.lastPathComponent,
                                currentDestinationFolderName: group.computedFolderName
                            )
                        )

                        var targetURL = destDir.appendingPathComponent(sourceURL.lastPathComponent)

                        if fm.fileExists(atPath: targetURL.path) {
                            if Self.filesAreIdentical(sourceURL, targetURL) {
                                totalSkippedIdentical += 1
                                groupSkippedIdentical += 1
                                completedFiles += 1
                                continue
                            } else if appendSuffixOnDifferentConflict {
                                targetURL = BatchExecutionEngine.uniqueDestinationURL(
                                    for: targetURL,
                                    avoidingLowercasedPaths: []
                                )
                            } else {
                                totalSkippedConflict += 1
                                failures.append(
                                    ImportCopyFailure(
                                        fileName: sourceURL.lastPathComponent,
                                        message: "A different file with the same name already exists in \(group.computedFolderName) — skipped to prevent overwrite."
                                    )
                                )
                                completedFiles += 1
                                continue
                            }
                        }

                        do {
                            // Strictly COPY-ONLY: never move or delete any file on the source SD card!
                            try fm.copyItem(at: sourceURL, to: targetURL)
                            totalCopied += 1
                            groupCopied += 1
                        } catch {
                            failures.append(
                                ImportCopyFailure(
                                    fileName: sourceURL.lastPathComponent,
                                    message: error.localizedDescription
                                )
                            )
                        }

                        completedFiles += 1
                    }
                }

                if groupCopied > 0 || groupSkippedIdentical > 0 {
                    folderSummaries.append(
                        ImportedFolderSummary(
                            folderName: group.computedFolderName,
                            folderURL: destDir,
                            copiedFilesCount: groupCopied,
                            skippedIdenticalCount: groupSkippedIdentical
                        )
                    )
                }
            }

            onProgress(
                ImportCopyProgress(
                    completedFiles: totalFiles,
                    totalFiles: totalFiles,
                    currentFileName: "Import complete",
                    currentDestinationFolderName: ""
                )
            )

            return ImportExecutionResult(
                copiedFilesCount: totalCopied,
                skippedIdenticalCount: totalSkippedIdentical,
                skippedConflictCount: totalSkippedConflict,
                importedFolders: folderSummaries,
                failures: failures
            )
        }.value
    }

    /// Compares file sizes first (O(1)) and then streaming SHA-256 digests so even 100MB RAF files
    /// are compared safely without loading the whole file into memory at once.
    public static func filesAreIdentical(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsSize = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        let rhsSize = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
        guard lhsSize >= 0, lhsSize == rhsSize else { return false }

        guard let h1 = streamingSHA256(of: lhs), let h2 = streamingSHA256(of: rhs) else {
            return false
        }
        return h1 == h2
    }

    private static func streamingSHA256(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024 // 1 MB streaming chunks
        do {
            while true {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                    break
                }
                hasher.update(data: chunk)
            }
            return Data(hasher.finalize())
        } catch {
            return nil
        }
    }
}
