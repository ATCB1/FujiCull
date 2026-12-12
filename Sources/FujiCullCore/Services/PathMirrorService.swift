import Foundation

public enum PathMirrorError: LocalizedError, Sendable {
    case shootFolderOutsideEditingRoot(shoot: URL, editingRoot: URL)
    case shootFolderInsideMirroredJPEGs(shoot: URL, editingRoot: URL)

    public var errorDescription: String? {
        switch self {
        case .shootFolderOutsideEditingRoot(let shoot, let editingRoot):
            return "Selected folder \"\(shoot.lastPathComponent)\" is not inside the configured Editing Root (\(editingRoot.path))."
        case .shootFolderInsideMirroredJPEGs(let shoot, _):
            return "Folder \"\(shoot.lastPathComponent)\" is inside the reserved EDITING/jpegs/ shadow directory. Select the matching shoot folder directly inside EDITING/ instead."
        }
    }
}

public struct PathMirrorService: Sendable {
    /// Visible top-level directory inside `EDITING/` storing mirrored companion JPEGs (`EDITING/jpegs/<relativePath>/`).
    public static let mirroredJPEGsRootName = "jpegs"

    public init() {}

    /// Resolves symlinks and standardizes a directory URL for reliable component comparison.
    public static func canonicalDirectoryURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Parses a trailing pass counter suffix like ` 1P`, ` 2P`, ` 12P` from a folder name.
    /// Returns `0` when no pass suffix is present.
    public static func passCount(ofFolderName name: String) -> Int {
        guard let range = name.range(of: #"\s+(\d+)[Pp]$"#, options: .regularExpression) else {
            return 0
        }
        let matched = name[range].trimmingCharacters(in: .whitespaces)
        let digits = matched.dropLast()
        return Int(digits) ?? 0
    }

    /// Strips a trailing pass counter suffix (e.g., `"10-12-26 2P"` → `"10-12-26"`) so repeated culling
    /// passes still mirror cleanly into the same `FINAL/` destination folder.
    public static func strippingPassSuffix(fromFolderName name: String) -> String {
        guard let range = name.range(of: #"\s+(\d+)[Pp]$"#, options: .regularExpression) else {
            return name
        }
        let stripped = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? name : stripped
    }

    /// Appends ` 1P` or increments an existing ` <N>P` suffix (`"10-12-26"` → `"10-12-26 1P"` → `"10-12-26 2P"`).
    public static func incrementingPassSuffix(ofFolderName name: String) -> String {
        let current = passCount(ofFolderName: name)
        let base = strippingPassSuffix(fromFolderName: name)
        return "\(base) \(current + 1)P"
    }

    /// Calculates the exact relative path between `editingRoot` and `shootFolder`.
    /// Returns `nil` if `shootFolder` is not equal to or nested inside `editingRoot`.
    public static func relativePath(from editingRoot: URL, to shootFolder: URL) -> String? {
        let rootComponents = canonicalDirectoryURL(editingRoot).pathComponents
        let shootComponents = canonicalDirectoryURL(shootFolder).pathComponents

        guard shootComponents.count >= rootComponents.count else {
            return nil
        }

        for index in 0..<rootComponents.count {
            if rootComponents[index] != shootComponents[index] {
                return nil
            }
        }

        let trailing = shootComponents.dropFirst(rootComponents.count)
        return trailing.joined(separator: "/")
    }

    /// Returns whether `shootFolder` is inside (or equal to) `editingRoot`.
    public static func isInsideEditingRoot(_ shootFolder: URL, editingRoot: URL) -> Bool {
        relativePath(from: editingRoot, to: shootFolder) != nil
    }

    /// Returns the visible mirrored JPEG root directory (`EDITING/jpegs/`).
    public static func mirroredJPEGsRoot(for editingRoot: URL) -> URL {
        canonicalDirectoryURL(editingRoot).appendingPathComponent(mirroredJPEGsRootName, isDirectory: true)
    }

    /// Returns true if `url` is `EDITING/jpegs/` itself or any descendant inside `EDITING/jpegs/`.
    public static func isInsideMirroredJPEGsTree(_ url: URL, editingRoot: URL) -> Bool {
        guard let rel = relativePath(from: editingRoot, to: url), !rel.isEmpty else {
            return false
        }
        guard let firstComponent = rel.split(separator: "/").first else {
            return false
        }
        return String(firstComponent).caseInsensitiveCompare(mirroredJPEGsRootName) == .orderedSame
    }

    /// Returns whether `shootFolder` is a valid shoot folder under `editingRoot` (inside root and NOT under `EDITING/jpegs/`).
    public static func isValidShootFolder(_ shootFolder: URL, editingRoot: URL) -> Bool {
        isInsideEditingRoot(shootFolder, editingRoot: editingRoot)
            && !isInsideMirroredJPEGsTree(shootFolder, editingRoot: editingRoot)
    }

    /// Returns the exact mirrored JPEG directory `EDITING/jpegs/<relativePath>/` for `shootFolder`.
    public static func mirroredJPEGsDirectory(
        editingRoot: URL,
        shootFolder: URL
    ) throws -> URL {
        guard let rel = relativePath(from: editingRoot, to: shootFolder) else {
            throw PathMirrorError.shootFolderOutsideEditingRoot(shoot: shootFolder, editingRoot: editingRoot)
        }
        if isInsideMirroredJPEGsTree(shootFolder, editingRoot: editingRoot) {
            throw PathMirrorError.shootFolderInsideMirroredJPEGs(shoot: shootFolder, editingRoot: editingRoot)
        }
        let jpegsRoot = mirroredJPEGsRoot(for: editingRoot)
        if rel.isEmpty {
            return jpegsRoot
        }
        return jpegsRoot.appendingPathComponent(rel, isDirectory: true)
    }

    /// Resolves an existing mirrored JPEG directory for `shootFolder` inside `EDITING/jpegs/`.
    /// Checks exact `<relativePath>` first, then falls back to pass-suffix-stripped `<relativePath>` if present.
    public static func resolveExistingMirroredJPEGsDirectory(
        editingRoot: URL,
        shootFolder: URL
    ) -> URL? {
        guard let rel = relativePath(from: editingRoot, to: shootFolder),
              !rel.isEmpty,
              !isInsideMirroredJPEGsTree(shootFolder, editingRoot: editingRoot) else {
            return nil
        }
        let fm = FileManager.default
        let jpegsRoot = mirroredJPEGsRoot(for: editingRoot)
        let exact = jpegsRoot.appendingPathComponent(rel, isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: exact.path, isDirectory: &isDir), isDir.boolValue {
            return exact
        }

        let strippedRel = rel
            .split(separator: "/")
            .map { strippingPassSuffix(fromFolderName: String($0)) }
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

    /// Returns true if `fileURL` resides directly inside or beneath `directoryURL`.
    public static func isURL(_ fileURL: URL, insideDirectory directoryURL: URL) -> Bool {
        let dirComponents = canonicalDirectoryURL(directoryURL).pathComponents
        let fileComponents = canonicalDirectoryURL(fileURL).pathComponents
        guard fileComponents.count >= dirComponents.count else { return false }
        for idx in 0..<dirComponents.count {
            if dirComponents[idx] != fileComponents[idx] { return false }
        }
        return true
    }

    /// Deletes `mirroredDir` if it contains no remaining non-hidden files or subdirectories, and walks up
    /// removing any empty intermediate parent folders inside `jpegsRoot` without ever deleting `jpegsRoot` itself.
    public static func pruneEmptyMirroredJPEGsDirectories(
        startingAt mirroredDir: URL,
        jpegsRoot: URL
    ) {
        let fm = FileManager.default
        let canonicalRoot = canonicalDirectoryURL(jpegsRoot)
        var current = canonicalDirectoryURL(mirroredDir)

        while current != canonicalRoot && isURL(current, insideDirectory: canonicalRoot) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: current.path, isDirectory: &isDir), isDir.boolValue else {
                current = current.deletingLastPathComponent()
                continue
            }

            guard let contents = try? fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isHiddenKey],
                options: []
            ) else {
                break
            }

            let meaningful = contents.filter { item in
                let name = item.lastPathComponent
                return name != ".DS_Store" && name != ".cull_state.json"
            }

            guard meaningful.isEmpty else {
                break
            }

            // Clean up any leftover Finder .DS_Store inside this empty mirrored directory before removing it.
            for leftover in contents {
                if leftover.lastPathComponent == ".DS_Store" {
                    try? fm.removeItem(at: leftover)
                }
            }
            do {
                try fm.removeItem(at: current)
            } catch {
                break
            }

            current = current.deletingLastPathComponent()
        }
    }

    /// Computes the mirrored directory under `finalRoot` corresponding to `shootFolder` under `editingRoot`.
    /// Strips any editing pass suffix (` 1P`, ` 2P`, …) from relative path components so subsequent passes
    /// export into the same `FINAL/<shoot>/` folder rather than creating duplicate pass-suffixed folders.
    public static func mirroredFinalDirectory(
        editingRoot: URL,
        finalRoot: URL,
        shootFolder: URL
    ) throws -> URL {
        guard let rel = relativePath(from: editingRoot, to: shootFolder) else {
            throw PathMirrorError.shootFolderOutsideEditingRoot(
                shoot: shootFolder,
                editingRoot: editingRoot
            )
        }
        if isInsideMirroredJPEGsTree(shootFolder, editingRoot: editingRoot) {
            throw PathMirrorError.shootFolderInsideMirroredJPEGs(
                shoot: shootFolder,
                editingRoot: editingRoot
            )
        }
        let cleanFinal = canonicalDirectoryURL(finalRoot)
        if rel.isEmpty {
            return cleanFinal
        }
        let cleanedRelative = rel
            .split(separator: "/")
            .map { strippingPassSuffix(fromFolderName: String($0)) }
            .joined(separator: "/")
        return cleanFinal.appendingPathComponent(cleanedRelative, isDirectory: true)
    }

    /// Returns the mirrored `misc/` subfolder inside `FINAL/<relativePath>/misc/`.
    public static func mirroredMiscDirectory(
        editingRoot: URL,
        finalRoot: URL,
        shootFolder: URL
    ) throws -> URL {
        let finalDir = try mirroredFinalDirectory(
            editingRoot: editingRoot,
            finalRoot: finalRoot,
            shootFolder: shootFolder
        )
        return finalDir.appendingPathComponent("misc", isDirectory: true)
    }

    /// Returns the legacy local `JPEG/` subfolder path inside a shoot folder (for backwards compatibility).
    public static func localJPEGDirectory(for shootFolder: URL) -> URL {
        canonicalDirectoryURL(shootFolder).appendingPathComponent("JPEG", isDirectory: true)
    }
}
