import Foundation
import Testing
@testable import FujiCullCore

/// Regression tests for behaviour that could cost someone photos or culling decisions.
@Suite("Photo and decision safety")
struct SafetyTests {
    private let fm = FileManager.default

    private struct Workspace {
        let root: URL
        let editing: URL
        let final: URL

        func shoot(_ name: String) -> URL { editing.appendingPathComponent(name, isDirectory: true) }
        func jpegs(_ name: String) -> URL { editing.appendingPathComponent("jpegs/\(name)", isDirectory: true) }
    }

    private func withWorkspace(_ body: (Workspace) async throws -> Void) async throws {
        let root = PathMirrorService.canonicalDirectoryURL(fm.temporaryDirectory)
            .appendingPathComponent("FujiCullSafety-\(UUID().uuidString)", isDirectory: true)
        let workspace = Workspace(
            root: root,
            editing: root.appendingPathComponent("EDITING", isDirectory: true),
            final: root.appendingPathComponent("FINAL", isDirectory: true)
        )
        try fm.createDirectory(at: workspace.editing, withIntermediateDirectories: true)
        try fm.createDirectory(at: workspace.final, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try await body(workspace)
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func run(
        _ workspace: Workspace,
        pairs: [PhotoPair],
        allPairs: [PhotoPair]? = nil,
        decisions: [String: CullFlag],
        appendPassCounter: Bool = false,
        deleteEmpty: Bool = true
    ) async -> MultiFolderBatchExecutionResult {
        let engine = BatchExecutionEngine()
        let plan = engine.buildMultiFolderPlan(
            editingRoot: workspace.editing,
            finalRoot: workspace.final,
            pairs: pairs,
            decisions: decisions
        )
        return await engine.executeMultiFolder(
            plan: plan,
            allPairs: allPairs ?? pairs,
            decisions: decisions,
            conflictStrategy: .requireManualResolution,
            editingRoot: workspace.editing,
            appendPassCounter: appendPassCounter,
            deleteEmptyEditingFolder: deleteEmpty
        ) { _ in }
    }

    // MARK: - Empty-folder cleanup

    @Test func emptiedParentFolderIsKeptWhenItStillHoldsANestedShoot() async throws {
        try await withWorkspace { ws in
            try write("loose", to: ws.shoot("Japan").appendingPathComponent("A.RAF"))
            let nestedRAW = ws.shoot("Japan/Day_01").appendingPathComponent("B.RAF")
            try write("nested", to: nestedRAW)

            let pairs = try FolderScanner().scan(shootFolder: ws.shoot("Japan"), editingRoot: ws.editing)
            let result = await run(ws, pairs: pairs, decisions: [pairs[0].id: .discard])

            #expect(exists(nestedRAW))
            #expect(result.deletedFolders.isEmpty)
        }
    }

    @Test func emptiedFolderIsKeptWhenItStillHoldsFilesTheAppDoesNotManage() async throws {
        try await withWorkspace { ws in
            let shoot = ws.shoot("2026-12-01")
            try write("raw", to: shoot.appendingPathComponent("A.RAF"))
            let video = shoot.appendingPathComponent("A.MOV")
            try write("video", to: video)

            let pairs = try FolderScanner().scan(shootFolder: shoot, editingRoot: ws.editing)
            let result = await run(ws, pairs: pairs, decisions: [pairs[0].id: .discard])

            #expect(exists(video))
            #expect(result.deletedFolders.isEmpty)
        }
    }

    // MARK: - Decisions outside the executed scope

    @Test func flagsOnShotsOutsideTheVisibleFilterSurviveExecution() async throws {
        try await withWorkspace { ws in
            let shoot = ws.shoot("2026-12-02")
            try write("raw-a", to: shoot.appendingPathComponent("A.RAF"))
            try write("jpg-a", to: ws.jpegs("2026-12-02").appendingPathComponent("A.JPG"))
            try write("raw-b", to: shoot.appendingPathComponent("B.RAF"))

            let all = try FolderScanner().scan(shootFolder: shoot, editingRoot: ws.editing)
            let withJPEG = all.filter(\.hasJPEG)
            let rawOnly = try #require(all.first { !$0.hasJPEG })
            let decisions: [String: CullFlag] = [withJPEG[0].id: .keepRAW, rawOnly.id: .discard]

            // The "JPEGs" browse filter hides RAW-only shots, so only the paired shot is planned.
            _ = await run(ws, pairs: withJPEG, allPairs: all, decisions: decisions)

            let after = try FolderScanner().scan(shootFolder: shoot, editingRoot: ws.editing)
            let state = CullStatePersistence().loadState(from: shoot, validPairs: after)
            #expect(exists(shoot.appendingPathComponent("B.RAF")))
            #expect(state.decisions[rawOnly.id] == .discard)
        }
    }

    // MARK: - Last remaining copy

    @Test func keepRAWDoesNotTrashTheJPEGWhenTheRAWHasGoneMissing() async throws {
        try await withWorkspace { ws in
            let shoot = ws.shoot("2026-12-03")
            let raw = shoot.appendingPathComponent("A.RAF")
            let jpeg = ws.jpegs("2026-12-03").appendingPathComponent("A.JPG")
            try write("raw", to: raw)
            try write("jpg", to: jpeg)

            let pairs = try FolderScanner().scan(shootFolder: shoot, editingRoot: ws.editing)
            try fm.removeItem(at: raw)
            let result = await run(ws, pairs: pairs, decisions: [pairs[0].id: .keepRAW])

            #expect(exists(jpeg))
            #expect(!result.allSucceeded)
        }
    }

    // MARK: - Unreadable state file

    @Test func unreadableStateFileIsSetAsideInsteadOfOverwritten() async throws {
        try await withWorkspace { ws in
            let shoot = ws.shoot("2026-12-04")
            try write("raw", to: shoot.appendingPathComponent("A.RAF"))
            let stateURL = shoot.appendingPathComponent(CullStatePersistence.fileName)
            let original = #"{"schemaVersion": 99, "decisions": {"a": "someFutureFlag"}}"#
            try write(original, to: stateURL)

            let persistence = CullStatePersistence()
            let pairs = try FolderScanner().scan(shootFolder: shoot, editingRoot: ws.editing)
            _ = persistence.loadState(from: shoot, validPairs: pairs)
            try persistence.save(decisions: [pairs[0].id: .keepRAW], in: shoot)

            let survivors = try fm.contentsOfDirectory(at: shoot, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".cull_state") }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            #expect(survivors.contains(original))
        }
    }

    // MARK: - Import

    @Test func importingAPairWhoseRAWIsAlreadyPresentDoesNotDuplicateTheRAW() async throws {
        try await withWorkspace { ws in
            let shoot = ws.shoot("2026-12-05")
            try write("same-raw-bytes", to: shoot.appendingPathComponent("1 - 2026-12-05.RAF"))
            let card = ws.root.appendingPathComponent("CARD", isDirectory: true)
            let cardRAW = card.appendingPathComponent("DSCF0001.RAF")
            let cardJPEG = card.appendingPathComponent("DSCF0001.JPG")
            try write("same-raw-bytes", to: cardRAW)
            try write("jpeg-bytes", to: cardJPEG)

            let result = await SDCardImportEngine().executeCopyImport(
                groups: [group(name: "2026-12-05", items: [item("DSCF0001", raw: cardRAW, jpeg: cardJPEG)])],
                editingRoot: ws.editing
            ) { _ in }

            let raws = try fm.contentsOfDirectory(atPath: shoot.path).filter { $0.hasSuffix(".RAF") }
            #expect(raws == ["1 - 2026-12-05.RAF"])
            #expect(exists(ws.jpegs("2026-12-05").appendingPathComponent("1 - 2026-12-05.JPG")))
            #expect(result.copiedFilesCount == 1)
            #expect(result.skippedIdenticalCount == 1)
        }
    }

    @Test(arguments: [false, true])
    func aShotWhoseNameIsTakenByADifferentPhotoIsNeverPairedWithIt(addsSuffix: Bool) async throws {
        try await withWorkspace { ws in
            let name = "2026-12-06"
            let shoot = ws.shoot(name)
            try write("an older, different raw", to: shoot.appendingPathComponent("DSCF0001.RAF"))
            let card = ws.root.appendingPathComponent("CARD", isDirectory: true)
            let cardRAW = card.appendingPathComponent("DSCF0001.RAF")
            let cardJPEG = card.appendingPathComponent("DSCF0001.JPG")
            try write("new raw", to: cardRAW)
            try write("new jpeg", to: cardJPEG)

            _ = await SDCardImportEngine().executeCopyImport(
                groups: [group(name: name, items: [item("DSCF0001", raw: cardRAW, jpeg: cardJPEG)])],
                editingRoot: ws.editing,
                renameMode: .keepOriginal,
                appendSuffixOnDifferentConflict: addsSuffix
            ) { _ in }

            #expect(!exists(ws.jpegs(name).appendingPathComponent("DSCF0001.JPG")))
            #expect(exists(shoot.appendingPathComponent("DSCF0001_1.RAF")) == addsSuffix)
            #expect(exists(ws.jpegs(name).appendingPathComponent("DSCF0001_1.JPG")) == addsSuffix)
        }
    }

    private func item(_ base: String, raw: URL?, jpeg: URL?, date: Date = Date(timeIntervalSince1970: 1_796_000_000)) -> ImportPhotoItem {
        ImportPhotoItem(
            id: base, baseName: base, rawURL: raw, jpegURL: jpeg,
            captureDate: date, hasEXIFDate: true, totalSizeBytes: 20
        )
    }

    private func group(name: String, items: [ImportPhotoItem]) -> ImportGroupSection {
        ImportGroupSection(
            groupIndex: 0, startIndex: 0, endIndex: items.count, items: items,
            dateRangeLabel: name, customDescription: "", computedFolderName: name
        )
    }
}
