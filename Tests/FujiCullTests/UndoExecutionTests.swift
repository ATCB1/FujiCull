import Foundation
import Testing
@testable import FujiCullCore

/// Undo must return the library to exactly how it was before Review & Execute, without overwriting anything newer.
@Suite("Undo last execute")
struct UndoExecutionTests {
    private let fm = FileManager.default

    private struct Library {
        let editing: URL
        let final: URL
        let support: URL

        func raw(_ shoot: String, _ name: String) -> URL { editing.appendingPathComponent("\(shoot)/\(name).RAF") }
        func jpeg(_ shoot: String, _ name: String) -> URL { editing.appendingPathComponent("jpegs/\(shoot)/\(name).JPG") }
        func shoot(_ name: String) -> URL { editing.appendingPathComponent(name, isDirectory: true) }
    }

    private func withLibrary(_ body: (Library) async throws -> Void) async throws {
        let root = PathMirrorService.canonicalDirectoryURL(fm.temporaryDirectory)
            .appendingPathComponent("FujiCullUndo-\(UUID().uuidString)", isDirectory: true)
        let library = Library(
            editing: root.appendingPathComponent("EDITING", isDirectory: true),
            final: root.appendingPathComponent("FINAL", isDirectory: true),
            support: root.appendingPathComponent("SUPPORT", isDirectory: true)
        )
        try fm.createDirectory(at: library.editing, withIntermediateDirectories: true)
        try fm.createDirectory(at: library.final, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try await body(library)
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func addShot(_ name: String, to shoot: String, in library: Library) throws {
        try write("raw \(shoot) \(name)", to: library.raw(shoot, name))
        try write("jpeg \(shoot) \(name)", to: library.jpeg(shoot, name))
    }

    private func pairs(_ shoot: String, in library: Library) throws -> [PhotoPair] {
        try FolderScanner().scan(shootFolder: library.shoot(shoot), editingRoot: library.editing)
    }

    /// Every photo and edit file under the library with its contents, keyed by path.
    private func snapshot(_ library: Library) throws -> [String: String] {
        var files: [String: String] = [:]
        for root in [library.editing, library.final] {
            let enumerator = try #require(fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in enumerator where !url.lastPathComponent.hasPrefix(".cull_state") {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                files[url.path] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return files
    }

    private func execute(
        _ library: Library,
        pairs: [PhotoPair],
        decisions: [String: CullFlag],
        appendPassCounter: Bool = false
    ) async -> MultiFolderBatchExecutionResult {
        let engine = BatchExecutionEngine()
        let plan = engine.buildMultiFolderPlan(
            editingRoot: library.editing, finalRoot: library.final, pairs: pairs, decisions: decisions
        )
        return await engine.executeMultiFolder(
            plan: plan, allPairs: pairs, decisions: decisions,
            conflictStrategy: .requireManualResolution, editingRoot: library.editing,
            appendPassCounter: appendPassCounter, deleteEmptyEditingFolder: true
        ) { _ in }
    }

    private func flag(_ name: String, in pairs: [PhotoPair], as flag: CullFlag) throws -> (String, CullFlag) {
        (try #require(pairs.first { $0.baseName == name }).id, flag)
    }

    @Test func everyFileFolderNameAndFlagComesBack() async throws {
        try await withLibrary { library in
            for name in ["A", "B", "C", "D"] { try addShot(name, to: "2026-12-01", in: library) }
            try write("lightroom edits", to: library.shoot("2026-12-01").appendingPathComponent("C.xmp"))
            let before = try snapshot(library)
            let shots = try pairs("2026-12-01", in: library)
            let decisions = Dictionary(uniqueKeysWithValues: [
                try flag("A", in: shots, as: .keepJPEG),
                try flag("B", in: shots, as: .keepRAW),
                try flag("C", in: shots, as: .discard)
            ])

            let executed = await execute(library, pairs: shots, decisions: decisions, appendPassCounter: true)
            #expect(executed.allSucceeded)
            #expect(try snapshot(library) != before)
            #expect(!fm.fileExists(atPath: library.shoot("2026-12-01").path))

            let undone = await ExecutionUndoService().undo(executed.journal)

            #expect(undone.allSucceeded)
            #expect(undone.restoredShotCount == 3)
            #expect(try snapshot(library) == before)
            #expect(try fm.contentsOfDirectory(atPath: library.final.path).filter { !$0.hasPrefix(".") }.isEmpty)
            let state = CullStatePersistence().loadState(
                from: library.shoot("2026-12-01"), validPairs: try pairs("2026-12-01", in: library)
            )
            #expect(state.decisions == decisions)
        }
    }

    @Test func aShootFolderThatWasRemovedForBeingEmptyComesBack() async throws {
        try await withLibrary { library in
            try addShot("A", to: "2026-12-02", in: library)
            let before = try snapshot(library)
            let shots = try pairs("2026-12-02", in: library)

            let executed = await execute(library, pairs: shots, decisions: [shots[0].id: .discard])
            #expect(!fm.fileExists(atPath: library.shoot("2026-12-02").path))

            let undone = await ExecutionUndoService().undo(executed.journal)
            #expect(undone.allSucceeded)
            #expect(try snapshot(library) == before)
        }
    }

    @Test func nestedShootsComeBackEvenWhenTheirParentWasRenamed() async throws {
        try await withLibrary { library in
            for shoot in ["Japan", "Japan/Day_01"] {
                try addShot("A", to: shoot, in: library)
                try addShot("B", to: shoot, in: library)
            }
            let before = try snapshot(library)
            let shots = try pairs("Japan", in: library) + pairs("Japan/Day_01", in: library)
            let decisions = Dictionary(uniqueKeysWithValues: shots.filter { $0.baseName == "A" }.map { ($0.id, CullFlag.discard) })
            #expect(decisions.count == 2)

            let executed = await execute(library, pairs: shots, decisions: decisions, appendPassCounter: true)
            #expect(executed.allSucceeded)

            let undone = await ExecutionUndoService().undo(executed.journal)
            #expect(undone.allSucceeded)
            #expect(try snapshot(library) == before)
        }
    }

    @Test func flagsSetSinceTheRunAreKept() async throws {
        try await withLibrary { library in
            try addShot("A", to: "2026-12-03", in: library)
            try addShot("B", to: "2026-12-03", in: library)
            let shots = try pairs("2026-12-03", in: library)
            let first = try flag("A", in: shots, as: .discard)
            let later = try flag("B", in: shots, as: .keepRAW)

            let executed = await execute(library, pairs: shots, decisions: [first.0: first.1])
            try CullStatePersistence().save(decisions: [later.0: later.1], in: library.shoot("2026-12-03"))
            _ = await ExecutionUndoService().undo(executed.journal)

            let state = CullStatePersistence().loadState(from: library.shoot("2026-12-03"), validPairs: shots)
            #expect(state.decisions == [first.0: first.1, later.0: later.1])
        }
    }

    @Test func aNewerFileAtTheOriginalLocationIsNeverOverwritten() async throws {
        try await withLibrary { library in
            try addShot("A", to: "2026-12-04", in: library)
            try addShot("B", to: "2026-12-04", in: library)
            let shots = try pairs("2026-12-04", in: library)
            let discard = try flag("A", in: shots, as: .discard)

            let executed = await execute(library, pairs: shots, decisions: [discard.0: discard.1])
            try write("a newer photo", to: library.raw("2026-12-04", "A"))
            let undone = await ExecutionUndoService().undo(executed.journal)

            #expect(try String(contentsOf: library.raw("2026-12-04", "A"), encoding: .utf8) == "a newer photo")
            #expect(undone.failures.map(\.fileName) == ["A.RAF"])
            #expect(fm.fileExists(atPath: library.jpeg("2026-12-04", "A").path))
        }
    }

    @Test func aFolderRenamedSinceTheRunIsLeftAloneAndCanBeRetried() async throws {
        try await withLibrary { library in
            try addShot("A", to: "2026-12-05", in: library)
            try addShot("B", to: "2026-12-05", in: library)
            let before = try snapshot(library)
            let shots = try pairs("2026-12-05", in: library)
            let discard = try flag("A", in: shots, as: .discard)
            let executed = await execute(library, pairs: shots, decisions: [discard.0: discard.1], appendPassCounter: true)

            let passFolder = library.shoot("2026-12-05 1P")
            let renamed = library.shoot("Somewhere else")
            try fm.moveItem(at: passFolder, to: renamed)
            let blocked = await ExecutionUndoService().undo(executed.journal)
            #expect(blocked.restoredFileCount == 0)
            #expect(blocked.untouchedFolders.count == 1)

            try fm.moveItem(at: renamed, to: passFolder)
            let retried = await ExecutionUndoService().undo(ExecutionJournal(folders: blocked.untouchedFolders))
            #expect(retried.allSucceeded)
            #expect(try snapshot(library) == before)
        }
    }

    @Test func theLastRunIsRememberedAcrossLaunches() async throws {
        try await withLibrary { library in
            try addShot("A", to: "2026-12-06", in: library)
            let shots = try pairs("2026-12-06", in: library)
            let executed = await execute(library, pairs: shots, decisions: [shots[0].id: .keepJPEG])

            ExecutionJournalStore(directory: library.support).save(executed.journal)
            #expect(ExecutionJournalStore(directory: library.support).load() == executed.journal)

            ExecutionJournalStore(directory: library.support).save(nil)
            #expect(ExecutionJournalStore(directory: library.support).load() == nil)
        }
    }
}
