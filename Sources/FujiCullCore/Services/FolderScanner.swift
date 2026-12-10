import Foundation

public struct FolderScanner: Sendable {
    public init() {}

    /// Non-recursively scans `shootFolder`, ignoring hidden files and all subdirectories
    /// (including any existing `JPEG/` subfolder), pairs RAW + JPEG files by case-insensitive
    /// base filename, and returns pairs sorted deterministically ascending by filename.
    public func scan(shootFolder: URL) throws -> [PhotoPair] {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey
        ]

        let contents = try fm.contentsOfDirectory(
            at: shootFolder,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        struct GroupBuilder {
            var displayBaseName: String
            var rawURL: URL?
            var jpegURL: URL?
        }

        var groups: [String: GroupBuilder] = [:]

        for url in contents {
            let fileName = url.lastPathComponent
            // Belt-and-suspenders check for hidden files
            if fileName.hasPrefix(".") { continue }

            let values = try? url.resourceValues(forKeys: resourceKeys)
            // Ignore hidden items and all directories (including JPEG/ and nested shoot folders)
            if values?.isHidden == true || values?.isDirectory == true { continue }
            if values?.isRegularFile == false { continue }

            let ext = url.pathExtension
            guard !ext.isEmpty else { continue }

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
                    // Prefer RAW base filename casing when paired
                    builder.displayBaseName = baseName
                }
            } else if isJPEG {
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

        let pairs: [PhotoPair] = groups.map { key, builder in
            PhotoPair(
                id: key,
                baseName: builder.displayBaseName,
                rawURL: builder.rawURL,
                jpegURL: builder.jpegURL
            )
        }

        return pairs.sorted(by: Self.deterministicSort)
    }

    /// Recursively discovers shoot folders inside `editingRoot` (excluding hidden folders and `JPEG` subfolders)
    /// to power quick folder switching inside the app.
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

    // MARK: - Deterministic Ordering

    private static func shouldPreferRAW(candidate: URL, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.rawPriority(for: candidate.pathExtension)
        let existPrio = SupportedMediaExtensions.rawPriority(for: existing.pathExtension)
        if candPrio != existPrio {
            return candPrio < existPrio
        }
        return candidate.lastPathComponent < existing.lastPathComponent
    }

    private static func shouldPreferJPEG(candidate: URL, over existing: URL) -> Bool {
        let candPrio = SupportedMediaExtensions.jpegPriority(for: candidate.pathExtension)
        let existPrio = SupportedMediaExtensions.jpegPriority(for: existing.pathExtension)
        if candPrio != existPrio {
            return candPrio < existPrio
        }
        return candidate.lastPathComponent < existing.lastPathComponent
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
