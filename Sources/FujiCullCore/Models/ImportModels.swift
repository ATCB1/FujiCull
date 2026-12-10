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

/// Pure date-cutoff & group partitioning helpers for the SD Card Importer.
public struct ImportGroupingEngine: Sendable {
    public init() {}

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

    /// Builds resolved `ImportGroupSection` models from a sorted item array, split boundary indices, and custom descriptions.
    public static func buildGroups(
        items: [ImportPhotoItem],
        splitIndices: [Int],
        descriptions: [String],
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
            let dateLabel = (firstDay == lastDay) ? firstDay : "\(firstDay) to \(lastDay)"
            let rawDesc = groupIndex < descriptions.count ? descriptions[groupIndex] : ""
            let sanitized = sanitizeFolderDescription(rawDesc)
            let folderName = sanitized.isEmpty ? dateLabel : "\(dateLabel) - \(sanitized)"

            return ImportGroupSection(
                groupIndex: groupIndex,
                startIndex: range.lowerBound,
                endIndex: range.upperBound,
                items: slice,
                dateRangeLabel: dateLabel,
                customDescription: rawDesc,
                computedFolderName: folderName
            )
        }
    }
}

public struct ImportGroupSection: Identifiable, Hashable, Sendable {
    public var id: Int { groupIndex }
    public let groupIndex: Int
    public let startIndex: Int
    public let endIndex: Int
    public let items: [ImportPhotoItem]
    public let dateRangeLabel: String
    public let customDescription: String
    public let computedFolderName: String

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

    public var allSucceeded: Bool {
        failures.isEmpty && skippedConflictCount == 0
    }
}
