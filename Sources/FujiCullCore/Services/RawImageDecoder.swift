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
    /// True only when a true RAW demosaic stalled/failed and we fell back to the embedded preview for display.
    public let isFallbackEmbeddedPreview: Bool

    public init(
        image: CGImage,
        tier: DecodeTier,
        nativePixelSize: CGSize,
        isLensCorrectionSupported: Bool,
        isFallbackEmbeddedPreview: Bool = false
    ) {
        self.image = image
        self.tier = tier
        self.nativePixelSize = nativePixelSize
        self.isLensCorrectionSupported = isLensCorrectionSupported
        self.isFallbackEmbeddedPreview = isFallbackEmbeddedPreview
    }

    /// True if `image` already covers full native resolution (no Stage 2 full decode needed).
    public var coversFullResolution: Bool {
        if isFallbackEmbeddedPreview { return true }
        return tier.isFullResolution
            || (CGFloat(image.width) >= nativePixelSize.width * 0.98
                && CGFloat(image.height) >= nativePixelSize.height * 0.98)
    }
}

public enum ImageDecodeError: LocalizedError, Sendable {
    case unsupportedRAW(URL)
    case rawOutputUnavailable(URL)
    case jpegLoadFailed(URL)
    case cgImageRenderFailed(URL)
    case timedOut(URL, seconds: Double)
    case cancelled(URL)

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
        case .timedOut(let url, let seconds):
            return "RAW decode timed out after \(Int(round(seconds)))s for \(url.lastPathComponent)."
        case .cancelled(let url):
            return "Decode cancelled for \(url.lastPathComponent)."
        }
    }
}

/// Isolated `CIContext` worker so two concurrent RAW decodes never contend on the same Metal `CIContext`.
private final class CIContextWorker: @unchecked Sendable {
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
        autoreleasepool {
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
}

/// Single-shot lock-guarded continuation gate supporting immediate cancellation and hard timeout.
private final class DecodeAsyncGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var timeoutWorkItem: DispatchWorkItem?
    private var isDone = false
    private var isCancelled = false

    var shouldAbort: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDone || isCancelled
    }

    func install(
        _ continuation: CheckedContinuation<T, Error>,
        timeoutQueue: DispatchQueue,
        timeoutSeconds: TimeInterval,
        onTimeout: @escaping @Sendable () -> Error
    ) {
        lock.lock()
        if isDone || isCancelled {
            isDone = true
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let item = DispatchWorkItem { [weak self] in
            self?.finish(with: .failure(onTimeout()))
        }
        self.timeoutWorkItem = item
        lock.unlock()
        timeoutQueue.asyncAfter(deadline: .now() + timeoutSeconds, execute: item)
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let cont = isDone ? nil : continuation
        let item = timeoutWorkItem
        isDone = true
        continuation = nil
        timeoutWorkItem = nil
        lock.unlock()
        item?.cancel()
        cont?.resume(throwing: CancellationError())
    }

    func finish(with result: Result<T, Error>) {
        lock.lock()
        guard !isDone else {
            lock.unlock()
            return
        }
        isDone = true
        let cont = continuation
        let item = timeoutWorkItem
        continuation = nil
        timeoutWorkItem = nil
        lock.unlock()
        item?.cancel()
        cont?.resume(with: result)
    }
}

/// Dedicated bounded GCD decode pool keeping all heavy `CIRAWFilter` and `CIContext` work completely off
/// Swift's shared cooperative thread pool, bounded to at most 2 concurrent RAW decodes with isolated
/// per-worker `CIContext` instances and strict `autoreleasepool` scoping.
internal final class BoundedDecodePool: @unchecked Sendable {
    static let shared = BoundedDecodePool()

    static let maxConcurrentRAWDecodes = 2
    static let maxConcurrentJPEGDecodes = 4
    static let maxConcurrentThumbnailDecodes = 4

    private init() {}

    let rawQueue = DispatchQueue(
        label: "com.fujicull.raw-decode",
        qos: .userInitiated,
        attributes: .concurrent
    )
    let jpegQueue = DispatchQueue(
        label: "com.fujicull.jpeg-decode",
        qos: .userInitiated,
        attributes: .concurrent
    )
    let thumbnailQueue = DispatchQueue(
        label: "com.fujicull.thumb-decode",
        qos: .utility,
        attributes: .concurrent
    )
    let timeoutQueue = DispatchQueue(
        label: "com.fujicull.decode-timeout",
        qos: .userInitiated
    )

    let rawSemaphore = DispatchSemaphore(value: maxConcurrentRAWDecodes)
    let jpegSemaphore = DispatchSemaphore(value: maxConcurrentJPEGDecodes)
    let thumbnailSemaphore = DispatchSemaphore(value: maxConcurrentThumbnailDecodes)

    private let workerLock = NSLock()
    private var idleWorkers: [CIContextWorker] = []

    fileprivate func withIsolatedWorker<T>(_ body: (CIContextWorker) throws -> T) rethrows -> T {
        let worker: CIContextWorker = {
            workerLock.lock()
            defer { workerLock.unlock() }
            if let reused = idleWorkers.popLast() {
                return reused
            }
            return CIContextWorker()
        }()

        defer {
            workerLock.lock()
            if idleWorkers.count < Self.maxConcurrentRAWDecodes + 1 {
                idleWorkers.append(worker)
            }
            workerLock.unlock()
        }

        return try autoreleasepool {
            try body(worker)
        }
    }

    func runBoundedAsync<T: Sendable>(
        url: URL,
        queue: DispatchQueue,
        semaphore: DispatchSemaphore,
        timeoutSeconds: TimeInterval,
        work: @escaping @Sendable (_ shouldAbort: @escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let gate = DecodeAsyncGate<T>()
        let effectiveTimeout = max(0.25, timeoutSeconds)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(
                    continuation,
                    timeoutQueue: timeoutQueue,
                    timeoutSeconds: effectiveTimeout,
                    onTimeout: { ImageDecodeError.timedOut(url, seconds: effectiveTimeout) }
                )
                if gate.shouldAbort {
                    return
                }

                queue.async {
                    if gate.shouldAbort {
                        return
                    }

                    let waitResult = semaphore.wait(timeout: .now() + effectiveTimeout)
                    if waitResult == .timedOut {
                        gate.finish(with: .failure(ImageDecodeError.timedOut(url, seconds: effectiveTimeout)))
                        return
                    }

                    defer { semaphore.signal() }

                    if gate.shouldAbort {
                        return
                    }

                    do {
                        let result: T = try autoreleasepool {
                            try work { gate.shouldAbort }
                        }
                        if gate.shouldAbort {
                            return
                        }
                        gate.finish(with: .success(result))
                    } catch {
                        gate.finish(with: .failure(error))
                    }
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }
}

/// Decodes true demosaiced RAW files via `CIRAWFilter` (never embedded JPEG previews)
/// and EXIF-oriented JPEGs through dedicated bounded worker queues with isolated Metal-backed `CIContext`s,
/// strict `autoreleasepool` memory release, immediate cancellation, and hard per-image decode timeouts.
public struct RawImageDecoder: Sendable {
    public static let defaultDecodeTimeoutSeconds: TimeInterval = 12.0

    private let pool: BoundedDecodePool
    public let decodeTimeoutSeconds: TimeInterval

    public init(decodeTimeoutSeconds: TimeInterval = RawImageDecoder.defaultDecodeTimeoutSeconds) {
        self.pool = BoundedDecodePool.shared
        self.decodeTimeoutSeconds = decodeTimeoutSeconds
    }

    /// Synchronous bounded RAW demosaic via `CIRAWFilter` wrapped strictly inside `autoreleasepool`.
    public func decodeRAW(
        at url: URL,
        tier: DecodeTier = .full,
        lensCorrectionEnabled: Bool = true
    ) throws -> DecodedPhotoImage {
        pool.rawSemaphore.wait()
        defer { pool.rawSemaphore.signal() }
        return try decodeRAWInternal(
            at: url,
            tier: tier,
            lensCorrectionEnabled: lensCorrectionEnabled,
            shouldAbort: { false }
        )
    }

    private func decodeRAWInternal(
        at url: URL,
        tier: DecodeTier,
        lensCorrectionEnabled: Bool,
        shouldAbort: () -> Bool
    ) throws -> DecodedPhotoImage {
        try pool.withIsolatedWorker { worker in
            if shouldAbort() {
                throw ImageDecodeError.cancelled(url)
            }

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

            if shouldAbort() {
                throw ImageDecodeError.cancelled(url)
            }

            guard let outputImage = rawFilter.outputImage else {
                throw ImageDecodeError.rawOutputUnavailable(url)
            }

            let extent = outputImage.extent
            guard !extent.isEmpty, extent.width > 0, extent.height > 0 else {
                throw ImageDecodeError.rawOutputUnavailable(url)
            }

            if shouldAbort() {
                throw ImageDecodeError.cancelled(url)
            }

            guard let cgImage = worker.renderCGImage(outputImage, from: extent) else {
                throw ImageDecodeError.cgImageRenderFailed(url)
            }

            let finalNativeSize = (nativeUprightSize.width > 0 && nativeUprightSize.height > 0)
                ? nativeUprightSize
                : CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

            return DecodedPhotoImage(
                image: cgImage,
                tier: tier,
                nativePixelSize: finalNativeSize,
                isLensCorrectionSupported: lensSupported,
                isFallbackEmbeddedPreview: false
            )
        }
    }

    /// Decodes a JPEG file either as a fast ImageIO screen-sized proxy (Stage 1)
    /// or a full-resolution EXIF-oriented image (Stage 2), strictly inside `autoreleasepool`.
    public func decodeJPEG(
        at url: URL,
        tier: DecodeTier = .full
    ) throws -> DecodedPhotoImage {
        try autoreleasepool {
            try decodeJPEGInternal(at: url, tier: tier, shouldAbort: { false })
        }
    }

    private func decodeJPEGInternal(
        at url: URL,
        tier: DecodeTier,
        shouldAbort: () -> Bool
    ) throws -> DecodedPhotoImage {
        if shouldAbort() {
            throw ImageDecodeError.cancelled(url)
        }

        let nativeSize = Self.readOrientedNativeSize(at: url)

        if case .proxy(let maxPixelSize) = tier {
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

        if shouldAbort() {
            throw ImageDecodeError.cancelled(url)
        }

        // Full-resolution Stage 2 decode (respecting EXIF orientation and color profile)
        if let ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            let extent = ciImage.extent
            if !extent.isEmpty, extent.width > 0, extent.height > 0 {
                let rendered: CGImage? = pool.withIsolatedWorker { worker in
                    worker.renderCGImage(ciImage, from: extent)
                }
                if let rendered {
                    let size = CGSize(width: CGFloat(rendered.width), height: CGFloat(rendered.height))
                    return DecodedPhotoImage(
                        image: rendered,
                        tier: .full,
                        nativePixelSize: size,
                        isLensCorrectionSupported: true
                    )
                }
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

    /// Unified synchronous decode entry point.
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

    /// Unified async decode off Swift's cooperative pool on a dedicated bounded queue with hard timeout
    /// and immediate task-cancellation wakeup.
    public func decodeImageAsync(
        at url: URL,
        role: ImageRole,
        tier: DecodeTier,
        lensCorrectionEnabled: Bool,
        timeoutSeconds: TimeInterval? = nil
    ) async throws -> DecodedPhotoImage {
        let timeout = timeoutSeconds ?? decodeTimeoutSeconds
        let selfCopy = self
        switch role {
        case .raw:
            return try await pool.runBoundedAsync(
                url: url,
                queue: pool.rawQueue,
                semaphore: pool.rawSemaphore,
                timeoutSeconds: timeout
            ) { shouldAbort in
                try selfCopy.decodeRAWInternal(
                    at: url,
                    tier: tier,
                    lensCorrectionEnabled: lensCorrectionEnabled,
                    shouldAbort: shouldAbort
                )
            }

        case .jpeg:
            return try await pool.runBoundedAsync(
                url: url,
                queue: pool.jpegQueue,
                semaphore: pool.jpegSemaphore,
                timeoutSeconds: timeout
            ) { shouldAbort in
                try selfCopy.decodeJPEGInternal(
                    at: url,
                    tier: tier,
                    shouldAbort: shouldAbort
                )
            }
        }
    }

    /// Fallback embedded preview extractor used ONLY when `CIRAWFilter` times out or fails on a RAW file,
    /// so the user never sees an infinite spinner and can inspect or manually retry true RAW decoding.
    public func decodeEmbeddedRAWPreview(at url: URL, maxPixelSize: Int = 2560) -> DecodedPhotoImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return nil
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let previewCG = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                return nil
            }
            let native = Self.readOrientedNativeSize(at: url)
                ?? CGSize(width: CGFloat(previewCG.width), height: CGFloat(previewCG.height))
            return DecodedPhotoImage(
                image: previewCG,
                tier: .proxy(maxPixelSize: maxPixelSize),
                nativePixelSize: native,
                isLensCorrectionSupported: true,
                isFallbackEmbeddedPreview: true
            )
        }
    }

    public func decodeEmbeddedRAWPreviewAsync(at url: URL, maxPixelSize: Int = 2560) async -> DecodedPhotoImage? {
        let selfCopy = self
        return try? await pool.runBoundedAsync(
            url: url,
            queue: pool.thumbnailQueue,
            semaphore: pool.thumbnailSemaphore,
            timeoutSeconds: 6.0
        ) { shouldAbort in
            guard !shouldAbort(),
                  let preview = selfCopy.decodeEmbeddedRAWPreview(at: url, maxPixelSize: maxPixelSize) else {
                throw ImageDecodeError.rawOutputUnavailable(url)
            }
            return preview
        }
    }

    /// Fast thumbnail decoding for filmstrip and Gallery View via `CGImageSourceCreateThumbnailAtIndex`.
    public func decodeThumbnail(at url: URL, maxPixelSize: Int = 360) -> CGImage? {
        autoreleasepool {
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
    }

    /// Dedicated-queue bounded async thumbnail decoder (off Swift's cooperative thread pool).
    public func decodeThumbnailAsync(at url: URL, maxPixelSize: Int = 360) async -> CGImage? {
        let selfCopy = self
        return try? await pool.runBoundedAsync(
            url: url,
            queue: pool.thumbnailQueue,
            semaphore: pool.thumbnailSemaphore,
            timeoutSeconds: 8.0
        ) { shouldAbort in
            guard !shouldAbort(),
                  let thumb = selfCopy.decodeThumbnail(at: url, maxPixelSize: maxPixelSize) else {
                throw ImageDecodeError.jpegLoadFailed(url)
            }
            return thumb
        }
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
