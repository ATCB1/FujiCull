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

    /// Calculates the exact relative path between `editingRoot` and `shootFolder`.
    /// Returns `nil` if `shootFolder` is not equal to or nested inside `editingRoot`.
    /// Examples:
    /// - `EDITING` + `EDITING/2026-12-10` -> `"2026-12-10"`
    /// - `EDITING` + `EDITING/Japan_Trip/Day_01` -> `"Japan_Trip/Day_01"`
    /// - `EDITING` + `EDITING` -> `""`
    /// - `EDITING` + `EDITING_2/Shoot` -> `nil`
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
        return cleanFinal.appendingPathComponent(rel, isDirectory: true)
    }

    /// Returns the mirrored `misc/` subfolder inside `FINAL/<relativePath>/misc/` (for "Keep JPEG Misc" actions).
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
