import Foundation
import ImageIO

/// Native Swift EXIF + TIFF + binary Fujifilm MakerNote parser (zero external CLI tools).
/// Verified against real Fujifilm X-S20 (`.RAF` / `.JPG`) and GFX100RF (`.JPG`) files.
public struct MetadataParser: Sendable {
    private static let rafMagic: [UInt8] = Array("FUJIFILMCCD-RAW".utf8)
    private static let exifHeader: [UInt8] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00] // "Exif\0\0"
    private static let fujiMagic: [UInt8] = Array("FUJIFILM".utf8)
    private static let initialHeaderChunkSize = 64 * 1024
    private static let extendedHeaderChunkSize = 256 * 1024

    public init() {}

    /// Parses full EXIF and Fujifilm MakerNote metadata for a `PhotoPair`.
    /// Reads only compact file headers (64 KB first, extending to 256 KB if needed) for instant response even on 100MP files.
    public func parsePair(_ pair: PhotoPair) -> PhotoMetadata {
        var meta = PhotoMetadata()

        if let rawURL = pair.rawURL {
            meta.rawFileSizeBytes = Self.fileSize(at: rawURL)
        }
        if let jpegURL = pair.jpegURL {
            meta.jpegFileSizeBytes = Self.fileSize(at: jpegURL)
        }

        // Primary EXIF/MakerNote source: prefer JPEG if present (fast header read, identical MakerNote),
        // falling back to RAF's embedded EXIF block; read true sensor dimensions via ImageIO from RAW if present.
        let primaryURL = pair.jpegURL ?? pair.rawURL
        if let primaryURL {
            let parsed = parseFile(at: primaryURL)
            meta = merge(primary: parsed, into: meta)
        }

        // If RAW is present alongside JPEG, prefer RAW's true sensor dimensions (e.g., 6240x4160) if higher than JPEG or missing.
        if let rawURL = pair.rawURL, rawURL != primaryURL {
            if let (w, h) = Self.readOrientedPixelDimensions(at: rawURL) {
                if meta.pixelWidth == nil || (w * h) >= ((meta.pixelWidth ?? 0) * (meta.pixelHeight ?? 0)) {
                    meta.pixelWidth = w
                    meta.pixelHeight = h
                }
            }
            // If JPEG lacked Fujifilm MakerNote (e.g., edited JPEG) or capture date, supplement from RAW.
            // Note: normal non-burst Fujifilm shots omit `sequenceNumber` (`0x1101`), so do not treat nil as missing metadata.
            if !meta.hasFujifilmMetadata || meta.captureDate == nil {
                let rawMeta = parseFile(at: rawURL)
                meta = supplement(from: rawMeta, into: meta)
            }
        }

        return meta
    }

    /// Parses EXIF + Fujifilm MakerNote directly from a single `.RAF`, `.JPG`, or other supported image URL.
    public func parseFile(at url: URL) -> PhotoMetadata {
        var meta = PhotoMetadata()

        // 1. Standard ImageIO EXIF & TIFF properties (fast, supports RAF/CR3/ARW/NEF/DNG/JPG)
        populateFromImageIO(url: url, into: &meta)

        // 2. Direct binary Fujifilm MakerNote (and EXIF fallback) parsing from header bytes
        if let tiffSlice = Self.extractEXIFTIFFData(from: url) {
            parseTIFFAndMakerNote(data: tiffSlice, into: &meta)
        }

        return meta
    }

    /// Fast date-only EXIF/TIFF probe for SD-card scanning, Final Library indexing, and chronological folder operations.
    /// Reads ONLY EXIF/TIFF date tags via ImageIO without caching image buffers, skipping MakerNote parsing,
    /// FileHandle header reads, and file-size stat calls. Falls back to lightweight header extraction ONLY if ImageIO returns `nil`.
    public func parseCaptureDateFast(at url: URL) -> Date? {
        if let date = Self.parseCaptureDateOnlyFromImageIO(at: url) {
            return date
        }
        if let tiffSlice = Self.extractEXIFTIFFData(from: url) {
            return Self.extractCaptureDateOnlyFromTIFF(data: tiffSlice)
        }
        return nil
    }

    /// Lightweight probe for background burst scanning.
    /// For paired shots, parses ONLY the JPEG (`captureDate` + burst drive/sequence MakerNote tags),
    /// skipping RAW pixel-dimension ImageIO calls and RAW file-size reads; for RAW-only shots, parses the RAW file.
    public func parseBurstProbe(for pair: PhotoPair) -> PhotoMetadata {
        guard let targetURL = pair.jpegURL ?? pair.rawURL else {
            return PhotoMetadata()
        }
        return parseBurstProbeFile(at: targetURL)
    }

    /// Lightweight fast read of capture date & Fujifilm burst tags (`0x1100`, `0x1101`, `0x1103`)
    /// for quick burst grouping and SD-card date grouping across hundreds of files.
    public func parseCaptureAndBurstInfo(at url: URL) -> (date: Date?, driveMode: UInt16?, sequenceNumber: UInt16?, driveSettings: UInt32?) {
        let meta = parseBurstProbeFile(at: url)
        return (meta.captureDate, meta.driveMode, meta.sequenceNumber, meta.driveSettings)
    }

    private func parseBurstProbeFile(at url: URL) -> PhotoMetadata {
        var meta = PhotoMetadata()
        if let tiffSlice = Self.extractEXIFTIFFData(from: url) {
            Self.parseBurstTIFFAndMakerNote(data: tiffSlice, into: &meta)
        }
        if meta.captureDate == nil, let parsed = Self.parseCaptureDateFromImageIO(at: url) {
            meta.captureDate = parsed.date
            meta.captureDateDisplay = parsed.display
        }
        return meta
    }

    // MARK: - ImageIO Standard EXIF Extraction

    private static func parseCaptureDateOnlyFromImageIO(at url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ) as? [CFString: Any] else {
            return nil
        }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let subsecStr = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String

        if let orig = exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
           let date = parseEXIFDateOnly(orig, subsec: subsecStr) {
            return date
        }
        if let digitized = exif?[kCGImagePropertyExifDateTimeDigitized] as? String,
           let date = parseEXIFDateOnly(digitized, subsec: subsecStr) {
            return date
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffDate = tiff[kCGImagePropertyTIFFDateTime] as? String,
           let date = parseEXIFDateOnly(tiffDate, subsec: nil) {
            return date
        }
        return nil
    }

    private static func parseCaptureDateFromImageIO(at url: URL) -> (date: Date, display: String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ) as? [CFString: Any] else {
            return nil
        }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let subsecStr = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String

        if let orig = exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
           let parsed = parseEXIFDateValid(orig, subsec: subsecStr) {
            return parsed
        }
        if let digitized = exif?[kCGImagePropertyExifDateTimeDigitized] as? String,
           let parsed = parseEXIFDateValid(digitized, subsec: subsecStr) {
            return parsed
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffDate = tiff[kCGImagePropertyTIFFDateTime] as? String,
           let parsed = parseEXIFDateValid(tiffDate, subsec: nil) {
            return parsed
        }
        return nil
    }

    private func populateFromImageIO(url: URL, into meta: inout PhotoMetadata) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ) as? [CFString: Any] else {
            return
        }

        let orientationRaw = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let swapsDims = (5...8).contains(orientationRaw)
        if let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            meta.pixelWidth = swapsDims ? h : w
            meta.pixelHeight = swapsDims ? w : h
        }

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        if let tiff {
            if let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !make.isEmpty {
                meta.cameraMake = make
            }
            if let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !model.isEmpty {
                meta.cameraModel = model
            }
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let lensMake = (exif[kCGImagePropertyExifLensMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lensModel = (exif[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let lensModel, !lensModel.isEmpty {
                if let lensMake, !lensMake.isEmpty,
                   !lensModel.localizedCaseInsensitiveContains(lensMake) {
                    meta.lensModel = "\(lensMake) \(lensModel)"
                } else {
                    meta.lensModel = lensModel
                }
            }

            if let fl = Self.doubleValue(exif[kCGImagePropertyExifFocalLength]) {
                let fl35 = Self.doubleValue(exif[kCGImagePropertyExifFocalLenIn35mmFilm])
                meta.focalLength = Self.formatFocalLength(fl, equivalent35mm: fl35)
            }

            if let fNum = Self.doubleValue(exif[kCGImagePropertyExifFNumber]) {
                meta.aperture = Self.formatAperture(fNum)
            }

            if let exp = Self.doubleValue(exif[kCGImagePropertyExifExposureTime]) {
                meta.shutterSpeed = Self.formatShutterSpeed(exp)
            }

            if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = isoArr.first {
                meta.iso = "ISO \(first.intValue)"
            } else if let isoSingle = exif[kCGImagePropertyExifISOSpeedRatings] as? NSNumber {
                meta.iso = "ISO \(isoSingle.intValue)"
            }

            if let bias = Self.doubleValue(exif[kCGImagePropertyExifExposureBiasValue]) {
                meta.exposureBias = Self.formatExposureBias(bias)
            }

            let dateStr = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif[kCGImagePropertyExifDateTimeDigitized] as? String)
            let subsecStr = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String
            if let dateStr {
                let (parsedDate, formatted) = Self.parseEXIFDate(dateStr, subsec: subsecStr)
                meta.captureDate = parsedDate
                meta.captureDateDisplay = formatted
            }
        }

        if meta.captureDate == nil,
           let tiffDateStr = tiff?[kCGImagePropertyTIFFDateTime] as? String {
            let (parsedDate, formatted) = Self.parseEXIFDate(tiffDateStr, subsec: nil)
            meta.captureDate = parsedDate
            if meta.captureDateDisplay == nil || parsedDate != nil {
                meta.captureDateDisplay = formatted
            }
        }
    }

    // MARK: - Binary EXIF / RAF Header Extraction & Fujifilm MakerNote Parser

    private enum EXIFSearchResult {
        case found(Data)
        case needsMoreData
        case notFound
    }

    /// Extracts the raw TIFF EXIF segment from a JPEG or a Fujifilm `.RAF` file by reading a 64 KB header first
    /// and extending up to 256 KB only when the APP1 EXIF segment is not complete inside the first 64 KB.
    private static func extractEXIFTIFFData(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard var initial = try? handle.read(upToCount: initialHeaderChunkSize), initial.count >= 16 else {
            return nil
        }

        if dataMatches(initial, at: 0, bytes: rafMagic) {
            guard initial.count >= 92 else { return nil }
            let jpegOffset = UInt64(readUInt32BE(initial, at: 84))
            let jpegLength = UInt64(readUInt32BE(initial, at: 88))
            guard jpegOffset > 0, jpegLength > 16 else { return nil }

            if jpegOffset < UInt64(initial.count) {
                let start = Int(jpegOffset)
                let maxAvailableInJPEG = Int(min(jpegLength, UInt64(Int.max - start)))
                let firstScanEnd = min(initial.count, start + maxAvailableInJPEG)
                switch findEXIFTIFFInJPEG(initial, startOffset: start, endOffset: firstScanEnd, allowTruncated: false) {
                case .found(let tiff):
                    return tiff
                case .notFound:
                    return nil
                case .needsMoreData:
                    let desiredTotal = start + Int(min(jpegLength, UInt64(extendedHeaderChunkSize)))
                    let remaining = desiredTotal - initial.count
                    if remaining > 0, let extra = try? handle.read(upToCount: remaining), !extra.isEmpty {
                        initial.append(extra)
                    }
                    let extendedScanEnd = min(initial.count, start + maxAvailableInJPEG)
                    if case .found(let tiff) = findEXIFTIFFInJPEG(
                        initial,
                        startOffset: start,
                        endOffset: extendedScanEnd,
                        allowTruncated: true
                    ) {
                        return tiff
                    }
                    return nil
                }
            } else {
                do {
                    try handle.seek(toOffset: jpegOffset)
                    let firstRead = Int(min(jpegLength, UInt64(initialHeaderChunkSize)))
                    guard var chunk = try handle.read(upToCount: firstRead), chunk.count >= 16 else {
                        return nil
                    }
                    switch findEXIFTIFFInJPEG(chunk, startOffset: 0, endOffset: chunk.count, allowTruncated: false) {
                    case .found(let tiff):
                        return tiff
                    case .notFound:
                        return nil
                    case .needsMoreData:
                        let desiredTotal = Int(min(jpegLength, UInt64(extendedHeaderChunkSize)))
                        let remaining = desiredTotal - chunk.count
                        if remaining > 0, let extra = try? handle.read(upToCount: remaining), !extra.isEmpty {
                            chunk.append(extra)
                        }
                        if case .found(let tiff) = findEXIFTIFFInJPEG(
                            chunk,
                            startOffset: 0,
                            endOffset: chunk.count,
                            allowTruncated: true
                        ) {
                            return tiff
                        }
                        return nil
                    }
                } catch {
                    return nil
                }
            }
        }

        // Standard JPEG header path: scan first 64 KB without copying, extending to 256 KB only if needed.
        switch findEXIFTIFFInJPEG(initial, startOffset: 0, endOffset: initial.count, allowTruncated: false) {
        case .found(let tiff):
            return tiff
        case .notFound:
            return nil
        case .needsMoreData:
            guard initial.count == initialHeaderChunkSize else {
                if case .found(let tiff) = findEXIFTIFFInJPEG(
                    initial,
                    startOffset: 0,
                    endOffset: initial.count,
                    allowTruncated: true
                ) {
                    return tiff
                }
                return nil
            }
            let remaining = extendedHeaderChunkSize - initial.count
            if let extra = try? handle.read(upToCount: remaining), !extra.isEmpty {
                initial.append(extra)
            }
            if case .found(let tiff) = findEXIFTIFFInJPEG(
                initial,
                startOffset: 0,
                endOffset: initial.count,
                allowTruncated: true
            ) {
                return tiff
            }
            return nil
        }
    }

    private static func findEXIFTIFFInJPEG(
        _ data: Data,
        startOffset: Int,
        endOffset: Int,
        allowTruncated: Bool
    ) -> EXIFSearchResult {
        let limit = min(endOffset, data.count)
        guard startOffset >= 0,
              startOffset + 4 <= limit,
              data[startOffset] == 0xFF,
              data[startOffset + 1] == 0xD8 else {
            return .notFound
        }

        var pos = startOffset + 2
        while pos + 4 <= limit {
            guard data[pos] == 0xFF else { return .notFound }
            let marker = data[pos + 1]
            if marker == 0xD9 || marker == 0xDA { return .notFound }
            let segLen = Int(readUInt16BE(data, at: pos + 2))
            guard segLen >= 2 else { return .notFound }
            let segEnd = pos + 2 + segLen

            if marker == 0xE1 {
                if pos + 10 > limit {
                    return .needsMoreData
                }
                if dataMatches(data, at: pos + 4, bytes: exifHeader) {
                    let tiffStart = pos + 10
                    if segEnd > limit && !allowTruncated {
                        return .needsMoreData
                    }
                    let clampedEnd = min(segEnd, limit)
                    if clampedEnd > tiffStart {
                        return .found(data.subdata(in: tiffStart..<clampedEnd))
                    }
                    return .notFound
                }
            }
            pos = segEnd
        }

        return .needsMoreData
    }

    private static func dataMatches(_ data: Data, at offset: Int, bytes target: [UInt8]) -> Bool {
        guard offset >= 0, offset + target.count <= data.count else { return false }
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            for i in 0..<target.count {
                if base[offset + i] != target[i] {
                    return false
                }
            }
            return true
        }
    }

    private struct IFDEntry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        let data: Data
    }

    private static func extractCaptureDateOnlyFromTIFF(data: Data) -> Date? {
        guard data.count >= 8 else { return nil }
        let littleEndian: Bool
        if data[0] == 0x49 && data[1] == 0x49 {
            littleEndian = true
        } else if data[0] == 0x4D && data[1] == 0x4D {
            littleEndian = false
        } else {
            return nil
        }

        let ifd0Offset = Int(readUInt32(data, at: 4, le: littleEndian))
        let ifd0 = parseIFD(in: data, baseOffset: 0, ifdOffset: ifd0Offset, le: littleEndian) {
            $0 == 0x8769 || $0 == 0x0132
        }

        if let exifPtrEntry = ifd0[0x8769], exifPtrEntry.data.count >= 4 {
            let exifOffset = Int(readUInt32(exifPtrEntry.data, at: 0, le: littleEndian))
            let exifIFD = parseIFD(in: data, baseOffset: 0, ifdOffset: exifOffset, le: littleEndian) {
                $0 == 0x9003 || $0 == 0x9004 || $0 == 0x9291
            }
            let subsec = exifIFD[0x9291].flatMap { decodeASCII($0.data) }
            if let dtEntry = exifIFD[0x9003], let dtStr = decodeASCII(dtEntry.data),
               let date = parseEXIFDateOnly(dtStr, subsec: subsec) {
                return date
            }
            if let dtEntry = exifIFD[0x9004], let dtStr = decodeASCII(dtEntry.data),
               let date = parseEXIFDateOnly(dtStr, subsec: subsec) {
                return date
            }
        }

        if let tiffDateEntry = ifd0[0x0132], let dtStr = decodeASCII(tiffDateEntry.data),
           let date = parseEXIFDateOnly(dtStr, subsec: nil) {
            return date
        }
        return nil
    }

    private static func parseBurstTIFFAndMakerNote(data: Data, into meta: inout PhotoMetadata) {
        guard data.count >= 8 else { return }
        let littleEndian: Bool
        if data[0] == 0x49 && data[1] == 0x49 {
            littleEndian = true
        } else if data[0] == 0x4D && data[1] == 0x4D {
            littleEndian = false
        } else {
            return
        }

        let ifd0Offset = Int(readUInt32(data, at: 4, le: littleEndian))
        let ifd0 = parseIFD(in: data, baseOffset: 0, ifdOffset: ifd0Offset, le: littleEndian) {
            $0 == 0x8769 || $0 == 0x0132
        }

        if let exifPtrEntry = ifd0[0x8769], exifPtrEntry.data.count >= 4 {
            let exifOffset = Int(readUInt32(exifPtrEntry.data, at: 0, le: littleEndian))
            let exifIFD = parseIFD(in: data, baseOffset: 0, ifdOffset: exifOffset, le: littleEndian) {
                $0 == 0x9003 || $0 == 0x9004 || $0 == 0x9291 || $0 == 0x927C
            }

            let subsec = exifIFD[0x9291].flatMap { decodeASCII($0.data) }
            if let dtEntry = exifIFD[0x9003], let dtStr = decodeASCII(dtEntry.data),
               let parsed = parseEXIFDateValid(dtStr, subsec: subsec) {
                meta.captureDate = parsed.date
                meta.captureDateDisplay = parsed.display
            } else if let dtEntry = exifIFD[0x9004], let dtStr = decodeASCII(dtEntry.data),
                      let parsed = parseEXIFDateValid(dtStr, subsec: subsec) {
                meta.captureDate = parsed.date
                meta.captureDateDisplay = parsed.display
            }

            if let mnEntry = exifIFD[0x927C] {
                let mnData = mnEntry.data
                if mnData.count >= 12, dataMatches(mnData, at: 0, bytes: fujiMagic) {
                    let mnIFDOffset = Int(readUInt32(mnData, at: 8, le: true))
                    let mn = parseIFD(in: mnData, baseOffset: 0, ifdOffset: mnIFDOffset, le: true) {
                        $0 == 0x1100 || $0 == 0x1101 || $0 == 0x1103
                    }
                    meta.driveMode = mn[0x1100].flatMap { decodeUInt16($0.data, le: true) }
                    meta.sequenceNumber = mn[0x1101].flatMap { decodeUInt16($0.data, le: true) }
                    meta.driveSettings = mn[0x1103].flatMap { decodeUInt32($0.data, le: true) }
                }
            }
        }

        if meta.captureDate == nil,
           let tiffDateEntry = ifd0[0x0132], let dtStr = decodeASCII(tiffDateEntry.data),
           let parsed = parseEXIFDateValid(dtStr, subsec: nil) {
            meta.captureDate = parsed.date
            meta.captureDateDisplay = parsed.display
        }
    }

    private func parseTIFFAndMakerNote(data: Data, into meta: inout PhotoMetadata) {
        guard data.count >= 8 else { return }
        let littleEndian: Bool
        if data[0] == 0x49 && data[1] == 0x49 { // "II"
            littleEndian = true
        } else if data[0] == 0x4D && data[1] == 0x4D { // "MM"
            littleEndian = false
        } else {
            return
        }

        let ifd0Offset = Int(Self.readUInt32(data, at: 4, le: littleEndian))
        let ifd0 = Self.parseIFD(in: data, baseOffset: 0, ifdOffset: ifd0Offset, le: littleEndian)

        // Supplement standard TIFF tags if missing
        if meta.cameraMake == nil, let e = ifd0[0x010F] {
            meta.cameraMake = Self.decodeASCII(e.data)
        }
        if meta.cameraModel == nil, let e = ifd0[0x0110] {
            meta.cameraModel = Self.decodeASCII(e.data)
        }

        guard let exifPtrEntry = ifd0[0x8769], exifPtrEntry.data.count >= 4 else { return }
        let exifOffset = Int(Self.readUInt32(exifPtrEntry.data, at: 0, le: littleEndian))
        let exifIFD = Self.parseIFD(in: data, baseOffset: 0, ifdOffset: exifOffset, le: littleEndian)

        // Supplement DateTimeOriginal + SubSecTimeOriginal if needed
        if meta.captureDate == nil, let dtEntry = exifIFD[0x9003], let dtStr = Self.decodeASCII(dtEntry.data) {
            let subsec = exifIFD[0x9291].flatMap { Self.decodeASCII($0.data) }
            let (date, display) = Self.parseEXIFDate(dtStr, subsec: subsec)
            meta.captureDate = date
            meta.captureDateDisplay = display
        }

        // Parse Fujifilm MakerNote (EXIF tag 0x927C)
        guard let mnEntry = exifIFD[0x927C] else { return }
        let mnData = mnEntry.data
        guard mnData.count >= 12, Self.dataMatches(mnData, at: 0, bytes: Self.fujiMagic) else { return }

        let mnIFDOffset = Int(Self.readUInt32(mnData, at: 8, le: true))
        let mn = Self.parseIFD(in: mnData, baseOffset: 0, ifdOffset: mnIFDOffset, le: true)
        decodeFujifilmMakerNote(mn, into: &meta)
    }

    private func decodeFujifilmMakerNote(_ mn: [UInt16: IFDEntry], into meta: inout PhotoMetadata) {
        // 0x1003 Saturation / Color (also carries Acros & B&W film modes when 0x1401 is omitted)
        let rawSaturation = mn[0x1003].flatMap { Self.decodeUInt16($0.data, le: true) }
        let rawFilmMode = mn[0x1401].flatMap { Self.decodeUInt16($0.data, le: true) }

        // Film Simulation
        if let filmSim = Self.decodeFilmSimulation(filmMode: rawFilmMode, saturation: rawSaturation) {
            meta.filmSimulation = filmSim
        }

        // Color / Saturation (only meaningful for non-monochrome modes)
        if let rawSaturation, let colorStr = Self.decodeColorSaturation(rawSaturation) {
            meta.colorSaturation = colorStr
        }

        // 0x1001 Sharpness
        if let rawSharp = mn[0x1001].flatMap({ Self.decodeUInt16($0.data, le: true) }) {
            meta.sharpness = Self.decodeSharpness(rawSharp)
        }

        // 0x1002 White Balance + 0x1005 Color Temperature
        if let rawWB = mn[0x1002].flatMap({ Self.decodeUInt16($0.data, le: true) }) {
            let kelvin = mn[0x1005].flatMap { Self.decodeUInt16($0.data, le: true) }
            meta.whiteBalance = Self.decodeWhiteBalance(rawWB, kelvin: kelvin)
        }

        // 0x100A White Balance Fine Tune (2 x Int32: [Red, Blue], 20 units = 1 Fujifilm grid step)
        if let wbShiftEntry = mn[0x100A], wbShiftEntry.data.count >= 8 {
            let rawR = Self.readInt32(wbShiftEntry.data, at: 0, le: true)
            let rawB = Self.readInt32(wbShiftEntry.data, at: 4, le: true)
            let stepR = Int(round(Double(rawR) / 20.0))
            let stepB = Int(round(Double(rawB) / 20.0))
            meta.whiteBalanceShift = "R \(Self.signedInt(stepR)), B \(Self.signedInt(stepB))"
        }

        // 0x100E High ISO Noise Reduction (modern Fuji); fallback to 0x100B
        if let rawHINR = mn[0x100E].flatMap({ Self.decodeUInt16($0.data, le: true) }) {
            meta.highISONoiseReduction = Self.decodeHighISONoiseReduction(rawHINR)
        } else if let rawOldNR = mn[0x100B].flatMap({ Self.decodeUInt16($0.data, le: true) }) {
            meta.highISONoiseReduction = Self.decodeLegacyNoiseReduction(rawOldNR)
        }

        // 0x100F Clarity (Int32 scaled by 1000 -> -5..+5)
        if let rawClarity = mn[0x100F].flatMap({ Self.decodeInt32($0.data, le: true) }) {
            let clarityVal = Double(rawClarity) / 1000.0
            meta.clarity = Self.formatSignedDecimal(clarityVal)
        }

        // 0x1040 Shadow Tone & 0x1041 Highlight Tone (Int32, inverted: -raw / 16.0 -> -2..+4)
        if let rawShadow = mn[0x1040].flatMap({ Self.decodeInt32($0.data, le: true) }) {
            let val = -Double(rawShadow) / 16.0
            meta.shadowTone = Self.formatSignedDecimal(val)
        }
        if let rawHighlight = mn[0x1041].flatMap({ Self.decodeInt32($0.data, le: true) }) {
            let val = -Double(rawHighlight) / 16.0
            meta.highlightTone = Self.formatSignedDecimal(val)
        }

        // 0x1047 Grain Roughness + 0x104C Grain Size
        let rawGrainRough = mn[0x1047].flatMap { Self.decodeInt32($0.data, le: true) }
        let rawGrainSize = mn[0x104C].flatMap { Self.decodeUInt16($0.data, le: true) }
        if rawGrainRough != nil || rawGrainSize != nil {
            meta.grainEffect = Self.decodeGrainEffect(roughness: rawGrainRough, size: rawGrainSize)
        }

        // 0x1048 Color Chrome Effect
        if let rawCCE = mn[0x1048].flatMap({ Self.decodeInt32($0.data, le: true) }) {
            meta.colorChromeEffect = Self.decodeStrengthLevel(rawCCE)
        }

        // 0x104E Color Chrome FX Blue
        if let rawCCFB = mn[0x104E].flatMap({ Self.decodeInt32($0.data, le: true) }) {
            meta.colorChromeFXBlue = Self.decodeStrengthLevel(rawCCFB)
        }

        // 0x1400 / 0x1402 / 0x1403 / 0x140B Dynamic Range
        let drSetting = mn[0x1402].flatMap { Self.decodeUInt16($0.data, le: true) }
        let devDR = mn[0x1403].flatMap { Self.decodeUInt16($0.data, le: true) }
        let autoDR = mn[0x140B].flatMap { Self.decodeUInt16($0.data, le: true) }
        let drMode = mn[0x1400].flatMap { Self.decodeUInt16($0.data, le: true) }
        if drSetting != nil || devDR != nil || autoDR != nil || drMode != nil {
            meta.dynamicRange = Self.decodeDynamicRange(
                mode: drMode,
                setting: drSetting,
                developmentDR: devDR,
                autoDR: autoDR
            )
        }

        // 0x1100 Drive / Bracketing, 0x1101 Sequence Number, 0x1103 Drive Settings (for Burst Detection)
        meta.driveMode = mn[0x1100].flatMap { Self.decodeUInt16($0.data, le: true) }
        meta.sequenceNumber = mn[0x1101].flatMap { Self.decodeUInt16($0.data, le: true) }
        meta.driveSettings = mn[0x1103].flatMap { Self.decodeUInt32($0.data, le: true) }
    }

    // MARK: - Fujifilm Value Decoders

    private static func decodeFilmSimulation(filmMode: UInt16?, saturation: UInt16?) -> String? {
        // Fujifilm encodes Acros & Monochrome simulations in tag 0x1003 while omitting 0x1401.
        if let sat = saturation {
            switch sat {
            case 0x0300: return "Monochrome"
            case 0x0301: return "Monochrome + R Filter"
            case 0x0302: return "Monochrome + Ye Filter"
            case 0x0303: return "Monochrome + G Filter"
            case 0x0310: return "Sepia"
            case 0x0500: return "Acros"
            case 0x0501: return "Acros + R Filter"
            case 0x0502: return "Acros + Ye Filter"
            case 0x0503: return "Acros + G Filter"
            default: break
            }
        }

        guard let filmMode else { return nil }
        switch filmMode {
        case 0x0000: return "Provia / Standard"
        case 0x0100: return "F1 / Studio Portrait"
        case 0x0110: return "F1a / Studio Portrait Enhanced"
        case 0x0120: return "Astia / Soft"
        case 0x0130: return "F1c / Studio Portrait Sharp"
        case 0x0200: return "Velvia / Vivid"
        case 0x0300: return "F3 / Studio Portrait Ex"
        case 0x0400: return "Velvia"
        case 0x0500: return "PRO Neg. Std"
        case 0x0501: return "PRO Neg. Hi"
        case 0x0600: return "Classic Chrome"
        case 0x0700: return "Eterna / Cinema"
        case 0x0800: return "Classic Negative"
        case 0x0900: return "Eterna Bleach Bypass"
        case 0x0A00: return "Nostalgic Neg."
        case 0x0B00: return "REALA ACE"
        default: return String(format: "Film Mode (0x%04X)", filmMode)
        }
    }

    private static func decodeColorSaturation(_ raw: UInt16) -> String? {
        switch raw {
        case 0x0000: return "0 (Normal)"
        case 0x0080: return "+1 (Medium High)"
        case 0x0100: return "+2 (High)"
        case 0x00C0: return "+3 (Very High)"
        case 0x00E0: return "+4 (Highest)"
        case 0x0180: return "-1 (Medium Low)"
        case 0x0200, 0x0400: return "-2 (Low)"
        case 0x04C0: return "-3 (Very Low)"
        case 0x04E0: return "-4 (Lowest)"
        case 0x0300...0x0310, 0x0500...0x0503:
            return "B&W / Acros"
        default:
            return String(format: "0x%04X", raw)
        }
    }

    private static func decodeSharpness(_ raw: UInt16) -> String {
        switch raw {
        case 0x0000: return "-4 (Softest)"
        case 0x0001: return "-3 (Very Soft)"
        case 0x0002: return "-2 (Soft)"
        case 0x0082: return "-1 (Medium Soft)"
        case 0x0003: return "0 (Normal)"
        case 0x0084: return "+1 (Medium Hard)"
        case 0x0004: return "+2 (Hard)"
        case 0x0005: return "+3 (Very Hard)"
        case 0x0006: return "+4 (Hardest)"
        case 0x8000: return "Film Simulation"
        default: return String(format: "0x%04X", raw)
        }
    }

    private static func decodeWhiteBalance(_ raw: UInt16, kelvin: UInt16?) -> String {
        switch raw {
        case 0x0000: return "Auto"
        case 0x0001: return "Auto (White Priority)"
        case 0x0002: return "Auto (Ambience Priority)"
        case 0x0100: return "Daylight"
        case 0x0200: return "Shade"
        case 0x0300: return "Daylight Fluorescent"
        case 0x0301: return "Day White Fluorescent"
        case 0x0302: return "White Fluorescent"
        case 0x0303: return "Warm White Fluorescent"
        case 0x0304: return "Living Room Warm White"
        case 0x0400: return "Incandescent"
        case 0x0500: return "Flash"
        case 0x0600: return "Underwater"
        case 0x0F00: return "Custom 1"
        case 0x0F01: return "Custom 2"
        case 0x0F02: return "Custom 3"
        case 0x0F03: return "Custom 4"
        case 0x0F04: return "Custom 5"
        case 0x0FF0:
            if let kelvin, kelvin > 0 {
                return "\(kelvin)K"
            }
            return "Kelvin"
        default:
            if let kelvin, kelvin > 0 { return "\(kelvin)K" }
            return String(format: "0x%04X", raw)
        }
    }

    private static func decodeHighISONoiseReduction(_ raw: UInt16) -> String {
        switch raw {
        case 0x0000: return "0 (Normal)"
        case 0x0180: return "+1 (Medium Strong)"
        case 0x0100: return "+2 (Strong)"
        case 0x01C0: return "+3 (Very Strong)"
        case 0x01E0: return "+4 (Strongest)"
        case 0x0280: return "-1 (Medium Weak)"
        case 0x0200: return "-2 (Weak)"
        case 0x02C0: return "-3 (Very Weak)"
        case 0x02E0: return "-4 (Weakest)"
        default: return String(format: "0x%04X", raw)
        }
    }

    private static func decodeLegacyNoiseReduction(_ raw: UInt16) -> String {
        switch raw {
        case 0x0040: return "Low"
        case 0x0080: return "Normal"
        case 0x0100: return "N/A"
        default: return String(format: "0x%04X", raw)
        }
    }

    private static func decodeGrainEffect(roughness: Int32?, size: UInt16?) -> String {
        let roughText: String
        switch roughness ?? 0 {
        case 0: roughText = "Off"
        case 32: roughText = "Weak"
        case 64: roughText = "Strong"
        default: roughText = "\(roughness ?? 0)"
        }

        if roughText == "Off" {
            return "Off"
        }

        let sizeText: String?
        switch size {
        case 16: sizeText = "Small"
        case 32: sizeText = "Large"
        default: sizeText = nil
        }

        if let sizeText {
            return "\(roughText) · \(sizeText)"
        }
        return roughText
    }

    private static func decodeStrengthLevel(_ raw: Int32) -> String {
        switch raw {
        case 0: return "Off"
        case 32: return "Weak"
        case 64: return "Strong"
        default: return "\(raw)"
        }
    }

    private static func decodeDynamicRange(
        mode: UInt16?,
        setting: UInt16?,
        developmentDR: UInt16?,
        autoDR: UInt16?
    ) -> String {
        if setting == 0x0000 { // Auto
            if let effective = autoDR ?? developmentDR, effective > 0 {
                return "Auto (DR\(effective))"
            }
            return "Auto"
        }
        if let dev = developmentDR, dev > 0 {
            return "DR\(dev)"
        }
        if let auto = autoDR, auto > 0 {
            return "Auto (DR\(auto))"
        }
        switch setting {
        case 0x0100: return "DR100"
        case 0x0200: return "DR200"
        case 0x0201: return "DR400"
        default:
            return mode == 3 ? "Wide" : "Standard"
        }
    }

    // MARK: - Low-Level Binary IFD Readers

    private static func typeByteSize(_ type: UInt16) -> Int {
        switch type {
        case 1, 2, 6, 7: return 1
        case 3, 8: return 2
        case 4, 9, 11: return 4
        case 5, 10, 12: return 8
        default: return 1
        }
    }

    private static func parseIFD(
        in data: Data,
        baseOffset: Int,
        ifdOffset: Int,
        le: Bool,
        tagFilter: ((UInt16) -> Bool)? = nil
    ) -> [UInt16: IFDEntry] {
        var result: [UInt16: IFDEntry] = [:]
        let start = baseOffset + ifdOffset
        guard start >= 0, start + 2 <= data.count else { return result }

        let count = Int(readUInt16(data, at: start, le: le))
        let clampedCount = min(count, 512)
        if tagFilter == nil {
            result.reserveCapacity(clampedCount)
        }
        for i in 0..<clampedCount {
            let entryPos = start + 2 + (i * 12)
            guard entryPos + 12 <= data.count else { break }

            let tag = readUInt16(data, at: entryPos, le: le)
            if let tagFilter, !tagFilter(tag) { continue }
            let type = readUInt16(data, at: entryPos + 2, le: le)
            let cnt = readUInt32(data, at: entryPos + 4, le: le)
            let totalSize = typeByteSize(type) * Int(cnt)
            guard totalSize >= 0, totalSize <= 512 * 1024 else { continue }

            let payload: Data
            if totalSize <= 4 {
                payload = data.subdata(in: (entryPos + 8)..<(entryPos + 8 + totalSize))
            } else {
                let relOffset = Int(readUInt32(data, at: entryPos + 8, le: le))
                let absOffset = baseOffset + relOffset
                guard absOffset >= 0, absOffset + totalSize <= data.count else { continue }
                payload = data.subdata(in: absOffset..<(absOffset + totalSize))
            }

            result[tag] = IFDEntry(tag: tag, type: type, count: cnt, data: payload)
        }
        return result
    }

    private static func readUInt16(_ data: Data, at offset: Int, le: Bool) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1])
        return le ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        readUInt16(data, at: offset, le: false)
    }

    private static func readUInt32(_ data: Data, at offset: Int, le: Bool) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return le
            ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        readUInt32(data, at: offset, le: false)
    }

    private static func readInt32(_ data: Data, at offset: Int, le: Bool) -> Int32 {
        Int32(bitPattern: readUInt32(data, at: offset, le: le))
    }

    private static func decodeUInt16(_ data: Data, le: Bool) -> UInt16? {
        guard data.count >= 2 else { return nil }
        return readUInt16(data, at: 0, le: le)
    }

    private static func decodeUInt32(_ data: Data, le: Bool) -> UInt32? {
        guard data.count >= 4 else { return nil }
        return readUInt32(data, at: 0, le: le)
    }

    private static func decodeInt32(_ data: Data, le: Bool) -> Int32? {
        guard data.count >= 4 else { return nil }
        return readInt32(data, at: 0, le: le)
    }

    private static func decodeASCII(_ data: Data) -> String? {
        let trimmedBytes = data.prefix(while: { $0 != 0 })
        let str = String(decoding: trimmedBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? nil : str
    }

    // MARK: - Formatting & Merge Helpers

    private static func readOrientedPixelDimensions(at url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let orientationRaw = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        return (5...8).contains(orientationRaw) ? (h, w) : (w, h)
    }

    private static func fileSize(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map(Int64.init)
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let d = raw as? Double { return d }
        return nil
    }

    private static func formatFocalLength(_ mm: Double, equivalent35mm: Double?) -> String {
        let base = mm.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f mm", mm)
            : String(format: "%.1f mm", mm)
        if let eq = equivalent35mm, eq > 0, abs(eq - mm) >= 1.5 {
            return "\(base) (\(Int(round(eq))) mm eq.)"
        }
        return base
    }

    private static func formatAperture(_ f: Double) -> String {
        guard f > 0 else { return "—" }
        if f.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "f/%.0f", f)
        }
        return String(format: "f/%.1f", f)
    }

    private static func formatShutterSpeed(_ seconds: Double) -> String {
        guard seconds > 0 else { return "—" }
        if seconds >= 1.0 {
            if seconds.truncatingRemainder(dividingBy: 1) == 0 {
                return String(format: "%.0f s", seconds)
            }
            return String(format: "%.1f s", seconds)
        }
        let denom = max(1, Int(round(1.0 / seconds)))
        return "1/\(denom) s"
    }

    private static func formatExposureBias(_ ev: Double) -> String {
        if abs(ev) < 0.01 { return "0.0 EV" }
        return String(format: "%+.2f EV", ev)
    }

    private static func signedInt(_ value: Int) -> String {
        if value > 0 { return "+\(value)" }
        return "\(value)"
    }

    private static func formatSignedDecimal(_ value: Double) -> String {
        if abs(value) < 0.001 { return "0" }
        if abs(value.truncatingRemainder(dividingBy: 1)) < 0.01 {
            let rounded = Int(round(value))
            return signedInt(rounded)
        }
        return String(format: "%+.1f", value)
    }

    internal static func parseEXIFDate(_ string: String, subsec: String?) -> (Date?, String) {
        if let parsed = parseEXIFDateValid(string, subsec: subsec) {
            return (parsed.date, parsed.display)
        }
        return (nil, string.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private struct ParsedEXIFDateFields {
        let year: Int
        let month: Int
        let day: Int
        let hour: Int
        let minute: Int
        let second: Int
        let fractionalSeconds: Double
    }

    private static func parseEXIFDateOnly(_ string: String, subsec: String?) -> Date? {
        guard let fields = parseEXIFDateASCII(string, subsec: subsec) else {
            return nil
        }
        return makeLocalDate(fields)
    }

    private static func parseEXIFDateValid(_ string: String, subsec: String?) -> (date: Date, display: String)? {
        guard let fields = parseEXIFDateASCII(string, subsec: subsec) else {
            return nil
        }
        let date = makeLocalDate(fields)
        let display = formatDisplayDate(
            year: fields.year,
            month: fields.month,
            day: fields.day,
            hour: fields.hour,
            minute: fields.minute,
            second: fields.second
        )
        return (date, display)
    }

    @inline(__always)
    private static func isASCIIWhitespaceOrNull(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x00
    }

    @inline(__always)
    private static func parseTwoDigits(
        in utf8: String.UTF8View,
        index: inout String.UTF8View.Index,
        end: String.UTF8View.Index
    ) -> Int? {
        guard index < end else { return nil }
        let b0 = utf8[index]
        guard b0 >= 0x30 && b0 <= 0x39 else { return nil }
        utf8.formIndex(after: &index)
        guard index < end else { return nil }
        let b1 = utf8[index]
        guard b1 >= 0x30 && b1 <= 0x39 else { return nil }
        utf8.formIndex(after: &index)
        return Int(b0 - 0x30) * 10 + Int(b1 - 0x30)
    }

    @inline(__always)
    private static func parseFourDigits(
        in utf8: String.UTF8View,
        index: inout String.UTF8View.Index,
        end: String.UTF8View.Index
    ) -> Int? {
        guard let hi = parseTwoDigits(in: utf8, index: &index, end: end),
              let lo = parseTwoDigits(in: utf8, index: &index, end: end) else {
            return nil
        }
        return hi * 100 + lo
    }

    private static func parseFractionalDigits(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index,
        to end: String.UTF8View.Index
    ) -> Double? {
        guard start < end else { return nil }
        var idx = start
        var numerator: Double = 0
        var divisor: Double = 1
        var significantDigits = 0
        while idx < end {
            let b = utf8[idx]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            if significantDigits < 15 {
                numerator = numerator * 10 + Double(b - 0x30)
                divisor *= 10
                significantDigits += 1
            }
            utf8.formIndex(after: &idx)
        }
        return numerator / divisor
    }

    private static func parseSubsecString(_ subsec: String) -> Double? {
        let utf8 = subsec.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && isASCIIWhitespaceOrNull(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespaceOrNull(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }
        return parseFractionalDigits(in: utf8, from: start, to: end)
    }

    /// Zero-allocation pure-Swift ASCII parser for `"YYYY:MM:DD HH:MM:SS"` with optional inline or separate subseconds.
    private static func parseEXIFDateASCII(_ string: String, subsec: String?) -> ParsedEXIFDateFields? {
        let utf8 = string.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && isASCIIWhitespaceOrNull(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespaceOrNull(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }

        var idx = start
        guard let year = parseFourDigits(in: utf8, index: &idx, end: end),
              idx < end, utf8[idx] == 0x3A else { return nil } // ':'
        utf8.formIndex(after: &idx)

        guard let month = parseTwoDigits(in: utf8, index: &idx, end: end),
              idx < end, utf8[idx] == 0x3A else { return nil } // ':'
        utf8.formIndex(after: &idx)

        guard let day = parseTwoDigits(in: utf8, index: &idx, end: end),
              idx < end, utf8[idx] == 0x20 else { return nil } // ' '
        utf8.formIndex(after: &idx)

        guard let hour = parseTwoDigits(in: utf8, index: &idx, end: end),
              idx < end, utf8[idx] == 0x3A else { return nil } // ':'
        utf8.formIndex(after: &idx)

        guard let minute = parseTwoDigits(in: utf8, index: &idx, end: end),
              idx < end, utf8[idx] == 0x3A else { return nil } // ':'
        utf8.formIndex(after: &idx)

        guard let second = parseTwoDigits(in: utf8, index: &idx, end: end) else { return nil }

        var fractionalSeconds: Double = 0
        var hasInlineSubsec = false
        if idx < end {
            guard utf8[idx] == 0x2E else { return nil } // '.'
            utf8.formIndex(after: &idx)
            guard let inlineFrac = parseFractionalDigits(in: utf8, from: idx, to: end) else {
                return nil
            }
            fractionalSeconds = inlineFrac
            hasInlineSubsec = true
        }

        guard year >= 1 && year <= 9999,
              month >= 1 && month <= 12,
              day >= 1 && day <= daysInMonth(month, year: year),
              hour >= 0 && hour <= 23,
              minute >= 0 && minute <= 59,
              second >= 0 && second <= 59 else {
            return nil
        }

        if !hasInlineSubsec, let subsec, let parsedSubsec = parseSubsecString(subsec) {
            fractionalSeconds = parsedSubsec
        }

        return ParsedEXIFDateFields(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            fractionalSeconds: fractionalSeconds
        )
    }

    @inline(__always)
    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    @inline(__always)
    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    /// Converts parsed Gregorian civil wall-clock components into a local-timezone `Date`
    /// matching `DateFormatter(locale: en_US_POSIX)` local timezone semantics without ICU allocations.
    private static func makeLocalDate(_ fields: ParsedEXIFDateFields) -> Date {
        let y = fields.month <= 2 ? fields.year - 1 : fields.year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mPrime = fields.month + (fields.month > 2 ? -3 : 9)
        let doy = (153 * mPrime + 2) / 5 + fields.day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = Int64(era) * 146097 + Int64(doe) - 719468
        let wallSeconds = days * 86400
            + Int64(fields.hour) * 3600
            + Int64(fields.minute) * 60
            + Int64(fields.second)

        let tz = TimeZone.current
        let approxUTC = Date(timeIntervalSince1970: Double(wallSeconds))
        let offset1 = Int64(tz.secondsFromGMT(for: approxUTC))
        let candidate1 = Date(timeIntervalSince1970: Double(wallSeconds - offset1))
        let offset2 = Int64(tz.secondsFromGMT(for: candidate1))
        let base = Date(timeIntervalSince1970: Double(wallSeconds - offset2))
        return fields.fractionalSeconds == 0 ? base : base.addingTimeInterval(fields.fractionalSeconds)
    }

    private static func formatDisplayDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int
    ) -> String {
        String(unsafeUninitializedCapacity: 19) { buf in
            buf[0] = UInt8(0x30 + (year / 1000) % 10)
            buf[1] = UInt8(0x30 + (year / 100) % 10)
            buf[2] = UInt8(0x30 + (year / 10) % 10)
            buf[3] = UInt8(0x30 + year % 10)
            buf[4] = 0x2D // '-'
            buf[5] = UInt8(0x30 + month / 10)
            buf[6] = UInt8(0x30 + month % 10)
            buf[7] = 0x2D // '-'
            buf[8] = UInt8(0x30 + day / 10)
            buf[9] = UInt8(0x30 + day % 10)
            buf[10] = 0x20 // ' '
            buf[11] = UInt8(0x30 + hour / 10)
            buf[12] = UInt8(0x30 + hour % 10)
            buf[13] = 0x3A // ':'
            buf[14] = UInt8(0x30 + minute / 10)
            buf[15] = UInt8(0x30 + minute % 10)
            buf[16] = 0x3A // ':'
            buf[17] = UInt8(0x30 + second / 10)
            buf[18] = UInt8(0x30 + second % 10)
            return 19
        }
    }

    private func merge(primary: PhotoMetadata, into base: PhotoMetadata) -> PhotoMetadata {
        var out = primary
        out.rawFileSizeBytes = base.rawFileSizeBytes ?? primary.rawFileSizeBytes
        out.jpegFileSizeBytes = base.jpegFileSizeBytes ?? primary.jpegFileSizeBytes
        return out
    }

    private func supplement(from extra: PhotoMetadata, into base: PhotoMetadata) -> PhotoMetadata {
        var out = base
        out.cameraMake = out.cameraMake ?? extra.cameraMake
        out.cameraModel = out.cameraModel ?? extra.cameraModel
        out.lensModel = out.lensModel ?? extra.lensModel
        out.focalLength = out.focalLength ?? extra.focalLength
        out.aperture = out.aperture ?? extra.aperture
        out.shutterSpeed = out.shutterSpeed ?? extra.shutterSpeed
        out.iso = out.iso ?? extra.iso
        out.exposureBias = out.exposureBias ?? extra.exposureBias
        out.captureDate = out.captureDate ?? extra.captureDate
        out.captureDateDisplay = out.captureDateDisplay ?? extra.captureDateDisplay
        out.filmSimulation = out.filmSimulation ?? extra.filmSimulation
        out.dynamicRange = out.dynamicRange ?? extra.dynamicRange
        out.grainEffect = out.grainEffect ?? extra.grainEffect
        out.highlightTone = out.highlightTone ?? extra.highlightTone
        out.shadowTone = out.shadowTone ?? extra.shadowTone
        out.colorSaturation = out.colorSaturation ?? extra.colorSaturation
        out.sharpness = out.sharpness ?? extra.sharpness
        out.highISONoiseReduction = out.highISONoiseReduction ?? extra.highISONoiseReduction
        out.colorChromeEffect = out.colorChromeEffect ?? extra.colorChromeEffect
        out.colorChromeFXBlue = out.colorChromeFXBlue ?? extra.colorChromeFXBlue
        out.clarity = out.clarity ?? extra.clarity
        out.whiteBalance = out.whiteBalance ?? extra.whiteBalance
        out.whiteBalanceShift = out.whiteBalanceShift ?? extra.whiteBalanceShift
        out.driveMode = out.driveMode ?? extra.driveMode
        out.sequenceNumber = out.sequenceNumber ?? extra.sequenceNumber
        out.driveSettings = out.driveSettings ?? extra.driveSettings
        return out
    }
}
