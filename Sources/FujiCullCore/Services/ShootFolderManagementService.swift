import Foundation

public enum ShootFolderManagementError: LocalizedError, Sendable {
    case invalidFolderName(String)
    case destinationAlreadyExists(String)
    case sourceNotFound(String)
    case needAtLeastTwoFoldersToMerge
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFolderName(let msg):
            return msg
        case .destinationAlreadyExists(let path):
            return "A folder already exists at \"\(path)\". Choose a different name to prevent overwriting."
        case .sourceNotFound(let name):
            return "Source folder \"\(name)\" could not be found on disk."
        case .needAtLeastTwoFoldersToMerge:
            return "Select at least two shoot folders to merge."
        case .operationFailed(let msg):
            return msg
        }
    }
}

public struct RenameShootFolderResult: Sendable {
    public let oldRelativePath: String
    public let newRelativePath: String
    public let newShootFolderURL: URL
    public let renamedEditingJPEGsFolder: Bool
    public let renamedFinalFolder: Bool
    public let renamedPairCount: Int
    public let renamedFinalFileCount: Int
}

public struct MergeShootFoldersResult: Sendable {
    public let mergedRelativePath: String
    public let mergedShootFolderURL: URL
    public let movedRAWCount: Int
    public let movedJPEGCount: Int
    public let movedFinalCount: Int
    public let removedSourceFolderCount: Int
}

/// Synchronized post-import Shoot Folder Rename and Merge engine that keeps
/// `EDITING/<rel>/`, `EDITING/jpegs/<rel>/`, `FINAL/<rel>/` (including `misc/`),
/// paired filenames, and `.cull_state.json` manifests completely aligned.
/// Runs on `BatchExecutionEngine.fileOperationsQueue` so UI and decoders never block.
public struct ShootFolderManagementService: Sendable {
    private let scanner: FolderScanner
    private let statePersistence: CullStatePersistence
    private let metadataParser: MetadataParser

    public init(
        scanner: FolderScanner = FolderScanner(),
        statePersistence: CullStatePersistence = CullStatePersistence(),
        metadataParser: MetadataParser = MetadataParser()
    ) {
        self.scanner = scanner
        self.statePersistence = statePersistence
        self.metadataParser = metadataParser
    }

    // MARK: - Date Range Computation Helpers

    /// Computes a compact union date range `(startDayKey, endDayKey)` across one or more shoot folders
    /// by parsing folder names first and falling back to EXIF/file timestamps if needed.
    public func computeCombinedDateRange(
        for folders: [URL],
        editingRoot: URL,
        dayCutoffHour: Int = 4
    ) -> (start: String, end: String)? {
        var ranges: [(start: String, end: String)] = []
        for folder in folders {
            if let parsed = ShootDateRangeFormatter.parse(folderName: folder.lastPathComponent) {
                ranges.append((parsed.startDayKey, parsed.endDayKey))
            } else {
                let pairs = (try? scanner.scan(shootFolder: folder, editingRoot: editingRoot)) ?? []
                for pair in pairs {
                    if let url = pair.jpegURL ?? pair.rawURL {
                        let date = extractCaptureDate(for: url)
                        let dayKey = ImportGroupingEngine.shootingDayString(for: date, cutoffHour: dayCutoffHour)
                        ranges.append((dayKey, dayKey))
                    }
                }
            }
        }
        return ShootDateRangeFormatter.unionRange(ranges)
    }

    /// Returns whether files inside `shootFolder` follow FujiCull's chronological auto-naming pattern
    /// (`1 - <Folder>` or `<Folder> - 1`), used to default the "Also rename files inside" checkbox.
    public func folderUsesAutoNaming(shootFolder: URL, editingRoot: URL) -> Bool {
        let pairs = (try? scanner.scan(shootFolder: shootFolder, editingRoot: editingRoot)) ?? []
        guard !pairs.isEmpty else { return false }
        return ImportNamingEngine.matchesAutoNamingPattern(
            stems: pairs.map(\.baseName),
            folderName: shootFolder.lastPathComponent
        )
    }

    // MARK: - 1. Post-Import Rename / Edit Custom Description

    public func renameShootFolder(
        shootFolder: URL,
        newFolderName rawNewName: String,
        editingRoot: URL,
        finalRoot: URL?,
        renameFilesInside: Bool,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool
    ) async throws -> RenameShootFolderResult {
        try await withCheckedThrowingContinuation { continuation in
            BatchExecutionEngine.fileOperationsQueue.async {
                do {
                    let result = try autoreleasepool {
                        try self.renameShootFolderSync(
                            shootFolder: shootFolder,
                            newFolderName: rawNewName,
                            editingRoot: editingRoot,
                            finalRoot: finalRoot,
                            renameFilesInside: renameFilesInside,
                            renameMode: renameMode,
                            zeroPadNumbers: zeroPadNumbers
                        )
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func renameShootFolderSync(
        shootFolder: URL,
        newFolderName rawNewName: String,
        editingRoot: URL,
        finalRoot: URL?,
        renameFilesInside: Bool,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool
    ) throws -> RenameShootFolderResult {
        let fm = FileManager.default
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(editingRoot)
        let canonicalOldShoot = PathMirrorService.canonicalDirectoryURL(shootFolder)

        guard fm.fileExists(atPath: canonicalOldShoot.path) else {
            throw ShootFolderManagementError.sourceNotFound(canonicalOldShoot.lastPathComponent)
        }
        guard let oldRel = PathMirrorService.relativePath(from: canonicalRoot, to: canonicalOldShoot),
              !oldRel.isEmpty else {
            throw ShootFolderManagementError.invalidFolderName("Cannot rename the Editing Root directory itself.")
        }

        let sanitizedLeaf = sanitizeLeafFolderName(rawNewName)
        guard !sanitizedLeaf.isEmpty, sanitizedLeaf != ".", sanitizedLeaf != ".." else {
            throw ShootFolderManagementError.invalidFolderName("Enter a valid folder name.")
        }

        let parentDir = canonicalOldShoot.deletingLastPathComponent()
        let isTopLevel = PathMirrorService.canonicalDirectoryURL(parentDir) == canonicalRoot
        if isTopLevel && sanitizedLeaf.caseInsensitiveCompare(PathMirrorService.mirroredJPEGsRootName) == .orderedSame {
            throw ShootFolderManagementError.invalidFolderName("The folder name \"jpegs\" is reserved for FujiCull's mirrored JPEG tree.")
        }

        let newShootURL = parentDir.appendingPathComponent(sanitizedLeaf, isDirectory: true)
        let newRel = PathMirrorService.relativePath(from: canonicalRoot, to: newShootURL) ?? sanitizedLeaf

        let sameExactPath = canonicalOldShoot.path == newShootURL.path
        let caseOnlyRename = !sameExactPath && canonicalOldShoot.path.lowercased() == newShootURL.path.lowercased()

        // Resolve mirrored EDITING/jpegs/ & FINAL/ directories BEFORE touching disk
        let oldMirroredJPEG = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
            editingRoot: canonicalRoot,
            shootFolder: canonicalOldShoot
        )
        let newMirroredJPEG = try? PathMirrorService.mirroredJPEGsDirectory(
            editingRoot: canonicalRoot,
            shootFolder: newShootURL
        )

        let oldFinalDir: URL? = finalRoot.flatMap { fRoot in
            guard let dir = try? PathMirrorService.mirroredFinalDirectory(
                editingRoot: canonicalRoot,
                finalRoot: fRoot,
                shootFolder: canonicalOldShoot
            ), fm.fileExists(atPath: dir.path) else {
                return nil
            }
            return dir
        }
        let newFinalDir: URL? = finalRoot.flatMap { fRoot in
            try? PathMirrorService.mirroredFinalDirectory(
                editingRoot: canonicalRoot,
                finalRoot: fRoot,
                shootFolder: newShootURL
            )
        }

        // Pre-flight collision checks across ALL THREE trees before modifying anything!
        if !sameExactPath && !caseOnlyRename {
            if fm.fileExists(atPath: newShootURL.path) {
                throw ShootFolderManagementError.destinationAlreadyExists("EDITING/\(newRel)")
            }
        }
        if let oldJPEG = oldMirroredJPEG, let newJPEG = newMirroredJPEG {
            let sameJPEG = oldJPEG.path == newJPEG.path
            let caseOnlyJPEG = !sameJPEG && oldJPEG.path.lowercased() == newJPEG.path.lowercased()
            if !sameJPEG && !caseOnlyJPEG && fm.fileExists(atPath: newJPEG.path) {
                throw ShootFolderManagementError.destinationAlreadyExists("EDITING/jpegs/\(newRel)")
            }
        }
        if let oldFinal = oldFinalDir, let newFinal = newFinalDir {
            let sameFinal = oldFinal.path == newFinal.path
            let caseOnlyFinal = !sameFinal && oldFinal.path.lowercased() == newFinal.path.lowercased()
            if !sameFinal && !caseOnlyFinal && fm.fileExists(atPath: newFinal.path) {
                let finalRel = PathMirrorService.strippingPassSuffix(fromFolderName: newRel)
                throw ShootFolderManagementError.destinationAlreadyExists("FINAL/\(finalRel)")
            }
        }

        // 1. Rename EDITING/<oldRel> -> EDITING/<newRel>
        if !sameExactPath {
            try moveDirectorySafely(from: canonicalOldShoot, to: newShootURL, caseOnly: caseOnlyRename, fm: fm)
        }

        // 2. Rename EDITING/jpegs/<oldRel> -> EDITING/jpegs/<newRel> if present
        var didRenameJPEGs = false
        if let oldJPEG = oldMirroredJPEG, let newJPEG = newMirroredJPEG, oldJPEG.path != newJPEG.path {
            let newParent = newJPEG.deletingLastPathComponent()
            if !fm.fileExists(atPath: newParent.path) {
                try fm.createDirectory(at: newParent, withIntermediateDirectories: true)
            }
            let caseOnlyJPEG = oldJPEG.path.lowercased() == newJPEG.path.lowercased()
            try moveDirectorySafely(from: oldJPEG, to: newJPEG, caseOnly: caseOnlyJPEG, fm: fm)
            didRenameJPEGs = true
        }

        // 3. Rename FINAL/<oldRel> -> FINAL/<newRel> (moves misc/ automatically too) if present
        var didRenameFinal = false
        if let oldFinal = oldFinalDir, let newFinal = newFinalDir, oldFinal.path != newFinal.path {
            let newParent = newFinal.deletingLastPathComponent()
            if !fm.fileExists(atPath: newParent.path) {
                try fm.createDirectory(at: newParent, withIntermediateDirectories: true)
            }
            let caseOnlyFinal = oldFinal.path.lowercased() == newFinal.path.lowercased()
            try moveDirectorySafely(from: oldFinal, to: newFinal, caseOnly: caseOnlyFinal, fm: fm)
            didRenameFinal = true
        }

        // 4. Optionally rename files inside to match the new folder name (preserving pair alignment,
        //    matching files in FINAL/ & FINAL/.../misc/, and remapping `.cull_state.json` keys)
        var renamedPairCount = 0
        var renamedFinalFileCount = 0

        if renameFilesInside {
            let effectiveMode: ImportRenameMode = (renameMode == .keepOriginal) ? .numberFirst : renameMode
            let cleanFolderLabel = PathMirrorService.strippingPassSuffix(fromFolderName: sanitizedLeaf)
            let pairs = (try? scanner.scan(shootFolder: newShootURL, editingRoot: canonicalRoot)) ?? []
            let existingState = statePersistence.loadState(from: newShootURL, validPairs: pairs)

            // Sort pairs chronologically (EXIF date ascending, natural filename tie-breaker)
            let datedPairs: [(pair: PhotoPair, date: Date)] = pairs.map { pair in
                let sampleURL = pair.jpegURL ?? pair.rawURL
                let date = sampleURL.map { extractCaptureDate(for: $0) } ?? Date.distantPast
                return (pair, date)
            }.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.pair.baseName.localizedStandardCompare(rhs.pair.baseName) == .orderedAscending
            }

            let totalPairs = datedPairs.count
            var stemMapping: [String: String] = [:] // lowercased old baseName -> new baseName
            var stagingMoves: [(tempURL: URL, finalURL: URL)] = []

            for (idx, entry) in datedPairs.enumerated() {
                let pair = entry.pair
                let newBase = ImportNamingEngine.formattedBaseName(
                    sequenceNumber: idx + 1,
                    maxSequenceInFolder: max(1, totalPairs),
                    folderName: cleanFolderLabel,
                    originalBaseName: pair.baseName,
                    mode: effectiveMode,
                    zeroPad: zeroPadNumbers
                )
                stemMapping[pair.localPairKey.lowercased()] = newBase

                var pairChanged = false
                if let rawURL = pair.rawURL {
                    let ext = rawURL.pathExtension
                    let targetName = ext.isEmpty ? newBase : "\(newBase).\(ext)"
                    let finalURL = rawURL.deletingLastPathComponent().appendingPathComponent(targetName)
                    if rawURL.path != finalURL.path {
                        let tempURL = rawURL.deletingLastPathComponent()
                            .appendingPathComponent(".__fc_rename_\(UUID().uuidString)_\(targetName)")
                        try fm.moveItem(at: rawURL, to: tempURL)
                        stagingMoves.append((tempURL, finalURL))
                        pairChanged = true
                    }
                }
                if let jpegURL = pair.jpegURL {
                    let ext = jpegURL.pathExtension
                    let targetName = ext.isEmpty ? newBase : "\(newBase).\(ext)"
                    let finalURL = jpegURL.deletingLastPathComponent().appendingPathComponent(targetName)
                    if jpegURL.path != finalURL.path {
                        let tempURL = jpegURL.deletingLastPathComponent()
                            .appendingPathComponent(".__fc_rename_\(UUID().uuidString)_\(targetName)")
                        try fm.moveItem(at: jpegURL, to: tempURL)
                        stagingMoves.append((tempURL, finalURL))
                        pairChanged = true
                    }
                }
                if pairChanged { renamedPairCount += 1 }
            }

            // Phase 2 of two-step rename: commit temp files -> final targets
            for move in stagingMoves {
                var dest = move.finalURL
                if fm.fileExists(atPath: dest.path) {
                    dest = BatchExecutionEngine.uniqueDestinationURL(for: dest, avoidingLowercasedPaths: [])
                }
                try fm.moveItem(at: move.tempURL, to: dest)
            }

            // Rename matching exported files in FINAL/<newRel>/ and FINAL/<newRel>/misc/ if present
            if let finalDir = newFinalDir, fm.fileExists(atPath: finalDir.path) {
                renamedFinalFileCount += try renameMatchingFiles(
                    in: finalDir,
                    stemMapping: stemMapping,
                    fm: fm
                )
                let miscDir = finalDir.appendingPathComponent("misc", isDirectory: true)
                if fm.fileExists(atPath: miscDir.path) {
                    renamedFinalFileCount += try renameMatchingFiles(
                        in: miscDir,
                        stemMapping: stemMapping,
                        fm: fm
                    )
                }
            }

            // Remap `.cull_state.json` keys so all staged flags & confirmed Keep Both decisions survive
            if !existingState.decisions.isEmpty || !existingState.confirmedKeepBoth.isEmpty {
                var remappedDecisions: [String: CullFlag] = [:]
                for (pairID, flag) in existingState.decisions {
                    let oldLocal = PhotoPair.extractLocalKey(from: pairID).lowercased()
                    let newLocal = (stemMapping[oldLocal] ?? oldLocal).lowercased()
                    remappedDecisions[newLocal] = flag
                }
                var remappedConfirmed: Set<String> = []
                for pairID in existingState.confirmedKeepBoth {
                    let oldLocal = PhotoPair.extractLocalKey(from: pairID).lowercased()
                    let newLocal = (stemMapping[oldLocal] ?? oldLocal).lowercased()
                    remappedConfirmed.insert(newLocal)
                }
                try statePersistence.save(
                    decisions: remappedDecisions,
                    confirmedKeepBoth: remappedConfirmed,
                    in: newShootURL
                )
            }
        }

        return RenameShootFolderResult(
            oldRelativePath: oldRel,
            newRelativePath: newRel,
            newShootFolderURL: newShootURL,
            renamedEditingJPEGsFolder: didRenameJPEGs,
            renamedFinalFolder: didRenameFinal,
            renamedPairCount: renamedPairCount,
            renamedFinalFileCount: renamedFinalFileCount
        )
    }

    // MARK: - 2. Post-Import Merge Selected Shoot Folders

    public func mergeShootFolders(
        sourceFolders: [URL],
        mergedFolderName rawMergedName: String,
        editingRoot: URL,
        finalRoot: URL?,
        renumberChronologically: Bool,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool
    ) async throws -> MergeShootFoldersResult {
        try await withCheckedThrowingContinuation { continuation in
            BatchExecutionEngine.fileOperationsQueue.async {
                do {
                    let result = try autoreleasepool {
                        try self.mergeShootFoldersSync(
                            sourceFolders: sourceFolders,
                            mergedFolderName: rawMergedName,
                            editingRoot: editingRoot,
                            finalRoot: finalRoot,
                            renumberChronologically: renumberChronologically,
                            renameMode: renameMode,
                            zeroPadNumbers: zeroPadNumbers
                        )
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func mergeShootFoldersSync(
        sourceFolders rawSources: [URL],
        mergedFolderName rawMergedName: String,
        editingRoot: URL,
        finalRoot: URL?,
        renumberChronologically: Bool,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool
    ) throws -> MergeShootFoldersResult {
        let fm = FileManager.default
        let canonicalRoot = PathMirrorService.canonicalDirectoryURL(editingRoot)

        // Deduplicate canonical sources preserving deterministic natural order
        var seenPaths: Set<String> = []
        var sources: [URL] = []
        for url in rawSources {
            let c = PathMirrorService.canonicalDirectoryURL(url)
            guard !seenPaths.contains(c.path) else { continue }
            guard fm.fileExists(atPath: c.path) else {
                throw ShootFolderManagementError.sourceNotFound(c.lastPathComponent)
            }
            seenPaths.insert(c.path)
            sources.append(c)
        }
        guard sources.count >= 2 else {
            throw ShootFolderManagementError.needAtLeastTwoFoldersToMerge
        }

        let sanitizedLeaf = sanitizeLeafFolderName(rawMergedName)
        guard !sanitizedLeaf.isEmpty, sanitizedLeaf != ".", sanitizedLeaf != ".." else {
            throw ShootFolderManagementError.invalidFolderName("Enter a valid merged folder name.")
        }

        // Place merged folder in common parent if all sources share the same parent, otherwise directly in EDITING/
        let parentPaths = Set(sources.map { PathMirrorService.canonicalDirectoryURL($0.deletingLastPathComponent()).path })
        let targetParent: URL = parentPaths.count == 1
            ? sources[0].deletingLastPathComponent()
            : canonicalRoot

        if PathMirrorService.canonicalDirectoryURL(targetParent) == canonicalRoot
            && sanitizedLeaf.caseInsensitiveCompare(PathMirrorService.mirroredJPEGsRootName) == .orderedSame {
            throw ShootFolderManagementError.invalidFolderName("The folder name \"jpegs\" is reserved for FujiCull's mirrored JPEG tree.")
        }

        let targetEditingURL = PathMirrorService.canonicalDirectoryURL(
            targetParent.appendingPathComponent(sanitizedLeaf, isDirectory: true)
        )
        let targetRel = PathMirrorService.relativePath(from: canonicalRoot, to: targetEditingURL) ?? sanitizedLeaf

        // Reject collision if target folder exists and is NOT one of the selected source folders
        let sourceLowerPaths = Set(sources.map { $0.path.lowercased() })
        if fm.fileExists(atPath: targetEditingURL.path)
            && !sourceLowerPaths.contains(targetEditingURL.path.lowercased()) {
            throw ShootFolderManagementError.destinationAlreadyExists("EDITING/\(targetRel)")
        }

        let targetMirroredJPEGURL = try PathMirrorService.mirroredJPEGsDirectory(
            editingRoot: canonicalRoot,
            shootFolder: targetEditingURL
        )
        let sourceMirroredJPEGPaths = Set(
            sources.compactMap {
                PathMirrorService.resolveExistingMirroredJPEGsDirectory(editingRoot: canonicalRoot, shootFolder: $0)?.path.lowercased()
            }
        )
        if fm.fileExists(atPath: targetMirroredJPEGURL.path)
            && !sourceMirroredJPEGPaths.contains(targetMirroredJPEGURL.path.lowercased()) {
            throw ShootFolderManagementError.destinationAlreadyExists("EDITING/jpegs/\(targetRel)")
        }

        let targetFinalURL: URL? = finalRoot.flatMap { fRoot in
            try? PathMirrorService.mirroredFinalDirectory(
                editingRoot: canonicalRoot,
                finalRoot: fRoot,
                shootFolder: targetEditingURL
            )
        }
        let sourceFinalDirs: [URL: URL] = {
            guard let finalRoot else { return [:] }
            var map: [URL: URL] = [:]
            for src in sources {
                if let fDir = try? PathMirrorService.mirroredFinalDirectory(
                    editingRoot: canonicalRoot,
                    finalRoot: finalRoot,
                    shootFolder: src
                ), fm.fileExists(atPath: fDir.path) {
                    map[src] = PathMirrorService.canonicalDirectoryURL(fDir)
                }
            }
            return map
        }()
        if let targetFinalURL {
            let srcFinalLower = Set(sourceFinalDirs.values.map { $0.path.lowercased() })
            if fm.fileExists(atPath: targetFinalURL.path)
                && !srcFinalLower.contains(targetFinalURL.path.lowercased()) {
                throw ShootFolderManagementError.destinationAlreadyExists("FINAL/\(targetFinalURL.lastPathComponent)")
            }
        }

        // Collect all pairs, staged flags, confirmed Keep Both states, and capture timestamps across sources
        struct CollectedPair {
            let sourceFolder: URL
            let pair: PhotoPair
            let captureDate: Date
            let stagedFlag: CullFlag?
            let isConfirmedKeepBoth: Bool
        }

        var collected: [CollectedPair] = []
        for src in sources {
            let scanned = (try? scanner.scan(shootFolder: src, editingRoot: canonicalRoot)) ?? []
            let state = statePersistence.loadState(from: src, validPairs: scanned)
            for pair in scanned {
                let sampleURL = pair.jpegURL ?? pair.rawURL
                let date = sampleURL.map { extractCaptureDate(for: $0) } ?? Date.distantPast
                collected.append(
                    CollectedPair(
                        sourceFolder: src,
                        pair: pair,
                        captureDate: date,
                        stagedFlag: state.decisions[pair.id],
                        isConfirmedKeepBoth: state.confirmedKeepBoth.contains(pair.id)
                    )
                )
            }
        }

        // Sort chronologically ascending (EXIF capture date, natural filename tie-breaker)
        collected.sort { lhs, rhs in
            if lhs.captureDate != rhs.captureDate { return lhs.captureDate < rhs.captureDate }
            let cmp = lhs.pair.baseName.localizedStandardCompare(rhs.pair.baseName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.sourceFolder.path < rhs.sourceFolder.path
        }

        // Ensure target directories exist
        if !fm.fileExists(atPath: targetEditingURL.path) {
            try fm.createDirectory(at: targetEditingURL, withIntermediateDirectories: true)
        }
        let hasAnyJPEG = collected.contains { $0.pair.hasJPEG }
        if hasAnyJPEG && !fm.fileExists(atPath: targetMirroredJPEGURL.path) {
            try fm.createDirectory(at: targetMirroredJPEGURL, withIntermediateDirectories: true)
        }

        let effectiveMode: ImportRenameMode = (renameMode == .keepOriginal) ? .numberFirst : renameMode
        let cleanFolderLabel = PathMirrorService.strippingPassSuffix(fromFolderName: sanitizedLeaf)
        let totalPairs = collected.count

        // Per-source stem remap table (used to also remap matched FINAL/ filenames if renumbering)
        var stemMapBySource: [URL: [String: String]] = [:]
        var mergedDecisions: [String: CullFlag] = [:]
        var mergedConfirmed: Set<String> = []
        var reservedBaseNames: Set<String> = []

        var stagedRAWFinalMoves: [(tempURL: URL, finalURL: URL)] = []
        var stagedJPEGFinalMoves: [(tempURL: URL, finalURL: URL)] = []
        var movedRAWCount = 0
        var movedJPEGCount = 0

        for (idx, item) in collected.enumerated() {
            let newBaseName: String
            if renumberChronologically {
                newBaseName = ImportNamingEngine.formattedBaseName(
                    sequenceNumber: idx + 1,
                    maxSequenceInFolder: max(1, totalPairs),
                    folderName: cleanFolderLabel,
                    originalBaseName: item.pair.baseName,
                    mode: effectiveMode,
                    zeroPad: zeroPadNumbers
                )
            } else {
                var candidate = item.pair.baseName
                var suffix = 1
                while reservedBaseNames.contains(candidate.lowercased()) {
                    candidate = "\(item.pair.baseName)_\(suffix)"
                    suffix += 1
                }
                newBaseName = candidate
            }
            reservedBaseNames.insert(newBaseName.lowercased())
            stemMapBySource[item.sourceFolder, default: [:]][item.pair.localPairKey.lowercased()] = newBaseName

            if let flag = item.stagedFlag {
                mergedDecisions[newBaseName.lowercased()] = flag
            } else if item.isConfirmedKeepBoth {
                mergedConfirmed.insert(newBaseName.lowercased())
            }

            if let rawURL = item.pair.rawURL {
                let ext = rawURL.pathExtension
                let targetName = ext.isEmpty ? newBaseName : "\(newBaseName).\(ext)"
                let finalURL = targetEditingURL.appendingPathComponent(targetName)
                if PathMirrorService.canonicalDirectoryURL(rawURL).path != PathMirrorService.canonicalDirectoryURL(finalURL).path {
                    let tempURL = targetEditingURL.appendingPathComponent(".__fc_merge_\(UUID().uuidString)_\(targetName)")
                    try fm.moveItem(at: rawURL, to: tempURL)
                    stagedRAWFinalMoves.append((tempURL, finalURL))
                }
                movedRAWCount += 1
            }

            if let jpegURL = item.pair.jpegURL {
                let ext = jpegURL.pathExtension
                let targetName = ext.isEmpty ? newBaseName : "\(newBaseName).\(ext)"
                let finalURL = targetMirroredJPEGURL.appendingPathComponent(targetName)
                if PathMirrorService.canonicalDirectoryURL(jpegURL).path != PathMirrorService.canonicalDirectoryURL(finalURL).path {
                    let tempURL = targetMirroredJPEGURL.appendingPathComponent(".__fc_merge_\(UUID().uuidString)_\(targetName)")
                    try fm.moveItem(at: jpegURL, to: tempURL)
                    stagedJPEGFinalMoves.append((tempURL, finalURL))
                }
                movedJPEGCount += 1
            }
        }

        // Phase 2: move staged temps into final target names cleanly
        for move in stagedRAWFinalMoves {
            var dest = move.finalURL
            if fm.fileExists(atPath: dest.path) {
                dest = BatchExecutionEngine.uniqueDestinationURL(for: dest, avoidingLowercasedPaths: [])
            }
            try fm.moveItem(at: move.tempURL, to: dest)
        }
        for move in stagedJPEGFinalMoves {
            var dest = move.finalURL
            if fm.fileExists(atPath: dest.path) {
                dest = BatchExecutionEngine.uniqueDestinationURL(for: dest, avoidingLowercasedPaths: [])
            }
            try fm.moveItem(at: move.tempURL, to: dest)
        }

        // Move any exported FINAL/<source>/ and FINAL/<source>/misc/ files into FINAL/<merged>/
        var movedFinalCount = 0
        if let targetFinalURL, !sourceFinalDirs.isEmpty {
            let targetMiscURL = targetFinalURL.appendingPathComponent("misc", isDirectory: true)
            for src in sources {
                guard let srcFinal = sourceFinalDirs[src] else { continue }
                let stemMap = renumberChronologically ? (stemMapBySource[src] ?? [:]) : [:]

                if srcFinal.path != targetFinalURL.path {
                    if !fm.fileExists(atPath: targetFinalURL.path) {
                        try fm.createDirectory(at: targetFinalURL, withIntermediateDirectories: true)
                    }
                    movedFinalCount += try moveFilesFromDirectory(
                        srcFinal,
                        to: targetFinalURL,
                        stemMapping: stemMap,
                        fm: fm
                    )
                    let srcMisc = srcFinal.appendingPathComponent("misc", isDirectory: true)
                    if fm.fileExists(atPath: srcMisc.path) {
                        if !fm.fileExists(atPath: targetMiscURL.path) {
                            try fm.createDirectory(at: targetMiscURL, withIntermediateDirectories: true)
                        }
                        movedFinalCount += try moveFilesFromDirectory(
                            srcMisc,
                            to: targetMiscURL,
                            stemMapping: stemMap,
                            fm: fm
                        )
                    }
                } else if renumberChronologically && !stemMap.isEmpty {
                    movedFinalCount += try renameMatchingFiles(in: targetFinalURL, stemMapping: stemMap, fm: fm)
                    if fm.fileExists(atPath: targetMiscURL.path) {
                        movedFinalCount += try renameMatchingFiles(in: targetMiscURL, stemMapping: stemMap, fm: fm)
                    }
                }
            }
        }

        // Persist merged `.cull_state.json` atomically into target folder
        try statePersistence.save(
            decisions: mergedDecisions,
            confirmedKeepBoth: mergedConfirmed,
            in: targetEditingURL
        )

        // All moves succeeded — clean up ONLY empty non-target source folders across EDITING/, EDITING/jpegs/, and FINAL/
        var removedSources = 0
        let jpegsRoot = PathMirrorService.mirroredJPEGsRoot(for: canonicalRoot)

        for src in sources {
            if src.path != targetEditingURL.path {
                statePersistence.removeStateFile(in: src)
                if removeDirectoryIfEmpty(src, fm: fm) {
                    removedSources += 1
                }
            }

            if let srcJPEG = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
                editingRoot: canonicalRoot,
                shootFolder: src
            ), srcJPEG.path != targetMirroredJPEGURL.path {
                PathMirrorService.pruneEmptyMirroredJPEGsDirectories(
                    startingAt: srcJPEG,
                    jpegsRoot: jpegsRoot
                )
            }

            if let srcFinal = sourceFinalDirs[src],
               let targetFinalURL,
               srcFinal.path != targetFinalURL.path {
                let srcMisc = srcFinal.appendingPathComponent("misc", isDirectory: true)
                _ = removeDirectoryIfEmpty(srcMisc, fm: fm)
                _ = removeDirectoryIfEmpty(srcFinal, fm: fm)
            }
        }

        return MergeShootFoldersResult(
            mergedRelativePath: targetRel,
            mergedShootFolderURL: targetEditingURL,
            movedRAWCount: movedRAWCount,
            movedJPEGCount: movedJPEGCount,
            movedFinalCount: movedFinalCount,
            removedSourceFolderCount: removedSources
        )
    }

    // MARK: - Private File Helpers

    private func sanitizeLeafFolderName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0")
        return raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func moveDirectorySafely(
        from source: URL,
        to destination: URL,
        caseOnly: Bool,
        fm: FileManager
    ) throws {
        if caseOnly {
            let temp = source.deletingLastPathComponent()
                .appendingPathComponent(".__fc_case_rename_\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: source, to: temp)
            try fm.moveItem(at: temp, to: destination)
        } else {
            try fm.moveItem(at: source, to: destination)
        }
    }

    private func renameMatchingFiles(
        in directory: URL,
        stemMapping: [String: String],
        fm: FileManager
    ) throws -> Int {
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var staging: [(tempURL: URL, finalURL: URL)] = []
        for url in contents {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            guard vals?.isRegularFile == true, vals?.isDirectory != true else { continue }
            let oldStem = url.deletingPathExtension().lastPathComponent.lowercased()
            guard let newStem = stemMapping[oldStem] else { continue }
            let ext = url.pathExtension
            let targetName = ext.isEmpty ? newStem : "\(newStem).\(ext)"
            let finalURL = directory.appendingPathComponent(targetName)
            guard url.path != finalURL.path else { continue }
            let tempURL = directory.appendingPathComponent(".__fc_final_rename_\(UUID().uuidString)_\(targetName)")
            try fm.moveItem(at: url, to: tempURL)
            staging.append((tempURL, finalURL))
        }

        for move in staging {
            var dest = move.finalURL
            if fm.fileExists(atPath: dest.path) {
                dest = BatchExecutionEngine.uniqueDestinationURL(for: dest, avoidingLowercasedPaths: [])
            }
            try fm.moveItem(at: move.tempURL, to: dest)
        }
        return staging.count
    }

    private func moveFilesFromDirectory(
        _ sourceDir: URL,
        to destDir: URL,
        stemMapping: [String: String],
        fm: FileManager
    ) throws -> Int {
        guard let contents = try? fm.contentsOfDirectory(
            at: sourceDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var moved = 0
        for url in contents {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            guard vals?.isRegularFile == true, vals?.isDirectory != true else { continue }
            let oldStem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            let targetStem = stemMapping[oldStem.lowercased()] ?? oldStem
            let targetName = ext.isEmpty ? targetStem : "\(targetStem).\(ext)"
            var destURL = destDir.appendingPathComponent(targetName)
            if fm.fileExists(atPath: destURL.path) {
                destURL = BatchExecutionEngine.uniqueDestinationURL(for: destURL, avoidingLowercasedPaths: [])
            }
            try fm.moveItem(at: url, to: destURL)
            moved += 1
        }
        return moved
    }

    @discardableResult
    private func removeDirectoryIfEmpty(_ dir: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard let contents = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return false
        }
        let meaningful = contents.filter {
            let name = $0.lastPathComponent
            return name != ".DS_Store" && name != ".cull_state.json"
        }
        guard meaningful.isEmpty else { return false }
        for leftover in contents {
            if leftover.lastPathComponent == ".DS_Store" || leftover.lastPathComponent == ".cull_state.json" {
                try? fm.removeItem(at: leftover)
            }
        }
        do {
            try fm.removeItem(at: dir)
            return true
        } catch {
            return false
        }
    }

    private func extractCaptureDate(for url: URL) -> Date {
        if let capture = autoreleasepool(invoking: { metadataParser.parseCaptureDateFast(at: url) }) {
            return capture
        }
        let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return vals?.creationDate ?? vals?.contentModificationDate ?? Date.distantPast
    }
}
