import Foundation

/// Recursively scans the configured `FINAL/` root directory, classifying regular Final vs `misc/`
/// photos and extracting EXIF capture timestamps for chronological library browsing.
public struct FinalLibraryScanner: Sendable {
    private let metadataParser: MetadataParser

    public init(metadataParser: MetadataParser = MetadataParser()) {
        self.metadataParser = metadataParser
    }

    private struct RawLibraryEntry: Sendable {
        let url: URL
        let shootFolderLabel: String
        let isMisc: Bool
        let fallbackDate: Date
        let fileSizeBytes: Int64
    }

    private static func collectEntries(in finalRoot: URL) -> [RawLibraryEntry] {
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(finalRoot)
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let rootComponents = canonicalRoot.pathComponents
        let rootLabel = finalRoot.lastPathComponent
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey
        ]
        let keySet = Set(keys)

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var entries: [RawLibraryEntry] = []
        let enumChunkSize = 64
        var done = false

        while !done {
            if Task.isCancelled { return [] }
            autoreleasepool {
                var processedInChunk = 0
                while processedInChunk < enumChunkSize {
                    guard let nextObj = enumerator.nextObject() else {
                        done = true
                        return
                    }
                    processedInChunk += 1
                    if Task.isCancelled {
                        done = true
                        return
                    }
                    guard let url = nextObj as? URL else { continue }

                    let name = url.lastPathComponent
                    if name.hasPrefix(".") { continue }

                    let vals = try? url.resourceValues(forKeys: keySet)
                    if vals?.isHidden == true || vals?.isDirectory == true || vals?.isRegularFile == false {
                        continue
                    }

                    let ext = url.pathExtension.lowercased()
                    guard SupportedMediaExtensions.jpegExtensions.contains(ext)
                        || SupportedMediaExtensions.rawExtensions.contains(ext) else {
                        continue
                    }

                    // Derive relative directory components directly from `canonicalRoot` without per-file `realpath()` syscalls,
                    // falling back to `canonicalDirectoryURL` only for symlinks or unexpected non-prefixed paths.
                    let filePath = url.standardizedFileURL.path
                    var isMisc = false
                    var shootParts: [String] = []

                    if vals?.isSymbolicLink != true && filePath.hasPrefix(rootPrefix) {
                        let relPath = filePath.dropFirst(rootPrefix.count)
                        let parts = relPath.split(separator: "/")
                        if parts.count > 1 {
                            shootParts.reserveCapacity(parts.count - 1)
                            for part in parts.dropLast() {
                                if part.caseInsensitiveCompare("misc") == .orderedSame {
                                    isMisc = true
                                } else {
                                    shootParts.append(String(part))
                                }
                            }
                        }
                    } else {
                        let fileComponents = PathMirrorService.canonicalDirectoryURL(url).pathComponents
                        if fileComponents.count > rootComponents.count + 1 {
                            let dirSlice = fileComponents[rootComponents.count..<(fileComponents.count - 1)]
                            shootParts.reserveCapacity(dirSlice.count)
                            for part in dirSlice {
                                if part.caseInsensitiveCompare("misc") == .orderedSame {
                                    isMisc = true
                                } else {
                                    shootParts.append(part)
                                }
                            }
                        }
                    }

                    let shootLabel = shootParts.isEmpty ? rootLabel : shootParts.joined(separator: "/")
                    let fallbackDate = vals?.creationDate ?? vals?.contentModificationDate ?? Date.distantPast
                    let size = Int64(vals?.fileSize ?? 0)
                    entries.append(
                        RawLibraryEntry(
                            url: url,
                            shootFolderLabel: shootLabel,
                            isMisc: isMisc,
                            fallbackDate: fallbackDate,
                            fileSizeBytes: size
                        )
                    )
                }
            }
        }

        if Task.isCancelled { return [] }
        return entries
    }

    public func scanLibrary(
        finalRoot: URL,
        onProgressCount: (@Sendable (Int) -> Void)? = nil
    ) async -> [LibraryPhotoItem] {
        let parser = self.metadataParser
        return await Task.detached(priority: .userInitiated) { () -> [LibraryPhotoItem] in
            let entries = Self.collectEntries(in: finalRoot)
            onProgressCount?(entries.count)
            guard !entries.isEmpty else { return [] }

            var items: [LibraryPhotoItem] = []
            items.reserveCapacity(entries.count)

            await withTaskGroup(of: [LibraryPhotoItem].self) { group in
                let maxConcurrency = 8
                let chunkSize = max(1, min(16, (entries.count + maxConcurrency - 1) / maxConcurrency))
                var nextStart = 0

                func enqueue() {
                    guard nextStart < entries.count, !Task.isCancelled else { return }
                    let chunkEnd = min(nextStart + chunkSize, entries.count)
                    let chunk = Array(entries[nextStart..<chunkEnd])
                    nextStart = chunkEnd
                    group.addTask {
                        if Task.isCancelled { return [] }
                        let calendar = Calendar.current
                        return autoreleasepool {
                            var batch: [LibraryPhotoItem] = []
                            batch.reserveCapacity(chunk.count)
                            for entry in chunk {
                                if Task.isCancelled { return [] }
                                let exifDate = parser.parseCaptureDateFast(at: entry.url)
                                let date = exifDate ?? entry.fallbackDate
                                let dayKey = Self.dayKeyString(for: date, calendar: calendar)
                                batch.append(
                                    LibraryPhotoItem(
                                        url: entry.url,
                                        shootFolderLabel: entry.shootFolderLabel,
                                        isMisc: entry.isMisc,
                                        captureDate: date,
                                        dayKey: dayKey,
                                        fileSizeBytes: entry.fileSizeBytes
                                    )
                                )
                            }
                            return batch
                        }
                    }
                }

                for _ in 0..<maxConcurrency {
                    enqueue()
                }

                while let batch = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    items.append(contentsOf: batch)
                    enqueue()
                }
            }

            items.sort { lhs, rhs in
                if lhs.captureDate != rhs.captureDate {
                    return lhs.captureDate > rhs.captureDate
                }
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
            }
            return items
        }.value
    }

    public static func dayKeyString(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }
}
