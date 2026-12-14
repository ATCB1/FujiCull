import AppKit
import CoreGraphics
import Foundation

public struct FileFingerprint: Hashable, Sendable {
    public let fileSize: Int64
    public let modificationTimeMs: Int64

    public static func current(for url: URL) -> FileFingerprint? {
        let canonical = url.standardizedFileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: canonical) else {
            return nil
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return FileFingerprint(fileSize: size, modificationTimeMs: Int64(mod * 1000))
    }
}

private final class DecodedPhotoBox: @unchecked Sendable {
    let decoded: DecodedPhotoImage
    let path: String
    let fingerprint: FileFingerprint?

    init(_ decoded: DecodedPhotoImage, path: String, fingerprint: FileFingerprint?) {
        self.decoded = decoded
        self.path = path
        self.fingerprint = fingerprint
    }

    var estimatedByteCost: Int {
        max(decoded.image.bytesPerRow * decoded.image.height, decoded.image.width * decoded.image.height * 4)
    }
}

private final class CGImageBox: @unchecked Sendable {
    let image: CGImage
    let path: String
    let fingerprint: FileFingerprint?

    init(_ image: CGImage, path: String, fingerprint: FileFingerprint?) {
        self.image = image
        self.path = path
        self.fingerprint = fingerprint
    }

    var estimatedByteCost: Int {
        max(image.bytesPerRow * image.height, image.width * image.height * 4)
    }
}

private final class ThreadSafeDecodedCache: @unchecked Sendable {
    private let cache = NSCache<NSString, DecodedPhotoBox>()
    private let lock = NSLock()
    /// Tracks keys by canonical file path so selective invalidation (on Cmd+R or Rename/Merge) is O(changed files).
    private var keysByPath: [String: Set<String>] = [:]
    private var fingerprintByPath: [String: FileFingerprint?] = [:]

    init(countLimit: Int, totalCostLimit: Int) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func value(forKey key: String) -> DecodedPhotoImage? {
        cache.object(forKey: key as NSString)?.decoded
    }

    func insert(_ decoded: DecodedPhotoImage, forKey key: String, url: URL) {
        let canonicalPath = url.standardizedFileURL.path
        let fp = FileFingerprint.current(for: url)
        let box = DecodedPhotoBox(decoded, path: canonicalPath, fingerprint: fp)
        cache.setObject(box, forKey: key as NSString, cost: box.estimatedByteCost)

        lock.lock()
        keysByPath[canonicalPath, default: []].insert(key)
        fingerprintByPath[canonicalPath] = fp
        lock.unlock()
    }

    func removeEntries(forPath canonicalPath: String) {
        lock.lock()
        let keys = keysByPath.removeValue(forKey: canonicalPath) ?? []
        fingerprintByPath.removeValue(forKey: canonicalPath)
        lock.unlock()

        for key in keys {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeEntries(matchingPathPrefix prefix: String) {
        lock.lock()
        let matchingPaths = keysByPath.keys.filter { $0.hasPrefix(prefix) }
        var keysToRemove: [String] = []
        for path in matchingPaths {
            if let keys = keysByPath.removeValue(forKey: path) {
                keysToRemove.append(contentsOf: keys)
            }
            fingerprintByPath.removeValue(forKey: path)
        }
        lock.unlock()

        for key in keysToRemove {
            cache.removeObject(forKey: key as NSString)
        }
    }

    /// Inspects every tracked cached file path on disk and evicts ONLY entries whose file was modified or removed.
    @discardableResult
    func invalidateStaleEntries() -> Int {
        lock.lock()
        let snapshot = fingerprintByPath
        lock.unlock()

        var evictedPaths: [String] = []
        for (path, cachedFP) in snapshot {
            let currentFP = FileFingerprint.current(for: URL(fileURLWithPath: path))
            if currentFP == nil || currentFP != cachedFP {
                evictedPaths.append(path)
            }
        }

        for path in evictedPaths {
            removeEntries(forPath: path)
        }
        return evictedPaths.count
    }

    func removeAll() {
        cache.removeAllObjects()
        lock.lock()
        keysByPath.removeAll()
        fingerprintByPath.removeAll()
        lock.unlock()
    }
}

private final class ThreadSafeCGImageCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImageBox>()
    private let lock = NSLock()
    private var keysByPath: [String: Set<String>] = [:]
    private var fingerprintByPath: [String: FileFingerprint?] = [:]

    init(countLimit: Int, totalCostLimit: Int) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    func insert(_ image: CGImage, forKey key: String, url: URL) {
        let canonicalPath = url.standardizedFileURL.path
        let fp = FileFingerprint.current(for: url)
        let box = CGImageBox(image, path: canonicalPath, fingerprint: fp)
        cache.setObject(box, forKey: key as NSString, cost: box.estimatedByteCost)

        lock.lock()
        keysByPath[canonicalPath, default: []].insert(key)
        fingerprintByPath[canonicalPath] = fp
        lock.unlock()
    }

    func removeEntries(forPath canonicalPath: String) {
        lock.lock()
        let keys = keysByPath.removeValue(forKey: canonicalPath) ?? []
        fingerprintByPath.removeValue(forKey: canonicalPath)
        lock.unlock()

        for key in keys {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeEntries(matchingPathPrefix prefix: String) {
        lock.lock()
        let matchingPaths = keysByPath.keys.filter { $0.hasPrefix(prefix) }
        var keysToRemove: [String] = []
        for path in matchingPaths {
            if let keys = keysByPath.removeValue(forKey: path) {
                keysToRemove.append(contentsOf: keys)
            }
            fingerprintByPath.removeValue(forKey: path)
        }
        lock.unlock()

        for key in keysToRemove {
            cache.removeObject(forKey: key as NSString)
        }
    }

    @discardableResult
    func invalidateStaleEntries() -> Int {
        lock.lock()
        let snapshot = fingerprintByPath
        lock.unlock()

        var evictedPaths: [String] = []
        for (path, cachedFP) in snapshot {
            let currentFP = FileFingerprint.current(for: URL(fileURLWithPath: path))
            if currentFP == nil || currentFP != cachedFP {
                evictedPaths.append(path)
            }
        }

        for path in evictedPaths {
            removeEntries(forPath: path)
        }
        return evictedPaths.count
    }

    func removeAll() {
        cache.removeAllObjects()
        lock.lock()
        keysByPath.removeAll()
        fingerprintByPath.removeAll()
        lock.unlock()
    }
}

public struct PreviewBuildProgress: Sendable {
    public let completed: Int
    public let total: Int
    public let currentFileName: String

    public var fraction: Double {
        guard total > 0 else { return 1.0 }
        return Double(completed) / Double(total)
    }
}

/// Two-stage progressive image pipeline with cost-limited `NSCache`s, Application Support disk cache,
/// dedicated bounded decode queues, hard per-image timeouts, batch-execution pause isolation, and
/// fingerprint-aware selective cache invalidation.
public final class ImageCachePipeline: Sendable {
    private let decoder: RawImageDecoder
    public let diskCache: PreviewDiskCache
    private let proxyCache: ThreadSafeDecodedCache
    private let fullResCache: ThreadSafeDecodedCache
    private let thumbnailCache: ThreadSafeCGImageCache
    private let coordinator: DecodeCoordinator

    /// Recommended screen-sized proxy max pixel dimension based on main display backing scale (~2560px).
    public static func recommendedProxyMaxPixels(backingScale: CGFloat = 2.0) -> Int {
        backingScale >= 2.0 ? 2560 : 1920
    }

    public init(
        decoder: RawImageDecoder = RawImageDecoder(),
        diskCache: PreviewDiskCache = PreviewDiskCache()
    ) {
        self.decoder = decoder
        self.diskCache = diskCache

        let physicalRAM = ProcessInfo.processInfo.physicalMemory
        // Cap Stage 1 proxy RAM safely (256 MB – 1.2 GB) and Stage 2 full-res RAM (512 MB – 1.8 GB).
        let proxyCostLimit = min(max(Int(min(UInt64(Int.max), physicalRAM / 10)), 256 * 1024 * 1024), 1_200 * 1024 * 1024)
        let fullCostLimit = min(max(Int(min(UInt64(Int.max), physicalRAM / 6)), 512 * 1024 * 1024), 1_800 * 1024 * 1024)

        let pCache = ThreadSafeDecodedCache(countLimit: 24, totalCostLimit: proxyCostLimit)
        let fCache = ThreadSafeDecodedCache(countLimit: 4, totalCostLimit: fullCostLimit)
        let tCache = ThreadSafeCGImageCache(countLimit: 1200, totalCostLimit: 180 * 1024 * 1024)

        self.proxyCache = pCache
        self.fullResCache = fCache
        self.thumbnailCache = tCache
        self.coordinator = DecodeCoordinator(
            decoder: decoder,
            diskCache: diskCache,
            proxyCache: pCache,
            fullResCache: fCache,
            thumbnailCache: tCache
        )
    }

    public static func cacheKey(
        for url: URL,
        role: ImageRole,
        tier: DecodeTier,
        lensCorrectionEnabled: Bool
    ) -> String {
        let lensPart = (role == .raw && lensCorrectionEnabled) ? "L1" : "L0"
        return "\(role.rawValue)::\(tier.keyComponent)::\(lensPart)::\(url.standardizedFileURL.path)"
    }

    /// Synchronous best-available cache lookup (returns full-res if cached, otherwise Stage 1 proxy).
    public func cachedBestImage(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        proxyMaxPixels: Int
    ) -> DecodedPhotoImage? {
        let fullKey = Self.cacheKey(for: url, role: role, tier: .full, lensCorrectionEnabled: lensCorrectionEnabled)
        if let full = fullResCache.value(forKey: fullKey) {
            return full
        }
        let proxyKey = Self.cacheKey(
            for: url,
            role: role,
            tier: .proxy(maxPixelSize: proxyMaxPixels),
            lensCorrectionEnabled: lensCorrectionEnabled
        )
        return proxyCache.value(forKey: proxyKey)
    }

    public func cachedFullImage(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool
    ) -> DecodedPhotoImage? {
        let fullKey = Self.cacheKey(for: url, role: role, tier: .full, lensCorrectionEnabled: lensCorrectionEnabled)
        return fullResCache.value(forKey: fullKey)
    }

    public func cachedThumbnail(for url: URL, maxPixelSize: Int = 360) -> CGImage? {
        thumbnailCache.image(forKey: "\(maxPixelSize)::\(url.standardizedFileURL.path)")
    }

    /// Stage 1: Loads screen-sized proxy (checks RAM cache -> Application Support disk cache -> bounded decode & cache).
    public func loadProxyImage(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        maxPixelSize: Int = 2560,
        priority: TaskPriority = .userInitiated,
        bypassMemoryCache: Bool = false
    ) async throws -> DecodedPhotoImage {
        if !bypassMemoryCache,
           let hit = cachedBestImage(
               for: url,
               role: role,
               lensCorrectionEnabled: lensCorrectionEnabled,
               proxyMaxPixels: maxPixelSize
           ) {
            return hit
        }
        return try await coordinator.loadImage(
            url: url,
            role: role,
            tier: .proxy(maxPixelSize: maxPixelSize),
            lensCorrectionEnabled: lensCorrectionEnabled,
            persistToDisk: true,
            priority: priority,
            bypassDiskCache: bypassMemoryCache
        )
    }

    /// Stage 2: Lazy full-resolution 1:1 decode (only called when zooming past proxy resolution).
    public func loadFullResolutionImage(
        for url: URL,
        role: ImageRole,
        lensCorrectionEnabled: Bool,
        priority: TaskPriority = .userInitiated
    ) async throws -> DecodedPhotoImage {
        if let hit = cachedFullImage(for: url, role: role, lensCorrectionEnabled: lensCorrectionEnabled) {
            return hit
        }
        return try await coordinator.loadImage(
            url: url,
            role: role,
            tier: .full,
            lensCorrectionEnabled: lensCorrectionEnabled,
            persistToDisk: false,
            priority: priority,
            bypassDiskCache: false
        )
    }

    /// Embedded preview fallback ONLY when `CIRAWFilter` stalls or fails on a RAW file.
    public func loadEmbeddedRAWFallback(
        for url: URL,
        maxPixelSize: Int = 2560
    ) async -> DecodedPhotoImage? {
        await decoder.decodeEmbeddedRAWPreviewAsync(at: url, maxPixelSize: maxPixelSize)
    }

    /// Cancels all in-flight Stage 2 full-resolution decodes (e.g., immediately when navigating to another photo).
    public func cancelInFlightFullResolutionDecodes() {
        Task {
            await coordinator.cancelInFlightFullRes()
        }
    }

    /// Immediately cancels all in-flight thumbnail decoding tasks (e.g., when switching dates in the Importer).
    public func cancelAllThumbnailLoads() {
        Task {
            await coordinator.cancelAllThumbnails()
        }
    }

    /// Immediately cancels ALL background RAW/JPEG decodes, thumbnails, and prefetches and pauses new
    /// background decode starts until `resumeDecodingAfterBatchExecution()` is called (isolates Review & Execute).
    public func pauseAllDecodingForBatchExecution() async {
        await coordinator.pauseAllForBatchExecution()
    }

    /// Resumes background decoding after Review & Execute finishes (or if the Review sheet is dismissed).
    public func resumeDecodingAfterBatchExecution() async {
        await coordinator.resumeAfterBatchExecution()
    }

    /// Cancels background prefetches & thumbnails without pausing foreground viewer loads (e.g., on opening Review sheet).
    public func cancelBackgroundPrefetchesAndThumbnails() {
        Task {
            await coordinator.cancelAllPrefetches()
            await coordinator.cancelAllThumbnails()
        }
    }

    /// Fast thumbnail loader for filmstrip & Gallery View (runs on bounded thumbnail GCD queue).
    public func loadThumbnail(for url: URL, maxPixelSize: Int = 360) async -> CGImage? {
        if let hit = cachedThumbnail(for: url, maxPixelSize: maxPixelSize) {
            return hit
        }
        return await coordinator.loadThumbnail(url: url, maxPixelSize: maxPixelSize)
    }

    /// Prefetches Stage 1 screen-sized proxies for previous 2 and next 3 pairs around `currentIndex`.
    public func updatePrefetchWindow(
        pairs: [PhotoPair],
        currentIndex: Int,
        lensCorrectionEnabled: Bool,
        proxyMaxPixels: Int = 2560
    ) {
        guard !pairs.isEmpty, pairs.indices.contains(currentIndex) else {
            Task { await coordinator.cancelAllPrefetches() }
            return
        }

        let tier = DecodeTier.proxy(maxPixelSize: proxyMaxPixels)
        let candidateOffsets = [1, -1, 2, 3, -2]
        var orderedTargets: [(URL, ImageRole)] = []
        var retainKeys: Set<String> = []

        let currentPair = pairs[currentIndex]
        if let rawURL = currentPair.rawURL {
            retainKeys.insert(Self.cacheKey(for: rawURL, role: .raw, tier: tier, lensCorrectionEnabled: lensCorrectionEnabled))
            retainKeys.insert(Self.cacheKey(for: rawURL, role: .raw, tier: .full, lensCorrectionEnabled: lensCorrectionEnabled))
        }
        if let jpegURL = currentPair.jpegURL {
            retainKeys.insert(Self.cacheKey(for: jpegURL, role: .jpeg, tier: tier, lensCorrectionEnabled: lensCorrectionEnabled))
            retainKeys.insert(Self.cacheKey(for: jpegURL, role: .jpeg, tier: .full, lensCorrectionEnabled: lensCorrectionEnabled))
        }

        for offset in candidateOffsets {
            let idx = currentIndex + offset
            guard pairs.indices.contains(idx) else { continue }
            let pair = pairs[idx]
            if let jpegURL = pair.jpegURL {
                let key = Self.cacheKey(for: jpegURL, role: .jpeg, tier: tier, lensCorrectionEnabled: lensCorrectionEnabled)
                retainKeys.insert(key)
                if proxyCache.value(forKey: key) == nil {
                    orderedTargets.append((jpegURL, .jpeg))
                }
            }
            if let rawURL = pair.rawURL {
                let key = Self.cacheKey(for: rawURL, role: .raw, tier: tier, lensCorrectionEnabled: lensCorrectionEnabled)
                retainKeys.insert(key)
                if proxyCache.value(forKey: key) == nil {
                    orderedTargets.append((rawURL, .raw))
                }
            }
        }

        Task(priority: .utility) {
            await coordinator.schedulePrefetches(
                targets: orderedTargets,
                tier: tier,
                lensCorrectionEnabled: lensCorrectionEnabled,
                retainKeys: retainKeys
            )
        }
    }

    /// Optional "Build Previews" background pass: pre-renders Stage 1 RAW & JPEG screen proxies to disk cache
    /// using the bounded decode queues (never saturating Swift's cooperative pool).
    public func buildDiskPreviews(
        pairs: [PhotoPair],
        lensCorrectionEnabled: Bool,
        proxyMaxPixels: Int = 2560,
        maxCacheBytes: Int64 = 2 * 1024 * 1024 * 1024,
        onProgress: @escaping @Sendable (PreviewBuildProgress) -> Void
    ) async {
        var targets: [(URL, ImageRole)] = []
        for pair in pairs {
            if let jpegURL = pair.jpegURL { targets.append((jpegURL, .jpeg)) }
            if let rawURL = pair.rawURL { targets.append((rawURL, .raw)) }
        }

        let total = targets.count
        guard total > 0 else {
            onProgress(PreviewBuildProgress(completed: 0, total: 0, currentFileName: ""))
            return
        }

        let decoder = self.decoder
        let diskCache = self.diskCache
        let tier = DecodeTier.proxy(maxPixelSize: proxyMaxPixels)

        await withTaskGroup(of: String.self) { group in
            let maxConcurrency = 2
            var nextIdx = 0
            var completed = 0

            func enqueueNext() {
                guard nextIdx < targets.count, !Task.isCancelled else { return }
                let (url, role) = targets[nextIdx]
                nextIdx += 1
                group.addTask(priority: .utility) {
                    if Task.isCancelled { return url.lastPathComponent }
                    if !diskCache.hasCachedProxy(
                        for: url,
                        role: role,
                        lensCorrectionEnabled: lensCorrectionEnabled,
                        maxPixelSize: proxyMaxPixels
                    ) {
                        if let decoded = try? await decoder.decodeImageAsync(
                            at: url,
                            role: role,
                            tier: tier,
                            lensCorrectionEnabled: lensCorrectionEnabled
                        ) {
                            if !Task.isCancelled {
                                diskCache.storeProxy(
                                    decoded.image,
                                    nativePixelSize: decoded.nativePixelSize,
                                    isLensCorrectionSupported: decoded.isLensCorrectionSupported,
                                    for: url,
                                    role: role,
                                    lensCorrectionEnabled: lensCorrectionEnabled,
                                    maxPixelSize: proxyMaxPixels
                                )
                            }
                        }
                    }
                    return url.lastPathComponent
                }
            }

            onProgress(PreviewBuildProgress(completed: 0, total: total, currentFileName: targets[0].0.lastPathComponent))

            for _ in 0..<min(maxConcurrency, targets.count) {
                enqueueNext()
            }

            while let finishedName = await group.next() {
                completed += 1
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                let nextLabel = nextIdx < targets.count ? targets[nextIdx].0.lastPathComponent : finishedName
                onProgress(PreviewBuildProgress(completed: completed, total: total, currentFileName: nextLabel))
                enqueueNext()
            }
        }

        diskCache.trimIfExceeding(maxBytes: maxCacheBytes)
    }

    // MARK: - Selective & Full Cache Invalidation

    /// Invalidates ONLY cached entries whose underlying file on disk changed size/modification date or disappeared,
    /// keeping unchanged thumbnails and decoded proxies warm for instant `Cmd+R` refresh.
    @discardableResult
    public func invalidateStaleMemoryEntries() -> Int {
        let p = proxyCache.invalidateStaleEntries()
        let f = fullResCache.invalidateStaleEntries()
        let t = thumbnailCache.invalidateStaleEntries()
        return p + f + t
    }

    public func invalidateCaches(for url: URL) {
        let canonical = url.standardizedFileURL.path
        proxyCache.removeEntries(forPath: canonical)
        fullResCache.removeEntries(forPath: canonical)
        thumbnailCache.removeEntries(forPath: canonical)
    }

    public func invalidateCaches(underDirectory directory: URL) {
        let canonical = PathMirrorService.canonicalDirectoryURL(directory).path
        let prefix = canonical.hasSuffix("/") ? canonical : canonical + "/"
        proxyCache.removeEntries(matchingPathPrefix: prefix)
        fullResCache.removeEntries(matchingPathPrefix: prefix)
        thumbnailCache.removeEntries(matchingPathPrefix: prefix)
    }

    public func clearMemoryCaches() {
        proxyCache.removeAll()
        fullResCache.removeAll()
        thumbnailCache.removeAll()
        Task {
            await coordinator.cancelAllPrefetches()
            await coordinator.cancelInFlightFullRes()
        }
    }

    public func clearAllCaches() {
        clearMemoryCaches()
    }
}

private actor DecodeCoordinator {
    private let decoder: RawImageDecoder
    private let diskCache: PreviewDiskCache
    private let proxyCache: ThreadSafeDecodedCache
    private let fullResCache: ThreadSafeDecodedCache
    private let thumbnailCache: ThreadSafeCGImageCache

    private var inFlightProxy: [String: Task<DecodedPhotoImage, Error>] = [:]
    private var inFlightFull: [String: Task<DecodedPhotoImage, Error>] = [:]
    private var inFlightThumbnails: [String: Task<CGImage?, Never>] = [:]
    private var prefetchTask: Task<Void, Never>?
    private var isPausedForBatchExecution: Bool = false

    init(
        decoder: RawImageDecoder,
        diskCache: PreviewDiskCache,
        proxyCache: ThreadSafeDecodedCache,
        fullResCache: ThreadSafeDecodedCache,
        thumbnailCache: ThreadSafeCGImageCache
    ) {
        self.decoder = decoder
        self.diskCache = diskCache
        self.proxyCache = proxyCache
        self.fullResCache = fullResCache
        self.thumbnailCache = thumbnailCache
    }

    func pauseAllForBatchExecution() {
        isPausedForBatchExecution = true
        prefetchTask?.cancel()
        prefetchTask = nil

        for (_, task) in inFlightProxy {
            task.cancel()
        }
        inFlightProxy.removeAll()

        for (_, task) in inFlightFull {
            task.cancel()
        }
        inFlightFull.removeAll()

        for (_, task) in inFlightThumbnails {
            task.cancel()
        }
        inFlightThumbnails.removeAll()
    }

    func resumeAfterBatchExecution() {
        isPausedForBatchExecution = false
    }

    func loadImage(
        url: URL,
        role: ImageRole,
        tier: DecodeTier,
        lensCorrectionEnabled: Bool,
        persistToDisk: Bool,
        priority: TaskPriority,
        bypassDiskCache: Bool
    ) async throws -> DecodedPhotoImage {
        if isPausedForBatchExecution {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let key = ImageCachePipeline.cacheKey(
            for: url,
            role: role,
            tier: tier,
            lensCorrectionEnabled: lensCorrectionEnabled
        )

        if tier.isFullResolution {
            if !bypassDiskCache, let hit = fullResCache.value(forKey: key) { return hit }
            if let existing = inFlightFull[key], !existing.isCancelled {
                return try await existing.value
            }
        } else {
            if !bypassDiskCache, let hit = proxyCache.value(forKey: key) { return hit }
            if let existing = inFlightProxy[key], !existing.isCancelled {
                return try await existing.value
            }
        }

        let decoder = self.decoder
        let diskCache = self.diskCache
        let targetCache = tier.isFullResolution ? self.fullResCache : self.proxyCache

        let task = Task(priority: priority) { () throws -> DecodedPhotoImage in
            try Task.checkCancellation()

            // For Stage 1 proxies, check Application Support disk cache first
            if !bypassDiskCache, case .proxy(let maxPx) = tier {
                if let diskHit = diskCache.loadProxy(
                    for: url,
                    role: role,
                    lensCorrectionEnabled: lensCorrectionEnabled,
                    maxPixelSize: maxPx
                ) {
                    let result = DecodedPhotoImage(
                        image: diskHit.image,
                        tier: tier,
                        nativePixelSize: diskHit.nativePixelSize,
                        isLensCorrectionSupported: diskHit.isLensCorrectionSupported
                    )
                    targetCache.insert(result, forKey: key, url: url)
                    return result
                }
            }

            try Task.checkCancellation()

            // Execute on dedicated bounded GCD decode pool (with autoreleasepool + hard timeout)
            let decoded = try await decoder.decodeImageAsync(
                at: url,
                role: role,
                tier: tier,
                lensCorrectionEnabled: lensCorrectionEnabled
            )

            try Task.checkCancellation()
            targetCache.insert(decoded, forKey: key, url: url)

            // Persist Stage 1 screen proxies to disk cache for instant repeat browsing
            if persistToDisk, case .proxy(let maxPx) = tier {
                diskCache.storeProxy(
                    decoded.image,
                    nativePixelSize: decoded.nativePixelSize,
                    isLensCorrectionSupported: decoded.isLensCorrectionSupported,
                    for: url,
                    role: role,
                    lensCorrectionEnabled: lensCorrectionEnabled,
                    maxPixelSize: maxPx
                )
            }

            return decoded
        }

        if tier.isFullResolution {
            inFlightFull[key] = task
        } else {
            inFlightProxy[key] = task
        }

        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if tier.isFullResolution {
                if inFlightFull[key] == task { inFlightFull.removeValue(forKey: key) }
            } else {
                if inFlightProxy[key] == task { inFlightProxy.removeValue(forKey: key) }
            }
            return result
        } catch {
            if tier.isFullResolution {
                if inFlightFull[key] == task { inFlightFull.removeValue(forKey: key) }
            } else {
                if inFlightProxy[key] == task { inFlightProxy.removeValue(forKey: key) }
            }
            throw error
        }
    }

    func loadThumbnail(url: URL, maxPixelSize: Int) async -> CGImage? {
        guard !isPausedForBatchExecution, !Task.isCancelled else { return nil }
        let key = "\(maxPixelSize)::\(url.standardizedFileURL.path)"
        if let cached = thumbnailCache.image(forKey: key) {
            return cached
        }
        if let existing = inFlightThumbnails[key], !existing.isCancelled {
            return await existing.value
        }

        let decoder = self.decoder
        let thumbnailCache = self.thumbnailCache
        let task = Task(priority: .utility) { () -> CGImage? in
            if Task.isCancelled { return nil }
            guard let thumb = await decoder.decodeThumbnailAsync(at: url, maxPixelSize: maxPixelSize) else {
                return nil
            }
            if Task.isCancelled { return nil }
            thumbnailCache.insert(thumb, forKey: key, url: url)
            return thumb
        }

        inFlightThumbnails[key] = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if inFlightThumbnails[key] == task {
            inFlightThumbnails.removeValue(forKey: key)
        }
        return result
    }

    func schedulePrefetches(
        targets: [(URL, ImageRole)],
        tier: DecodeTier,
        lensCorrectionEnabled: Bool,
        retainKeys: Set<String>
    ) {
        prefetchTask?.cancel()

        for (key, task) in inFlightProxy where !retainKeys.contains(key) {
            task.cancel()
            inFlightProxy.removeValue(forKey: key)
        }

        guard !isPausedForBatchExecution, !targets.isEmpty else {
            prefetchTask = nil
            return
        }

        prefetchTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                // Bounded to 1 concurrent background prefetch so foreground RAW decodes always get immediate slot access
                let maxConcurrency = 1
                var nextIdx = 0

                func enqueueNext() {
                    guard nextIdx < targets.count, !Task.isCancelled else { return }
                    let (url, role) = targets[nextIdx]
                    nextIdx += 1
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        _ = try? await self.loadImage(
                            url: url,
                            role: role,
                            tier: tier,
                            lensCorrectionEnabled: lensCorrectionEnabled,
                            persistToDisk: true,
                            priority: .utility,
                            bypassDiskCache: false
                        )
                    }
                }

                for _ in 0..<min(maxConcurrency, targets.count) {
                    enqueueNext()
                }

                while await group.next() != nil {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    enqueueNext()
                }
            }
        }
    }

    func cancelAllPrefetches() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    func cancelInFlightFullRes() {
        for (_, task) in inFlightFull {
            task.cancel()
        }
        inFlightFull.removeAll()
    }

    func cancelAllThumbnails() {
        for (_, task) in inFlightThumbnails {
            task.cancel()
        }
        inFlightThumbnails.removeAll()
    }
}
