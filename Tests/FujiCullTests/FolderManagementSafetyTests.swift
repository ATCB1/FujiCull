import Foundation
import Testing
@testable import FujiCullCore

/// Renaming and merging shoots must keep Lightroom edits with their RAWs, and must never stop halfway.
@Suite("Renaming and merging shoots safely")
struct FolderManagementSafetyTests {
    private let fm = FileManager.default

    private func withEditingRoot(_ body: (URL) async throws -> Void) async throws {
        let root = PathMirrorService.canonicalDirectoryURL(fm.temporaryDirectory)
            .appendingPathComponent("FujiCullFolders-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try await body(root)
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Relative path → contents for every file, including hidden ones, so stranded temporary files show up too.
    private func snapshot(_ root: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try fm.subpathsOfDirectory(atPath: root.path) where !path.hasSuffix(".cull_state.json") {
            let url = root.appendingPathComponent(path)
            if let text = try? String(contentsOf: url, encoding: .utf8) { files[path] = text }
        }
        return files
    }

    private func rename(_ folder: URL, to name: String, in root: URL) async throws {
        _ = try await ShootFolderManagementService().renameShootFolder(
            shootFolder: folder, newFolderName: name, editingRoot: root, finalRoot: nil,
            renameFilesInside: true, renameMode: .numberFirst, zeroPadNumbers: false
        )
    }

    private func merge(_ folders: [URL], into name: String, renumber: Bool, in root: URL) async throws {
        _ = try await ShootFolderManagementService().mergeShootFolders(
            sourceFolders: folders, mergedFolderName: name, editingRoot: root, finalRoot: nil,
            renumberChronologically: renumber, renameMode: .numberFirst, zeroPadNumbers: false
        )
    }

    @Test func renamingFilesKeepsLightroomEditsWithTheirRAW() async throws {
        try await withEditingRoot { root in
            try write("raw", to: root.appendingPathComponent("2026-12-01/DSCF0001.RAF"))
            try write("lightroom", to: root.appendingPathComponent("2026-12-01/DSCF0001.xmp"))
            try write("darktable", to: root.appendingPathComponent("2026-12-01/DSCF0001.RAF.xmp"))

            try await rename(root.appendingPathComponent("2026-12-01"), to: "2026-12-01 - Kyoto", in: root)

            #expect(try snapshot(root) == [
                "2026-12-01 - Kyoto/1 - 2026-12-01 - Kyoto.RAF": "raw",
                "2026-12-01 - Kyoto/1 - 2026-12-01 - Kyoto.xmp": "lightroom",
                "2026-12-01 - Kyoto/1 - 2026-12-01 - Kyoto.RAF.xmp": "darktable"
            ])
        }
    }

    @Test(arguments: [true, false])
    func mergingKeepsEachRAWWithItsOwnEdits(renumber: Bool) async throws {
        try await withEditingRoot { root in
            let shoots = ["2026-12-01", "2026-12-02"]
            for shoot in shoots {
                try write("raw \(shoot)", to: root.appendingPathComponent("\(shoot)/DSCF0001.RAF"))
                try write("raw \(shoot)", to: root.appendingPathComponent("\(shoot)/DSCF0001.xmp"))
            }

            try await merge(shoots.map { root.appendingPathComponent($0) }, into: "Trip", renumber: renumber, in: root)

            let files = try snapshot(root)
            #expect(files.count == 4)
            #expect(files.keys.allSatisfy { $0.hasPrefix("Trip/") })
            for (path, contents) in files where path.hasSuffix(".RAF") {
                #expect(files[path.replacingOccurrences(of: ".RAF", with: ".xmp")] == contents)
            }
        }
    }

    @Test func editorCataloguesAreNotListedAsShoots() async throws {
        try await withEditingRoot { root in
            try write("raw", to: root.appendingPathComponent("2026-12-01/A.RAF"))
            try write("preview", to: root.appendingPathComponent("Lightroom Catalog Previews.lrdata/0/A.JPG"))
            try write("cache", to: root.appendingPathComponent("Capture One Catalog.cocatalog/Cache/A.JPG"))
            let shoots = FolderScanner().listCandidateShootFolders(inside: root).map(\.lastPathComponent)
            #expect(shoots == ["2026-12-01"])
        }
    }

    @Test func aRenameThatFailsPartwayPutsEverythingBack() async throws {
        try await withEditingRoot { root in
            let shoot = root.appendingPathComponent("2026-12-01", isDirectory: true)
            let jpegs = root.appendingPathComponent("jpegs/2026-12-01", isDirectory: true)
            for name in ["DSCF0001", "DSCF0002"] {
                try write("raw \(name)", to: shoot.appendingPathComponent("\(name).RAF"))
                try write("jpeg \(name)", to: jpegs.appendingPathComponent("\(name).JPG"))
            }
            let before = try snapshot(root)

            // Files in a read-only folder cannot be renamed, so this fails after the RAW has already moved.
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: jpegs.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: jpegs.path) }
            await #expect(throws: (any Error).self) {
                try await rename(shoot, to: "2026-12-01 - Kyoto", in: root)
            }
            #expect(try snapshot(root) == before)
        }
    }

    @Test func aMergeThatFailsPartwayPutsEverythingBack() async throws {
        try await withEditingRoot { root in
            let shoots = ["2026-12-01", "2026-12-02"].map { root.appendingPathComponent($0, isDirectory: true) }
            for shoot in shoots { try write("raw \(shoot.lastPathComponent)", to: shoot.appendingPathComponent("A.RAF")) }
            let before = try snapshot(root)

            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shoots[1].path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shoots[1].path) }
            await #expect(throws: (any Error).self) {
                try await merge(shoots, into: "Trip", renumber: true, in: root)
            }
            #expect(try snapshot(root) == before)
        }
    }
}
