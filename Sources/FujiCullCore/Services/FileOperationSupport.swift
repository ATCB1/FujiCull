import Foundation

/// Where FujiCull keeps its own small records (never photos).
public enum AppSupportDirectory {
    public static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FujiCull", isDirectory: true)
    }
}

/// Tracks work that is moving or copying photos, so the Mac stays awake and the app does not quit halfway through.
public final class FileOperationActivity: @unchecked Sendable {
    public static let shared = FileOperationActivity()

    public struct Token {
        fileprivate let owner: FileOperationActivity
        fileprivate let systemActivity: NSObjectProtocol

        public func end() {
            ProcessInfo.processInfo.endActivity(systemActivity)
            owner.finishOne()
        }
    }

    private let lock = NSLock()
    private var activeCount = 0
    private var idleHandlers: [@Sendable () -> Void] = []

    public init() {}

    public var isActive: Bool {
        lock.withLock { activeCount > 0 }
    }

    public func begin(_ reason: String) -> Token {
        lock.withLock { activeCount += 1 }
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: reason
        )
        return Token(owner: self, systemActivity: activity)
    }

    /// Runs `handler` once no photo work is in progress (immediately if there is none).
    public func whenIdle(_ handler: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock { () -> Bool in
            if activeCount == 0 { return true }
            idleHandlers.append(handler)
            return false
        }
        if runNow { handler() }
    }

    private func finishOne() {
        let ready = lock.withLock { () -> [@Sendable () -> Void] in
            activeCount -= 1
            guard activeCount == 0 else { return [] }
            defer { idleHandlers = [] }
            return idleHandlers
        }
        ready.forEach { $0() }
    }
}

/// A flag that lets the main thread ask a file loop on another queue to stop at the next safe point.
public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool { lock.withLock { cancelled } }
    public func cancel() { lock.withLock { cancelled = true } }
}

/// Performs a series of moves that either all happen or are put back.
///
/// Renaming and merging park files under hidden temporary names, so stopping halfway without a rollback would make
/// photos appear to vanish.
final class MoveTransaction {
    private let fm: FileManager
    private var completed: [(from: URL, to: URL)] = []

    init(fm: FileManager = .default) {
        self.fm = fm
    }

    func move(from source: URL, to destination: URL) throws {
        try fm.moveItem(at: source, to: destination)
        completed.append((source, destination))
    }

    func rollBack() {
        for move in completed.reversed() {
            try? fm.createDirectory(at: move.from.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: move.to, to: move.from)
        }
        completed = []
    }
}

/// Gives a batch of files new names in two steps, so swaps such as 1 → 2 and 2 → 1 never collide.
struct TwoStepRename {
    let moves: MoveTransaction
    private var parked: [(temporary: URL, destination: URL)] = []

    init(moves: MoveTransaction) {
        self.moves = moves
    }

    /// Moves `source` aside under a hidden name next to `destination`, until `finish()`.
    /// - Returns: false when the file already has the right name and stays put.
    @discardableResult
    mutating func park(_ source: URL, for destination: URL) throws -> Bool {
        guard source.path != destination.path else { return false }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".__fc_rename_\(UUID().uuidString)_\(destination.lastPathComponent)")
        try moves.move(from: source, to: temporary)
        parked.append((temporary, destination))
        return true
    }

    /// Like `park`, and takes the RAW's Lightroom edits along with it.
    @discardableResult
    mutating func parkRAW(_ raw: URL, for destination: URL) throws -> Bool {
        guard raw.path != destination.path else { return false }
        for sidecar in RAWSidecars.urls(forRAW: raw) {
            try park(sidecar, for: RAWSidecars.renamed(sidecar, from: raw, to: destination))
        }
        return try park(raw, for: destination)
    }

    mutating func finish() throws {
        for file in parked {
            var destination = file.destination
            if FileManager.default.fileExists(atPath: destination.path) {
                destination = BatchExecutionEngine.uniqueDestinationURL(for: destination, avoidingLowercasedPaths: [])
            }
            try moves.move(from: file.temporary, to: destination)
        }
        parked = []
    }
}

/// Finds the edit files that belong to a RAW: Lightroom's `<name>.xmp`, and the `<name>.raf.xmp` style other editors use.
public enum RAWSidecars {
    private static let sidecarExtension = "xmp"

    public static func urls(forRAW rawURL: URL, fm: FileManager = .default) -> [URL] {
        let candidates = [
            rawURL.deletingPathExtension().appendingPathExtension(sidecarExtension),
            rawURL.appendingPathExtension(sidecarExtension)
        ]
        return candidates.filter { fm.fileExists(atPath: $0.path) }
    }

    /// The name `sidecar` should take once its RAW is renamed from `rawURL` to `newRAWURL`.
    static func renamed(_ sidecar: URL, from rawURL: URL, to newRAWURL: URL) -> URL {
        let includesRAWExtension = sidecar.deletingPathExtension().lastPathComponent == rawURL.lastPathComponent
        let base = includesRAWExtension ? newRAWURL : newRAWURL.deletingPathExtension()
        return base.appendingPathExtension(sidecar.pathExtension)
    }
}

enum FolderContents {
    /// True only when `folder` can be read and everything inside it, at any depth, is disposable system or app metadata.
    static func holdsNothingOfValue(_ folder: URL, fm: FileManager = .default) -> Bool {
        guard let contents = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return false
        }
        return contents.allSatisfy { url in
            if isDisposable(url.lastPathComponent) { return true }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { return false }
            return holdsNothingOfValue(url, fm: fm)
        }
    }

    private static func isDisposable(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || name.hasPrefix(CullStatePersistence.fileNamePrefix)
    }
}
