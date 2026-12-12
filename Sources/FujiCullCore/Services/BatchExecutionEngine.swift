import Foundation

/// Plans and safely executes staged culling actions off the main thread.
///
/// Safety guarantees:
/// - All photo deletions strictly use `FileManager.default.trashItem(at:resultingItemURL:)`.
/// - Never silently overwrites an existing file at any destination.
/// - For `Keep JPEG Final` and `Keep JPEG Misc`, exports/moves the JPEG BEFORE trashing the RAW
///   so a destination or compression failure never causes unintended RAW loss.
/// - For `Keep JPEG Misc` files `> 4.0 MB`, verifies the compressed file exists before trashing the source JPEG.
/// - Removes `.cull_state.json` ONLY when all staged operations succeed without errors or skips.
public struct BatchExecutionEngine: Sendable {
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
        let localJPEGDir = PathMirrorService.localJPEGDirectory(for: canonicalShoot)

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

        var stagedPairCount = 0
        var jpegsToFinal = 0
        var jpegsToMiscUntouched = 0
        var jpegsToMiscCompressed = 0
        var rawsToMiscConverted = 0
        var jpegsToLocal = 0
        var rawsStaying = 0
        var rawsToTrash = 0
        var jpegsToTrash = 0
        var operations: [PlannedFileOperation] = []

        var needsFinalRoot = false

        for pair in pairs {
            guard let flag = decisions[pair.id], flag.isValid(for: pair) else {
                continue
            }
            stagedPairCount += 1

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
                            kind: .moveToTrash(role: .jpeg)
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
                if pair.hasRAW {
                    rawsStaying += 1
                }
                if let jpegURL = pair.jpegURL {
                    jpegsToLocal += 1
                    operations.append(
                        PlannedFileOperation(
                            pairID: pair.id,
                            pairBaseName: pair.baseName,
                            flag: flag,
                            sourceURL: jpegURL,
                            kind: .moveToLocalJPEG(destinationDirectory: localJPEGDir)
                        )
                    )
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
            localJPEGDirectory: localJPEGDir,
            stagedPairCount: stagedPairCount,
            jpegsMovingToFinalCount: jpegsToFinal,
            jpegsMovingToMiscUntouchedCount: jpegsToMiscUntouched,
            jpegsCompressingToMiscCount: jpegsToMiscCompressed,
            rawsConvertingToMiscCount: rawsToMiscConverted,
            jpegsMovingToLocalJPEGCount: jpegsToLocal,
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

        return await Task.detached(priority: .userInitiated) { () -> BatchExecutionResult in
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

            var createdDirectories: Set<URL> = []

            func ensureDirectory(_ dir: URL) throws {
                guard !createdDirectories.contains(dir) else { return }
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                createdDirectories.insert(dir)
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

                        try fm.moveItem(at: op.sourceURL, to: targetURL)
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
                            var resultingTrashURL: NSURL?
                            try fm.trashItem(at: op.sourceURL, resultingItemURL: &resultingTrashURL)
                            exportedToMisc += 1
                            compressedToMisc += 1
                            movedToTrash += 1
                        } else {
                            try fm.moveItem(at: op.sourceURL, to: targetURL)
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

                case .moveToTrash:
                    do {
                        var resultingURL: NSURL?
                        try fm.trashItem(at: op.sourceURL, resultingItemURL: &resultingURL)
                        movedToTrash += 1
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

            let stateRemoved: Bool
            if failures.isEmpty && skippedCount == 0 {
                persistence.removeStateFile(in: plan.shootFolder)
                stateRemoved = true
            } else {
                let remaining = decisions.filter { incompletePairIDs.contains($0.key) }
                try? persistence.save(decisions: remaining, in: plan.shootFolder)
                stateRemoved = remaining.isEmpty
            }

            // V3 Post-Execution Folder Housekeeping:
            // 1. Delete empty editing folder (via macOS Trash) if zero images remain in it and its local JPEG/ subfolder.
            // 2. Otherwise, if enabled and all staged operations succeeded, append/increment pass counter (`1P`, `2P`, ...).
            var renamedFolderURL: URL?
            var deletedEmptyFolder = false
            var folderPostNote: String?

            let isEditingRootItself: Bool = {
                guard let editingRoot else { return false }
                return PathMirrorService.canonicalDirectoryURL(plan.shootFolder)
                    == PathMirrorService.canonicalDirectoryURL(editingRoot)
            }()

            if failures.isEmpty && skippedCount == 0 && !isEditingRootItself {
                let remainingInFolder = (try? FolderScanner().scan(shootFolder: plan.shootFolder)) ?? []
                let remainingInLocalJPEG: [PhotoPair] = {
                    guard fm.fileExists(atPath: plan.localJPEGDirectory.path) else { return [] }
                    return (try? FolderScanner().scan(shootFolder: plan.localJPEGDirectory)) ?? []
                }()
                let hasRemainingImages = !remainingInFolder.isEmpty || !remainingInLocalJPEG.isEmpty

                if !hasRemainingImages && deleteEmptyEditingFolder {
                    do {
                        var trashedURL: NSURL?
                        try fm.trashItem(at: plan.shootFolder, resultingItemURL: &trashedURL)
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
                        do {
                            try fm.moveItem(at: plan.shootFolder, to: targetFolderURL)
                            renamedFolderURL = targetFolderURL
                            folderPostNote = "Folder updated to \"\(nextName)\" after completing culling pass."
                        } catch {
                            folderPostNote = "Could not rename folder to \"\(nextName)\": \(error.localizedDescription)"
                        }
                    }
                }
            }

            return BatchExecutionResult(
                movedToFinalCount: movedToFinal,
                exportedToMiscCount: exportedToMisc,
                compressedToMiscCount: compressedToMisc,
                convertedRAWToMiscCount: convertedRAWToMisc,
                movedToLocalJPEGCount: movedToLocalJPEG,
                movedToTrashCount: movedToTrash,
                rawsKeptInPlaceCount: plan.rawsStayingCount,
                skippedCount: skippedCount,
                failures: failures,
                incompletePairIDs: incompletePairIDs,
                stateFileRemoved: stateRemoved,
                renamedShootFolderURL: renamedFolderURL,
                deletedEmptyShootFolder: deletedEmptyFolder,
                folderPostActionNote: folderPostNote
            )
        }.value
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
}
