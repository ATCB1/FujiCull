import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal

public enum DecodeTier: Hashable, Sendable {
    case proxy(maxPixelSize: Int)
    case full

    public var keyComponent: String {
        switch self {
        case .proxy(let maxPx): return "proxy\(maxPx)"
        case .full: return "full"
        }
    }

    public var isFullResolution: Bool {
        if case .full = self { return true }
        return false
    }
}

public struct DecodedPhotoImage: Sendable {
    public let image: CGImage
    public let tier: DecodeTier
    /// Upright full native pixel dimensions of the underlying photo (e.g., 11648x8736 even when `image` is a 2560px proxy).
    public let nativePixelSize: CGSize
    /// For RAW files, reports `CIRAWFilter.isLensCorrectionSupported`. Always `true` for JPEGs.
    public let isLensCorrectionSupported: Bool

    public init(
        image: CGImage,
        tier: DecodeTier,
        nativePixelSize: CGSize,
        isLensCorrectionSupported: Bool
    ) {
        self.image = image
        self.tier = tier
        self.nativePixelSize = nativePixelSize
        self.isLensCorrectionSupported = isLensCorrectionSupported
    }

    /// True if `image` already covers full native resolution (no Stage 2 full decode needed).
    public var coversFullResolution: Bool {
        tier.isFullResolution
            || (CGFloat(image.width) >= nativePixelSize.width * 0.98
                && CGFloat(image.height) >= nativePixelSize.height * 0.98)
    }
}

public enum ImageDecodeError: LocalizedError, Sendable {
    case unsupportedRAW(URL)
    case rawOutputUnavailable(URL)
    case jpegLoadFailed(URL)
    case cgImageRenderFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .unsupportedRAW(let url):
            return "Unable to open RAW file with CIRAWFilter: \(url.lastPathComponent)"
        case .rawOutputUnavailable(let url):
            return "CIRAWFilter produced no image output for: \(url.lastPathComponent)"
        case .jpegLoadFailed(let url):
            return "Unable to load JPEG image: \(url.lastPathComponent)"
        case .cgImageRenderFailed(let url):
            return "Failed to render image into display buffer: \(url.lastPathComponent)"
        }
    }
}

/// Thread-safe wrapper around Apple's Metal-backed `CIContext`.
private final class SharedCIContextBox: @unchecked Sendable {
    let context: CIContext
    let fallbackContext: CIContext
    let outputColorSpace: CGColorSpace

    init() {
        let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        let outSpace = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()

        let metalOptions: [CIContextOption: Any] = [
            .workingColorSpace: workingSpace,
            .cacheIntermediates: false,
            .useSoftwareRenderer: false
        ]

        let softwareOptions: [CIContextOption: Any] = [
            .workingColorSpace: workingSpace,
            .cacheIntermediates: false,
            .useSoftwareRenderer: true
        ]

        if let device = MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: device, options: metalOptions)
        } else {
            self.context = CIContext(options: metalOptions)
        }
        self.fallbackContext = CIContext(options: softwareOptions)
        self.outputColorSpace = outSpace
    }

    func renderCGImage(_ image: CIImage, from extent: CGRect) -> CGImage? {
        if let gpuImage = context.createCGImage(
            image,
            from: extent,
            format: .RGBA8,
            colorSpace: outputColorSpace
        ) {
            return gpuImage
        }
        return fallbackContext.createCGImage(
            image,
            from: extent,
            format: .RGBA8,
            colorSpace: outputColorSpace
        )
    }
}

/// Decodes true demosaiced RAW files via `CIRAWFilter` (never embedded JPEG previews)
/// and EXIF-oriented JPEGs through a shared Metal-backed `CIContext`, supporting fast
/// Stage 1 screen-sized proxies and lazy Stage 2 full 1:1 decodes.
public struct RawImageDecoder: Sendable {
    private let contextBox: SharedCIContextBox

    public init() {
        self.contextBox = SharedCIContextBox()
    }

    /// Decodes a RAW file using `CIRAWFilter` full demosaicing (never embedded JPEG preview).
    /// - When `tier == .proxy(maxPixelSize)`, sets `CIRAWFilter.scaleFactor` to fit `maxPixelSize`
    ///   so 100MP files render fast and lightweight for Fit-to-View.
    /// - Applies `isLensCorrectionEnabled` when `isLensCorrectionSupported` is true.
    public func decodeRAW(
        at url: URL,
        tier: DecodeTier = .full,
        lensCorrectionEnabled: Bool = true
    ) throws -> DecodedPhotoImage {
        guard let rawFilter = CIRAWFilter(imageURL: url) else {
            throw ImageDecodeError.unsupportedRAW(url)
        }

        // Disable draft mode so even screen proxies use genuine neutral RAW demosaicing.
        rawFilter.isDraftModeEnabled = false
        rawFilter.extendedDynamicRangeAmount = 0.0
        rawFilter.isGamutMappingEnabled = true

        // Apply EXIF orientation explicitly so upright dimensions match JPEG identically.
        var exifOrientation = rawFilter.orientation
        if let rawOrientationValue = rawFilter.properties[kCGImagePropertyOrientation as String] as? UInt32,
           let parsed = CGImagePropertyOrientation(rawValue: rawOrientationValue) {
            exifOrientation = parsed
            rawFilter.orientation = parsed
        }

        let lensSupported = rawFilter.isLensCorrectionSupported
        if lensSupported {
            rawFilter.isLensCorrectionEnabled = lensCorrectionEnabled
        }

        // Compute upright native pixel dimensions for accurate 1:1 zoom mapping
        let rawNative = rawFilter.nativeSize
        let swapsDims: Bool
        switch exifOrientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            swapsDims = true
        default:
            swapsDims = false
        }
        let nativeUprightSize = CGSize(
            width: swapsDims ? rawNative.height : rawNative.width,
            height: swapsDims ? rawNative.width : rawNative.height
        )

        switch tier {
        case .proxy(let maxPixelSize):
            let maxNativeDim = max(nativeUprightSize.width, nativeUprightSize.height)
            if maxNativeDim > CGFloat(maxPixelSize), maxNativeDim > 0 {
                let factor = max(0.05, min(1.0, Float(maxPixelSize) / Float(maxNativeDim)))
                rawFilter.scaleFactor = factor
            } else {
                rawFilter.scaleFactor = 1.0
            }
        case .full:
            rawFilter.scaleFactor = 1.0
        }

        guard let outputImage = rawFilter.outputImage else {
            throw ImageDecodeError.rawOutputUnavailable(url)
        }

        let extent = outputImage.extent
        guard !extent.isEmpty, extent.width > 0, extent.height > 0 else {
            throw ImageDecodeError.rawOutputUnavailable(url)
        }

        guard let cgImage = contextBox.renderCGImage(outputImage, from: extent) else {
            throw ImageDecodeError.cgImageRenderFailed(url)
        }

        let finalNativeSize = (nativeUprightSize.width > 0 && nativeUprightSize.height > 0)
            ? nativeUprightSize
            : CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

        return DecodedPhotoImage(
            image: cgImage,
            tier: tier,
            nativePixelSize: finalNativeSize,
            isLensCorrectionSupported: lensSupported
        )
    }

    /// Decodes a JPEG file either as a fast ImageIO screen-sized proxy (Stage 1)
    /// or a full-resolution EXIF-oriented image (Stage 2).
    public func decodeJPEG(
        at url: URL,
        tier: DecodeTier = .full
    ) throws -> DecodedPhotoImage {
        let nativeSize = Self.readOrientedNativeSize(at: url)

        if case .proxy(let maxPixelSize) = tier {
            // Fast hardware-accelerated downsampled decode via ImageIO (never allocates a full 100MP buffer!)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw ImageDecodeError.jpegLoadFailed(url)
            }
            let proxyOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let proxyCG = CGImageSourceCreateThumbnailAtIndex(source, 0, proxyOptions as CFDictionary) {
                let resolvedNative = nativeSize
                    ?? CGSize(width: CGFloat(proxyCG.width), height: CGFloat(proxyCG.height))
                return DecodedPhotoImage(
                    image: proxyCG,
                    tier: tier,
                    nativePixelSize: resolvedNative,
                    isLensCorrectionSupported: true
                )
            }
        }

        // Full-resolution Stage 2 decode (respecting EXIF orientation and color profile)
        if let ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            let extent = ciImage.extent
            if !extent.isEmpty, extent.width > 0, extent.height > 0,
               let rendered = contextBox.renderCGImage(ciImage, from: extent) {
                let size = CGSize(width: CGFloat(rendered.width), height: CGFloat(rendered.height))
                return DecodedPhotoImage(
                    image: rendered,
                    tier: .full,
                    nativePixelSize: size,
                    isLensCorrectionSupported: true
                )
            }
        }

        // Fallback via ImageIO + explicit CoreGraphics EXIF orientation transform
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let rawCG = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageDecodeError.jpegLoadFailed(url)
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let finalCG: CGImage
        if orientation == .up {
            finalCG = rawCG
        } else if let oriented = Self.orientCGImage(rawCG, orientation: orientation) {
            finalCG = oriented
        } else {
            throw ImageDecodeError.cgImageRenderFailed(url)
        }

        return DecodedPhotoImage(
            image: finalCG,
            tier: .full,
            nativePixelSize: CGSize(width: CGFloat(finalCG.width), height: CGFloat(finalCG.height)),
            isLensCorrectionSupported: true
        )
    }

    /// Unified decode entry point for main viewer display.
    public func decodeImage(
        at url: URL,
        role: ImageRole,
        tier: DecodeTier,
        lensCorrectionEnabled: Bool
    ) throws -> DecodedPhotoImage {
        switch role {
        case .raw:
            return try decodeRAW(
                at: url,
                tier: tier,
                lensCorrectionEnabled: lensCorrectionEnabled
            )
        case .jpeg:
            return try decodeJPEG(at: url, tier: tier)
        }
    }

    /// Fast thumbnail decoding for filmstrip and Gallery View via `CGImageSourceCreateThumbnailAtIndex`.
    public func decodeThumbnail(at url: URL, maxPixelSize: Int = 360) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let fastOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]

        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, fastOptions as CFDictionary) {
            return thumb
        }

        let fallbackOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOptions as CFDictionary)
    }

    // MARK: - Helpers

    private static func readOrientedNativeSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let orientationRaw = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let swaps = (5...8).contains(orientationRaw)
        return CGSize(width: CGFloat(swaps ? h : w), height: CGFloat(swaps ? w : h))
    }

    private static func orientCGImage(
        _ image: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        let swapsDimensions: Bool
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            swapsDimensions = true
        default:
            swapsDimensions = false
        }

        let dstW = Int(swapsDimensions ? srcH : srcW)
        let dstH = Int(swapsDimensions ? srcW : srcH)
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        switch orientation {
        case .up:
            break
        case .upMirrored:
            ctx.translateBy(x: srcW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case .down:
            ctx.translateBy(x: srcW, y: srcH)
            ctx.rotate(by: .pi)
        case .downMirrored:
            ctx.translateBy(x: 0, y: srcH)
            ctx.scaleBy(x: 1, y: -1)
        case .leftMirrored:
            ctx.translateBy(x: srcH, y: srcW)
            ctx.rotate(by: -.pi / 2)
            ctx.scaleBy(x: 1, y: -1)
        case .right:
            ctx.translateBy(x: 0, y: srcW)
            ctx.rotate(by: -.pi / 2)
        case .rightMirrored:
            ctx.rotate(by: .pi / 2)
            ctx.scaleBy(x: 1, y: -1)
        case .left:
            ctx.translateBy(x: srcH, y: 0)
            ctx.rotate(by: .pi / 2)
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }
}
