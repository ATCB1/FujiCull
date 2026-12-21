import Foundation

public enum PlannedOperationKind: Hashable, Sendable {
    case moveToFinal(destinationDirectory: URL)
    case exportToMisc(destinationDirectory: URL, requiresCompression: Bool)
    case convertRAWToMisc(destinationDirectory: URL, outputFileName: String)
    case moveToLocalJPEG(destinationDirectory: URL)
    case moveToTrash(role: ImageRole)
}

public struct PlannedFileOperation: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let pairID: String
    public let pairBaseName: String
    public let flag: CullFlag
    public let sourceURL: URL
    public let kind: PlannedOperationKind
    /// The other half of the shot, which must still be on disk before `sourceURL` may be trashed.
    public let requiredSurvivor: URL?

    public init(
        id: UUID = UUID(),
        pairID: String,
        pairBaseName: String,
        flag: CullFlag,
        sourceURL: URL,
        kind: PlannedOperationKind,
        requiredSurvivor: URL? = nil
    ) {
        self.id = id
        self.pairID = pairID
        self.pairBaseName = pairBaseName
        self.flag = flag
        self.sourceURL = sourceURL
        self.kind = kind
        self.requiredSurvivor = requiredSurvivor
    }

    public var destinationURL: URL? {
        switch kind {
        case .moveToFinal(let dir), .exportToMisc(let dir, _), .moveToLocalJPEG(let dir):
            return dir.appendingPathComponent(sourceURL.lastPathComponent)
        case .convertRAWToMisc(let dir, let outputFileName):
            return dir.appendingPathComponent(outputFileName)
        case .moveToTrash:
            return nil
        }
    }

    public var summaryLabel: String {
        switch kind {
        case .moveToFinal(let dir):
            return "Move \(sourceURL.lastPathComponent) → \(dir.path)/"
        case .exportToMisc(let dir, let compress):
            if compress {
                return "Smart-compress (3–4 MB) \(sourceURL.lastPathComponent) → \(dir.path)/ (+ trash original)"
            }
            return "Move untouched \(sourceURL.lastPathComponent) → \(dir.path)/"
        case .convertRAWToMisc(let dir, let outputFileName):
            return "Convert RAW \(sourceURL.lastPathComponent) → \(dir.path)/\(outputFileName) (3–4 MB JPEG)"
        case .moveToLocalJPEG(let dir):
            return "Move legacy \(sourceURL.lastPathComponent) → \(dir.path)/"
        case .moveToTrash:
            return "Move \(sourceURL.lastPathComponent) → macOS Trash"
        }
    }
}

public struct FileConflict: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let operationID: UUID
    public let pairID: String
    public let sourceURL: URL
    public let destinationURL: URL
    public let suggestedSuffixedURL: URL
    public let reason: String

    public init(
        id: UUID = UUID(),
        operationID: UUID,
        pairID: String,
        sourceURL: URL,
        destinationURL: URL,
        suggestedSuffixedURL: URL,
        reason: String
    ) {
        self.id = id
        self.operationID = operationID
        self.pairID = pairID
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.suggestedSuffixedURL = suggestedSuffixedURL
        self.reason = reason
    }
}

public enum ConflictResolutionStrategy: String, CaseIterable, Identifiable, Sendable {
    case requireManualResolution
    case appendSafeSuffix
    case skipConflicting

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .requireManualResolution:
            return "Do not execute until I resolve conflicts manually"
        case .appendSafeSuffix:
            return "Append a safe unique suffix (e.g. _1) to conflicting files"
        case .skipConflicting:
            return "Skip conflicting files and keep their flags staged"
        }
    }
}

public struct ExecutionPlan: Sendable {
    public let shootFolder: URL
    public let relativePath: String
    public let finalDestinationDirectory: URL?
    public let miscDestinationDirectory: URL?
    public let localJPEGDirectory: URL

    public let stagedPairCount: Int
    public let jpegsMovingToFinalCount: Int
    public let jpegsMovingToMiscUntouchedCount: Int
    public let jpegsCompressingToMiscCount: Int
    public let rawsConvertingToMiscCount: Int
    public let jpegsMovingToLocalJPEGCount: Int
    /// Count of `Keep Both` pairs whose JPEGs are already inside `EDITING/jpegs/<relativePath>/` (no file move required).
    public let jpegsAlreadyMirroredKeepBothCount: Int
    /// Every pair this plan acts on, including those that need no file operation.
    public let stagedPairIDs: Set<String>
    /// Pair IDs staged as `Keep Both` that will be persisted as confirmed in `.cull_state.json`.
    public let keepBothPairIDs: Set<String>
    public let rawsStayingCount: Int
    public let rawsMovingToTrashCount: Int
    public let jpegsMovingToTrashCount: Int

    public let operations: [PlannedFileOperation]
    public let conflicts: [FileConflict]
    public let blockingErrors: [String]

    public var totalJPEGsToMiscCount: Int {
        jpegsMovingToMiscUntouchedCount + jpegsCompressingToMiscCount
    }

    public var totalExportsToMiscCount: Int {
        totalJPEGsToMiscCount + rawsConvertingToMiscCount
    }

    /// Note: when a >4 MB JPEG is compressed to `misc/`, the original editing JPEG is also moved to Trash after verification.
    public var totalFilesMovingToTrashCount: Int {
        rawsMovingToTrashCount + jpegsMovingToTrashCount + jpegsCompressingToMiscCount
    }

    public var hasConflicts: Bool { !conflicts.isEmpty }
    public var hasBlockingErrors: Bool { !blockingErrors.isEmpty }
    public var isEmpty: Bool { stagedPairCount == 0 }

    public init(
        shootFolder: URL,
        relativePath: String,
        finalDestinationDirectory: URL?,
        miscDestinationDirectory: URL?,
        localJPEGDirectory: URL,
        stagedPairCount: Int,
        jpegsMovingToFinalCount: Int,
        jpegsMovingToMiscUntouchedCount: Int,
        jpegsCompressingToMiscCount: Int,
        rawsConvertingToMiscCount: Int,
        jpegsMovingToLocalJPEGCount: Int,
        jpegsAlreadyMirroredKeepBothCount: Int = 0,
        stagedPairIDs: Set<String> = [],
        keepBothPairIDs: Set<String> = [],
        rawsStayingCount: Int,
        rawsMovingToTrashCount: Int,
        jpegsMovingToTrashCount: Int,
        operations: [PlannedFileOperation],
        conflicts: [FileConflict],
        blockingErrors: [String]
    ) {
        self.shootFolder = shootFolder
        self.relativePath = relativePath
        self.finalDestinationDirectory = finalDestinationDirectory
        self.miscDestinationDirectory = miscDestinationDirectory
        self.localJPEGDirectory = localJPEGDirectory
        self.stagedPairCount = stagedPairCount
        self.jpegsMovingToFinalCount = jpegsMovingToFinalCount
        self.jpegsMovingToMiscUntouchedCount = jpegsMovingToMiscUntouchedCount
        self.jpegsCompressingToMiscCount = jpegsCompressingToMiscCount
        self.rawsConvertingToMiscCount = rawsConvertingToMiscCount
        self.jpegsMovingToLocalJPEGCount = jpegsMovingToLocalJPEGCount
        self.jpegsAlreadyMirroredKeepBothCount = jpegsAlreadyMirroredKeepBothCount
        self.stagedPairIDs = stagedPairIDs
        self.keepBothPairIDs = keepBothPairIDs
        self.rawsStayingCount = rawsStayingCount
        self.rawsMovingToTrashCount = rawsMovingToTrashCount
        self.jpegsMovingToTrashCount = jpegsMovingToTrashCount
        self.operations = operations
        self.conflicts = conflicts
        self.blockingErrors = blockingErrors
    }
}

public struct ExecutionProgress: Sendable {
    public let completed: Int
    public let total: Int
    public let currentFileName: String

    public init(completed: Int, total: Int, currentFileName: String) {
        self.completed = completed
        self.total = total
        self.currentFileName = currentFileName
    }

    public var fraction: Double {
        guard total > 0 else { return 1.0 }
        return Double(completed) / Double(total)
    }
}

public struct OperationFailure: Identifiable, Sendable {
    public let id: UUID
    public let pairID: String
    public let fileName: String
    public let message: String

    public init(id: UUID = UUID(), pairID: String, fileName: String, message: String) {
        self.id = id
        self.pairID = pairID
        self.fileName = fileName
        self.message = message
    }
}

public struct BatchExecutionResult: Sendable {
    public let movedToFinalCount: Int
    public let exportedToMiscCount: Int
    public let compressedToMiscCount: Int
    public let convertedRAWToMiscCount: Int
    public let movedToLocalJPEGCount: Int
    public let confirmedKeepBothCount: Int
    public let movedToTrashCount: Int
    public let rawsKeptInPlaceCount: Int
    public let skippedCount: Int
    public let failures: [OperationFailure]
    public let incompletePairIDs: Set<String>
    public let stateFileRemoved: Bool
    /// Updated shoot folder URL if a pass counter suffix (e.g. `10-12-26 2P`) was appended.
    public let renamedShootFolderURL: URL?
    /// True if the shoot folder no longer contained any images after execution and was deleted (moved to Trash).
    public let deletedEmptyShootFolder: Bool
    /// Optional human-readable notice about post-execution folder cleanup or renaming.
    public let folderPostActionNote: String?
    /// Everything this run did to disk, for Undo. `nil` when nothing was attempted.
    public let journal: ExecutionJournal.Folder?

    public var allSucceeded: Bool {
        failures.isEmpty && skippedCount == 0
    }

    public init(
        movedToFinalCount: Int,
        exportedToMiscCount: Int,
        compressedToMiscCount: Int,
        convertedRAWToMiscCount: Int,
        movedToLocalJPEGCount: Int,
        confirmedKeepBothCount: Int = 0,
        movedToTrashCount: Int,
        rawsKeptInPlaceCount: Int,
        skippedCount: Int,
        failures: [OperationFailure],
        incompletePairIDs: Set<String>,
        stateFileRemoved: Bool,
        renamedShootFolderURL: URL? = nil,
        deletedEmptyShootFolder: Bool = false,
        folderPostActionNote: String? = nil,
        journal: ExecutionJournal.Folder? = nil
    ) {
        self.movedToFinalCount = movedToFinalCount
        self.exportedToMiscCount = exportedToMiscCount
        self.compressedToMiscCount = compressedToMiscCount
        self.convertedRAWToMiscCount = convertedRAWToMiscCount
        self.movedToLocalJPEGCount = movedToLocalJPEGCount
        self.confirmedKeepBothCount = confirmedKeepBothCount
        self.movedToTrashCount = movedToTrashCount
        self.rawsKeptInPlaceCount = rawsKeptInPlaceCount
        self.skippedCount = skippedCount
        self.failures = failures
        self.incompletePairIDs = incompletePairIDs
        self.stateFileRemoved = stateFileRemoved
        self.renamedShootFolderURL = renamedShootFolderURL
        self.deletedEmptyShootFolder = deletedEmptyShootFolder
        self.folderPostActionNote = folderPostActionNote
        self.journal = journal
    }
}

/// Aggregated execution plan spanning one or multiple shoot folders inside the unified `EDITING/` workspace.
public struct MultiFolderExecutionPlan: Sendable {
    public let folderPlans: [ExecutionPlan]

    public init(folderPlans: [ExecutionPlan]) {
        self.folderPlans = folderPlans
    }

    public var isEmpty: Bool { folderPlans.isEmpty || stagedPairCount == 0 }
    public var isMultiFolder: Bool { folderPlans.count > 1 }
    public var stagedPairCount: Int { folderPlans.reduce(0) { $0 + $1.stagedPairCount } }
    public var jpegsMovingToFinalCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsMovingToFinalCount } }
    public var jpegsMovingToMiscUntouchedCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsMovingToMiscUntouchedCount } }
    public var jpegsCompressingToMiscCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsCompressingToMiscCount } }
    public var rawsConvertingToMiscCount: Int { folderPlans.reduce(0) { $0 + $1.rawsConvertingToMiscCount } }
    public var jpegsMovingToLocalJPEGCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsMovingToLocalJPEGCount } }
    public var jpegsAlreadyMirroredKeepBothCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsAlreadyMirroredKeepBothCount } }
    public var keepBothTotalCount: Int { folderPlans.reduce(0) { $0 + $1.keepBothPairIDs.count } }
    public var rawsStayingCount: Int { folderPlans.reduce(0) { $0 + $1.rawsStayingCount } }
    public var rawsMovingToTrashCount: Int { folderPlans.reduce(0) { $0 + $1.rawsMovingToTrashCount } }
    public var jpegsMovingToTrashCount: Int { folderPlans.reduce(0) { $0 + $1.jpegsMovingToTrashCount } }
    public var totalExportsToMiscCount: Int { folderPlans.reduce(0) { $0 + $1.totalExportsToMiscCount } }
    public var totalFilesMovingToTrashCount: Int { folderPlans.reduce(0) { $0 + $1.totalFilesMovingToTrashCount } }

    public var operations: [PlannedFileOperation] { folderPlans.flatMap(\.operations) }
    public var conflicts: [FileConflict] { folderPlans.flatMap(\.conflicts) }
    public var blockingErrors: [String] { Array(Set(folderPlans.flatMap(\.blockingErrors))).sorted() }
    public var hasConflicts: Bool { !conflicts.isEmpty }
    public var hasBlockingErrors: Bool { !blockingErrors.isEmpty }
}

public struct FolderExecutionOutcome: Identifiable, Sendable {
    public var id: String { shootFolder.path }
    public let relativePath: String
    public let shootFolder: URL
    public let result: BatchExecutionResult

    public init(relativePath: String, shootFolder: URL, result: BatchExecutionResult) {
        self.relativePath = relativePath
        self.shootFolder = shootFolder
        self.result = result
    }
}

public struct MultiFolderBatchExecutionResult: Sendable {
    public let folderOutcomes: [FolderExecutionOutcome]
    /// Per-folder records in the order the folders were processed.
    public let journal: ExecutionJournal

    public init(folderOutcomes: [FolderExecutionOutcome], journal: ExecutionJournal = ExecutionJournal()) {
        self.folderOutcomes = folderOutcomes
        self.journal = journal
    }

    public var movedToFinalCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.movedToFinalCount } }
    public var exportedToMiscCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.exportedToMiscCount } }
    public var compressedToMiscCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.compressedToMiscCount } }
    public var convertedRAWToMiscCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.convertedRAWToMiscCount } }
    public var movedToLocalJPEGCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.movedToLocalJPEGCount } }
    public var confirmedKeepBothCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.confirmedKeepBothCount } }
    public var movedToTrashCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.movedToTrashCount } }
    public var rawsKeptInPlaceCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.rawsKeptInPlaceCount } }
    public var skippedCount: Int { folderOutcomes.reduce(0) { $0 + $1.result.skippedCount } }
    public var failures: [OperationFailure] { folderOutcomes.flatMap(\.result.failures) }
    public var allSucceeded: Bool { folderOutcomes.allSatisfy(\.result.allSucceeded) }
    public var allStateFilesRemoved: Bool { folderOutcomes.allSatisfy(\.result.stateFileRemoved) }
    public var folderNotes: [(relativePath: String, note: String, deletedEmpty: Bool)] {
        folderOutcomes.compactMap { outcome in
            guard let note = outcome.result.folderPostActionNote else { return nil }
            return (outcome.relativePath, note, outcome.result.deletedEmptyShootFolder)
        }
    }
    public var renamedFolders: [URL: URL] {
        var map: [URL: URL] = [:]
        for outcome in folderOutcomes {
            if let renamed = outcome.result.renamedShootFolderURL {
                map[PathMirrorService.canonicalDirectoryURL(outcome.shootFolder)] = PathMirrorService.canonicalDirectoryURL(renamed)
            }
        }
        return map
    }
    public var deletedFolders: Set<URL> {
        Set(folderOutcomes.filter(\.result.deletedEmptyShootFolder).map { PathMirrorService.canonicalDirectoryURL($0.shootFolder) })
    }
}
