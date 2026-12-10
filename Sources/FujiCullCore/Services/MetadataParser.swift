import Foundation
import ImageIO

/// Native Swift EXIF + TIFF + binary Fujifilm MakerNote parser (zero external CLI tools).
/// Verified against real Fujifilm X-S20 (`.RAF` / `.JPG`) and GFX100RF (`.JPG`) files.
public struct MetadataParser: Sendable {
    public init() {}

    /// Parses full EXIF and Fujifilm MakerNote metadata for a `PhotoPair`.
    /// Reads only compact file headers (~256 KB) for instant response even on 100MP files.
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

        // If RAW is present, prefer RAW's true sensor dimensions (e.g., 6240x4160) if higher than JPEG or missing.
        if let rawURL = pair.rawURL {
            if let (w, h) = Self.readOrientedPixelDimensions(at: rawURL) {
                if meta.pixelWidth == nil || (w * h) >= ((meta.pixelWidth ?? 0) * (meta.pixelHeight ?? 0)) {
                    meta.pixelWidth = w
                    meta.pixelHeight = h
                }
            }
            // If JPEG lacked Fujifilm MakerNote (e.g., edited JPEG) or failed, supplement from RAW.
            if !meta.hasFujifilmMetadata || meta.captureDate == nil || meta.sequenceNumber == nil {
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

    /// Lightweight fast read of capture date & Fujifilm burst tags (`0x1100`, `0x1101`, `0x1103`)
    /// for quick burst grouping and SD-card date grouping across hundreds of files.
    public func parseCaptureAndBurstInfo(at url: URL) -> (date: Date?, driveMode: UInt16?, sequenceNumber: UInt16?, driveSettings: UInt32?) {
        let meta = parseFile(at: url)
        return (meta.captureDate, meta.driveMode, meta.sequenceNumber, meta.driveSettings)
    }

    // MARK: - ImageIO Standard EXIF Extraction

    private func populateFromImageIO(url: URL, into meta: inout PhotoMetadata) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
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

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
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
    }

    // MARK: - Binary EXIF / RAF Header Extraction & Fujifilm MakerNote Parser

    /// Extracts the raw TIFF EXIF segment from a JPEG or a Fujifilm `.RAF` file by reading only the header.
    private static func extractEXIFTIFFData(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let initial = try? handle.read(upToCount: 256 * 1024), initial.count >= 16 else {
            return nil
        }

        let rafMagic = Data("FUJIFILMCCD-RAW".utf8)
        let jpegHeaderData: Data

        if initial.prefix(rafMagic.count) == rafMagic {
            guard initial.count >= 92 else { return nil }
            let jpegOffset = readUInt32BE(initial, at: 84)
            let jpegLength = readUInt32BE(initial, at: 88)
            guard jpegOffset > 0, jpegLength > 16 else { return nil }

            let readCount = Int(min(UInt64(jpegLength), 256 * 1024))
            if UInt64(jpegOffset) + UInt64(readCount) <= UInt64(initial.count) {
                let start = Int(jpegOffset)
                jpegHeaderData = initial.subdata(in: start..<(start + readCount))
            } else {
                do {
                    try handle.seek(toOffset: UInt64(jpegOffset))
                    guard let chunk = try handle.read(upToCount: readCount) else { return nil }
                    jpegHeaderData = chunk
                } catch {
                    return nil
                }
            }
        } else {
            jpegHeaderData = initial
        }

        return findEXIFTIFFInJPEG(jpegHeaderData)
    }

    private static func findEXIFTIFFInJPEG(_ data: Data) -> Data? {
        guard data.count >= 4, data[0] == 0xFF, data[1] == 0xD8 else { return nil }
        let exifHeader = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) // "Exif\0\0"
        var pos = 2
        while pos + 4 <= data.count {
            guard data[pos] == 0xFF else { break }
            let marker = data[pos + 1]
            if marker == 0xD9 || marker == 0xDA { break }
            let segLen = Int(readUInt16BE(data, at: pos + 2))
            guard segLen >= 2 else { break }
            if marker == 0xE1 && pos + 10 <= data.count {
                let headerSlice = data.subdata(in: (pos + 4)..<(pos + 10))
                if headerSlice == exifHeader {
                    let tiffStart = pos + 10
                    let segEnd = min(pos + 2 + segLen, data.count)
                    if segEnd > tiffStart {
                        return data.subdata(in: tiffStart..<segEnd)
                    }
                }
            }
            pos += 2 + segLen
        }
        return nil
    }

    private struct IFDEntry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        let data: Data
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
        let fujiMagic = Data("FUJIFILM".utf8)
        guard mnData.count >= 12, mnData.prefix(8) == fujiMagic else { return }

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
        le: Bool
    ) -> [UInt16: IFDEntry] {
        var result: [UInt16: IFDEntry] = [:]
        let start = baseOffset + ifdOffset
        guard start >= 0, start + 2 <= data.count else { return result }

        let count = Int(readUInt16(data, at: start, le: le))
        for i in 0..<min(count, 512) {
            let entryPos = start + 2 + (i * 12)
            guard entryPos + 12 <= data.count else { break }

            let tag = readUInt16(data, at: entryPos, le: le)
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
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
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

    private static func parseEXIFDate(_ string: String, subsec: String?) -> (Date?, String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard var date = formatter.date(from: trimmed) else {
            return (nil, trimmed)
        }
        if let subsec = subsec?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subsec.isEmpty,
           let frac = Double("0.\(subsec)") {
            date = date.addingTimeInterval(frac)
        }
        let displayFmt = DateFormatter()
        displayFmt.locale = Locale(identifier: "en_US_POSIX")
        displayFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return (date, displayFmt.string(from: date))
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
