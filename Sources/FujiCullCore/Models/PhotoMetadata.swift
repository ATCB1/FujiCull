import CoreGraphics
import Foundation

/// Individually toggleable metadata fields shown in the Metadata Inspector.
public enum MetadataField: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    // Standard EXIF
    case cameraMake
    case cameraModel
    case lensModel
    case focalLength
    case aperture
    case shutterSpeed
    case iso
    case exposureBias
    case captureDateTime
    case dimensions
    case fileSize

    // Fujifilm Film Simulation & Recipe MakerNote
    case filmSimulation
    case dynamicRange
    case grainEffect
    case highlightTone
    case shadowTone
    case colorSaturation
    case sharpness
    case highISONoiseReduction
    case colorChromeEffect
    case colorChromeFXBlue
    case clarity
    case whiteBalance
    case whiteBalanceShift

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cameraMake: return "Camera Make"
        case .cameraModel: return "Camera Model"
        case .lensModel: return "Lens Model"
        case .focalLength: return "Focal Length"
        case .aperture: return "Aperture"
        case .shutterSpeed: return "Shutter Speed"
        case .iso: return "ISO"
        case .exposureBias: return "Exposure Bias"
        case .captureDateTime: return "Capture Date/Time"
        case .dimensions: return "Dimensions"
        case .fileSize: return "File Size"
        case .filmSimulation: return "Film Simulation"
        case .dynamicRange: return "Dynamic Range"
        case .grainEffect: return "Grain Effect"
        case .highlightTone: return "Highlight Tone"
        case .shadowTone: return "Shadow Tone"
        case .colorSaturation: return "Color / Saturation"
        case .sharpness: return "Sharpness"
        case .highISONoiseReduction: return "High ISO NR"
        case .colorChromeEffect: return "Color Chrome Effect"
        case .colorChromeFXBlue: return "Color Chrome FX Blue"
        case .clarity: return "Clarity"
        case .whiteBalance: return "White Balance"
        case .whiteBalanceShift: return "WB Shift (R/B)"
        }
    }

    public var isFujifilmRecipeField: Bool {
        switch self {
        case .cameraMake, .cameraModel, .lensModel, .focalLength, .aperture,
             .shutterSpeed, .iso, .exposureBias, .captureDateTime, .dimensions, .fileSize:
            return false
        case .filmSimulation, .dynamicRange, .grainEffect, .highlightTone, .shadowTone,
             .colorSaturation, .sharpness, .highISONoiseReduction, .colorChromeEffect,
             .colorChromeFXBlue, .clarity, .whiteBalance, .whiteBalanceShift:
            return true
        }
    }

    public static var standardEXIFFields: [MetadataField] {
        allCases.filter { !$0.isFujifilmRecipeField }
    }

    public static var fujifilmFields: [MetadataField] {
        allCases.filter { $0.isFujifilmRecipeField }
    }

    public static var defaultVisibleFields: Set<MetadataField> {
        Set(allCases)
    }

    public static var minimalVisibleFields: Set<MetadataField> {
        [
            .cameraModel, .lensModel, .focalLength, .aperture, .shutterSpeed,
            .iso, .exposureBias, .filmSimulation, .whiteBalance, .whiteBalanceShift
        ]
    }
}

/// Complete extracted EXIF + Fujifilm MakerNote metadata for a `PhotoPair`.
public struct PhotoMetadata: Equatable, Sendable {
    // Standard EXIF
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var focalLength: String?
    public var aperture: String?
    public var shutterSpeed: String?
    public var iso: String?
    public var exposureBias: String?
    public var captureDate: Date?
    public var captureDateDisplay: String?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var rawFileSizeBytes: Int64?
    public var jpegFileSizeBytes: Int64?

    // Fujifilm Film Simulation & Recipe MakerNote
    public var filmSimulation: String?
    public var dynamicRange: String?
    public var grainEffect: String?
    public var highlightTone: String?
    public var shadowTone: String?
    public var colorSaturation: String?
    public var sharpness: String?
    public var highISONoiseReduction: String?
    public var colorChromeEffect: String?
    public var colorChromeFXBlue: String?
    public var clarity: String?
    public var whiteBalance: String?
    public var whiteBalanceShift: String?

    // Fujifilm Burst / Drive MakerNote tags (0x1100, 0x1101, 0x1103)
    public var driveMode: UInt16?
    public var sequenceNumber: UInt16?
    public var driveSettings: UInt32?

    public init() {}

    public var hasFujifilmMetadata: Bool {
        filmSimulation != nil || dynamicRange != nil || grainEffect != nil
            || highlightTone != nil || shadowTone != nil || colorChromeEffect != nil
            || whiteBalanceShift != nil || clarity != nil
    }

    public var dimensionsDisplay: String? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return nil }
        let mp = Double(w * h) / 1_000_000.0
        return String(format: "%d × %d (%.1f MP)", w, h, mp)
    }

    public var fileSizeDisplay: String? {
        var parts: [String] = []
        if let rawBytes = rawFileSizeBytes {
            parts.append("RAW \(Self.formatBytes(rawBytes))")
        }
        if let jpgBytes = jpegFileSizeBytes {
            parts.append("JPG \(Self.formatBytes(jpgBytes))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public func value(for field: MetadataField) -> String? {
        switch field {
        case .cameraMake: return cameraMake
        case .cameraModel: return cameraModel
        case .lensModel: return lensModel
        case .focalLength: return focalLength
        case .aperture: return aperture
        case .shutterSpeed: return shutterSpeed
        case .iso: return iso
        case .exposureBias: return exposureBias
        case .captureDateTime: return captureDateDisplay
        case .dimensions: return dimensionsDisplay
        case .fileSize: return fileSizeDisplay
        case .filmSimulation: return filmSimulation
        case .dynamicRange: return dynamicRange
        case .grainEffect: return grainEffect
        case .highlightTone: return highlightTone
        case .shadowTone: return shadowTone
        case .colorSaturation: return colorSaturation
        case .sharpness: return sharpness
        case .highISONoiseReduction: return highISONoiseReduction
        case .colorChromeEffect: return colorChromeEffect
        case .colorChromeFXBlue: return colorChromeFXBlue
        case .clarity: return clarity
        case .whiteBalance: return whiteBalance
        case .whiteBalanceShift: return whiteBalanceShift
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(bytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }
}
