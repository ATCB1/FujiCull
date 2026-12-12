import Foundation

public enum SupportedMediaExtensions {
    /// Supported RAW extensions ordered by priority when resolving unlikely duplicate stems.
    public static let rawPriorityOrder: [String] = ["raf", "dng", "cr3", "cr2", "arw", "nef"]
    public static let rawExtensions: Set<String> = Set(rawPriorityOrder)

    /// Supported JPEG extensions ordered by priority.
    public static let jpegPriorityOrder: [String] = ["jpg", "jpeg"]
    public static let jpegExtensions: Set<String> = Set(jpegPriorityOrder)

    /// Strict case-insensitive allowlist of every supported image extension (RAW + JPEG).
    /// Non-image files (`.MOV`, `.MP4`, `.M4V`, `.AVI`, `.MTS`, `.THM`, `.XMP`, etc.) are never allowed.
    public static let allowedImageExtensions: Set<String> = rawExtensions.union(jpegExtensions)

    public static func isRAW(_ ext: String) -> Bool {
        rawExtensions.contains(ext.lowercased())
    }

    public static func isJPEG(_ ext: String) -> Bool {
        jpegExtensions.contains(ext.lowercased())
    }

    public static func isAllowedImageExtension(_ ext: String) -> Bool {
        guard !ext.isEmpty else { return false }
        return allowedImageExtensions.contains(ext.lowercased())
    }

    public static func isAllowedImageURL(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return false }
        return isAllowedImageExtension(url.pathExtension)
    }

    public static func rawPriority(for ext: String) -> Int {
        rawPriorityOrder.firstIndex(of: ext.lowercased()) ?? rawPriorityOrder.count
    }

    public static func jpegPriority(for ext: String) -> Int {
        jpegPriorityOrder.firstIndex(of: ext.lowercased()) ?? jpegPriorityOrder.count
    }
}

public enum PairType: String, Codable, Hashable, Sendable {
    case paired
    case rawOnly
    case jpegOnly

    public var badgeLabel: String {
        switch self {
        case .paired: return "R+J"
        case .rawOnly: return "RAW"
        case .jpegOnly: return "JPG"
        }
    }
}

public struct PhotoPair: Identifiable, Hashable, Sendable {
    /// Deterministic case-insensitive base filename key (e.g., "dscf1605").
    public let id: String

    /// Original display base filename without extension (e.g., "DSCF1605").
    public let baseName: String

    public let rawURL: URL?
    public let jpegURL: URL?

    public init(id: String, baseName: String, rawURL: URL?, jpegURL: URL?) {
        self.id = id
        self.baseName = baseName
        self.rawURL = rawURL
        self.jpegURL = jpegURL
    }

    public var hasRAW: Bool { rawURL != nil }
    public var hasJPEG: Bool { jpegURL != nil }

    public var pairType: PairType {
        switch (rawURL != nil, jpegURL != nil) {
        case (true, true): return .paired
        case (true, false): return .rawOnly
        case (false, true): return .jpegOnly
        case (false, false): return .rawOnly
        }
    }

    /// URL preferred for fast filmstrip thumbnail generation (JPEG first, falling back to RAW).
    public var thumbnailSourceURL: URL? {
        jpegURL ?? rawURL
    }

    public var allFileURLs: [URL] {
        [rawURL, jpegURL].compactMap { $0 }
    }

    public var rawExtensionLabel: String {
        rawURL?.pathExtension.uppercased() ?? "RAW"
    }

    public var jpegExtensionLabel: String {
        jpegURL?.pathExtension.uppercased() ?? "JPG"
    }
}
