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

    /// Pre-canonicalized Editing Root and mirrored `EDITING/jpegs/` context that avoids redundant
    /// `realpath()` syscalls across recursive folder discovery, sorting, and per-shoot scanning.
    private struct CanonicalEditingContext {
        let canonicalRoot: URL
        let rootPath: String
        let rootPrefix: String
        let jpegsRoot: URL

        init(editingRoot: URL) {
            let canonical = PathMirrorService.canonicalDirectoryURL(editingRoot)
            self.canonicalRoot = canonical
            let path = canonical.path
            self.rootPath = path
            self.rootPrefix = path.hasSuffix("/") ? path : path + "/"
            self.jpegsRoot = canonical.appendingPathComponent(
                PathMirrorService.mirroredJPEGsRootName,
                isDirectory: true
            )
        }

        func relativePath(for url: URL) -> String? {
            let path = url.standardizedFileURL.path
            if path == rootPath {
                return ""
            }
            if path.hasPrefix(rootPrefix) {
                return String(path.dropFirst(rootPrefix.count))
            }
            return PathMirrorService.relativePath(from: canonicalRoot, to: url)
        }

        func isInsideMirroredJPEGs(relativePath rel: String) -> Bool {
            guard !rel.isEmpty else { return false }
            let firstComponent: Substring
            if let slash = rel.firstIndex(of: "/") {
                firstComponent = rel[..<slash]
            } else {
                firstComponent = rel[...]
            }
            return firstComponent.caseInsensitiveCompare(PathMirrorService.mirroredJPEGsRootName) == .orderedSame
        }

        func resolveExistingMirroredJPEGsDirectory(relativePath rel: String, fm: FileManager) -> URL? {
            guard !rel.isEmpty, !isInsideMirroredJPEGs(relativePath: rel) else {
                return nil
            }
            let exact = jpegsRoot.appendingPathComponent(rel, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: exact.path, isDirectory: &isDir), isDir.boolValue {
                return exact
            }

            let strippedRel = rel
                .split(separator: "/")
                .map { PathMirrorService.strippingPassSuffix(fromFolderName: String($0)) }
                .joined(separator: "/")
            if strippedRel != rel {
                let fallback = jpegsRoot.appendingPathComponent(strippedRel, isDirectory: true)
                var fallbackIsDir: ObjCBool = false
                if fm.fileExists(atPath: fallback.path, isDirectory: &fallbackIsDir), fallbackIsDir.boolValue {
                    return fallback
                }
            }
            return nil
        }
    }

    private struct CandidateFolderEntry {
        let url: URL
        let relativePath: String
    }

    /// Non-recursively scans `shootFolder` for RAWs (and legacy in-place JPEGs), plus the mirrored
    /// `EDITING/jpegs/<relativePath>/` folder (when `editingRoot` is provided), pairs RAW + JPEG files
    /// by case-insensitive base filename, and returns pairs sorted naturally ascending via `localizedStandardCompare`.
    public func scan(shootFolder: URL, editingRoot: URL? = nil) throws -> [PhotoPair] {
        let canonicalShoot = PathMirrorService.canonicalDirectoryURL(shootFolder)
        let context = editingRoot.map(CanonicalEditingContext.init)
        let relPath = context?.relativePath(for: canonicalShoot) ?? ""
        return try scanDirectory(
            shootFolder: shootFolder,
            canonicalShoot: canonicalShoot,
            relativePath: relPath,
            context: context
        )
    }

    private func scanDirectory(
        shootFolder: URL,
        canonicalShoot: URL,
        relativePath relPath: String,
        context: CanonicalEditingContext?
    ) throws -> [PhotoPair] {
        let fm = FileManager.default
        let resourceKeysList: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey
        ]
        let resourceKeys = Set(resourceKeysList)

        struct GroupBuilder {
            var displayBaseName: String
            var rawURL: URL?
            var jpegURL: URL?
            var jpegIsFromMirroredTree: Bool = false
        }

        // 1. Scan the RAW shoot folder directly (ignoring hidden files & subdirectories)
        let primaryContents = try fm.contentsOfDirectory(
            at: shootFolder,
            includingPropertiesForKeys: resourceKeysList,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        var groups: [String: GroupBuilder] = [:]
        groups.reserveCapacity(primaryContents.count)

        for url in primaryContents {
            let fileName = url.lastPathComponent
            guard !fileName.isEmpty, !fileName.hasPrefix(".") else { continue }
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty else { continue }
            let isRAW = SupportedMediaExtensions.rawExtensions.contains(ext)
            let isJPEG = !isRAW && SupportedMediaExtensions.jpegExtensions.contains(ext)
            guard isRAW || isJPEG else { continue }

            let values = try? url.resourceValues(forKeys: resourceKeys)
            if values?.isHidden == true || values?.isDirectory == true || values?.isRegularFile != true {
                continue
            }

            let baseName = url.deletingPathExtension().lastPathComponent
            guard !baseName.isEmpty else { continue }
            let key = baseName.lowercased()

            var builder = groups[key] ?? GroupBuilder(displayBaseName: baseName, rawURL: nil, jpegURL: nil)

            if isRAW {
                if let existing = builder.rawURL {
                    if Self.shouldPreferRAW(candidate: url, candidateExt: ext, over: existing) {
                        builder.rawURL = url
                        builder.displayBaseName = baseName
                    }
                } else {
                    builder.rawURL = url
                    builder.displayBaseName = baseName
                }
            } else {
                // Backwards compatibility: pair legacy JPEGs still inside EDITING/<relativePath>/
                if let existing = builder.jpegURL {
                    if Self.shouldPreferJPEG(candidate: url, candidateExt: ext, over: existing) {
                        builder.jpegURL = url
                    }
                } else {
                    builder.jpegURL = url
                }
            }

            groups[key] = builder
        }

        // 2. Scan mirrored JPEGs in `EDITING/jpegs/<relativePath>/` (if present) and merge by base filename
        if let context,
           let mirroredDir = context.resolveExistingMirroredJPEGsDirectory(relativePath: relPath, fm: fm),
           let mirroredContents = try? fm.contentsOfDirectory(
               at: mirroredDir,
               includingPropertiesForKeys: resourceKeysList,
               options: [.skipsHiddenFiles, .skipsPackageDescendants]
           ) {
            if groups.isEmpty {
                groups.reserveCapacity(mirroredContents.count)
            }
            for url in mirroredContents {
                let fileName = url.lastPathComponent
                guard !fileName.isEmpty, !fileName.hasPrefix(".") else { continue }
                let ext = url.pathExtension.lowercased()
                guard SupportedMediaExtensions.jpegExtensions.contains(ext) else { continue }

                let values = try? url.resourceValues(forKeys: resourceKeys)
                if values?.isHidden == true || values?.isDirectory == true || values?.isRegularFile != true {
                    continue
                }

                let baseName = url.deletingPathExtension().lastPathComponent
                guard !baseName.isEmpty else { continue }
                let key = baseName.lowercased()

                var builder = groups[key] ?? GroupBuilder(displayBaseName: baseName, rawURL: nil, jpegURL: nil)

                if let existing = builder.jpegURL {
                    // Prefer mirrored `EDITING/jpegs/` copy over legacy in-place duplicate, or resolve by JPEG priority
                    if !builder.jpegIsFromMirroredTree || Self.shouldPreferJPEG(candidate: url, candidateExt: ext, over: existing) {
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

        var pairs: [PhotoPair] = []
        pairs.reserveCapacity(groups.count)
        for (key, builder) in groups {
            pairs.append(
                PhotoPair(
                    id: PhotoPair.makeGlobalID(relativeFolderPath: relPath, localPairKey: key),
                    baseName: builder.displayBaseName,
                    rawURL: builder.rawURL,
                    jpegURL: builder.jpegURL,
                    localPairKey: key,
                    shootFolderURL: canonicalShoot,
                    relativeFolderPath: relPath
                )
            )
        }

        pairs.sort(by: Self.deterministicSort)
        return pairs
    }

    /// Recursively scans the entire `editingRoot` (strictly excluding `EDITING/jpegs/` and legacy `JPEG/`),
    /// returning every shoot folder's `ShootFolderSummary` and all paired `PhotoPair` items sorted naturally
    /// by shoot folder relative path and filename (`localizedStandardCompare`).
    public func scanAllShoots(inside editingRoot: URL) -> (summaries: [ShootFolderSummary], pairs: [PhotoPair]) {
        let context = CanonicalEditingContext(editingRoot: editingRoot)
        let entries = listCandidateShootFolderEntries(context: context)

        var summaries: [ShootFolderSummary] = []
        summaries.reserveCapacity(entries.count)
        var allPairs: [PhotoPair] = []

        // Check if loose image files exist directly inside `editingRoot` itself
        if let rootPairs = try? scanDirectory(
            shootFolder: context.canonicalRoot,
            canonicalShoot: context.canonicalRoot,
            relativePath: "",
            context: context
        ), !rootPairs.isEmpty {
            allPairs.append(contentsOf: rootPairs)
        }

        for entry in entries {
            let scanned = (try? scanDirectory(
                shootFolder: entry.url,
                canonicalShoot: entry.url,
                relativePath: entry.relativePath,
                context: context
            )) ?? []
            var rawCount = 0
            var jpegCount = 0
            for pair in scanned {
                if pair.hasRAW { rawCount += 1 }
                if pair.hasJPEG { jpegCount += 1 }
            }

            summaries.append(
                ShootFolderSummary(
                    url: entry.url,
                    relativePath: entry.relativePath.isEmpty ? entry.url.lastPathComponent : entry.relativePath,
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
        let context = CanonicalEditingContext(editingRoot: editingRoot)
        return listCandidateShootFolderEntries(context: context).map(\.url)
    }

    /// Editor catalogues are folders on disk but never shoots. macOS only reports them as packages while the app that
    /// made them is installed.
    private static let catalogueExtensions: Set<String> = [
        "lrdata", "lrcat-data", "lrlibrary", "cocatalog", "cosessiondb", "photoslibrary"
    ]

    private func listCandidateShootFolderEntries(context: CanonicalEditingContext) -> [CandidateFolderEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey, .isPackageKey]
        let keySet = Set(keys)

        guard let enumerator = fm.enumerator(
            at: context.canonicalRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var entries: [CandidateFolderEntry] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: keySet)
            guard values?.isDirectory == true, values?.isHidden != true else { continue }
            if values?.isPackage == true || Self.catalogueExtensions.contains(url.pathExtension.lowercased()) {
                enumerator.skipDescendants()
                continue
            }

            let canonicalURL = values?.isSymbolicLink == true
                ? PathMirrorService.canonicalDirectoryURL(url)
                : url.standardizedFileURL
            let rel = context.relativePath(for: canonicalURL) ?? canonicalURL.path

            // Strictly exclude EDITING/jpegs/ (and everything inside it)
            if context.isInsideMirroredJPEGs(relativePath: rel) {
                enumerator.skipDescendants()
                continue
            }

            let name = canonicalURL.lastPathComponent
            if name.caseInsensitiveCompare("JPEG") == .orderedSame {
                enumerator.skipDescendants()
                continue
            }
            entries.append(CandidateFolderEntry(url: canonicalURL, relativePath: rel))
        }

        entries.sort { lhs, rhs in
            let cmp = lhs.relativePath.localizedStandardCompare(rhs.relativePath)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.relativePath < rhs.relativePath
        }
        return entries
    }

    /// Computes exact RAW and JPEG counts for every candidate shoot folder inside `editingRoot`.
    /// RAW files are counted from `EDITING/<relativePath>/`; JPEG files are counted from
    /// `EDITING/jpegs/<relativePath>/` plus any legacy JPEGs directly inside `EDITING/<relativePath>/`.
    public func listCandidateShootFolderSummaries(inside editingRoot: URL) -> [ShootFolderSummary] {
        let context = CanonicalEditingContext(editingRoot: editingRoot)
        let entries = listCandidateShootFolderEntries(context: context)
        var summaries: [ShootFolderSummary] = []
        summaries.reserveCapacity(entries.count)
        for entry in entries {
            let counts = countMediaFiles(
                inShootFolder: entry.url,
                relativePath: entry.relativePath,
                context: context
            )
            summaries.append(
                ShootFolderSummary(
                    url: entry.url,
                    relativePath: entry.relativePath.isEmpty ? entry.url.lastPathComponent : entry.relativePath,
                    rawCount: counts.rawCount,
                    jpegCount: counts.jpegCount
                )
            )
        }
        return summaries
    }

    public func countMediaFiles(inShootFolder shootFolder: URL, editingRoot: URL) -> (rawCount: Int, jpegCount: Int) {
        let context = CanonicalEditingContext(editingRoot: editingRoot)
        let relPath = context.relativePath(for: shootFolder) ?? ""
        return countMediaFiles(inShootFolder: shootFolder, relativePath: relPath, context: context)
    }

    private func countMediaFiles(
        inShootFolder shootFolder: URL,
        relativePath relPath: String,
        context: CanonicalEditingContext
    ) -> (rawCount: Int, jpegCount: Int) {
        let fm = FileManager.default
        let keysList: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isHiddenKey]
        let keys = Set(keysList)

        var rawCount = 0
        var jpegCount = 0

        if let contents = try? fm.contentsOfDirectory(
            at: shootFolder,
            includingPropertiesForKeys: keysList,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for url in contents {
                let fileName = url.lastPathComponent
                guard !fileName.isEmpty, !fileName.hasPrefix(".") else { continue }
                let ext = url.pathExtension.lowercased()
                guard !ext.isEmpty else { continue }
                let isRAW = SupportedMediaExtensions.rawExtensions.contains(ext)
                let isJPEG = !isRAW && SupportedMediaExtensions.jpegExtensions.contains(ext)
                guard isRAW || isJPEG else { continue }

                let vals = try? url.resourceValues(forKeys: keys)
                guard vals?.isRegularFile == true, vals?.isDirectory != true, vals?.isHidden != true else { continue }
                if isRAW {
                    rawCount += 1
                } else {
                    jpegCount += 1
                }
            }
        }

        if let mirroredDir = context.resolveExistingMirroredJPEGsDirectory(relativePath: relPath, fm: fm),
           let mirroredContents = try? fm.contentsOfDirectory(
               at: mirroredDir,
               includingPropertiesForKeys: keysList,
               options: [.skipsHiddenFiles, .skipsPackageDescendants]
           ) {
            for url in mirroredContents {
                let fileName = url.lastPathComponent
                guard !fileName.isEmpty, !fileName.hasPrefix(".") else { continue }
                let ext = url.pathExtension.lowercased()
                guard SupportedMediaExtensions.jpegExtensions.contains(ext) else { continue }

                let vals = try? url.resourceValues(forKeys: keys)
                guard vals?.isRegularFile == true, vals?.isDirectory != true, vals?.isHidden != true else { continue }
                jpegCount += 1
            }
        }

        return (rawCount, jpegCount)
    }

    // MARK: - Deterministic Natural Ordering (`localizedStandardCompare`)

    private static func shouldPreferRAW(candidate: URL, candidateExt: String, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.rawPriority(for: candidateExt)
        let existPrio = SupportedMediaExtensions.rawPriority(for: existing.pathExtension)
        if candPrio != existPrio {
            return candPrio < existPrio
        }
        return candidate.lastPathComponent.localizedStandardCompare(existing.lastPathComponent) == .orderedAscending
    }

    private static func shouldPreferJPEG(candidate: URL, candidateExt: String, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.jpegPriority(for: candidateExt)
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
