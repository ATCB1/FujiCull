import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PreviewDiskCacheStats: Sendable {
    public let fileCount: Int
    public let totalBytes: Int64

    public var formattedSize: String {
        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.1f MB", mb)
    }
}

public struct DiskCachedProxy: Sendable {
    public let image: CGImage
    public let nativePixelSize: CGSize
    public let isLensCorrectionSupported: Bool
}

/// Application Support disk cache for pre-rendered screen-sized RAW and JPEG proxies.
/// Keyed by canonical file path, modification date, file size, role, lens-correction state, and proxy size.
/// Format: 16-byte binary header ("FCPR", u32 nativeW, u32 nativeH, u8 flags, 3 reserved) + Display P3 JPEG bytes.
public struct PreviewDiskCache: Sendable {
    private static let magic: [UInt8] = [0x46, 0x43, 0x50, 0x52] // "FCPR"
    private static let headerSize = 16

    public let cacheDirectory: URL

    public init(cacheDirectory: URL? = nil) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = appSupport
                .appendingPathComponent("FujiCull", isDirectory: true)
                .appendingPathComponent("PreviewCache", isDirectory: true)
        }
    }

    public func cacheKey(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        maxPixelSize: Int,
        fingerprint: FileFingerprint? = nil
    ) -> String {
        let canonical = url.standardizedFileURL.path
        let modTimeMs: Int64
        let fileSize: Int64
        if let fingerprint {
            modTimeMs = fingerprint.modificationTimeMs
            fileSize = fingerprint.fileSize
        } else {
            let freshURL = URL(fileURLWithPath: canonical)
            let vals = try? freshURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let modTime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
            modTimeMs = Int64(modTime * 1000)
            fileSize = Int64(vals?.fileSize ?? 0)
        }
        let lensFlag = (role == .raw && lensCorrectionEnabled) ? "L1" : "L0"
        let rawInput = "\(canonical)|\(modTimeMs)|\(fileSize)|\(role.rawValue)|\(lensFlag)|\(maxPixelSize)"
        let digest = SHA256.hash(data: Data(rawInput.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func fileURL(forKey key: String) -> URL {
        cacheDirectory.appendingPathComponent("\(key).fcpreview", isDirectory: false)
    }

    public func hasCachedProxy(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        maxPixelSize: Int,
        fingerprint: FileFingerprint? = nil
    ) -> Bool {
        let key = cacheKey(
            for: url,
            role: role,
            lensCorrectionEnabled: lensCorrectionEnabled,
            maxPixelSize: maxPixelSize,
            fingerprint: fingerprint
        )
        return FileManager.default.fileExists(atPath: fileURL(forKey: key).path)
    }

    public func loadProxy(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        maxPixelSize: Int,
        fingerprint: FileFingerprint? = nil
    ) -> DiskCachedProxy? {
        let key = cacheKey(
            for: url,
            role: role,
            lensCorrectionEnabled: lensCorrectionEnabled,
            maxPixelSize: maxPixelSize,
            fingerprint: fingerprint
        )
        let pathURL = fileURL(forKey: key)

        return autoreleasepool {
            guard let data = try? Data(contentsOf: pathURL),
                  data.count > Self.headerSize else {
                return nil
            }

            // Validate 16-byte header
            for i in 0..<4 {
                if data[i] != Self.magic[i] { return nil }
            }
            let nativeW = readUInt32LE(data, at: 4)
            let nativeH = readUInt32LE(data, at: 8)
            let flags = data[12]
            let lensSupported = (flags & 0x01) != 0

            let jpegData = data.subdata(in: Self.headerSize..<data.count)
            guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
                return nil
            }
            let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else {
                return nil
            }

            let size = (nativeW > 0 && nativeH > 0)
                ? CGSize(width: CGFloat(nativeW), height: CGFloat(nativeH))
                : CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

            return DiskCachedProxy(
                image: cgImage,
                nativePixelSize: size,
                isLensCorrectionSupported: lensSupported
            )
        }
    }

    public func storeProxy(
        _ image: CGImage,
        nativePixelSize: CGSize,
        isLensCorrectionSupported: Bool,
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        maxPixelSize: Int,
        fingerprint: FileFingerprint? = nil
    ) {
        autoreleasepool {
            let fm = FileManager.default
            if !fm.fileExists(atPath: cacheDirectory.path) {
                try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            }

            let mutableData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                mutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return
            }

            let props: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return }

            var payload = Data(capacity: Self.headerSize + mutableData.length)
            payload.append(contentsOf: Self.magic)
            appendUInt32LE(UInt32(max(0, Int(round(nativePixelSize.width)))), to: &payload)
            appendUInt32LE(UInt32(max(0, Int(round(nativePixelSize.height)))), to: &payload)
            let flags: UInt8 = isLensCorrectionSupported ? 0x01 : 0x00
            payload.append(flags)
            payload.append(contentsOf: [0, 0, 0])
            payload.append(mutableData as Data)

            let key = cacheKey(
                for: url,
                role: role,
                lensCorrectionEnabled: lensCorrectionEnabled,
                maxPixelSize: maxPixelSize,
                fingerprint: fingerprint
            )
            try? payload.write(to: fileURL(forKey: key), options: [.atomic])
        }
    }

    public func stats() -> PreviewDiskCacheStats {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return PreviewDiskCacheStats(fileCount: 0, totalBytes: 0)
        }

        var count = 0
        var total: Int64 = 0
        for item in items where item.pathExtension == "fcpreview" {
            let vals = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if vals?.isRegularFile == true {
                count += 1
                total += Int64(vals?.fileSize ?? 0)
            }
        }
        return PreviewDiskCacheStats(fileCount: count, totalBytes: total)
    }

    /// Removes ONLY `.fcpreview` cache files inside FujiCull's Application Support preview cache folder.
    public func clearCache() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for item in items where item.pathExtension == "fcpreview" {
            try? fm.removeItem(at: item)
        }
    }

    /// Trims oldest preview cache files if disk usage exceeds `maxBytes` (default 2 GB).
    public func trimIfExceeding(maxBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for item in items where item.pathExtension == "fcpreview" {
            let vals = try? item.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let date = vals?.contentModificationDate ?? .distantPast
            entries.append((item, size, date))
            total += size
        }

        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        let target = Int64(Double(maxBytes) * 0.8)
        for entry in entries {
            guard total > target else { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
