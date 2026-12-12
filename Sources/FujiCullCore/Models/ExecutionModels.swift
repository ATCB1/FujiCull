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

    public init(
        id: UUID = UUID(),
        pairID: String,
        pairBaseName: String,
        flag: CullFlag,
        sourceURL: URL,
        kind: PlannedOperationKind
    ) {
        self.id = id
        self.pairID = pairID
        self.pairBaseName = pairBaseName
        self.flag = flag
        self.sourceURL = sourceURL
        self.kind = kind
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
        folderPostActionNote: String? = nil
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
    }
}
