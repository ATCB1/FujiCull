import Foundation

/// Plans and safely executes staged culling actions off the main thread.
///
/// Safety guarantees:
/// - All photo deletions strictly use `FileManager.default.trashItem(at:resultingItemURL:)`.
/// - Never silently overwrites an existing file at any destination.
/// - For `Keep JPEG Final` and `Keep JPEG Misc`, exports/moves the JPEG BEFORE trashing the RAW
///   so a destination or compression failure never causes unintended RAW loss.
/// - For `Keep JPEG Misc` files `> 4.0 MB`, verifies the compressed file exists before trashing the source JPEG.
/// - For `Keep RAW Only`, checks the RAW is still on disk before trashing its JPEG.
/// - Trashes an emptied shoot folder only when nothing of value is left at any depth inside it.
/// - Clears flags only for shots it actually finished, and records every step so the run can be undone.
public struct BatchExecutionEngine: Sendable {
    /// Dedicated background file-operations queue isolated from Swift's cooperative pool and RAW decode workers
    /// so Review & Execute never freezes or contends with image decoding.
    public static let fileOperationsQueue = DispatchQueue(
        label: "com.fujicull.file-ops",
        qos: .userInitiated
    )

    private let statePersistence: CullStatePersistence
    private let jpegCompressor: JPEGCompressionService
    private let rawDecoder: RawImageDecoder

    public init(
        statePersistence: CullStatePersistence = CullStatePersistence(),
        jpegCompressor: JPEGCompressionService = JPEGCompressionService(),
        rawDecoder: RawImageDecoder = RawImageDecoder()
    ) {
        self.statePersistence = statePersistence
        self.jpegCompressor = jpegCompressor
        self.rawDecoder = rawDecoder
    }

    // MARK: - Dry-Run Planning & Pre-Flight Collision Detection

    public func buildPlan(
        shootFolder: URL,
        editingRoot: URL?,
        finalRoot: URL?,
        pairs: [PhotoPair],
        decisions: [String: CullFlag],
        miscMaxFileSizeMB: Double = 4.0
    ) -> ExecutionPlan {
        let miscMaxBytes = Int64(round(miscMaxFileSizeMB * 1024.0 * 1024.0))
        let canonicalShoot = PathMirrorService.canonicalDirectoryURL(shootFolder)
        let mirroredJPEGsDir: URL? = editingRoot.flatMap {
            try? PathMirrorService.mirroredJPEGsDirectory(editingRoot: $0, shootFolder: canonicalShoot)
        }
        let existingMirroredJPEGsDir: URL? = editingRoot.flatMap {
            PathMirrorService.resolveExistingMirroredJPEGsDirectory(editingRoot: $0, shootFolder: canonicalShoot)
        }
        let targetKeepBothJPEGDir = existingMirroredJPEGsDir
            ?? mirroredJPEGsDir
            ?? PathMirrorService.localJPEGDirectory(for: canonicalShoot)

        let relativePath: String
        if let editingRoot {
            relativePath = PathMirrorService.relativePath(from: editingRoot, to: canonicalShoot)
                ?? canonicalShoot.lastPathComponent
        } else {
            relativePath = canonicalShoot.lastPathComponent
        }

        var blockingErrors: [String] = []
        let mirroredFinalDir: URL?
        let mirroredMiscDir: URL?
        if let editingRoot, let finalRoot {
            do {
                let fDir = try PathMirrorService.mirroredFinalDirectory(
                    editingRoot: editingRoot,
                    finalRoot: finalRoot,
                    shootFolder: canonicalShoot
                )
                mirroredFinalDir = fDir
                mirroredMiscDir = fDir.appendingPathComponent("misc", isDirectory: true)
            } catch {
                mirroredFinalDir = nil
                mirroredMiscDir = nil
                blockingErrors.append(error.localizedDescription)
            }
        } else {
            mirroredFinalDir = nil
            mirroredMiscDir = nil
        }

        var stagedPairIDs: Set<String> = []
        var jpegsToFinal = 0
        var jpegsToMiscUntouched = 0
        var jpegsToMiscCompressed = 0
        var rawsToMiscConverted = 0
        var jpegsToLocal = 0
        var jpegsAlreadyMirroredKeepBoth = 0
        var keepBothPairIDs: Set<String> = []
        var rawsStaying = 0
        var rawsToTrash = 0
        var jpegsToTrash = 0
        var operations: [PlannedFileOperation] = []

        var needsFinalRoot = false

        for pair in pairs {
            guard let flag = decisions[pair.id], flag.isValid(for: pair) else {
                continue
            }
            stagedPairIDs.insert(pair.id)

            switch flag {
            case .keepRAW:
                if pair.hasRAW {
                    rawsStaying += 1
                }
                if let jpegURL = pair.jpegURL {
                    jpegsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .moveToTrash(role: .jpeg),
                            requiredSurvivor: pair.rawURL
                        )
                    )
                }

            case .keepJPEG:
                needsFinalRoot = true
                if let jpegURL = pair.jpegURL {
                    jpegsToFinal += 1
                    let destDir = mirroredFinalDir ?? URL(fileURLWithPath: "/UNCONFIGURED_FINAL", isDirectory: true)
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .moveToFinal(destinationDirectory: destDir)
                        )
                    )
                }
                if let rawURL = pair.rawURL {
                    rawsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: rawURL,
                            kind: .moveToTrash(role: .raw)
                        )
                    )
                }

            case .keepJPEGMisc:
                needsFinalRoot = true
                if let jpegURL = pair.jpegURL {
                    let needsCompress = jpegCompressor.requiresCompression(at: jpegURL, maxBytes: miscMaxBytes)
                    if needsCompress {
                        jpegsToMiscCompressed += 1
                    } else {
                        jpegsToMiscUntouched += 1
                    }
                    let destDir = mirroredMiscDir ?? URL(fileURLWithPath: "/UNCONFIGURED_FINAL/misc", isDirectory: true)
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .exportToMisc(destinationDirectory: destDir, requiresCompression: needsCompress)
                        )
                    )
                }
                if let rawURL = pair.rawURL {
                    rawsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: rawURL,
                            kind: .moveToTrash(role: .raw)
                        )
                    )
                }

            case .keepRAWMisc:
                needsFinalRoot = true
                if let rawURL = pair.rawURL {
                    rawsToMiscConverted += 1
                    let destDir = mirroredMiscDir ?? URL(fileURLWithPath: "/UNCONFIGURED_FINAL/misc", isDirectory: true)
                    let outputName = "\(pair.baseName).JPG"
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: rawURL,
                            kind: .convertRAWToMisc(destinationDirectory: destDir, outputFileName: outputName)
                        )
                    )
                    rawsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: rawURL,
                            kind: .moveToTrash(role: .raw)
                        )
                    )
                }
                if let jpegURL = pair.jpegURL {
                    jpegsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .moveToTrash(role: .jpeg)
                        )
                    )
                }

            case .keepBoth:
                keepBothPairIDs.insert(pair.id)
                if pair.hasRAW {
                    rawsStaying += 1
                }
                if let jpegURL = pair.jpegURL {
                    let alreadyInMirroredTree: Bool = {
                        if let editingRoot {
                            return PathMirrorService.isInsideMirroredJPEGsTree(jpegURL, editingRoot: editingRoot)
                        }
                        return PathMirrorService.isURL(jpegURL, insideDirectory: targetKeepBothJPEGDir)
                    }()

                    if alreadyInMirroredTree {
                        // Already inside EDITING/jpegs/<relativePath>/ — no file move needed!
                        jpegsAlreadyMirroredKeepBoth += 1
                    } else {
                        // Legacy JPEG directly inside the shoot folder — move into EDITING/jpegs/<relativePath>/
                        jpegsToLocal += 1
                        operations.append(
                            PlannedFileOperation(
                                pairID: pair.id,
                                pairBaseName: pair.baseName,
                                flag: flag,
                                sourceURL: jpegURL,
                                kind: .moveToLocalJPEG(destinationDirectory: targetKeepBothJPEGDir)
                            )
                        )
                    }
                }

            case .discard:
                if let rawURL = pair.rawURL {
                    rawsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: rawURL,
                            kind: .moveToTrash(role: .raw)
                        )
                    )
                }
                if let jpegURL = pair.jpegURL {
                    jpegsToTrash += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .moveToTrash(role: .jpeg)
                        )
                    )
                }
            }
        }

        if needsFinalRoot {
            if editingRoot == nil || finalRoot == nil {
                blockingErrors.append("Configure both Editing Root and Final Root before executing Keep JPEG Final / Misc actions.")
            } else if let finalRoot, !FileManager.default.fileExists(atPath: finalRoot.path) {
                blockingErrors.append("Final Root is not currently accessible: \(finalRoot.path)")
            }
        }

        // Pre-flight collision detection
        var conflicts: [FileConflict] = []
        var reservedDestinationKeys: Set<String> = []
        let fm = FileManager.default

        for op in operations {
            guard let destURL = op.destinationURL else { continue }
            if needsFinalRoot && mirroredFinalDir == nil { continue }

            let normalizedKey = destURL.standardizedFileURL.path.lowercased()
            let existsOnDisk = fm.fileExists(atPath: destURL.path)
            let collidesInBatch = reservedDestinationKeys.contains(normalizedKey)

            if existsOnDisk || collidesInBatch {
                let suggested = Self.uniqueDestinationURL(
                    for: destURL,
                    avoidingLowercasedPaths: reservedDestinationKeys
                )
                reservedDestinationKeys.insert(suggested.standardizedFileURL.path.lowercased())

                let reason = existsOnDisk
                    ? "A file named \"\(destURL.lastPathComponent)\" already exists at the destination."
                    : "Another file in this batch targets \"\(destURL.lastPathComponent)\"."
                conflicts.append(
                    FileConflict(
                        operationID: op.id,
                        pairID: op.pairID,
                        sourceURL: op.sourceURL,
                        destinationURL: destURL,
                        suggestedSuffixedURL: suggested,
                        reason: reason
                    )
                )
            } else {
                reservedDestinationKeys.insert(normalizedKey)
            }
        }

        return ExecutionPlan(
            shootFolder: canonicalShoot,
            relativePath: relativePath,
            finalDestinationDirectory: mirroredFinalDir,
            miscDestinationDirectory: mirroredMiscDir,
            localJPEGDirectory: targetKeepBothJPEGDir,
            stagedPairCount: stagedPairIDs.count,
            jpegsMovingToFinalCount: jpegsToFinal,
            jpegsMovingToMiscUntouchedCount: jpegsToMiscUntouched,
            jpegsCompressingToMiscCount: jpegsToMiscCompressed,
            rawsConvertingToMiscCount: rawsToMiscConverted,
            jpegsMovingToLocalJPEGCount: jpegsToLocal,
            jpegsAlreadyMirroredKeepBothCount: jpegsAlreadyMirroredKeepBoth,
            stagedPairIDs: stagedPairIDs,
            keepBothPairIDs: keepBothPairIDs,
            rawsStayingCount: rawsStaying,
            rawsMovingToTrashCount: rawsToTrash,
            jpegsMovingToTrashCount: jpegsToTrash,
            operations: operations,
            conflicts: conflicts,
            blockingErrors: blockingErrors
        )
    }

    // MARK: - Off-Main-Thread Safe Execution

    public func execute(
        plan: ExecutionPlan,
        decisions: [String: CullFlag],
        existingConfirmedKeepBoth: Set<String> = [],
        conflictStrategy: ConflictResolutionStrategy,
        editingRoot: URL? = nil,
        lensCorrectionEnabled: Bool = true,
        miscMaxFileSizeMB: Double = 4.0,
        appendPassCounter: Bool = false,
        deleteEmptyEditingFolder: Bool = false,
        onProgress: @escaping @Sendable (ExecutionProgress) -> Void
    ) async -> BatchExecutionResult {
        let persistence = self.statePersistence
        let compressor = self.jpegCompressor
        let decoder = self.rawDecoder
        let miscMaxBytes = Int64(round(miscMaxFileSizeMB * 1024.0 * 1024.0))
        let activity = FileOperationActivity.shared.begin("Moving culled photos")
        defer { activity.end() }

        return await withCheckedContinuation { continuation in
            Self.fileOperationsQueue.async {
                let result = autoreleasepool { () -> BatchExecutionResult in
                    let fm = FileManager.default

            if plan.hasBlockingErrors {
                let failures = plan.blockingErrors.map {
                    OperationFailure(pairID: "", fileName: "Pre-flight Check", message: $0)
                }
                return BatchExecutionResult(
                    movedToFinalCount: 0,
                    exportedToMiscCount: 0,
                    compressedToMiscCount: 0,
                    convertedRAWToMiscCount: 0,
                    movedToLocalJPEGCount: 0,
                    movedToTrashCount: 0,
                    rawsKeptInPlaceCount: 0,
                    skippedCount: 0,
                    failures: failures,
                    incompletePairIDs: Set(decisions.keys),
                    stateFileRemoved: false
                )
            }

            if plan.hasConflicts && conflictStrategy == .requireManualResolution {
                let failures = plan.conflicts.map {
                    OperationFailure(
                        pairID: $0.pairID,
                        fileName: $0.sourceURL.lastPathComponent,
                        message: $0.reason
                    )
                }
                return BatchExecutionResult(
                    movedToFinalCount: 0,
                    exportedToMiscCount: 0,
                    compressedToMiscCount: 0,
                    convertedRAWToMiscCount: 0,
                    movedToLocalJPEGCount: 0,
                    movedToTrashCount: 0,
                    rawsKeptInPlaceCount: 0,
                    skippedCount: 0,
                    failures: failures,
                    incompletePairIDs: Set(decisions.keys),
                    stateFileRemoved: false
                )
            }

            let totalOps = plan.operations.count
            var completedOps = 0
            var movedToFinal = 0
            var exportedToMisc = 0
            var compressedToMisc = 0
            var convertedRAWToMisc = 0
            var movedToLocalJPEG = 0
            var movedToTrash = 0
            var skippedCount = 0
            var failures: [OperationFailure] = []
            var incompletePairIDs: Set<String> = []
            var failedOrSkippedExportPairs: Set<String> = []

            var journal = ExecutionJournal.Folder(shootFolder: plan.shootFolder)
            for pairID in plan.stagedPairIDs {
                let key = PhotoPair.extractLocalKey(from: pairID).lowercased()
                journal.executedKeys.insert(key)
                if let flag = decisions[pairID] { journal.decisions[key] = flag }
                if existingConfirmedKeepBoth.contains(pairID) { journal.confirmedKeepBoth.insert(key) }
            }

            func ensureDirectory(_ dir: URL) throws {
                var missing: [URL] = []
                var current = dir
                while !fm.fileExists(atPath: current.path), current.path != "/" {
                    missing.append(current)
                    current = current.deletingLastPathComponent()
                }
                guard !missing.isEmpty else { return }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                journal.steps.append(contentsOf: missing.reversed().map { .createdDirectory($0) })
            }

            func moveFile(_ source: URL, to destination: URL) throws {
                try fm.moveItem(at: source, to: destination)
                journal.steps.append(.moved(from: source, to: destination))
            }

            func trash(_ url: URL) throws {
                var resultingURL: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &resultingURL)
                if let inTrash = resultingURL as URL? {
                    journal.steps.append(.trashed(original: url, inTrash: inTrash))
                }
            }

            func resolveTargetURL(
                sourceURL: URL,
                destinationDirectory: URL,
                fileNameOverride: String? = nil,
                op: PlannedFileOperation
            ) -> URL? {
                let fileName = fileNameOverride ?? sourceURL.lastPathComponent
                var targetURL = destinationDirectory.appendingPathComponent(fileName)
                if fm.fileExists(atPath: targetURL.path) {
                    switch conflictStrategy {
                    case .requireManualResolution:
                        failures.append(
                            OperationFailure(
                                pairID: op.pairID,
                                fileName: sourceURL.lastPathComponent,
                                message: "Destination file already exists: \(targetURL.path)"
                            )
                        )
                        incompletePairIDs.insert(op.pairID)
                        if op.flag == .keepJPEG || op.flag == .keepJPEGMisc || op.flag == .keepRAWMisc {
                            failedOrSkippedExportPairs.insert(op.pairID)
                        }
                        return nil

                    case .skipConflicting:
                        skippedCount += 1
                        incompletePairIDs.insert(op.pairID)
                        if op.flag == .keepJPEG || op.flag == .keepJPEGMisc || op.flag == .keepRAWMisc {
                            failedOrSkippedExportPairs.insert(op.pairID)
                        }
                        return nil

                    case .appendSafeSuffix:
                        targetURL = Self.uniqueDestinationURL(for: targetURL, avoidingLowercasedPaths: [])
                    }
                }
                return targetURL
            }

            for op in plan.operations {
                onProgress(
                    ExecutionProgress(
                        completed: completedOps,
                        total: totalOps,
                        currentFileName: op.sourceURL.lastPathComponent
                    )
                )

                // Safety invariant: if a Keep JPEG Final, Keep JPEG Misc, or Keep RAW Misc pair failed
                // or skipped exporting its output file, DO NOT trash its source RAW or JPEG!
                if (op.flag == .keepJPEG || op.flag == .keepJPEGMisc || op.flag == .keepRAWMisc),
                   case .moveToTrash = op.kind,
                   failedOrSkippedExportPairs.contains(op.pairID) {
                    skippedCount += 1
                    incompletePairIDs.insert(op.pairID)
                    completedOps += 1
                    continue
                }

                guard fm.fileExists(atPath: op.sourceURL.path) else {
                    failures.append(
                        OperationFailure(
                            pairID: op.pairID,
                            fileName: op.sourceURL.lastPathComponent,
                            message: "Source file no longer exists on disk."
                        )
                    )
                    incompletePairIDs.insert(op.pairID)
                    if op.flag == .keepJPEG || op.flag == .keepJPEGMisc || op.flag == .keepRAWMisc {
                        failedOrSkippedExportPairs.insert(op.pairID)
                    }
                    completedOps += 1
                    continue
                }

                if let survivor = op.requiredSurvivor, !fm.fileExists(atPath: survivor.path) {
                    failures.append(
                        OperationFailure(
                            pairID: op.pairID,
                            fileName: op.sourceURL.lastPathComponent,
                            message: "Kept, because \(survivor.lastPathComponent) is no longer on disk and this is the only copy left."
                        )
                    )
                    incompletePairIDs.insert(op.pairID)
                    completedOps += 1
                    continue
                }

                switch op.kind {
                case .moveToFinal(let destDir), .moveToLocalJPEG(let destDir):
                    let isFinalMove: Bool
                    if case .moveToFinal = op.kind { isFinalMove = true } else { isFinalMove = false }

                    do {
                        try ensureDirectory(destDir)
                        guard let targetURL = resolveTargetURL(
                            sourceURL: op.sourceURL,
                            destinationDirectory: destDir,
                            op: op
                        ) else {
                            completedOps += 1
                            continue
                        }

                        try moveFile(op.sourceURL, to: targetURL)
                        if isFinalMove {
                            movedToFinal += 1
                        } else {
                            movedToLocalJPEG += 1
                        }
                    } catch {
                        failures.append(
                            OperationFailure(
                                pairID: op.pairID,
                                fileName: op.sourceURL.lastPathComponent,
                                message: error.localizedDescription
                            )
                        )
                        incompletePairIDs.insert(op.pairID)
                        if op.flag == .keepJPEG {
                            failedOrSkippedExportPairs.insert(op.pairID)
                        }
                    }

                case .exportToMisc(let destDir, _):
                    do {
                        try ensureDirectory(destDir)
                        guard let targetURL = resolveTargetURL(
                            sourceURL: op.sourceURL,
                            destinationDirectory: destDir,
                            op: op
                        ) else {
                            completedOps += 1
                            continue
                        }

                        if compressor.requiresCompression(at: op.sourceURL, maxBytes: miscMaxBytes) {
                            _ = try compressor.compressPreservingMetadata(
                                from: op.sourceURL,
                                to: targetURL,
                                maxBytes: miscMaxBytes
                            )
                            journal.steps.append(.created(targetURL))
                            try trash(op.sourceURL)
                            exportedToMisc += 1
                            compressedToMisc += 1
                            movedToTrash += 1
                        } else {
                            try moveFile(op.sourceURL, to: targetURL)
                            exportedToMisc += 1
                        }
                    } catch {
                        failures.append(
                            OperationFailure(
                                pairID: op.pairID,
                                fileName: op.sourceURL.lastPathComponent,
                                message: error.localizedDescription
                            )
                        )
                        incompletePairIDs.insert(op.pairID)
                        failedOrSkippedExportPairs.insert(op.pairID)
                    }

                case .convertRAWToMisc(let destDir, let outputFileName):
                    do {
                        try ensureDirectory(destDir)
                        guard let targetURL = resolveTargetURL(
                            sourceURL: op.sourceURL,
                            destinationDirectory: destDir,
                            fileNameOverride: outputFileName,
                            op: op
                        ) else {
                            completedOps += 1
                            continue
                        }

                        _ = try compressor.convertRAWToMiscJPEG(
                            from: op.sourceURL,
                            to: targetURL,
                            lensCorrectionEnabled: lensCorrectionEnabled,
                            maxBytes: miscMaxBytes,
                            decoder: decoder
                        )
                        journal.steps.append(.created(targetURL))
                        exportedToMisc += 1
                        convertedRAWToMisc += 1
                    } catch {
                        failures.append(
                            OperationFailure(
                                pairID: op.pairID,
                                fileName: op.sourceURL.lastPathComponent,
                                message: error.localizedDescription
                            )
                        )
                        incompletePairIDs.insert(op.pairID)
                        failedOrSkippedExportPairs.insert(op.pairID)
                    }

                case .moveToTrash(let role):
                    do {
                        let sidecars = role == .raw ? RAWSidecars.urls(forRAW: op.sourceURL, fm: fm) : []
                        try trash(op.sourceURL)
                        movedToTrash += 1
                        for sidecar in sidecars { try trash(sidecar) }
                    } catch {
                        failures.append(
                            OperationFailure(
                                pairID: op.pairID,
                                fileName: op.sourceURL.lastPathComponent,
                                message: "Could not move to Trash: \(error.localizedDescription)"
                            )
                        )
                        incompletePairIDs.insert(op.pairID)
                    }
                }

                completedOps += 1
            }

            onProgress(
                ExecutionProgress(
                    completed: totalOps,
                    total: totalOps,
                    currentFileName: "Finalizing…"
                )
            )

            // Compute updated confirmed `Keep Both` set persisted across sessions:
            // - Keep previously confirmed pairs unless they were successfully acted on by another flag in this batch.
            // - Add newly executed `Keep Both` pairs that had zero errors/skips.
            var updatedConfirmedKeepBoth = existingConfirmedKeepBoth
            let finishedPairIDs = plan.stagedPairIDs.subtracting(incompletePairIDs)
            for (pairID, flag) in decisions where finishedPairIDs.contains(pairID) {
                if flag == .keepBoth {
                    updatedConfirmedKeepBoth.insert(pairID)
                } else {
                    updatedConfirmedKeepBoth.remove(pairID)
                }
            }
            let newlyConfirmedKeepBoth = plan.keepBothPairIDs.filter { !incompletePairIDs.contains($0) }
            for pid in newlyConfirmedKeepBoth {
                updatedConfirmedKeepBoth.insert(pid)
            }

            // Prune empty mirrored `EDITING/jpegs/<relativePath>/` directory (and empty intermediate parents,
            // never deleting `EDITING/jpegs/` itself).
            if let editingRoot {
                let jpegsRoot = PathMirrorService.mirroredJPEGsRoot(for: editingRoot)
                if let resolvedExisting = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
                    editingRoot: editingRoot,
                    shootFolder: plan.shootFolder
                ) {
                    PathMirrorService.pruneEmptyMirroredJPEGsDirectories(
                        startingAt: resolvedExisting,
                        jpegsRoot: jpegsRoot
                    )
                }
                if let exactMirrored = try? PathMirrorService.mirroredJPEGsDirectory(
                    editingRoot: editingRoot,
                    shootFolder: plan.shootFolder
                ) {
                    PathMirrorService.pruneEmptyMirroredJPEGsDirectories(
                        startingAt: exactMirrored,
                        jpegsRoot: jpegsRoot
                    )
                }
            }

            // V3.1 Post-Execution Folder Housekeeping:
            // 1. Delete empty editing folder (via macOS Trash) if zero images remain across BOTH
            //    `EDITING/<relativePath>/` AND `EDITING/jpegs/<relativePath>/` (and legacy `JPEG/`).
            // 2. Otherwise, if enabled and all staged operations succeeded, append/increment pass counter (`1P`, `2P`, ...),
            //    renaming any non-empty mirrored `EDITING/jpegs/<relativePath>/` folder in lockstep.
            var renamedFolderURL: URL?
            var deletedEmptyFolder = false
            var folderPostNote: String?

            let isEditingRootItself: Bool = {
                guard let editingRoot else { return false }
                return PathMirrorService.canonicalDirectoryURL(plan.shootFolder)
                    == PathMirrorService.canonicalDirectoryURL(editingRoot)
            }()

            if failures.isEmpty && skippedCount == 0 && !isEditingRootItself {
                // `nil` means the folder could not be read, which must never be mistaken for empty.
                let remainingPairs = try? FolderScanner().scan(shootFolder: plan.shootFolder, editingRoot: editingRoot)
                let legacyLocalJPEGDir = PathMirrorService.localJPEGDirectory(for: plan.shootFolder)
                let remainingInLegacyJPEG: [PhotoPair] = {
                    guard fm.fileExists(atPath: legacyLocalJPEGDir.path) else { return [] }
                    return (try? FolderScanner().scan(shootFolder: legacyLocalJPEGDir)) ?? []
                }()
                let hasRemainingImages = remainingPairs?.isEmpty != true || !remainingInLegacyJPEG.isEmpty

                if !hasRemainingImages && deleteEmptyEditingFolder
                    && !FolderContents.holdsNothingOfValue(plan.shootFolder, fm: fm) {
                    folderPostNote = "Kept \"\(plan.shootFolder.lastPathComponent)\": no photos left at its top level, but it still contains other files or folders."
                } else if !hasRemainingImages && deleteEmptyEditingFolder {
                    persistence.removeStateFile(in: plan.shootFolder)
                    do {
                        try trash(plan.shootFolder)
                        deletedEmptyFolder = true
                        folderPostNote = "No images left — moved empty folder \"\(plan.shootFolder.lastPathComponent)\" to macOS Trash."
                    } catch {
                        folderPostNote = "Could not delete empty folder \"\(plan.shootFolder.lastPathComponent)\": \(error.localizedDescription)"
                    }
                } else if hasRemainingImages && appendPassCounter && plan.stagedPairCount > 0 {
                    let currentName = plan.shootFolder.lastPathComponent
                    let nextName = PathMirrorService.incrementingPassSuffix(ofFolderName: currentName)
                    let targetFolderURL = plan.shootFolder
                        .deletingLastPathComponent()
                        .appendingPathComponent(nextName, isDirectory: true)

                    if fm.fileExists(atPath: targetFolderURL.path) {
                        folderPostNote = "Pass counter rename skipped because \"\(nextName)\" already exists."
                    } else {
                        let oldMirroredJPEGDir = editingRoot.flatMap {
                            PathMirrorService.resolveExistingMirroredJPEGsDirectory(
                                editingRoot: $0,
                                shootFolder: plan.shootFolder
                            )
                        }
                        do {
                            try fm.moveItem(at: plan.shootFolder, to: targetFolderURL)
                            journal.steps.append(.renamedFolder(from: plan.shootFolder, to: targetFolderURL))
                            renamedFolderURL = targetFolderURL
                            folderPostNote = "Folder updated to \"\(nextName)\" after completing culling pass."

                            // Rename mirrored `EDITING/jpegs/<relativePath>/` in lockstep if it still exists
                            if let editingRoot,
                               let oldMirrored = oldMirroredJPEGDir,
                               fm.fileExists(atPath: oldMirrored.path),
                               let newMirrored = try? PathMirrorService.mirroredJPEGsDirectory(
                                   editingRoot: editingRoot,
                                   shootFolder: targetFolderURL
                               ),
                               !fm.fileExists(atPath: newMirrored.path) {
                                let newParent = newMirrored.deletingLastPathComponent()
                                if !fm.fileExists(atPath: newParent.path) {
                                    try? fm.createDirectory(at: newParent, withIntermediateDirectories: true)
                                }
                                if (try? fm.moveItem(at: oldMirrored, to: newMirrored)) != nil {
                                    journal.steps.append(.renamedFolder(from: oldMirrored, to: newMirrored))
                                }
                            }
                        } catch {
                            folderPostNote = "Could not rename folder to \"\(nextName)\": \(error.localizedDescription)"
                        }
                    }
                }
            }

            // Persist or clean up `.cull_state.json` inside the active (possibly renamed) shoot folder
            let stateRemoved: Bool
            if deletedEmptyFolder {
                stateRemoved = true
            } else {
                let targetStateFolder = renamedFolderURL ?? plan.shootFolder
                // Shots outside this plan (for example, hidden by the JPEGs filter) keep their flags.
                let remainingDecisions = decisions.filter { !finishedPairIDs.contains($0.key) }

                if remainingDecisions.isEmpty && updatedConfirmedKeepBoth.isEmpty {
                    persistence.removeStateFile(in: targetStateFolder)
                    stateRemoved = true
                } else {
                    try? persistence.save(
                        decisions: remainingDecisions,
                        confirmedKeepBoth: updatedConfirmedKeepBoth,
                        in: targetStateFolder
                    )
                    stateRemoved = false
                }
            }

            return BatchExecutionResult(
                movedToFinalCount: movedToFinal,
                exportedToMiscCount: exportedToMisc,
                compressedToMiscCount: compressedToMisc,
                convertedRAWToMiscCount: convertedRAWToMisc,
                movedToLocalJPEGCount: movedToLocalJPEG,
                confirmedKeepBothCount: newlyConfirmedKeepBoth.count,
                movedToTrashCount: movedToTrash,
                rawsKeptInPlaceCount: plan.rawsStayingCount,
                skippedCount: skippedCount,
                failures: failures,
                incompletePairIDs: incompletePairIDs,
                stateFileRemoved: stateRemoved,
                        renamedShootFolderURL: renamedFolderURL,
                        deletedEmptyShootFolder: deletedEmptyFolder,
                        folderPostActionNote: folderPostNote,
                        journal: journal
                    )
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// Generates a safe non-colliding filename by appending `_1`, `_2`, ... before the file extension.
    public static func uniqueDestinationURL(
        for url: URL,
        avoidingLowercasedPaths reserved: Set<String>
    ) -> URL {
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let fm = FileManager.default

        var counter = 1
        while counter < 100_000 {
            let candidateName = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
            let candidateURL = directory.appendingPathComponent(candidateName)
            let key = candidateURL.standardizedFileURL.path.lowercased()
            if !fm.fileExists(atPath: candidateURL.path) && !reserved.contains(key) {
                return candidateURL
            }
            counter += 1
        }
        let fallbackName = ext.isEmpty
            ? "\(stem)_\(UUID().uuidString.prefix(8))"
            : "\(stem)_\(UUID().uuidString.prefix(8)).\(ext)"
        return directory.appendingPathComponent(fallbackName)
    }

    // MARK: - Multi-Folder Planning & Execution (Unified EDITING/ Workspace)

    /// Groups staged pairs by their individual shoot folder (`EDITING/<relativePath>/`) and builds an independent
    /// mirrored `ExecutionPlan` per folder so every photo mirrors to its own `FINAL/<relativePath>/` destination.
    public func buildMultiFolderPlan(
        editingRoot: URL?,
        finalRoot: URL?,
        pairs: [PhotoPair],
        decisions: [String: CullFlag],
        miscMaxFileSizeMB: Double = 4.0
    ) -> MultiFolderExecutionPlan {
        // Group all pairs that have a valid staged flag by their owning shoot folder
        var pairsByFolder: [URL: [PhotoPair]] = [:]
        for pair in pairs {
            guard let flag = decisions[pair.id], flag.isValid(for: pair) else { continue }
            guard let folderURL = pair.shootFolderURL ?? pair.rawURL?.deletingLastPathComponent() ?? pair.jpegURL?.deletingLastPathComponent() else {
                continue
            }
            let canonical = PathMirrorService.canonicalDirectoryURL(folderURL)
            pairsByFolder[canonical, default: []].append(pair)
        }

        let sortedFolders = pairsByFolder.keys.sorted { lhs, rhs in
            let lRel = editingRoot.flatMap { PathMirrorService.relativePath(from: $0, to: lhs) } ?? lhs.path
            let rRel = editingRoot.flatMap { PathMirrorService.relativePath(from: $0, to: rhs) } ?? rhs.path
            return lRel.localizedStandardCompare(rRel) == .orderedAscending
        }

        var plans: [ExecutionPlan] = []
        for folder in sortedFolders {
            let folderPairs = pairsByFolder[folder] ?? []
            let folderPairIDs = Set(folderPairs.map(\.id))
            let folderDecisions = decisions.filter { folderPairIDs.contains($0.key) }
            let plan = buildPlan(
                shootFolder: folder,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: folderPairs,
                decisions: folderDecisions,
                miscMaxFileSizeMB: miscMaxFileSizeMB
            )
            if !plan.isEmpty {
                plans.append(plan)
            }
        }

        return MultiFolderExecutionPlan(folderPlans: plans)
    }

    /// Executes staged operations across one or multiple shoot folders sequentially off the main thread,
    /// mirroring each shoot to its own `FINAL/<relativePath>/` and handling per-folder pass counters,
    /// empty mirrored `EDITING/jpegs/` pruning, empty editing folder cleanup, and `.cull_state.json`.
    public func executeMultiFolder(
        plan: MultiFolderExecutionPlan,
        allPairs: [PhotoPair],
        decisions: [String: CullFlag],
        existingConfirmedKeepBoth: Set<String> = [],
        conflictStrategy: ConflictResolutionStrategy,
        editingRoot: URL? = nil,
        lensCorrectionEnabled: Bool = true,
        miscMaxFileSizeMB: Double = 4.0,
        appendPassCounter: Bool = false,
        deleteEmptyEditingFolder: Bool = false,
        onProgress: @escaping @Sendable (ExecutionProgress) -> Void
    ) async -> MultiFolderBatchExecutionResult {
        let totalOps = max(1, plan.operations.count)
        var completedOffset = 0
        var outcomes: [(position: Int, outcome: FolderExecutionOutcome)] = []
        var journal = ExecutionJournal()
        let activity = FileOperationActivity.shared.begin("Moving culled photos")
        defer { activity.end() }

        // Deepest folders first: finishing a parent can rename it, which would invalidate its nested shoots' paths.
        let executionOrder = plan.folderPlans.enumerated().sorted { lhs, rhs in
            let lhsDepth = lhs.element.shootFolder.pathComponents.count
            let rhsDepth = rhs.element.shootFolder.pathComponents.count
            return lhsDepth != rhsDepth ? lhsDepth > rhsDepth : lhs.offset < rhs.offset
        }

        for (position, folderPlan) in executionOrder {
            let canonicalFolder = PathMirrorService.canonicalDirectoryURL(folderPlan.shootFolder)
            let folderPairIDs = Set(
                allPairs
                    .filter { pair in
                        guard let url = pair.shootFolderURL else { return false }
                        return PathMirrorService.canonicalDirectoryURL(url) == canonicalFolder
                    }
                    .map(\.id)
            )
            let folderDecisions = decisions.filter { folderPairIDs.contains($0.key) }
            let folderConfirmed = existingConfirmedKeepBoth.filter { folderPairIDs.contains($0) }
            let folderOpCount = folderPlan.operations.count
            let baseCompleted = completedOffset

            let folderResult = await execute(
                plan: folderPlan,
                decisions: folderDecisions,
                existingConfirmedKeepBoth: folderConfirmed,
                conflictStrategy: conflictStrategy,
                editingRoot: editingRoot,
                lensCorrectionEnabled: lensCorrectionEnabled,
                miscMaxFileSizeMB: miscMaxFileSizeMB,
                appendPassCounter: appendPassCounter,
                deleteEmptyEditingFolder: deleteEmptyEditingFolder
            ) { localProgress in
                let overallCompleted = min(totalOps, baseCompleted + localProgress.completed)
                let label = plan.isMultiFolder
                    ? "[\(folderPlan.relativePath)] \(localProgress.currentFileName)"
                    : localProgress.currentFileName
                onProgress(
                    ExecutionProgress(
                        completed: overallCompleted,
                        total: totalOps,
                        currentFileName: label
                    )
                )
            }

            completedOffset += folderOpCount
            outcomes.append((
                position,
                FolderExecutionOutcome(
                    relativePath: folderPlan.relativePath,
                    shootFolder: folderPlan.shootFolder,
                    result: folderResult
                )
            ))
            if let folderJournal = folderResult.journal {
                journal.folders.append(folderJournal)
            }
        }

        onProgress(ExecutionProgress(completed: totalOps, total: totalOps, currentFileName: "Done"))
        return MultiFolderBatchExecutionResult(
            folderOutcomes: outcomes.sorted { $0.position < $1.position }.map(\.outcome),
            journal: journal
        )
    }
}
