import Foundation

/// Detects mounted removable SD cards containing a `DCIM` directory and recursively scans
/// strictly allowlisted photo files (`raf`, `cr2`, `cr3`, `arw`, `nef`, `dng`, `jpg`, `jpeg`),
/// pairing RAW+JPEG while never surfacing videos, sidecars, or any other non-image files.
public struct SDCardScanner: Sendable {
    private let metadataParser: MetadataParser

    public init(metadataParser: MetadataParser = MetadataParser()) {
        self.metadataParser = metadataParser
    }

    /// Scans `/Volumes/` for mounted volumes containing a `DCIM` directory.
    public func detectRemovableDCIMVolumes() -> [DetectedSDCard] {
        let fm = FileManager.default
        let volumesRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        var found: [DetectedSDCard] = []
        var seenPaths: Set<String> = []

        var candidateVolumes: [URL] = []
        if let mounted = fm.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey],
            options: [.skipHiddenVolumes]
        ) {
            candidateVolumes.append(contentsOf: mounted)
        }
        if let directEntries = try? fm.contentsOfDirectory(
            at: volumesRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .volumeNameKey],
            options: [.skipsHiddenFiles]
        ) {
            candidateVolumes.append(contentsOf: directEntries)
        }

        for volURL in candidateVolumes {
            let canonical = volURL.standardizedFileURL
            // Never treat root startup volume `/` as an SD card
            if canonical.path == "/" { continue }
            guard !seenPaths.contains(canonical.path) else { continue }
            seenPaths.insert(canonical.path)

            if let dcimURL = findDCIMDirectory(in: canonical) {
                let name = (try? canonical.resourceValues(forKeys: [.volumeNameKey]).volumeName)
                    ?? canonical.lastPathComponent
                found.append(DetectedSDCard(name: name, volumeURL: canonical, dcimURL: dcimURL))
            }
        }

        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func findDCIMDirectory(in volumeURL: URL) -> URL? {
        let fm = FileManager.default
        let direct = volumeURL.appendingPathComponent("DCIM", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: direct.path, isDirectory: &isDir), isDir.boolValue {
            return direct
        }
        guard let children = try? fm.contentsOfDirectory(
            at: volumeURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for child in children where child.lastPathComponent.caseInsensitiveCompare("DCIM") == .orderedSame {
            let vals = try? child.resourceValues(forKeys: [.isDirectoryKey])
            if vals?.isDirectory == true {
                return child
            }
        }
        return nil
    }

    private struct PairAccumulator: Sendable {
        var baseName: String
        var rawURL: URL?
        var jpegURL: URL?
        var rawSize: Int64 = 0
        var jpegSize: Int64 = 0
        var fallbackDate: Date
    }

    private static func collectPhotoGroups(
        at sourceDirectory: URL,
        onScanCountUpdate: (@Sendable (Int) -> Void)?
    ) -> [(String, PairAccumulator)] {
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
            at: sourceDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let keySet = Set(keys)
        var grouped: [String: PairAccumulator] = [:]
        var discoveredFiles = 0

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

                    let fileName = url.lastPathComponent
                    if fileName.hasPrefix(".") { continue }

                    let values = try? url.resourceValues(forKeys: keySet)
                    if values?.isHidden == true || values?.isDirectory == true || values?.isRegularFile != true {
                        continue
                    }

                    // Strict case-insensitive image allowlist ONLY (never relies on a video blocklist).
                    guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }

                    let ext = url.pathExtension.lowercased()
                    let isRAW = SupportedMediaExtensions.rawExtensions.contains(ext)
                    let isJPEG = !isRAW && SupportedMediaExtensions.jpegExtensions.contains(ext)
                    guard isRAW || isJPEG else { continue }

                    let baseName = url.deletingPathExtension().lastPathComponent
                    guard !baseName.isEmpty else { continue }

                    discoveredFiles += 1
                    if discoveredFiles % 25 == 0 {
                        onScanCountUpdate?(discoveredFiles)
                    }

                    let parentKey = url.deletingLastPathComponent().standardizedFileURL.path.lowercased()
                    let groupKey = "\(parentKey)::\(baseName.lowercased())"
                    let size = Int64(values?.fileSize ?? 0)
                    let fallbackDate = values?.creationDate ?? values?.contentModificationDate ?? Date.distantPast

                    var acc = grouped[groupKey] ?? PairAccumulator(
                        baseName: baseName,
                        rawURL: nil,
                        jpegURL: nil,
                        rawSize: 0,
                        jpegSize: 0,
                        fallbackDate: fallbackDate
                    )

                    if isRAW {
                        if let existing = acc.rawURL {
                            if SupportedMediaExtensions.rawPriority(for: ext) < SupportedMediaExtensions.rawPriority(for: existing.pathExtension) {
                                acc.rawURL = url
                                acc.rawSize = size
                                acc.baseName = baseName
                            }
                        } else {
                            acc.rawURL = url
                            acc.rawSize = size
                            acc.baseName = baseName
                        }
                    } else if isJPEG {
                        if let existing = acc.jpegURL {
                            if SupportedMediaExtensions.jpegPriority(for: ext) < SupportedMediaExtensions.jpegPriority(for: existing.pathExtension) {
                                acc.jpegURL = url
                                acc.jpegSize = size
                            }
                        } else {
                            acc.jpegURL = url
                            acc.jpegSize = size
                        }
                    }

                    if fallbackDate < acc.fallbackDate {
                        acc.fallbackDate = fallbackDate
                    }
                    grouped[groupKey] = acc
                }
            }
        }

        if Task.isCancelled { return [] }
        onScanCountUpdate?(discoveredFiles)
        return Array(grouped)
    }

    /// Recursively scans `sourceDirectory` for supported RAW and JPEG photo files, pairs them by
    /// `(parentFolder, caseInsensitiveBaseName)`, ignores all video files completely, extracts EXIF capture dates,
    /// and returns items sorted chronologically ascending.
    public func scanSource(
        at sourceDirectory: URL,
        onScanCountUpdate: (@Sendable (Int) -> Void)? = nil
    ) async -> [ImportPhotoItem] {
        let parser = self.metadataParser
        return await Task.detached(priority: .userInitiated) { () -> [ImportPhotoItem] in
            let entries = Self.collectPhotoGroups(at: sourceDirectory, onScanCountUpdate: onScanCountUpdate)
            guard !entries.isEmpty else { return [] }

            var items: [ImportPhotoItem] = []
            items.reserveCapacity(entries.count)

            await withTaskGroup(of: [ImportPhotoItem].self) { group in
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
                        return autoreleasepool {
                            var chunkItems: [ImportPhotoItem] = []
                            chunkItems.reserveCapacity(chunk.count)
                            for (key, acc) in chunk {
                                if Task.isCancelled { return [] }
                                let probeURL = acc.jpegURL ?? acc.rawURL
                                var exifDate: Date?
                                if let probeURL {
                                    exifDate = parser.parseCaptureDateFast(at: probeURL)
                                }
                                if exifDate == nil, let rawURL = acc.rawURL, rawURL != probeURL {
                                    exifDate = parser.parseCaptureDateFast(at: rawURL)
                                }
                                chunkItems.append(
                                    ImportPhotoItem(
                                        id: key,
                                        baseName: acc.baseName,
                                        rawURL: acc.rawURL,
                                        jpegURL: acc.jpegURL,
                                        captureDate: exifDate ?? acc.fallbackDate,
                                        hasEXIFDate: exifDate != nil,
                                        totalSizeBytes: acc.rawSize + acc.jpegSize
                                    )
                                )
                            }
                            return chunkItems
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

            // Chronological ascending sort (tie-broken deterministically by filename and key)
            items.sort { lhs, rhs in
                if lhs.captureDate != rhs.captureDate {
                    return lhs.captureDate < rhs.captureDate
                }
                let cmp = lhs.baseName.localizedStandardCompare(rhs.baseName)
                if cmp != .orderedSame {
                    return cmp == .orderedAscending
                }
                return lhs.id < rhs.id
            }
            return items
        }.value
    }
}
