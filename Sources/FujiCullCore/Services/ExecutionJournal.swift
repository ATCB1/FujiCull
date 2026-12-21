import Foundation

/// A record of everything one Review & Execute run did to disk, in order, so it can be reversed.
public struct ExecutionJournal: Codable, Equatable, Sendable {
    public enum Step: Codable, Equatable, Sendable {
        case moved(from: URL, to: URL)
        case trashed(original: URL, inTrash: URL)
        case created(URL)
        case createdDirectory(URL)
        case renamedFolder(from: URL, to: URL)
    }

    /// What happened to one shoot folder, plus the flags its shots had beforehand.
    public struct Folder: Codable, Equatable, Sendable {
        /// The shoot folder's location before the run.
        public let shootFolder: URL
        public var steps: [Step] = []
        /// Folder-local keys of the shots this run acted on.
        public var executedKeys: Set<String> = []
        public var decisions: [String: CullFlag] = [:]
        public var confirmedKeepBoth: Set<String> = []
    }

    public let executedAt: Date
    public var folders: [Folder]

    public init(executedAt: Date = Date(), folders: [Folder] = []) {
        self.executedAt = executedAt
        self.folders = folders
    }

    public var shotCount: Int { folders.reduce(0) { $0 + $1.executedKeys.count } }
    public var isEmpty: Bool { folders.allSatisfy { $0.executedKeys.isEmpty } }
}

/// Keeps the most recent journal on disk so Undo still works after the app is closed and reopened.
public struct ExecutionJournalStore: Sendable {
    private let fileURL: URL

    public init(directory: URL = AppSupportDirectory.url) {
        self.fileURL = directory.appendingPathComponent("last-execution.json", isDirectory: false)
    }

    public func load() -> ExecutionJournal? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(ExecutionJournal.self, from: data)
    }

    public func save(_ journal: ExecutionJournal?) {
        guard let journal, !journal.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? JSONEncoder().encode(journal).write(to: fileURL, options: [.atomic])
    }
}

public struct ExecutionUndoResult: Sendable {
    public internal(set) var restoredFileCount = 0
    public internal(set) var restoredShotCount = 0
    public internal(set) var failures: [OperationFailure] = []
    /// Folders left exactly as they were because they have been renamed or moved since. These can be retried.
    public internal(set) var untouchedFolders: [ExecutionJournal.Folder] = []

    public var allSucceeded: Bool { failures.isEmpty && untouchedFolders.isEmpty }
}

/// Reverses a Review & Execute run: returns files from the Trash and FINAL, restores folder names, and re-stages flags.
/// Never overwrites a file that has since appeared at the original location.
public struct ExecutionUndoService: Sendable {
    private let statePersistence: CullStatePersistence

    public init(statePersistence: CullStatePersistence = CullStatePersistence()) {
        self.statePersistence = statePersistence
    }

    public func undo(_ journal: ExecutionJournal) async -> ExecutionUndoResult {
        let activity = FileOperationActivity.shared.begin("Undoing the last culling run")
        defer { activity.end() }
        return await withCheckedContinuation { continuation in
            BatchExecutionEngine.fileOperationsQueue.async {
                continuation.resume(returning: autoreleasepool { undoSync(journal) })
            }
        }
    }

    private func undoSync(_ journal: ExecutionJournal) -> ExecutionUndoResult {
        var result = ExecutionUndoResult()
        // Folders are reversed newest first so a renamed parent is put back before the shoots nested inside it.
        for folder in journal.folders.reversed() {
            undoFolder(folder, into: &result)
        }
        return result
    }

    private func undoFolder(_ folder: ExecutionJournal.Folder, into result: inout ExecutionUndoResult) {
        let fm = FileManager.default

        for case .renamedFolder(let from, let to) in folder.steps
        where !fm.fileExists(atPath: to.path) || fm.fileExists(atPath: from.path) {
            result.untouchedFolders.append(folder)
            result.failures.append(
                OperationFailure(
                    pairID: "",
                    fileName: to.lastPathComponent,
                    message: "This folder has been renamed or moved since, so nothing in it was changed."
                )
            )
            return
        }

        for step in folder.steps.reversed() {
            do {
                switch step {
                case .moved(let from, let to):
                    try putBack(to, at: from, fm: fm)
                    result.restoredFileCount += 1
                case .trashed(let original, let inTrash):
                    try putBack(inTrash, at: original, fm: fm)
                    result.restoredFileCount += 1
                case .renamedFolder(let from, let to):
                    try fm.moveItem(at: to, to: from)
                case .created(let url):
                    if fm.fileExists(atPath: url.path) {
                        try fm.trashItem(at: url, resultingItemURL: nil)
                    }
                case .createdDirectory(let url):
                    if FolderContents.holdsNothingOfValue(url, fm: fm) {
                        try fm.removeItem(at: url)
                    }
                }
            } catch {
                result.failures.append(failure(for: step, error: error))
            }
        }

        restoreFlags(folder)
        result.restoredShotCount += folder.executedKeys.count
    }

    private func putBack(_ current: URL, at original: URL, fm: FileManager) throws {
        guard !fm.fileExists(atPath: original.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: original.path])
        }
        try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: current, to: original)
    }

    private func failure(for step: ExecutionJournal.Step, error: Error) -> OperationFailure {
        let name: String
        let context: String
        switch step {
        case .moved(let from, _):
            (name, context) = (from.lastPathComponent, "Could not move it back")
        case .trashed(let original, _):
            (name, context) = (original.lastPathComponent, "Could not restore it from the Trash")
        case .created(let url), .createdDirectory(let url):
            (name, context) = (url.lastPathComponent, "Could not remove it")
        case .renamedFolder(_, let to):
            (name, context) = (to.lastPathComponent, "Could not restore the folder name")
        }
        return OperationFailure(pairID: "", fileName: name, message: "\(context): \(error.localizedDescription)")
    }

    /// Puts back the flags of the executed shots while keeping any flags set on other shots since.
    private func restoreFlags(_ folder: ExecutionJournal.Folder) {
        let current = statePersistence.readDocument(in: folder.shootFolder)
        var decisions = (current?.decisions ?? [:]).filter { !folder.executedKeys.contains($0.key) }
        var confirmed = (current?.confirmedKeepBoth ?? []).subtracting(folder.executedKeys)
        decisions.merge(folder.decisions) { _, before in before }
        confirmed.formUnion(folder.confirmedKeepBoth)
        try? statePersistence.save(decisions: decisions, confirmedKeepBoth: confirmed, in: folder.shootFolder)
    }
}
