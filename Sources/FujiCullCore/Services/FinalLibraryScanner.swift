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
        let rootComponents = canonicalRoot.pathComponents
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey
        ]

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var entries: [RawLibraryEntry] = []

        for case let url as URL in enumerator {
            if Task.isCancelled { return [] }
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }

            let vals = try? url.resourceValues(forKeys: Set(keys))
            if vals?.isHidden == true || vals?.isDirectory == true || vals?.isRegularFile == false {
                continue
            }

            let ext = url.pathExtension.lowercased()
            guard SupportedMediaExtensions.isJPEG(ext) || SupportedMediaExtensions.isRAW(ext) else {
                continue
            }

            let fileComponents = PathMirrorService.canonicalDirectoryURL(url).pathComponents
            let relDirComponents: [String]
            if fileComponents.count > rootComponents.count + 1 {
                relDirComponents = Array(fileComponents[rootComponents.count..<(fileComponents.count - 1)])
            } else {
                relDirComponents = []
            }

            let isMisc = relDirComponents.contains { $0.caseInsensitiveCompare("misc") == .orderedSame }
            let shootParts = relDirComponents.filter { $0.caseInsensitiveCompare("misc") != .orderedSame }
            let shootLabel = shootParts.isEmpty ? finalRoot.lastPathComponent : shootParts.joined(separator: "/")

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

            await withTaskGroup(of: LibraryPhotoItem?.self) { group in
                let maxConcurrency = 8
                var nextIdx = 0

                func enqueue() {
                    guard nextIdx < entries.count, !Task.isCancelled else { return }
                    let entry = entries[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        if Task.isCancelled { return nil }
                        let exifDate = parser.parseFile(at: entry.url).captureDate
                        let date = exifDate ?? entry.fallbackDate
                        let dayKey = Self.dayKeyString(for: date)
                        return LibraryPhotoItem(
                            url: entry.url,
                            shootFolderLabel: entry.shootFolderLabel,
                            isMisc: entry.isMisc,
                            captureDate: date,
                            dayKey: dayKey,
                            fileSizeBytes: entry.fileSizeBytes
                        )
                    }
                }

                for _ in 0..<min(maxConcurrency, entries.count) {
                    enqueue()
                }

                while let item = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let item { items.append(item) }
                    enqueue()
                }
            }

            return items.sorted { lhs, rhs in
                if lhs.captureDate != rhs.captureDate {
                    return lhs.captureDate > rhs.captureDate
                }
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
            }
        }.value
    }

    public static func dayKeyString(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }
}
