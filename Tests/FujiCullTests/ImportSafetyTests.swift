import Darwin
import Foundation
import Testing
@testable import FujiCullCore

@Suite("Safe SD card import")
struct ImportSafetyTests {
    private let fm = FileManager.default
    private static let captureDate = Date(timeIntervalSince1970: 1_796_000_000)

    private struct Workspace {
        let root: URL
        let card: URL
        let editing: URL

        func shoot(_ name: String) -> URL { editing.appendingPathComponent(name, isDirectory: true) }
        func jpegs(_ name: String) -> URL { editing.appendingPathComponent("jpegs/\(name)", isDirectory: true) }
    }

    private func withWorkspace(
        isolation: isolated (any Actor)? = #isolation,
        _ body: (Workspace) async throws -> Void
    ) async throws {
        let root = PathMirrorService.canonicalDirectoryURL(fm.temporaryDirectory)
            .appendingPathComponent("FujiCullImport-\(UUID().uuidString)", isDirectory: true)
        let workspace = Workspace(
            root: root,
            card: root.appendingPathComponent("CARD", isDirectory: true),
            editing: root.appendingPathComponent("EDITING", isDirectory: true)
        )
        try fm.createDirectory(at: workspace.card, withIntermediateDirectories: true)
        try fm.createDirectory(at: workspace.editing, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try await body(workspace)
    }

    /// Puts a RAW and JPEG pair on the pretend card.
    private func shot(_ name: String, on card: URL, secondsLater: TimeInterval = 0) throws -> ImportPhotoItem {
        let raw = card.appendingPathComponent("\(name).RAF")
        let jpeg = card.appendingPathComponent("\(name).JPG")
        try Data("raw \(name)".utf8).write(to: raw)
        try Data("jpeg \(name)".utf8).write(to: jpeg)
        return ImportPhotoItem(
            id: name, baseName: name, rawURL: raw, jpegURL: jpeg,
            captureDate: Self.captureDate.addingTimeInterval(secondsLater), hasEXIFDate: true, totalSizeBytes: 26
        )
    }

    private func group(_ name: String, _ items: [ImportPhotoItem]) -> ImportGroupSection {
        ImportGroupSection(
            groupIndex: 0, startIndex: 0, endIndex: items.count, items: items,
            dateRangeLabel: name, customDescription: "", computedFolderName: name
        )
    }

    private func names(in folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    // MARK: - Verified copy

    /// Copying from a card always streams the data; cloning only happens within one disk.
    @Test(arguments: [true, false])
    func copyKeepsContentsAndDatesAndLeavesNothingBehind(allowsCloning: Bool) async throws {
        try await withWorkspace { ws in
            let source = ws.card.appendingPathComponent("A.RAF")
            let contents = Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            try contents.write(to: source)
            let taken = Date(timeIntervalSince1970: 1_700_000_000)
            try fm.setAttributes([.creationDate: taken, .modificationDate: taken], ofItemAtPath: source.path)

            let copy = ws.editing.appendingPathComponent("A.RAF")
            let digest = try VerifiedCopy.copy(source, to: copy, allowsCloning: allowsCloning)

            #expect((digest == nil) == allowsCloning)
            #expect(try Data(contentsOf: copy) == contents)
            let attributes = try fm.attributesOfItem(atPath: copy.path)
            #expect(attributes[.creationDate] as? Date == taken)
            #expect(attributes[.modificationDate] as? Date == taken)
            #expect(names(in: ws.editing) == ["A.RAF"])
        }
    }

    @Test(arguments: [true, false])
    func photosProtectedInCameraAreNotLockedOnTheMac(allowsCloning: Bool) async throws {
        try await withWorkspace { ws in
            let source = ws.card.appendingPathComponent("A.RAF")
            try Data("raw".utf8).write(to: source)
            #expect(chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
            defer { chflags(source.path, 0) }

            let copy = ws.editing.appendingPathComponent("A.RAF")
            try VerifiedCopy.copy(source, to: copy, allowsCloning: allowsCloning)
            #expect(try copy.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable == false)
        }
    }

    @Test func copyNeverReplacesAnExistingFile() async throws {
        try await withWorkspace { ws in
            let source = ws.card.appendingPathComponent("A.RAF")
            let existing = ws.editing.appendingPathComponent("A.RAF")
            try Data("new".utf8).write(to: source)
            try Data("old".utf8).write(to: existing)

            #expect(throws: (any Error).self) { try VerifiedCopy.copy(source, to: existing) }
            #expect(try String(contentsOf: existing, encoding: .utf8) == "old")
            #expect(names(in: ws.editing) == ["A.RAF"])
        }
    }

    @Test func leftoversOfAnInterruptedImportAreClearedButPhotosAreNot() async throws {
        try await withWorkspace { ws in
            let item = try shot("DSCF0001", on: ws.card)
            try fm.createDirectory(at: ws.shoot("2026-12-01"), withIntermediateDirectories: true)
            try Data("half".utf8).write(to: ws.shoot("2026-12-01").appendingPathComponent(".fujicull-copy-X.part"))
            try Data("keep".utf8).write(to: ws.shoot("2026-12-01").appendingPathComponent("notes.txt"))

            _ = await SDCardImportEngine().executeCopyImport(
                groups: [group("2026-12-01", [item])], editingRoot: ws.editing
            ) { _ in }
            #expect(names(in: ws.shoot("2026-12-01")) == ["1 - 2026-12-01.RAF", "notes.txt"])
        }
    }

    // MARK: - Stopping

    @Test func stoppingKeepsWholePairsAndImportingAgainFinishesTheJob() async throws {
        try await withWorkspace { ws in
            let items = try (1...4).map { try shot("DSCF000\($0)", on: ws.card, secondsLater: Double($0)) }
            let stop = CancellationFlag()
            let stopped = await SDCardImportEngine().executeCopyImport(
                groups: [group("2026-12-02", items)], editingRoot: ws.editing, cancellation: stop
            ) { progress in
                if progress.currentFileName == "DSCF0002.RAF" { stop.cancel() }
            }

            #expect(stopped.wasCancelled)
            #expect(!stopped.allSucceeded)
            #expect(stopped.completedItemIDs == ["DSCF0001", "DSCF0002"])
            #expect(names(in: ws.shoot("2026-12-02")) == ["1 - 2026-12-02.RAF", "2 - 2026-12-02.RAF"])
            #expect(names(in: ws.jpegs("2026-12-02")) == ["1 - 2026-12-02.JPG", "2 - 2026-12-02.JPG"])

            let resumed = await SDCardImportEngine().executeCopyImport(
                groups: [group("2026-12-02", items)], editingRoot: ws.editing
            ) { _ in }
            #expect(resumed.allSucceeded)
            #expect(resumed.copiedFilesCount == 4)
            #expect(resumed.skippedIdenticalCount == 4)
            #expect(names(in: ws.shoot("2026-12-02")).count == 4)
        }
    }

    @Test func pullingTheCardOutStopsWithOneClearMessage() async throws {
        try await withWorkspace { ws in
            let items = try (1...4).map { try shot("DSCF000\($0)", on: ws.card, secondsLater: Double($0)) }
            let card = ws.card
            let result = await SDCardImportEngine().executeCopyImport(
                groups: [group("2026-12-03", items)], editingRoot: ws.editing
            ) { progress in
                if progress.currentFileName == "DSCF0002.RAF" { try? FileManager.default.removeItem(at: card) }
            }

            #expect(result.failures.count == 1)
            #expect(result.failures.first?.message.contains("disconnected") == true)
            #expect(result.completedItemIDs == ["DSCF0001"])
            #expect(!result.allSucceeded)
        }
    }

    @Test func anImportThatCopiesNothingLeavesNoEmptyFolders() async throws {
        try await withWorkspace { ws in
            let item = try shot("DSCF0001", on: ws.card)
            try fm.removeItem(at: ws.card)
            _ = await SDCardImportEngine().executeCopyImport(
                groups: [group("2026-12-04", [item])], editingRoot: ws.editing
            ) { _ in }
            #expect(!fm.fileExists(atPath: ws.shoot("2026-12-04").path))
            #expect(!fm.fileExists(atPath: ws.jpegs("2026-12-04").path))
        }
    }

    // MARK: - Import history

    @Test func onlyPhotosImportedBeforeAreRemembered() async throws {
        try await withWorkspace { ws in
            let first = try shot("DSCF0001", on: ws.card)
            let second = try shot("DSCF0002", on: ws.card)
            // The camera's counter went round and reused the number for a photo taken later.
            let reusedNumber = ImportPhotoItem(
                id: "later", baseName: "DSCF0001", rawURL: first.rawURL, jpegURL: first.jpegURL,
                captureDate: Self.captureDate.addingTimeInterval(86_400), hasEXIFDate: true, totalSizeBytes: 26
            )
            let store = ImportHistoryStore(directory: ws.root.appendingPathComponent("SUPPORT", isDirectory: true))
            #expect(store.previouslyImportedIDs(among: [first]).isEmpty)

            store.record([first])
            #expect(store.previouslyImportedIDs(among: [first, second, reusedNumber]) == ["DSCF0001"])
            store.record([second])
            #expect(store.previouslyImportedIDs(among: [first, second]) == ["DSCF0001", "DSCF0002"])
        }
    }

    @MainActor
    @Test func aCardScannedAgainOnlyPreselectsNewPhotos() async throws {
        try await withWorkspace { ws in
            _ = try shot("DSCF0001", on: ws.card)
            let store = ImportHistoryStore(directory: ws.root.appendingPathComponent("SUPPORT", isDirectory: true))
            let importVM = SDCardImportViewModel(
                editingRoot: ws.editing, dayCutoffHour: 4, imagePipeline: ImageCachePipeline(),
                historyStore: store, onDayCutoffChanged: { _ in }
            )
            @MainActor func waitUntil(_ condition: @MainActor () -> Bool) async throws {
                for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
                #expect(condition())
            }

            importVM.startScan(url: ws.card, displayName: "Card")
            try await waitUntil { !importVM.isScanning }
            #expect(importVM.selectedItemIDs.count == 1)
            importVM.startCopyImport()
            try await waitUntil { importVM.step == .summary }
            #expect(importVM.importResult?.allSucceeded == true)

            // Closing the finished window must not leave the old summary in the way of the next import.
            importVM.handleWindowClosed()
            #expect(importVM.step == .selectPhotos)
            #expect(importVM.selectedSourceURL == nil)

            _ = try shot("DSCF0002", on: ws.card)
            importVM.startScan(url: ws.card, displayName: "Card")
            try await waitUntil { !importVM.isScanning }
            #expect(importVM.allScannedItems.count == 2)
            #expect(importVM.selectedItemsChronological.map(\.baseName) == ["DSCF0002"])
            #expect(importVM.previouslyImportedIDs.count == 1)
        }
    }
}
