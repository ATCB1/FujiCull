import Foundation

public struct LibraryPhotoItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let fileName: String
    public let baseName: String
    public let shootFolderLabel: String
    public let isMisc: Bool
    public let captureDate: Date
    public let dayKey: String
    public let fileSizeBytes: Int64

    public init(
        url: URL,
        shootFolderLabel: String,
        isMisc: Bool,
        captureDate: Date,
        dayKey: String,
        fileSizeBytes: Int64
    ) {
        self.id = url.standardizedFileURL.path
        self.url = url
        self.fileName = url.lastPathComponent
        self.baseName = url.deletingPathExtension().lastPathComponent
        self.shootFolderLabel = shootFolderLabel
        self.isMisc = isMisc
        self.captureDate = captureDate
        self.dayKey = dayKey
        self.fileSizeBytes = fileSizeBytes
    }

    public var imageRole: ImageRole {
        SupportedMediaExtensions.isRAW(url.pathExtension) ? .raw : .jpeg
    }
}

public enum LibraryMiscFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case finalOnly
    case miscOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .finalOnly: return "Final Only"
        case .miscOnly: return "Misc Only"
        }
    }

    public func matches(isMisc: Bool) -> Bool {
        switch self {
        case .all: return true
        case .finalOnly: return !isMisc
        case .miscOnly: return isMisc
        }
    }
}

public enum LibraryDatePreset: String, CaseIterable, Identifiable, Sendable {
    case allTime
    case last7Days
    case last30Days
    case thisMonth
    case thisYear
    case customRange

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .allTime: return "All Time"
        case .last7Days: return "Last 7 Days"
        case .last30Days: return "Last 30 Days"
        case .thisMonth: return "This Month"
        case .thisYear: return "This Year"
        case .customRange: return "Custom Range"
        }
    }
}

public struct LibraryDateSection: Identifiable, Sendable {
    public var id: String { dayKey }
    public let dayKey: String
    public let displayTitle: String
    public let shootNames: [String]
    public let items: [LibraryPhotoItem]

    public init(dayKey: String, displayTitle: String, shootNames: [String], items: [LibraryPhotoItem]) {
        self.dayKey = dayKey
        self.displayTitle = displayTitle
        self.shootNames = shootNames
        self.items = items
    }
}
