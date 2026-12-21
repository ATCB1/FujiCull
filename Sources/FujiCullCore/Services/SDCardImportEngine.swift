import Foundation

/// Safe **copy-only** SD card importer using the visible `EDITING/jpegs/` mirrored architecture,
/// chronological auto-renaming, and overlapping-date merge support.
///
/// Guarantees:
/// - Strict image-only extension allowlist (`raf`, `cr2`, `cr3`, `arw`, `nef`, `dng`, `jpg`, `jpeg`)
///   enforced at the copy stage as well as scanning — videos and sidecars are never copied.
/// - NEVER moves, trashes, or deletes any file on the SD card / source volume.
/// - Every copy is checked against the original before it appears under its real name (see `VerifiedCopy`).
/// - A RAW and JPEG pair always shares one name, and never takes a name that a different photo already uses.
/// - Copies RAWs into `EDITING/<folderName>/` and JPEGs into `EDITING/jpegs/<folderName>/`.
/// - Always creates the anchor folder `EDITING/<folderName>/` even for JPEG-only shoots.
/// - Supports merging overlapping import groups into existing shoot folders (inheriting custom descriptions,
///   extending compact date ranges across `EDITING/`, `EDITING/jpegs/`, and `FINAL/`, skipping exact duplicates,
///   and continuing chronological numbering from `maxExisting + 1`).
public struct SDCardImportEngine: Sendable {
    public init() {}

    public func executeCopyImport(
        groups: [ImportGroupSection],
        editingRoot: URL,
        finalRoot: URL? = nil,
        renameMode: ImportRenameMode = .numberFirst,
        zeroPadNumbers: Bool = false,
        appendSuffixOnDifferentConflict: Bool = false,
        overlapResolutions: [UUID: ImportOverlapChoice] = [:],
        cancellation: CancellationFlag = CancellationFlag(),
        onProgress: @escaping @Sendable (ImportCopyProgress) -> Void
    ) async -> ImportExecutionResult {
        let activity = FileOperationActivity.shared.begin("Importing photos")
        defer { activity.end() }
        return await withCheckedContinuation { continuation in
            BatchExecutionEngine.fileOperationsQueue.async {
                let result = autoreleasepool {
                    Self.executeCopyImportSync(
                        groups: groups,
                        editingRoot: editingRoot,
                        finalRoot: finalRoot,
                        renameMode: renameMode,
                        zeroPadNumbers: zeroPadNumbers,
                        appendSuffixOnDifferentConflict: appendSuffixOnDifferentConflict,
                        overlapResolutions: overlapResolutions,
                        cancellation: cancellation,
                        onProgress: onProgress
                    )
                }
                continuation.resume(returning: result)
            }
        }
    }

    private static func executeCopyImportSync(
        groups: [ImportGroupSection],
        editingRoot: URL,
        finalRoot: URL?,
        renameMode: ImportRenameMode,
        zeroPadNumbers: Bool,
        appendSuffixOnDifferentConflict: Bool,
        overlapResolutions: [UUID: ImportOverlapChoice],
        cancellation: CancellationFlag,
        onProgress: @escaping @Sendable (ImportCopyProgress) -> Void
    ) -> ImportExecutionResult {
        let fm = FileManager.default
        let canonicalEditing = PathMirrorService.canonicalDirectoryURL(editingRoot)
        let mirroredJPEGsRoot = PathMirrorService.mirroredJPEGsRoot(for: canonicalEditing)

        // Count ONLY strictly allowlisted image files across all groups
        let totalFiles = groups.reduce(0) { acc, group in
            acc + group.items.reduce(0) { inner, item in
                inner + item.allSourceURLs.filter { SupportedMediaExtensions.isAllowedImageURL($0) }.count
            }
        }

        var completedFiles = 0
        var totalCopied = 0
        var totalSkippedIdentical = 0
        var totalSkippedConflict = 0
        var folderSummaries: [ImportedFolderSummary] = []
        var failures: [ImportCopyFailure] = []
        var completedItemIDs: Set<String> = []
        /// Set once nothing further can be copied, e.g. the card was pulled out or the disk is full.
        var hasStopped = false

        // If two groups merge into the same existing folder and the first group extends its date-range folder name,
        // track the redirected folder URL so the second group targets the already-renamed folder cleanly.
        var redirectedFolderURLs: [URL: URL] = [:]

        for group in groups where !hasStopped && !cancellation.isCancelled {
            let choice = overlapResolutions[group.id]
            let rawDestDir: URL
            let jpegDestDir: URL
            let folderDisplayName: String
            let namingFolderLabel: String

            switch choice {
            case .mergeIntoExisting(let originalTarget):
                let canonicalTarget = redirectedFolderURLs[PathMirrorService.canonicalDirectoryURL(originalTarget)]
                    ?? PathMirrorService.canonicalDirectoryURL(originalTarget)

                let resolvedMerged = resolveAndExtendMergedTarget(
                    existingFolder: canonicalTarget,
                    incomingGroup: group,
                    editingRoot: canonicalEditing,
                    finalRoot: finalRoot,
                    fm: fm
                )
                if resolvedMerged.url != canonicalTarget {
                    redirectedFolderURLs[PathMirrorService.canonicalDirectoryURL(originalTarget)] = resolvedMerged.url
                    redirectedFolderURLs[canonicalTarget] = resolvedMerged.url
                }
                rawDestDir = resolvedMerged.url
                folderDisplayName = resolvedMerged.relativePath
                namingFolderLabel = PathMirrorService.strippingPassSuffix(fromFolderName: rawDestDir.lastPathComponent)
                jpegDestDir = (try? PathMirrorService.mirroredJPEGsDirectory(
                    editingRoot: canonicalEditing,
                    shootFolder: rawDestDir
                )) ?? mirroredJPEGsRoot.appendingPathComponent(folderDisplayName, isDirectory: true)

            case .createSeparateFolder:
                let uniqueName = uniqueSeparateFolderName(
                    baseName: group.computedFolderName,
                    in: canonicalEditing,
                    fm: fm
                )
                rawDestDir = canonicalEditing.appendingPathComponent(uniqueName, isDirectory: true)
                jpegDestDir = mirroredJPEGsRoot.appendingPathComponent(uniqueName, isDirectory: true)
                folderDisplayName = uniqueName
                namingFolderLabel = uniqueName

            case nil:
                let folderName = group.computedFolderName
                rawDestDir = canonicalEditing.appendingPathComponent(folderName, isDirectory: true)
                jpegDestDir = mirroredJPEGsRoot.appendingPathComponent(folderName, isDirectory: true)
                folderDisplayName = folderName
                namingFolderLabel = PathMirrorService.strippingPassSuffix(fromFolderName: folderName)
            }

            var groupCopied = 0
            var groupSkippedIdentical = 0

            let foldersToRemoveIfUnused = [jpegDestDir, rawDestDir].filter { !fm.fileExists(atPath: $0.path) }
            // `rmdir` only ever removes a folder that is completely empty.
            defer { foldersToRemoveIfUnused.forEach { rmdir($0.path) } }

            // Always create the anchor shoot folder inside EDITING/ (even for JPEG-only shoots!)
            do {
                if !fm.fileExists(atPath: rawDestDir.path) {
                    try fm.createDirectory(at: rawDestDir, withIntermediateDirectories: true)
                }
            } catch {
                failures.append(
                    ImportCopyFailure(
                        fileName: folderDisplayName,
                        message: "Could not create destination folder: \(error.localizedDescription)"
                    )
                )
                completedFiles += group.items.reduce(0) { $0 + $1.allSourceURLs.filter { SupportedMediaExtensions.isAllowedImageURL($0) }.count }
                continue
            }

            // Chronological sort within the group (EXIF timestamp ascending, natural filename tie-breaker)
            let sortedItems = ImportNamingEngine.sortChronologically(group.items)

            // Check if this group contains any allowlisted JPEGs before creating EDITING/jpegs/<folderName>/
            let hasAnyJPEG = sortedItems.contains { item in
                if let j = item.jpegURL { return SupportedMediaExtensions.isAllowedImageURL(j) }
                return false
            }
            if hasAnyJPEG && !fm.fileExists(atPath: jpegDestDir.path) {
                do {
                    try fm.createDirectory(at: jpegDestDir, withIntermediateDirectories: true)
                } catch {
                    failures.append(
                        ImportCopyFailure(
                            fileName: "jpegs/\(folderDisplayName)",
                            message: "Could not create mirrored JPEG folder: \(error.localizedDescription)"
                        )
                    )
                    completedFiles += sortedItems.reduce(0) { $0 + $1.allSourceURLs.filter { SupportedMediaExtensions.isAllowedImageURL($0) }.count }
                    continue
                }
            }

            VerifiedCopy.removeLeftovers(in: rawDestDir)
            VerifiedCopy.removeLeftovers(in: jpegDestDir)
            let rawIndex = ImportDestinationIndex(folder: rawDestDir)
            let jpegIndex = ImportDestinationIndex(folder: jpegDestDir)

            // Determine starting sequence number when appending/merging into an existing folder
            let highestExisting = ImportNamingEngine.highestExistingSequenceNumber(
                folderName: namingFolderLabel,
                rawDirectory: rawDestDir,
                jpegDirectory: jpegDestDir
            )
            var nextSequence = highestExisting + 1
            let maxPossibleSequence = highestExisting + sortedItems.count

            for item in sortedItems {
                // Enforce strict allowlist on both RAW and JPEG URLs at the copy stage
                let validRAW = item.rawURL.flatMap { SupportedMediaExtensions.isAllowedImageURL($0) && SupportedMediaExtensions.isRAW($0.pathExtension) ? $0 : nil }
                let validJPEG = item.jpegURL.flatMap { SupportedMediaExtensions.isAllowedImageURL($0) && SupportedMediaExtensions.isJPEG($0.pathExtension) ? $0 : nil }
                guard validRAW != nil || validJPEG != nil else { continue }

                // Between shots is the only safe place to stop: it never leaves a RAW without its JPEG.
                if hasStopped || cancellation.isCancelled { break }

                // Look for exact duplicates BEFORE consuming a sequence number so re-importing never creates gaps.
                let existingRAW = validRAW.flatMap(rawIndex.match)
                let existingJPEG = validJPEG.flatMap(jpegIndex.match)
                let alreadyPresentCount = (existingRAW == nil ? 0 : 1) + (existingJPEG == nil ? 0 : 1)
                totalSkippedIdentical += alreadyPresentCount
                groupSkippedIdentical += alreadyPresentCount
                completedFiles += alreadyPresentCount

                let missingHalves: [(source: URL, folder: URL, index: ImportDestinationIndex)] = [
                    existingRAW == nil ? validRAW.map { ($0, rawDestDir, rawIndex) } : nil,
                    existingJPEG == nil ? validJPEG.map { ($0, jpegDestDir, jpegIndex) } : nil
                ].compactMap { $0 }
                guard !missingHalves.isEmpty else {
                    completedItemIDs.insert(item.id)
                    continue
                }

                // Assign ONE shared base filename for the entire pair so RAW + JPEG pairing stays 100% intact
                var assignedBaseName: String
                if let existing = existingRAW ?? existingJPEG {
                    // Half the pair is here already, so the other half has to join it under the same name.
                    assignedBaseName = existing.deletingPathExtension().lastPathComponent
                } else if renameMode == .keepOriginal {
                    assignedBaseName = item.baseName
                } else {
                    assignedBaseName = ImportNamingEngine.formattedBaseName(
                        sequenceNumber: nextSequence,
                        maxSequenceInFolder: maxPossibleSequence,
                        folderName: namingFolderLabel,
                        originalBaseName: item.baseName,
                        mode: renameMode,
                        zeroPad: zeroPadNumbers
                    )
                    nextSequence += 1
                }

                // A name used by a different photo is off limits to both halves; sharing it would pair unrelated photos.
                func isTaken(_ name: String) -> Bool {
                    (rawIndex.files(named: name) + jpegIndex.files(named: name))
                        .contains { $0 != existingRAW && $0 != existingJPEG }
                }
                if isTaken(assignedBaseName) {
                    guard appendSuffixOnDifferentConflict else {
                        totalSkippedConflict += missingHalves.count
                        completedFiles += missingHalves.count
                        failures.append(
                            ImportCopyFailure(
                                fileName: missingHalves.map(\.source.lastPathComponent).joined(separator: " + "),
                                message: "A different photo named \"\(assignedBaseName)\" already exists in \(folderDisplayName) — skipped to prevent overwrite."
                            )
                        )
                        continue
                    }
                    let original = assignedBaseName
                    assignedBaseName = (1...).lazy.map { "\(original)_\($0)" }.first { !isTaken($0) } ?? original
                }

                var copiedEveryHalf = true
                for half in missingHalves {
                    onProgress(
                        ImportCopyProgress(
                            completedFiles: completedFiles,
                            totalFiles: totalFiles,
                            currentFileName: half.source.lastPathComponent,
                            currentDestinationFolderName: folderDisplayName
                        )
                    )

                    let target = half.folder.appendingPathComponent("\(assignedBaseName).\(half.source.pathExtension)")
                    do {
                        // Strictly COPY-ONLY: never move or delete any file on the source SD card!
                        let digest = try VerifiedCopy.copy(half.source, to: target)
                        let size = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        half.index.add(target, size: size, digest: digest)
                        totalCopied += 1
                        groupCopied += 1
                        completedFiles += 1
                    } catch {
                        copiedEveryHalf = false
                        if let reason = reasonToStop(after: error, copying: half.source) {
                            failures.append(ImportCopyFailure(fileName: "Import stopped", message: reason))
                            hasStopped = true
                            break
                        }
                        completedFiles += 1
                        failures.append(
                            ImportCopyFailure(
                                fileName: half.source.lastPathComponent,
                                message: error.localizedDescription
                            )
                        )
                    }
                }
                if copiedEveryHalf { completedItemIDs.insert(item.id) }
            }

            if groupCopied > 0 || groupSkippedIdentical > 0 {
                folderSummaries.append(
                    ImportedFolderSummary(
                        folderName: folderDisplayName,
                        folderURL: rawDestDir,
                        copiedFilesCount: groupCopied,
                        skippedIdenticalCount: groupSkippedIdentical
                    )
                )
            }
        }

        return ImportExecutionResult(
            copiedFilesCount: totalCopied,
            skippedIdenticalCount: totalSkippedIdentical,
            skippedConflictCount: totalSkippedConflict,
            importedFolders: folderSummaries,
            failures: failures,
            completedItemIDs: completedItemIDs,
            wasCancelled: cancellation.isCancelled && completedFiles < totalFiles
        )
    }

    /// Explains why no more photos can be copied after `error`, or returns `nil` if only this photo is affected.
    private static func reasonToStop(after error: Error, copying source: URL) -> String? {
        if !FileManager.default.fileExists(atPath: source.deletingLastPathComponent().path) {
            return "The card or source folder was disconnected. Photos copied before that are safe; reconnect it and import again to get the rest."
        }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        let isDiskFull = [error as NSError, underlying].compactMap { $0 }.contains {
            ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC))
                || ($0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileWriteOutOfSpace.rawValue)
        }
        return isDiskFull
            ? "Your Mac ran out of space. Photos copied before that are safe; free some space and import again to get the rest."
            : nil
    }

    /// How many more bytes are needed to import `byteCount` of photos from `source`, or `nil` if they fit.
    /// Counts space macOS can free by itself, as Finder does.
    public static func spaceShortfall(forImporting byteCount: Int64, from source: URL?, into editingRoot: URL) -> Int64? {
        let volume = try? editingRoot.resourceValues(forKeys: [.volumeIdentifierKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeSupportsFileCloningKey])
        let sourceVolume = try? source?.resourceValues(forKeys: [.volumeIdentifierKey])
        let isSameVolume = volume?.volumeIdentifier.flatMap { id in sourceVolume?.volumeIdentifier.map(id.isEqual) } ?? false
        // Copies within one volume that supports cloning take no extra space.
        if isSameVolume && volume?.volumeSupportsFileCloning == true { return nil }

        // External drives report 0 for "important usage", so fall back to the plain figure there.
        let important = volume?.volumeAvailableCapacityForImportantUsage ?? 0
        guard let available = important > 0 ? important : volume?.volumeAvailableCapacity.map(Int64.init) else { return nil }
        let headroom: Int64 = 1_000_000_000
        let shortfall = byteCount + headroom - available
        return shortfall > 0 ? shortfall : nil
    }

    // MARK: - Overlap Merge Helpers

    /// When merging an incoming import group into an existing folder, checks if the incoming group's dates
    /// extend earlier or later than the existing folder's parsed date range. If so, updates the folder name's
    /// compact date range cleanly across `EDITING/`, `EDITING/jpegs/`, and `FINAL/` while preserving its custom description.
    private static func resolveAndExtendMergedTarget(
        existingFolder: URL,
        incomingGroup: ImportGroupSection,
        editingRoot: URL,
        finalRoot: URL?,
        fm: FileManager
    ) -> (url: URL, relativePath: String) {
        let canonicalExisting = PathMirrorService.canonicalDirectoryURL(existingFolder)
        let currentRel = PathMirrorService.relativePath(from: editingRoot, to: canonicalExisting)
            ?? canonicalExisting.lastPathComponent

        guard let parsed = ShootDateRangeFormatter.parse(folderName: canonicalExisting.lastPathComponent) else {
            return (canonicalExisting, currentRel)
        }

        let incomingStart = incomingGroup.startDayKey.isEmpty
            ? (ShootDateRangeFormatter.parse(folderName: incomingGroup.dateRangeLabel)?.startDayKey ?? parsed.startDayKey)
            : incomingGroup.startDayKey
        let incomingEnd = incomingGroup.endDayKey.isEmpty
            ? (ShootDateRangeFormatter.parse(folderName: incomingGroup.dateRangeLabel)?.endDayKey ?? parsed.endDayKey)
            : incomingGroup.endDayKey

        let newStart = min(parsed.startDayKey, incomingStart)
        let newEnd = max(parsed.endDayKey, incomingEnd)

        guard newStart != parsed.startDayKey || newEnd != parsed.endDayKey else {
            return (canonicalExisting, currentRel)
        }

        let extendedLeafName = ShootDateRangeFormatter.buildFolderName(
            startDayKey: newStart,
            endDayKey: newEnd,
            customDescription: parsed.customDescription,
            passCount: parsed.passCount
        )
        let extendedEditingURL = PathMirrorService.canonicalDirectoryURL(
            canonicalExisting.deletingLastPathComponent().appendingPathComponent(extendedLeafName, isDirectory: true)
        )

        guard extendedEditingURL.path != canonicalExisting.path,
              !fm.fileExists(atPath: extendedEditingURL.path) else {
            return (canonicalExisting, currentRel)
        }

        // Pre-check mirrored EDITING/jpegs/ & FINAL/ targets so we never leave trees out of sync
        let oldJPEG = PathMirrorService.resolveExistingMirroredJPEGsDirectory(
            editingRoot: editingRoot,
            shootFolder: canonicalExisting
        )
        let newJPEG = try? PathMirrorService.mirroredJPEGsDirectory(
            editingRoot: editingRoot,
            shootFolder: extendedEditingURL
        )
        if let oldJPEG, let newJPEG, oldJPEG.path != newJPEG.path, fm.fileExists(atPath: newJPEG.path) {
            return (canonicalExisting, currentRel)
        }

        let oldFinal: URL? = finalRoot.flatMap { fRoot in
            guard let dir = try? PathMirrorService.mirroredFinalDirectory(
                editingRoot: editingRoot,
                finalRoot: fRoot,
                shootFolder: canonicalExisting
            ), fm.fileExists(atPath: dir.path) else {
                return nil
            }
            return dir
        }
        let newFinal: URL? = finalRoot.flatMap { fRoot in
            try? PathMirrorService.mirroredFinalDirectory(
                editingRoot: editingRoot,
                finalRoot: fRoot,
                shootFolder: extendedEditingURL
            )
        }
        if let oldFinal, let newFinal, oldFinal.path != newFinal.path, fm.fileExists(atPath: newFinal.path) {
            return (canonicalExisting, currentRel)
        }

        let moves = MoveTransaction(fm: fm)
        do {
            try moves.move(from: canonicalExisting, to: extendedEditingURL)

            if let oldJPEG, let newJPEG, oldJPEG.path != newJPEG.path {
                let parent = newJPEG.deletingLastPathComponent()
                if !fm.fileExists(atPath: parent.path) {
                    try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                try moves.move(from: oldJPEG, to: newJPEG)
            }

            if let oldFinal, let newFinal, oldFinal.path != newFinal.path {
                let parent = newFinal.deletingLastPathComponent()
                if !fm.fileExists(atPath: parent.path) {
                    try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                try moves.move(from: oldFinal, to: newFinal)
            }

            let newRel = PathMirrorService.relativePath(from: editingRoot, to: extendedEditingURL) ?? extendedLeafName
            return (extendedEditingURL, newRel)
        } catch {
            moves.rollBack()
            return (canonicalExisting, currentRel)
        }
    }

    private static func uniqueSeparateFolderName(
        baseName: String,
        in directory: URL,
        fm: FileManager
    ) -> String {
        let initial = directory.appendingPathComponent(baseName, isDirectory: true)
        if !fm.fileExists(atPath: initial.path) {
            return baseName
        }
        var counter = 2
        while counter < 10_000 {
            let candidate = "\(baseName) (\(counter))"
            let url = directory.appendingPathComponent(candidate, isDirectory: true)
            if !fm.fileExists(atPath: url.path) {
                return candidate
            }
            counter += 1
        }
        return "\(baseName) (\(UUID().uuidString.prefix(6)))"
    }
}
