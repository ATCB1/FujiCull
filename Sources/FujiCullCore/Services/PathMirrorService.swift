import Foundation

public enum PathMirrorError: LocalizedError, Sendable {
    case shootFolderOutsideEditingRoot(shoot: URL, editingRoot: URL)

    public var errorDescription: String? {
        switch self {
        case .shootFolderOutsideEditingRoot(let shoot, let editingRoot):
            return "Selected folder \"\(shoot.lastPathComponent)\" is not inside the configured Editing Root (\(editingRoot.path))."
        }
    }
}

public struct PathMirrorService: Sendable {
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

    /// Returns the local `JPEG/` subfolder path inside a shoot folder (for "Keep Both" actions).
    public static func localJPEGDirectory(for shootFolder: URL) -> URL {
        canonicalDirectoryURL(shootFolder).appendingPathComponent("JPEG", isDirectory: true)
    }
}
