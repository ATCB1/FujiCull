import Foundation

/// Summary metadata for a shoot folder listed inside the in-app Editing folder picker.
public struct ShootFolderSummary: Identifiable, Hashable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let relativePath: String
    public let rawCount: Int
    public let jpegCount: Int

    /// True when the shoot folder has zero JPEGs remaining (neither in `EDITING/jpegs/<rel>/` nor legacy in-place).
    public var hasZeroJPEGs: Bool { jpegCount == 0 }

    public init(url: URL, relativePath: String, rawCount: Int, jpegCount: Int) {
        self.url = url
        self.relativePath = relativePath
        self.rawCount = rawCount
        self.jpegCount = jpegCount
    }
}

public struct FolderScanner: Sendable {
    public init() {}

    /// Non-recursively scans `shootFolder` for RAWs (and legacy in-place JPEGs), plus the mirrored
    /// `EDITING/jpegs/<relativePath>/` folder (when `editingRoot` is provided), pairs RAW + JPEG files
    /// by case-insensitive base filename, and returns pairs sorted naturally ascending via `localizedStandardCompare`.
    public func scan(shootFolder: URL, editingRoot: URL? = nil) throws -> [PhotoPair] {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey
        ]

        struct GroupBuilder {
            var displayBaseName: String
            var rawURL: URL?
            var jpegURL: URL?
            var jpegIsFromMirroredTree: Bool = false
        }

        var groups: [String: GroupBuilder] = [:]

        // 1. Scan the RAW shoot folder directly (ignoring hidden files & subdirectories)
        let primaryContents = try fm.contentsOfDirectory(
            at: shootFolder,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        for url in primaryContents {
            guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }
            let values = try? url.resourceValues(forKeys: resourceKeys)
            if values?.isHidden == true || values?.isDirectory == true || values?.isRegularFile != true {
                continue
            }

            let ext = url.pathExtension
            let isRAW = SupportedMediaExtensions.isRAW(ext)
            let isJPEG = SupportedMediaExtensions.isJPEG(ext)
            guard isRAW || isJPEG else { continue }

            let baseName = url.deletingPathExtension().lastPathComponent
            guard !baseName.isEmpty else { continue }
            let key = baseName.lowercased()

            var builder = groups[key] ?? GroupBuilder(displayBaseName: baseName, rawURL: nil, jpegURL: nil)

            if isRAW {
                if let existing = builder.rawURL {
                    if Self.shouldPreferRAW(candidate: url, over: existing) {
                        builder.rawURL = url
                        builder.displayBaseName = baseName
                    }
                } else {
                    builder.rawURL = url
                    builder.displayBaseName = baseName
                }
            } else if isJPEG {
                // Backwards compatibility: pair legacy JPEGs still inside EDITING/<relativePath>/
                if let existing = builder.jpegURL {
                    if Self.shouldPreferJPEG(candidate: url, over: existing) {
                        builder.jpegURL = url
                    }
                } else {
                    builder.jpegURL = url
                }
            }

            groups[key] = builder
        }

        // 2. Scan mirrored JPEGs in `EDITING/jpegs/<relativePath>/` (if present) and merge by base filename
        if let editingRoot,
           let mirroredDir = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
               editingRoot: editingRoot,
               shootFolder: shootFolder
           ),
           let mirroredContents = try? fm.contentsOfDirectory(
               at: mirroredDir,
               includingPropertiesForKeys: Array(resourceKeys),
               options: [.skipsHiddenFiles, .skipsPackageDescendants]
           ) {
            for url in mirroredContents {
                guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }
                let values = try? url.resourceValues(forKeys: resourceKeys)
                if values?.isHidden == true || values?.isDirectory == true || values?.isRegularFile != true {
                    continue
                }

                let ext = url.pathExtension
                guard SupportedMediaExtensions.isJPEG(ext) else { continue }

                let baseName = url.deletingPathExtension().lastPathComponent
                guard !baseName.isEmpty else { continue }
                let key = baseName.lowercased()

                var builder = groups[key] ?? GroupBuilder(displayBaseName: baseName, rawURL: nil, jpegURL: nil)

                if let existing = builder.jpegURL {
                    // Prefer mirrored `EDITING/jpegs/` copy over legacy in-place duplicate, or resolve by JPEG priority
                    if !builder.jpegIsFromMirroredTree || Self.shouldPreferJPEG(candidate: url, over: existing) {
                        builder.jpegURL = url
                        builder.jpegIsFromMirroredTree = true
                    }
                } else {
                    builder.jpegURL = url
                    builder.jpegIsFromMirroredTree = true
                }

                groups[key] = builder
            }
        }

        let canonicalShoot = PathMirrorService.canonicalDirectoryURL(shootFolder)
        let relPath: String = {
            guard let editingRoot else { return "" }
            return PathMirrorService.relativePath(from: editingRoot, to: canonicalShoot) ?? ""
        }()

        let pairs: [PhotoPair] = groups.map { key, builder in
            PhotoPair(
                id: PhotoPair.makeGlobalID(relativeFolderPath: relPath, localPairKey: key),
                baseName: builder.displayBaseName,
                rawURL: builder.rawURL,
                jpegURL: builder.jpegURL,
                localPairKey: key,
                shootFolderURL: canonicalShoot,
                relativeFolderPath: relPath
            )
        }

        return pairs.sorted(by: Self.deterministicSort)
    }

    /// Recursively scans the entire `editingRoot` (strictly excluding `EDITING/jpegs/` and legacy `JPEG/`),
    /// returning every shoot folder's `ShootFolderSummary` and all paired `PhotoPair` items sorted naturally
    /// by shoot folder relative path and filename (`localizedStandardCompare`).
    public func scanAllShoots(inside editingRoot: URL) -> (summaries: [ShootFolderSummary], pairs: [PhotoPair]) {
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(editingRoot)
        let folders = listCandidateShootFolders(inside: canonicalRoot)

        var summaries: [ShootFolderSummary] = []
        var allPairs: [PhotoPair] = []

        // Check if loose image files exist directly inside `editingRoot` itself
        if let rootPairs = try? scan(shootFolder: canonicalRoot, editingRoot: canonicalRoot), !rootPairs.isEmpty {
            allPairs.append(contentsOf: rootPairs)
        }

        for folder in folders {
            let rel = PathMirrorService.relativePath(from: canonicalRoot, to: folder) ?? folder.lastPathComponent
            let scanned = (try? scan(shootFolder: folder, editingRoot: canonicalRoot)) ?? []
            let rawCount = scanned.reduce(into: 0) { if $1.hasRAW { $0 += 1 } }
            let jpegCount = scanned.reduce(into: 0) { if $1.hasJPEG { $0 += 1 } }

            summaries.append(
                ShootFolderSummary(
                    url: folder,
                    relativePath: rel.isEmpty ? folder.lastPathComponent : rel,
                    rawCount: rawCount,
                    jpegCount: jpegCount
                )
            )
            allPairs.append(contentsOf: scanned)
        }

        return (summaries, allPairs)
    }

    /// Recursively discovers shoot folders inside `editingRoot`, completely excluding the visible
    /// `EDITING/jpegs/` mirrored tree (and all descendants) as well as legacy `JPEG/` subfolders.
    public func listCandidateShootFolders(inside editingRoot: URL) -> [URL] {
        let fm = FileManager.default
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(editingRoot)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey]

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var folders: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isHidden != true else { continue }

            // Strictly exclude EDITING/jpegs/ (and everything inside it)
            if PathMirrorService.isInsideMirroredJPEGsTree(url, editingRoot: canonicalRoot) {
                enumerator.skipDescendants()
                continue
            }

            let name = url.lastPathComponent
            if name.caseInsensitiveCompare("JPEG") == .orderedSame {
                enumerator.skipDescendants()
                continue
            }
            folders.append(url)
        }

        return folders.sorted { lhs, rhs in
            let lPath = PathMirrorService.relativePath(from: canonicalRoot, to: lhs) ?? lhs.path
            let rPath = PathMirrorService.relativePath(from: canonicalRoot, to: rhs) ?? rhs.path
            let cmp = lPath.localizedStandardCompare(rPath)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lPath < rPath
        }
    }

    /// Computes exact RAW and JPEG counts for every candidate shoot folder inside `editingRoot`.
    /// RAW files are counted from `EDITING/<relativePath>/`; JPEG files are counted from
    /// `EDITING/jpegs/<relativePath>/` plus any legacy JPEGs directly inside `EDITING/<relativePath>/`.
    public func listCandidateShootFolderSummaries(inside editingRoot: URL) -> [ShootFolderSummary] {
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(editingRoot)
        let folders = listCandidateShootFolders(inside: canonicalRoot)
        return folders.map { folder in
            let rel = PathMirrorService.relativePath(from: canonicalRoot, to: folder) ?? folder.lastPathComponent
            let counts = countMediaFiles(inShootFolder: folder, editingRoot: canonicalRoot)
            return ShootFolderSummary(
                url: folder,
                relativePath: rel.isEmpty ? folder.lastPathComponent : rel,
                rawCount: counts.rawCount,
                jpegCount: counts.jpegCount
            )
        }
    }

    public func countMediaFiles(inShootFolder shootFolder: URL, editingRoot: URL) -> (rawCount: Int, jpegCount: Int) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isHiddenKey]

        var rawCount = 0
        var jpegCount = 0

        if let contents = try? fm.contentsOfDirectory(
            at: shootFolder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for url in contents {
                guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }
                let vals = try? url.resourceValues(forKeys: keys)
                guard vals?.isRegularFile == true, vals?.isDirectory != true, vals?.isHidden != true else { continue }
                let ext = url.pathExtension
                if SupportedMediaExtensions.isRAW(ext) {
                    rawCount += 1
                } else if SupportedMediaExtensions.isJPEG(ext) {
                    jpegCount += 1
                }
            }
        }

        if let mirroredDir = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
            editingRoot: editingRoot,
            shootFolder: shootFolder
        ),
           let mirroredContents = try? fm.contentsOfDirectory(
               at: mirroredDir,
               includingPropertiesForKeys: Array(keys),
               options: [.skipsHiddenFiles, .skipsPackageDescendants]
           ) {
            for url in mirroredContents {
                guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }
                let vals = try? url.resourceValues(forKeys: keys)
                guard vals?.isRegularFile == true, vals?.isDirectory != true, vals?.isHidden != true else { continue }
                if SupportedMediaExtensions.isJPEG(url.pathExtension) {
                    jpegCount += 1
                }
            }
        }

        return (rawCount, jpegCount)
    }

    // MARK: - Deterministic Natural Ordering (`localizedStandardCompare`)

    private static func shouldPreferRAW(candidate: URL, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.rawPriority(for: candidate.pathExtension)
        let existPrio = SupportedMediaExtensions.rawPriority(for: existing.pathExtension)
        if candPrio != existPrio {
            return candPrio < existPrio
        }
        return candidate.lastPathComponent.localizedStandardCompare(existing.lastPathComponent) == .orderedAscending
    }

    private static func shouldPreferJPEG(candidate: URL, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.jpegPriority(for: candidate.pathExtension)
        let existPrio = SupportedMediaExtensions.jpegPriority(for: existing.pathExtension)
        if candPrio != existPrio {
            return candPrio < existPrio
        }
        return candidate.lastPathComponent.localizedStandardCompare(existing.lastPathComponent) == .orderedAscending
    }

    private static func deterministicSort(_ lhs: PhotoPair, _ rhs: PhotoPair) -> Bool {
        let standard = lhs.baseName.localizedStandardCompare(rhs.baseName)
        if standard != .orderedSame {
            return standard == .orderedAscending
        }
        let ci = lhs.baseName.caseInsensitiveCompare(rhs.baseName)
        if ci != .orderedSame {
            return ci == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}
