import Foundation
import SwiftUI

/// Staged culling decision stored in memory and `.cull_state.json`.
/// Each shot holds at most one decision, so `keepJPEGMisc` and `keepRAWMisc` are mutually exclusive.
/// Never modifies files on disk until the user confirms Review & Execute.
public enum CullFlag: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case keepRAW
    case keepJPEG
    case keepBoth
    case discard
    case keepJPEGMisc
    case keepRAWMisc

    public var id: String { rawValue }

    public var shortcutKey: String {
        switch self {
        case .keepRAW: return "1"
        case .keepJPEG: return "2"
        case .keepBoth: return "3"
        case .discard: return "4"
        case .keepJPEGMisc: return "5"
        case .keepRAWMisc: return "6"
        }
    }

    public var title: String {
        switch self {
        case .keepRAW: return "Keep RAW Only"
        case .keepJPEG: return "Keep JPEG Final"
        case .keepBoth: return "Keep Both"
        case .discard: return "Discard Shot"
        case .keepJPEGMisc: return "Keep JPEG Misc"
        case .keepRAWMisc: return "Keep RAW Misc"
        }
    }

    public var shortLabel: String {
        switch self {
        case .keepRAW: return "RAW"
        case .keepJPEG: return "FINAL"
        case .keepBoth: return "BOTH"
        case .discard: return "TRASH"
        case .keepJPEGMisc: return "J·MISC"
        case .keepRAWMisc: return "R·MISC"
        }
    }

    public var filterLabel: String {
        switch self {
        case .keepRAW: return "Keep RAW"
        case .keepJPEG: return "Keep JPEG Final"
        case .keepBoth: return "Keep Both"
        case .discard: return "Discard"
        case .keepJPEGMisc: return "Keep JPEG Misc"
        case .keepRAWMisc: return "Keep RAW Misc"
        }
    }

    public var symbolName: String {
        switch self {
        case .keepRAW: return "camera.aperture"
        case .keepJPEG: return "photo"
        case .keepBoth: return "square.stack.3d.up"
        case .discard: return "trash"
        case .keepJPEGMisc: return "tray.and.arrow.down"
        case .keepRAWMisc: return "wand.and.stars.inverse"
        }
    }

    public var actionDescription: String {
        switch self {
        case .keepRAW: return "Keep RAW in editing folder; move JPEG to Trash"
        case .keepJPEG: return "Move JPEG to FINAL/<relativePath>/; move RAW to Trash"
        case .keepBoth: return "Keep RAW in editing folder and JPEG in EDITING/jpegs/<relativePath>/"
        case .discard: return "Move both RAW and JPEG to Trash"
        case .keepJPEGMisc: return "Export JPEG (≤4 MB untouched or smart-compressed 3–4 MB) to FINAL/<relativePath>/misc/; move RAW to Trash"
        case .keepRAWMisc: return "Convert RAW via CIRAWFilter to a 3–4 MB JPEG in FINAL/<relativePath>/misc/; move original RAW (and JPEG if present) to Trash"
        }
    }

    /// Accent color used strictly for filmstrip/gallery borders and compact status badges.
    public var badgeColor: Color {
        switch self {
        case .keepRAW: return Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0)     // Blue
        case .keepJPEG: return Color(red: 34.0 / 255.0, green: 197.0 / 255.0, blue: 94.0 / 255.0)     // Green
        case .keepBoth: return Color(red: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0)    // Amber
        case .discard: return Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0)       // Red
        case .keepJPEGMisc: return Color(red: 20.0 / 255.0, green: 184.0 / 255.0, blue: 166.0 / 255.0) // Teal
        case .keepRAWMisc: return Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0)  // Violet
        }
    }

    /// Validates whether this flag is legal for the given `PhotoPair` (handles RAW-only and JPEG-only items).
    public func isValid(for pair: PhotoPair) -> Bool {
        switch self {
        case .keepRAW, .keepRAWMisc:
            return pair.hasRAW
        case .keepJPEG, .keepJPEGMisc:
            return pair.hasJPEG
        case .keepBoth:
            return pair.hasRAW && pair.hasJPEG
        case .discard:
            return pair.hasRAW || pair.hasJPEG
        }
    }

    /// Explains why a flag cannot be applied to a single-file item.
    public func incompatibilityReason(for pair: PhotoPair) -> String? {
        guard !isValid(for: pair) else { return nil }
        switch self {
        case .keepRAW:
            return "Keep RAW Only is unavailable: no RAW file exists for \(pair.baseName)."
        case .keepRAWMisc:
            return "Keep RAW Misc is unavailable: no RAW file exists for \(pair.baseName)."
        case .keepJPEG:
            return "Keep JPEG Final is unavailable: no JPEG file exists for \(pair.baseName)."
        case .keepJPEGMisc:
            return "Keep JPEG Misc is unavailable: no JPEG file exists for \(pair.baseName)."
        case .keepBoth:
            if !pair.hasRAW {
                return "Keep Both is unavailable: no RAW file exists for \(pair.baseName)."
            }
            return "Keep Both is unavailable: no JPEG file exists for \(pair.baseName)."
        case .discard:
            return "No files exist for \(pair.baseName)."
        }
    }
}

public enum FilmstripFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unreviewed
    case keepRAW
    case keepJPEG
    case keepJPEGMisc
    case keepRAWMisc
    case keepBoth
    case discard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .unreviewed: return "Unreviewed"
        case .keepRAW: return "Keep RAW"
        case .keepJPEG: return "JPEG Final"
        case .keepJPEGMisc: return "JPEG Misc"
        case .keepRAWMisc: return "RAW Misc"
        case .keepBoth: return "Keep Both"
        case .discard: return "Discard"
        }
    }

    public var associatedFlag: CullFlag? {
        switch self {
        case .all, .unreviewed: return nil
        case .keepRAW: return .keepRAW
        case .keepJPEG: return .keepJPEG
        case .keepJPEGMisc: return .keepJPEGMisc
        case .keepRAWMisc: return .keepRAWMisc
        case .keepBoth: return .keepBoth
        case .discard: return .discard
        }
    }

    public func matches(flag: CullFlag?) -> Bool {
        switch self {
        case .all: return true
        case .unreviewed: return flag == nil
        case .keepRAW: return flag == .keepRAW
        case .keepJPEG: return flag == .keepJPEG
        case .keepJPEGMisc: return flag == .keepJPEGMisc
        case .keepRAWMisc: return flag == .keepRAWMisc
        case .keepBoth: return flag == .keepBoth
        case .discard: return flag == .discard
        }
    }
}

public struct FlagUndoRecord: Equatable, Sendable {
    public let pairID: String
    public let previousFlag: CullFlag?
    public let newFlag: CullFlag?
    public let previousWasConfirmedKeepBoth: Bool
    public let newWasConfirmedKeepBoth: Bool

    public init(
        pairID: String,
        previousFlag: CullFlag?,
        newFlag: CullFlag?,
        previousWasConfirmedKeepBoth: Bool = false,
        newWasConfirmedKeepBoth: Bool = false
    ) {
        self.pairID = pairID
        self.previousFlag = previousFlag
        self.newFlag = newFlag
        self.previousWasConfirmedKeepBoth = previousWasConfirmedKeepBoth
        self.newWasConfirmedKeepBoth = newWasConfirmedKeepBoth
    }
}
