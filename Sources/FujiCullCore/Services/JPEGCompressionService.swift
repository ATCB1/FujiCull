import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum JPEGCompressionError: LocalizedError, Sendable {
    case unreadableSource(URL)
    case encodingFailed(URL)
    case destinationVerificationFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .unreadableSource(let url):
            return "Unable to open image for smart compression: \(url.lastPathComponent)"
        case .encodingFailed(let url):
            return "Failed to encode JPEG within 3–4 MB target: \(url.lastPathComponent)"
        case .destinationVerificationFailed(let url):
            return "Output JPEG could not be verified at destination: \(url.path)"
        }
    }
}

public struct JPEGCompressionOutcome: Sendable {
    public let wasCompressed: Bool
    public let originalBytes: Int64
    public let outputBytes: Int64
}

/// Handles smart 3–4 MB export to `FINAL/<relativePath>/misc/`:
/// - **Keep JPEG Misc:** Moves `<= 4.0 MB` JPEGs untouched; binary-searches quality for `> 4.0 MB` JPEGs
///   preserving verbatim EXIF, orientation, IPTC, ICC profile, and raw binary Fujifilm MakerNote tags.
/// - **Keep RAW Misc:** Demosaics the true RAW via `CIRAWFilter` (upright Display P3), binary-searches JPEG
///   quality to land within ~3.0–4.0 MB, and splices the RAW's EXIF + Fujifilm MakerNote (with Orientation
///   normalized to upright `.up` = `1` so portrait shots are never double-rotated).
public struct JPEGCompressionService: Sendable {
    /// 4.0 MB upper ceiling (`4 * 1024 * 1024` bytes = 4,194,304 bytes).
    public static let maxUntouchedBytes: Int64 = 4 * 1024 * 1024
    /// Target band for re-encoded files: ~3.0–3.9 MB so final output sits cleanly within 3–4 MB.
    public static let targetMinBytes: Int64 = 3_145_728
    public static let targetMaxBytes: Int64 = 4_080_000

    public init() {}

    public func fileSizeBytes(at url: URL) -> Int64 {
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(vals?.fileSize ?? 0)
    }

    public func requiresCompression(at url: URL, maxBytes: Int64 = JPEGCompressionService.maxUntouchedBytes) -> Bool {
        fileSizeBytes(at: url) > maxBytes
    }

    // MARK: - Keep JPEG Misc (Smart Compression)

    /// Re-encodes `sourceURL` into `destinationURL` within `~[(maxBytes - 1 MB), maxBytes]` while preserving
    /// all EXIF, orientation, IPTC, ICC profile, and raw binary Fujifilm MakerNote tags.
    public func compressPreservingMetadata(
        from sourceURL: URL,
        to destinationURL: URL,
        maxBytes: Int64 = JPEGCompressionService.maxUntouchedBytes
    ) throws -> JPEGCompressionOutcome {
        let origSize = fileSizeBytes(at: sourceURL)
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw JPEGCompressionError.unreadableSource(sourceURL)
        }

        let preservedSegments = Self.extractPreservedMetadataSegments(fromJPEGOrRAF: sourceURL, normalizeOrientationToUp: false)

        var encodedData = binarySearchQuality(
            preservedSegments: preservedSegments,
            maxBytes: maxBytes,
            encodeAtQuality: { quality, maxDim in
                self.encodeFromImageSource(source: source, quality: quality, maxPixelSize: maxDim)
            },
            maxPixelSize: nil
        )

        if let current = encodedData, Int64(current.count) > maxBytes {
            for maxDim in [7200, 5600, 4400, 3400] {
                if let resized = binarySearchQuality(
                    preservedSegments: preservedSegments,
                    maxBytes: maxBytes,
                    encodeAtQuality: { quality, dim in
                        self.encodeFromImageSource(source: source, quality: quality, maxPixelSize: dim)
                    },
                    maxPixelSize: maxDim
                ) {
                    encodedData = resized
                    if Int64(resized.count) <= maxBytes {
                        break
                    }
                }
            }
        }

        guard let finalData = encodedData, !finalData.isEmpty else {
            throw JPEGCompressionError.encodingFailed(sourceURL)
        }

        try finalData.write(to: destinationURL, options: [.atomic])

        let writtenSize = fileSizeBytes(at: destinationURL)
        guard FileManager.default.fileExists(atPath: destinationURL.path), writtenSize > 0 else {
            throw JPEGCompressionError.destinationVerificationFailed(destinationURL)
        }

        return JPEGCompressionOutcome(
            wasCompressed: true,
            originalBytes: origSize,
            outputBytes: writtenSize
        )
    }

    // MARK: - Keep RAW Misc (CIRAWFilter Decode → 3–4 MB JPEG)

    /// Decodes a genuine RAW file via `CIRAWFilter`, binary-searches JPEG quality to land in ~3.0–4.0 MB,
    /// preserves EXIF + Fujifilm MakerNote metadata (with Orientation normalized to `1` matching the
    /// upright decoded pixels), writes atomically, and verifies output existence.
    public func convertRAWToMiscJPEG(
        from rawURL: URL,
        to destinationURL: URL,
        lensCorrectionEnabled: Bool = true,
        maxBytes: Int64 = JPEGCompressionService.maxUntouchedBytes,
        decoder: RawImageDecoder = RawImageDecoder()
    ) throws -> JPEGCompressionOutcome {
        let origSize = fileSizeBytes(at: rawURL)
        let decoded = try decoder.decodeRAW(
            at: rawURL,
            tier: .full,
            lensCorrectionEnabled: lensCorrectionEnabled
        )
        let cgImage = decoded.image

        // Extract EXIF + MakerNote from RAF's embedded EXIF block and set Orientation = 1 (since `cgImage` is already upright)
        let preservedSegments = Self.extractPreservedMetadataSegments(
            fromJPEGOrRAF: rawURL,
            normalizeOrientationToUp: true
        )

        // Fallback ImageIO properties (for non-RAF RAW formats like DNG/CR3/ARW where APP1 isn't in a RAF wrapper)
        let fallbackProperties: [CFString: Any]? = preservedSegments.isEmpty
            ? Self.uprightMetadataProperties(from: rawURL)
            : nil

        var encodedData = binarySearchQuality(
            preservedSegments: preservedSegments,
            maxBytes: maxBytes,
            encodeAtQuality: { quality, maxDim in
                self.encodeCGImage(
                    cgImage,
                    quality: quality,
                    maxPixelSize: maxDim,
                    baseProperties: fallbackProperties
                )
            },
            maxPixelSize: nil
        )

        if let current = encodedData, Int64(current.count) > maxBytes {
            for maxDim in [7200, 5600, 4400, 3400] {
                if let resized = binarySearchQuality(
                    preservedSegments: preservedSegments,
                    maxBytes: maxBytes,
                    encodeAtQuality: { quality, dim in
                        self.encodeCGImage(
                            cgImage,
                            quality: quality,
                            maxPixelSize: dim,
                            baseProperties: fallbackProperties
                        )
                    },
                    maxPixelSize: maxDim
                ) {
                    encodedData = resized
                    if Int64(resized.count) <= maxBytes {
                        break
                    }
                }
            }
        }

        guard let finalData = encodedData, !finalData.isEmpty else {
            throw JPEGCompressionError.encodingFailed(rawURL)
        }

        try finalData.write(to: destinationURL, options: [.atomic])

        let writtenSize = fileSizeBytes(at: destinationURL)
        guard FileManager.default.fileExists(atPath: destinationURL.path), writtenSize > 0 else {
            throw JPEGCompressionError.destinationVerificationFailed(destinationURL)
        }

        return JPEGCompressionOutcome(
            wasCompressed: true,
            originalBytes: origSize,
            outputBytes: writtenSize
        )
    }

    // MARK: - Binary Search & ImageIO Encoders

    private func binarySearchQuality(
        preservedSegments: PreservedJPEGSegments,
        maxBytes: Int64,
        encodeAtQuality: (Double, Int?) -> Data?,
        maxPixelSize: Int?
    ) -> Data? {
        let targetMin = max(Int64(512 * 1024), maxBytes - (1024 * 1024))
        let targetMax = Int64(Double(maxBytes) * 0.975)
        var low: Double = 0.12
        var high: Double = 0.96
        var bestWithinCeiling: Data?
        var smallestOverall: Data?

        for iteration in 0..<8 {
            let quality = (iteration == 0) ? 0.82 : (low + high) * 0.5
            let candidate: Data? = autoreleasepool {
                guard let rawEncoded = encodeAtQuality(quality, maxPixelSize) else {
                    return nil
                }
                return Self.splicePreservedMetadata(preservedSegments, into: rawEncoded)
            }
            guard let candidate else {
                break
            }
            let size = Int64(candidate.count)

            if smallestOverall == nil || candidate.count < smallestOverall!.count {
                smallestOverall = candidate
            }

            if size <= maxBytes {
                bestWithinCeiling = candidate
                if size >= targetMin && size <= targetMax {
                    return candidate
                }
                low = quality
            } else {
                high = quality
            }
        }

        return bestWithinCeiling ?? smallestOverall
    }

    private func encodeFromImageSource(source: CGImageSource, quality: Double, maxPixelSize: Int?) -> Data? {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            buffer,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        if let maxPixelSize {
            options[kCGImageDestinationImageMaxPixelSize] = maxPixelSize
        }

        CGImageDestinationAddImageFromSource(dest, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return buffer as Data
    }

    private func encodeCGImage(
        _ cgImage: CGImage,
        quality: Double,
        maxPixelSize: Int?,
        baseProperties: [CFString: Any]?
    ) -> Data? {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            buffer,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var options: [CFString: Any] = baseProperties ?? [:]
        options[kCGImageDestinationLossyCompressionQuality] = quality
        options[kCGImagePropertyOrientation] = 1
        if let maxPixelSize {
            options[kCGImageDestinationImageMaxPixelSize] = maxPixelSize
        }

        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return buffer as Data
    }

    private static func uprightMetadataProperties(from url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              var props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props.removeValue(forKey: kCGImagePropertyPixelWidth)
        props.removeValue(forKey: kCGImagePropertyPixelHeight)
        return props
    }

    // MARK: - Lossless JPEG APP1 EXIF/MakerNote & APP13 IPTC Segment Preservation

    private struct PreservedJPEGSegments {
        let exifAPP1Segment: Data?
        let iptcAPP13Segments: [Data]

        var isEmpty: Bool { exifAPP1Segment == nil && iptcAPP13Segments.isEmpty }
    }

    private static let exifHeaderPrefix = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) // "Exif\0\0"
    private static let rafMagic = Data("FUJIFILMCCD-RAW".utf8)

    private static func extractPreservedMetadataSegments(
        fromJPEGOrRAF url: URL,
        normalizeOrientationToUp: Bool
    ) -> PreservedJPEGSegments {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
        }
        defer { try? handle.close() }

        guard let initial = try? handle.read(upToCount: 512 * 1024) else {
            return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
        }

        let jpegHeaderData: Data
        if initial.count >= 92 && initial.prefix(rafMagic.count) == rafMagic {
            let jpegOffset = Int(
                (UInt32(initial[84]) << 24)
                    | (UInt32(initial[85]) << 16)
                    | (UInt32(initial[86]) << 8)
                    | UInt32(initial[87])
            )
            let jpegLength = Int(
                (UInt32(initial[88]) << 24)
                    | (UInt32(initial[89]) << 16)
                    | (UInt32(initial[90]) << 8)
                    | UInt32(initial[91])
            )
            let readCount = min(jpegLength, 512 * 1024)
            if jpegOffset > 0 && readCount > 16 {
                if jpegOffset + readCount <= initial.count {
                    jpegHeaderData = initial.subdata(in: jpegOffset..<(jpegOffset + readCount))
                } else {
                    do {
                        try handle.seek(toOffset: UInt64(jpegOffset))
                        guard let chunk = try handle.read(upToCount: readCount) else {
                            return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
                        }
                        jpegHeaderData = chunk
                    } catch {
                        return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
                    }
                }
            } else {
                return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
            }
        } else {
            jpegHeaderData = initial
        }

        guard jpegHeaderData.count >= 4, jpegHeaderData[0] == 0xFF, jpegHeaderData[1] == 0xD8 else {
            return PreservedJPEGSegments(exifAPP1Segment: nil, iptcAPP13Segments: [])
        }

        var exifSegment: Data?
        var iptcSegments: [Data] = []
        var pos = 2

        while pos + 4 <= jpegHeaderData.count {
            guard jpegHeaderData[pos] == 0xFF else { break }
            let marker = jpegHeaderData[pos + 1]
            if marker == 0xDA || marker == 0xD9 { break }
            let segLen = Int(UInt16(jpegHeaderData[pos + 2]) << 8 | UInt16(jpegHeaderData[pos + 3]))
            guard segLen >= 2, pos + 2 + segLen <= jpegHeaderData.count else { break }

            var segment = jpegHeaderData.subdata(in: pos..<(pos + 2 + segLen))
            if marker == 0xE1 && segLen >= 8 && exifSegment == nil {
                let prefix = jpegHeaderData.subdata(in: (pos + 4)..<(pos + 10))
                if prefix == exifHeaderPrefix {
                    if normalizeOrientationToUp {
                        segment = patchTIFFOrientationToUp(inAPP1Segment: segment)
                    }
                    exifSegment = segment
                }
            } else if marker == 0xED {
                iptcSegments.append(segment)
            }

            pos += 2 + segLen
        }

        return PreservedJPEGSegments(exifAPP1Segment: exifSegment, iptcAPP13Segments: iptcSegments)
    }

    /// Patches TIFF IFD0 `Orientation` (`0x0112`) to `1` (upright `.up`) inside a raw `APP1 Exif\0\0` segment
    /// when splicing metadata onto an already-upright decoded RAW `CGImage`.
    private static func patchTIFFOrientationToUp(inAPP1Segment segment: Data) -> Data {
        // Segment layout: [0..1] 0xFFE1, [2..3] len, [4..9] "Exif\0\0", [10..] TIFF header
        let tiffBase = 10
        guard segment.count >= tiffBase + 8 else { return segment }

        let littleEndian: Bool
        if segment[tiffBase] == 0x49 && segment[tiffBase + 1] == 0x49 {
            littleEndian = true
        } else if segment[tiffBase] == 0x4D && segment[tiffBase + 1] == 0x4D {
            littleEndian = false
        } else {
            return segment
        }

        func readU16(_ off: Int) -> UInt16 {
            let b0 = UInt16(segment[off])
            let b1 = UInt16(segment[off + 1])
            return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
        }
        func readU32(_ off: Int) -> UInt32 {
            let b0 = UInt32(segment[off])
            let b1 = UInt32(segment[off + 1])
            let b2 = UInt32(segment[off + 2])
            let b3 = UInt32(segment[off + 3])
            return littleEndian
                ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
                : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        }

        let ifd0Rel = Int(readU32(tiffBase + 4))
        let ifd0Start = tiffBase + ifd0Rel
        guard ifd0Start + 2 <= segment.count else { return segment }

        let count = Int(readU16(ifd0Start))
        var patched = segment

        for i in 0..<min(count, 256) {
            let entryPos = ifd0Start + 2 + (i * 12)
            guard entryPos + 12 <= patched.count else { break }
            let tag = readU16(entryPos)
            let type = readU16(entryPos + 2)
            if tag == 0x0112 && type == 3 {
                // Write UInt16(1) in TIFF endianness
                if littleEndian {
                    patched[entryPos + 8] = 0x01
                    patched[entryPos + 9] = 0x00
                } else {
                    patched[entryPos + 8] = 0x00
                    patched[entryPos + 9] = 0x01
                }
                break
            }
        }

        return patched
    }

    private static func splicePreservedMetadata(
        _ preserved: PreservedJPEGSegments,
        into reencodedJPEG: Data
    ) -> Data {
        guard !preserved.isEmpty,
              reencodedJPEG.count >= 4,
              reencodedJPEG[0] == 0xFF,
              reencodedJPEG[1] == 0xD8 else {
            return reencodedJPEG
        }

        var output = Data(capacity: reencodedJPEG.count + (preserved.exifAPP1Segment?.count ?? 0))
        output.append(contentsOf: [0xFF, 0xD8])

        var insertedPreserved = false
        var pos = 2

        while pos + 4 <= reencodedJPEG.count {
            guard reencodedJPEG[pos] == 0xFF else {
                output.append(reencodedJPEG.subdata(in: pos..<reencodedJPEG.count))
                return output
            }

            let marker = reencodedJPEG[pos + 1]
            if marker == 0xDA {
                if !insertedPreserved {
                    if let exif = preserved.exifAPP1Segment { output.append(exif) }
                    for iptc in preserved.iptcAPP13Segments { output.append(iptc) }
                    insertedPreserved = true
                }
                output.append(reencodedJPEG.subdata(in: pos..<reencodedJPEG.count))
                return output
            }

            if marker == 0xD9 {
                output.append(reencodedJPEG.subdata(in: pos..<reencodedJPEG.count))
                return output
            }

            let segLen = Int(UInt16(reencodedJPEG[pos + 2]) << 8 | UInt16(reencodedJPEG[pos + 3]))
            guard segLen >= 2, pos + 2 + segLen <= reencodedJPEG.count else {
                output.append(reencodedJPEG.subdata(in: pos..<reencodedJPEG.count))
                return output
            }

            let isExifAPP1 = (marker == 0xE1 && segLen >= 8
                              && reencodedJPEG.subdata(in: (pos + 4)..<(pos + 10)) == exifHeaderPrefix)
            let isIPTCAPP13 = (marker == 0xED)

            if isExifAPP1 && preserved.exifAPP1Segment != nil {
                if !insertedPreserved {
                    if let exif = preserved.exifAPP1Segment { output.append(exif) }
                    for iptc in preserved.iptcAPP13Segments { output.append(iptc) }
                    insertedPreserved = true
                }
            } else if isIPTCAPP13 && !preserved.iptcAPP13Segments.isEmpty {
                // Already emitted verbatim IPTC above
            } else {
                let segment = reencodedJPEG.subdata(in: pos..<(pos + 2 + segLen))
                output.append(segment)

                if marker == 0xE0 && !insertedPreserved {
                    if let exif = preserved.exifAPP1Segment { output.append(exif) }
                    for iptc in preserved.iptcAPP13Segments { output.append(iptc) }
                    insertedPreserved = true
                }
            }

            pos += 2 + segLen
        }

        return output
    }
}
