import Foundation

/// A detected removable volume containing a `DCIM` directory.
public struct DetectedSDCard: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let volumeURL: URL
    public let dcimURL: URL

    public init(name: String, volumeURL: URL, dcimURL: URL) {
        self.id = volumeURL.standardizedFileURL.path
        self.name = name
        self.volumeURL = volumeURL
        self.dcimURL = dcimURL
    }
}

/// A paired RAW+JPEG (or single-file) photo discovered on an SD card or import source folder.
/// Video files are strictly excluded and never represented here.
public struct ImportPhotoItem: Identifiable, Hashable, Sendable {
    /// Deterministic key combining relative source folder and lowercased base filename.
    public let id: String
    public let baseName: String
    public let rawURL: URL?
    public let jpegURL: URL?
    public let captureDate: Date
    public let hasEXIFDate: Bool
    public let totalSizeBytes: Int64

    public init(
        id: String,
        baseName: String,
        rawURL: URL?,
        jpegURL: URL?,
        captureDate: Date,
        hasEXIFDate: Bool,
        totalSizeBytes: Int64
    ) {
        self.id = id
        self.baseName = baseName
        self.rawURL = rawURL
        self.jpegURL = jpegURL
        self.captureDate = captureDate
        self.hasEXIFDate = hasEXIFDate
        self.totalSizeBytes = totalSizeBytes
    }

    public var pairType: PairType {
        switch (rawURL != nil, jpegURL != nil) {
        case (true, true): return .paired
        case (true, false): return .rawOnly
        case (false, true): return .jpegOnly
        case (false, false): return .rawOnly
        }
    }

    public var thumbnailSourceURL: URL? {
        jpegURL ?? rawURL
    }

    public var allSourceURLs: [URL] {
        [rawURL, jpegURL].compactMap { $0 }
    }
}

public enum ImportDateFilterMode: String, CaseIterable, Identifiable, Sendable {
    case dateRoller
    case dateRange

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dateRoller: return "Date Roller"
        case .dateRange: return "Date Range"
        }
    }
}

public enum ImportRenameMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case numberFirst
    case folderNameFirst
    case keepOriginal

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .numberFirst: return "Number First (1 - Folder Name)"
        case .folderNameFirst: return "Folder Name First (Folder Name - 1)"
        case .keepOriginal: return "Keep Original Filename"
        }
    }

    public var shortTitle: String {
        switch self {
        case .numberFirst: return "Number First"
        case .folderNameFirst: return "Folder Name First"
        case .keepOriginal: return "Keep Original"
        }
    }
}

/// Chronological auto-renaming & sequence detection helpers for SD Card Imports.
public struct ImportNamingEngine: Sendable {
    public init() {}

    /// Sorts pairs chronologically by EXIF capture timestamp ascending,
    /// tie-breaking deterministically by original filename using natural sort (`localizedStandardCompare`).
    public static func sortChronologically(_ items: [ImportPhotoItem]) -> [ImportPhotoItem] {
        items.sorted { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            let cmp = lhs.baseName.localizedStandardCompare(rhs.baseName)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Scans existing image files in BOTH `rawDirectory` (`EDITING/<folderName>/`) and
    /// `jpegDirectory` (`EDITING/jpegs/<folderName>/`) to detect the highest existing leading or trailing
    /// sequence number so subsequent imports continue cleanly from `max + 1`.
    public static func highestExistingSequenceNumber(
        folderName: String,
        rawDirectory: URL,
        jpegDirectory: URL
    ) -> Int {
        var maxNum = 0
        let fm = FileManager.default
        let directories = [rawDirectory, jpegDirectory]

        for dir in directories {
            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for url in contents {
                guard SupportedMediaExtensions.isAllowedImageURL(url) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                if let seq = extractSequenceNumber(fromStem: stem, folderName: folderName) {
                    maxNum = max(maxNum, seq)
                }
            }
        }
        return maxNum
    }

    /// Extracts a sequence number from either `<num> - <folder>` or `<folder> - <num>` (with optional zero-padding).
    public static func extractSequenceNumber(fromStem stem: String, folderName: String) -> Int? {
        let trimmed = stem.trimmingCharacters(in: .whitespaces)
        // Leading pattern: e.g. "12 - 2026-12-10" or "012 - 2026-12-10 - London"
        if let range = trimmed.range(of: #"^(\d+)\s*-\s*(.+)$"#, options: .regularExpression) {
            let matched = String(trimmed[range])
            if let dashIdx = matched.firstIndex(of: "-") {
                let numPart = matched[..<dashIdx].trimmingCharacters(in: .whitespaces)
                let restPart = matched[matched.index(after: dashIdx)...].trimmingCharacters(in: .whitespaces)
                if restPart.caseInsensitiveCompare(folderName) == .orderedSame || !restPart.isEmpty,
                   let value = Int(numPart), value > 0 {
                    return value
                }
            }
        }

        // Trailing pattern: e.g. "2026-12-10 - 12" or "2026-12-10 - London - 012"
        if let range = trimmed.range(of: #"^(.+?)\s*-\s*(\d+)$"#, options: .regularExpression) {
            let matched = String(trimmed[range])
            if let dashIdx = matched.lastIndex(of: "-") {
                let prefixPart = matched[..<dashIdx].trimmingCharacters(in: .whitespaces)
                let numPart = matched[matched.index(after: dashIdx)...].trimmingCharacters(in: .whitespaces)
                if prefixPart.caseInsensitiveCompare(folderName) == .orderedSame || !prefixPart.isEmpty,
                   let value = Int(numPart), value > 0 {
                    return value
                }
            }
        }

        return nil
    }

    /// Returns true if at least one image stem in the folder follows FujiCull's chronological auto-naming pattern
    /// (`<num> - <folderName>` or `<folderName> - <num>`).
    public static func matchesAutoNamingPattern(stems: [String], folderName: String) -> Bool {
        let strippedFolder = PathMirrorService.strippingPassSuffix(fromFolderName: folderName)
        return stems.contains { stem in
            let trimmed = stem.trimmingCharacters(in: .whitespaces)
            if trimmed.range(of: #"^\d+\s*-\s*"#, options: .regularExpression) != nil {
                let rest = trimmed.replacingOccurrences(of: #"^\d+\s*-\s*"#, with: "", options: .regularExpression)
                if rest.caseInsensitiveCompare(folderName) == .orderedSame
                    || rest.caseInsensitiveCompare(strippedFolder) == .orderedSame {
                    return true
                }
            }
            if trimmed.range(of: #"\s*-\s*\d+$"#, options: .regularExpression) != nil {
                let prefix = trimmed.replacingOccurrences(of: #"\s*-\s*\d+$"#, with: "", options: .regularExpression)
                if prefix.caseInsensitiveCompare(folderName) == .orderedSame
                    || prefix.caseInsensitiveCompare(strippedFolder) == .orderedSame {
                    return true
                }
            }
            return false
        }
    }

    /// Formats the target base filename (without extension) for one imported pair.
    public static func formattedBaseName(
        sequenceNumber: Int,
        maxSequenceInFolder: Int,
        folderName: String,
        originalBaseName: String,
        mode: ImportRenameMode,
        zeroPad: Bool
    ) -> String {
        switch mode {
        case .keepOriginal:
            return originalBaseName
        case .numberFirst:
            let numStr = formatNumber(sequenceNumber, maxSequence: maxSequenceInFolder, zeroPad: zeroPad)
            return "\(numStr) - \(folderName)"
        case .folderNameFirst:
            let numStr = formatNumber(sequenceNumber, maxSequence: maxSequenceInFolder, zeroPad: zeroPad)
            return "\(folderName) - \(numStr)"
        }
    }

    public static func formatNumber(_ number: Int, maxSequence: Int, zeroPad: Bool) -> String {
        guard zeroPad else { return "\(number)" }
        let width = max(3, String(max(1, maxSequence)).count)
        return String(format: "%0*d", width, number)
    }

    /// Generates a concise live example filename reflecting the active naming settings.
    public static func previewExample(
        folderName: String,
        sampleCount: Int = 42,
        mode: ImportRenameMode,
        zeroPad: Bool
    ) -> String {
        let base = formattedBaseName(
            sequenceNumber: 1,
            maxSequenceInFolder: max(1, sampleCount),
            folderName: folderName,
            originalBaseName: "DSCF0332",
            mode: mode,
            zeroPad: zeroPad
        )
        return "\(base).RAF / .JPG"
    }
}

/// A discrete scrollable date window representing up to `spanDays` consecutive shooting days.
public struct ImportDateBucket: Identifiable, Hashable, Sendable {
    public let id: String
    public let startDayKey: String
    public let endDayKey: String
    public let displayLabel: String
    public let yearLabel: String
    public let itemCount: Int

    public init(
        startDayKey: String,
        endDayKey: String,
        displayLabel: String,
        yearLabel: String,
        itemCount: Int
    ) {
        self.id = "\(startDayKey)..\(endDayKey)"
        self.startDayKey = startDayKey
        self.endDayKey = endDayKey
        self.displayLabel = displayLabel
        self.yearLabel = yearLabel
        self.itemCount = itemCount
    }

    public func contains(dayKey: String) -> Bool {
        dayKey >= startDayKey && dayKey <= endDayKey
    }
}

/// Pure date-cutoff & group partitioning helpers for the SD Card Importer.
public struct ImportGroupingEngine: Sendable {
    public init() {}

    /// Parses a `YYYY-MM-DD` day key into a local-calendar midnight `Date`.
    public static func date(fromDayKey dayKey: String, calendar: Calendar = .current) -> Date? {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Groups chronologically sorted photos into discrete scrollable N-day buckets (e.g., 3-day chunks),
    /// starting each chunk on the next shooting day with photos so empty multi-week gaps are skipped cleanly.
    public static func buildScrollDateBuckets(
        for sortedItems: [ImportPhotoItem],
        cutoffHour: Int,
        spanDays: Int,
        calendar: Calendar = .current
    ) -> [ImportDateBucket] {
        guard !sortedItems.isEmpty else { return [] }
        let clampedSpan = max(1, min(spanDays, 30))

        // Count items per logical shooting day key in chronological order
        var dayOrder: [String] = []
        var countsByDay: [String: Int] = [:]
        for item in sortedItems {
            let key = shootingDayString(for: item.captureDate, cutoffHour: cutoffHour, calendar: calendar)
            if countsByDay[key] == nil {
                dayOrder.append(key)
            }
            countsByDay[key, default: 0] += 1
        }
        dayOrder.sort()

        let shortFormatter = DateFormatter()
        shortFormatter.locale = Locale(identifier: "en_US_POSIX")
        shortFormatter.dateFormat = "MMM d"

        let yearFormatter = DateFormatter()
        yearFormatter.locale = Locale(identifier: "en_US_POSIX")
        yearFormatter.dateFormat = "yyyy"

        var buckets: [ImportDateBucket] = []
        var idx = 0

        while idx < dayOrder.count {
            let startKey = dayOrder[idx]
            guard let startDate = date(fromDayKey: startKey, calendar: calendar) else {
                let count = countsByDay[startKey] ?? 0
                buckets.append(
                    ImportDateBucket(
                        startDayKey: startKey,
                        endDayKey: startKey,
                        displayLabel: startKey,
                        yearLabel: String(startKey.prefix(4)),
                        itemCount: count
                    )
                )
                idx += 1
                continue
            }

            let windowEndDate = calendar.date(byAdding: .day, value: clampedSpan - 1, to: startDate) ?? startDate
            let windowMaxKey = shootingDayString(for: windowEndDate, cutoffHour: 0, calendar: calendar)

            var actualEndKey = startKey
            var actualEndDate = startDate
            var totalItems = 0

            while idx < dayOrder.count && dayOrder[idx] <= windowMaxKey {
                let key = dayOrder[idx]
                actualEndKey = key
                if let d = date(fromDayKey: key, calendar: calendar) {
                    actualEndDate = d
                }
                totalItems += countsByDay[key] ?? 0
                idx += 1
            }

            let label: String
            if startKey == actualEndKey {
                label = shortFormatter.string(from: startDate)
            } else {
                label = "\(shortFormatter.string(from: startDate)) – \(shortFormatter.string(from: actualEndDate))"
            }

            buckets.append(
                ImportDateBucket(
                    startDayKey: startKey,
                    endDayKey: actualEndKey,
                    displayLabel: label,
                    yearLabel: yearFormatter.string(from: startDate),
                    itemCount: totalItems
                )
            )
        }

        return buckets
    }

    /// Computes the logical shooting day (`YYYY-MM-DD`) applying a late-night `cutoffHour` (default `4` = 4:00 AM)
    /// so shots taken past midnight (e.g., 01:30 AM) remain grouped with the previous night's shoot.
    public static func shootingDayString(
        for date: Date,
        cutoffHour: Int,
        calendar: Calendar = .current
    ) -> String {
        let clampedCutoff = min(max(cutoffHour, 0), 12)
        let shifted = date.addingTimeInterval(-TimeInterval(clampedCutoff) * 3600.0)
        let comps = calendar.dateComponents([.year, .month, .day], from: shifted)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Computes default split boundary indices (`1 ..< items.count`) where consecutive chronologically
    /// sorted photos transition to a different logical shooting day.
    public static func defaultSplitIndices(
        for sortedItems: [ImportPhotoItem],
        cutoffHour: Int,
        calendar: Calendar = .current
    ) -> [Int] {
        guard sortedItems.count >= 2 else { return [] }
        var splits: [Int] = []
        var prevDay = shootingDayString(for: sortedItems[0].captureDate, cutoffHour: cutoffHour, calendar: calendar)

        for idx in 1..<sortedItems.count {
            let day = shootingDayString(for: sortedItems[idx].captureDate, cutoffHour: cutoffHour, calendar: calendar)
            if day != prevDay {
                splits.append(idx)
                prevDay = day
            }
        }
        return splits
    }

    /// Sanitizes an optional user-entered description into a safe macOS folder name suffix.
    public static func sanitizeFolderDescription(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned
    }

    /// Builds resolved `ImportGroupSection` models from a sorted item array, split boundary indices,
    /// persistent group UUIDs, and custom descriptions, using compact multi-day date range formatting.
    public static func buildGroups(
        items: [ImportPhotoItem],
        splitIndices: [Int],
        descriptions: [String],
        groupIDs: [UUID] = [],
        cutoffHour: Int,
        calendar: Calendar = .current
    ) -> [ImportGroupSection] {
        guard !items.isEmpty else { return [] }

        let cleanSplits = Array(Set(splitIndices.filter { $0 > 0 && $0 < items.count })).sorted()
        var ranges: [Range<Int>] = []
        var start = 0
        for split in cleanSplits {
            ranges.append(start..<split)
            start = split
        }
        ranges.append(start..<items.count)

        return ranges.enumerated().map { groupIndex, range in
            let slice = Array(items[range])
            let firstDay = shootingDayString(for: slice[0].captureDate, cutoffHour: cutoffHour, calendar: calendar)
            let lastDay = shootingDayString(for: slice[slice.count - 1].captureDate, cutoffHour: cutoffHour, calendar: calendar)
            let dateLabel = ShootDateRangeFormatter.format(startDayKey: firstDay, endDayKey: lastDay)
            let rawDesc = groupIndex < descriptions.count ? descriptions[groupIndex] : ""
            let sanitized = sanitizeFolderDescription(rawDesc)
            let folderName = sanitized.isEmpty ? dateLabel : "\(dateLabel) - \(sanitized)"
            let persistentID = groupIndex < groupIDs.count ? groupIDs[groupIndex] : UUID()

            return ImportGroupSection(
                id: persistentID,
                groupIndex: groupIndex,
                startIndex: range.lowerBound,
                endIndex: range.upperBound,
                startDayKey: min(firstDay, lastDay),
                endDayKey: max(firstDay, lastDay),
                items: slice,
                dateRangeLabel: dateLabel,
                customDescription: rawDesc,
                computedFolderName: folderName
            )
        }
    }
}

public struct ImportGroupSection: Identifiable, Hashable, Sendable {
    /// Persistent UUID so SwiftUI never destroys or rebuilds a group's description `TextField` mid-edit.
    public let id: UUID
    public let groupIndex: Int
    public let startIndex: Int
    public let endIndex: Int
    public let startDayKey: String
    public let endDayKey: String
    public let items: [ImportPhotoItem]
    public let dateRangeLabel: String
    public let customDescription: String
    public let computedFolderName: String

    public init(
        id: UUID = UUID(),
        groupIndex: Int,
        startIndex: Int,
        endIndex: Int,
        startDayKey: String = "",
        endDayKey: String = "",
        items: [ImportPhotoItem],
        dateRangeLabel: String,
        customDescription: String,
        computedFolderName: String
    ) {
        self.id = id
        self.groupIndex = groupIndex
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.startDayKey = startDayKey
        self.endDayKey = endDayKey
        self.items = items
        self.dateRangeLabel = dateRangeLabel
        self.customDescription = customDescription
        self.computedFolderName = computedFolderName
    }

    public var totalFileCount: Int {
        items.reduce(0) { $0 + $1.allSourceURLs.count }
    }

    public var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.totalSizeBytes }
    }
}

public struct ImportCopyProgress: Sendable {
    public let completedFiles: Int
    public let totalFiles: Int
    public let currentFileName: String
    public let currentDestinationFolderName: String

    public var fraction: Double {
        guard totalFiles > 0 else { return 1.0 }
        return Double(completedFiles) / Double(totalFiles)
    }
}

public struct ImportedFolderSummary: Identifiable, Hashable, Sendable {
    public var id: String { folderURL.path }
    public let folderName: String
    public let folderURL: URL
    public let copiedFilesCount: Int
    public let skippedIdenticalCount: Int
}

public struct ImportCopyFailure: Identifiable, Sendable {
    public let id = UUID()
    public let fileName: String
    public let message: String
}

public struct ImportExecutionResult: Sendable {
    public let copiedFilesCount: Int
    public let skippedIdenticalCount: Int
    public let skippedConflictCount: Int
    public let importedFolders: [ImportedFolderSummary]
    public let failures: [ImportCopyFailure]
    /// Shots whose every file is now in the library.
    public let completedItemIDs: Set<String>
    /// True when the user stopped the import before it finished.
    public let wasCancelled: Bool

    public var allSucceeded: Bool {
        failures.isEmpty && skippedConflictCount == 0 && !wasCancelled
    }
}

/// Represents an import group whose date range overlaps one or more existing shoot folders in `EDITING/`.
public struct ImportOverlapMatch: Identifiable, Hashable, Sendable {
    public var id: UUID { group.id }
    public let group: ImportGroupSection
    public let overlappingExistingFolders: [ShootFolderSummary]

    public init(group: ImportGroupSection, overlappingExistingFolders: [ShootFolderSummary]) {
        self.group = group
        self.overlappingExistingFolders = overlappingExistingFolders
    }
}

/// Per-group user choice when an import group overlaps an existing shoot folder's date range.
public enum ImportOverlapChoice: Hashable, Sendable {
    case mergeIntoExisting(targetFolderURL: URL)
    case createSeparateFolder
}

/// Detects date-range overlaps between staged SD card import groups and existing `EDITING/` shoot folders.
public struct ImportOverlapDetector: Sendable {
    public init() {}

    public static func detectOverlaps(
        groups: [ImportGroupSection],
        editingRoot: URL,
        scanner: FolderScanner = FolderScanner()
    ) -> [ImportOverlapMatch] {
        let existingSummaries = scanner.listCandidateShootFolderSummaries(inside: editingRoot)
        guard !existingSummaries.isEmpty else { return [] }

        let parsedExisting: [(summary: ShootFolderSummary, parsed: ParsedShootFolderName)] = existingSummaries.compactMap { summary in
            guard let parsed = ShootDateRangeFormatter.parse(folderName: summary.url.lastPathComponent) else {
                return nil
            }
            return (summary, parsed)
        }
        guard !parsedExisting.isEmpty else { return [] }

        var matches: [ImportOverlapMatch] = []
        for group in groups {
            let startKey = group.startDayKey.isEmpty
                ? (ShootDateRangeFormatter.parse(folderName: group.dateRangeLabel)?.startDayKey ?? "")
                : group.startDayKey
            let endKey = group.endDayKey.isEmpty
                ? (ShootDateRangeFormatter.parse(folderName: group.dateRangeLabel)?.endDayKey ?? startKey)
                : group.endDayKey
            guard !startKey.isEmpty, !endKey.isEmpty else { continue }

            let overlapping = parsedExisting
                .filter { entry in
                    ShootDateRangeFormatter.rangesOverlap(
                        startA: startKey,
                        endA: endKey,
                        startB: entry.parsed.startDayKey,
                        endB: entry.parsed.endDayKey
                    )
                }
                .map(\.summary)

            if !overlapping.isEmpty {
                matches.append(ImportOverlapMatch(group: group, overlappingExistingFolders: overlapping))
            }
        }
        return matches
    }
}
