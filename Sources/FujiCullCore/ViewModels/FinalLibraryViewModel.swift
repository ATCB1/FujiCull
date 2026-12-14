import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
public final class FinalLibraryViewModel: ObservableObject {
    @Published public var allItems: [LibraryPhotoItem] = [] {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDerivedCaches(itemsChanged: true)
            }
        }
    }
    @Published public var isScanning: Bool = false
    @Published public var discoveredCount: Int = 0
    @Published public var lastScannedRootPath: String?

    // Filters & Display
    @Published public var miscFilter: LibraryMiscFilter = .all {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var datePreset: LibraryDatePreset = .allTime {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var customStartDate: Date = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date() {
        didSet {
            if !isBatchUpdatingCaches && datePreset == .customRange {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var customEndDate: Date = Date() {
        didSet {
            if !isBatchUpdatingCaches && datePreset == .customRange {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var searchQuery: String = "" {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var sortNewestFirst: Bool = true {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDerivedCaches(itemsChanged: false)
            }
        }
    }
    @Published public var thumbnailWidth: Double = 200

    // Lightbox Detail View (with full Zoom/Pan down to 50% Fit + Lazy 1:1 Full-Res Decode)
    @Published public var lightboxItemID: String?
    @Published public var lightboxDecodedImage: DecodedPhotoImage?
    @Published public var isLoadingLightboxImage: Bool = false
    @Published public var isUpgradingLightboxFullRes: Bool = false
    @Published public var lightboxTransform: ViewportTransform = .fit
    @Published public var lightboxMetadata: PhotoMetadata?
    @Published public var showLightboxInspector: Bool = true
    @Published public var isFilmstripVisible: Bool = true
    public var activeLightboxFitScale: CGFloat = 0.4

    // MARK: - Memoized Derived Caches
    private static let sectionDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter
    }()

    private var isBatchUpdatingCaches: Bool = false
    private var hasInitializedCustomDateRange: Bool = false
    private var cachedFilteredItems: [LibraryPhotoItem] = []
    private var cachedGroupedSections: [LibraryDateSection] = []
    private var cachedPhotoCountByDayKey: [String: Int] = [:]
    private var cachedFinalOnlyCount: Int = 0
    private var cachedMiscOnlyCount: Int = 0
    private var cachedAllItemByID: [String: LibraryPhotoItem] = [:]
    private var cachedFilteredIndexByID: [String: Int] = [:]

    public let imagePipeline: ImageCachePipeline
    private let scanner: FinalLibraryScanner
    private let metadataParser: MetadataParser

    private var scanTask: Task<Void, Never>?
    private var lightboxLoadTask: Task<Void, Never>?
    private var lightboxFullResTask: Task<Void, Never>?
    private var lightboxFullResDebounceTask: Task<Void, Never>?
    private let lightboxFullResDebounceNanoseconds: UInt64 = 120_000_000

    public init(
        imagePipeline: ImageCachePipeline,
        scanner: FinalLibraryScanner = FinalLibraryScanner(),
        metadataParser: MetadataParser = MetadataParser()
    ) {
        self.imagePipeline = imagePipeline
        self.scanner = scanner
        self.metadataParser = metadataParser
    }

    // MARK: - Scanning

    public func loadIfNeeded(finalRoot: URL?) {
        guard let finalRoot else {
            allItems = []
            lastScannedRootPath = nil
            hasInitializedCustomDateRange = false
            return
        }
        let path = PathMirrorService.canonicalDirectoryURL(finalRoot).path
        if lastScannedRootPath == path && !allItems.isEmpty {
            return
        }
        refresh(finalRoot: finalRoot)
    }

    public func refresh(finalRoot: URL?) {
        scanTask?.cancel()
        guard let finalRoot else {
            allItems = []
            lastScannedRootPath = nil
            hasInitializedCustomDateRange = false
            isScanning = false
            return
        }
        let canonicalPath = PathMirrorService.canonicalDirectoryURL(finalRoot).path
        if lastScannedRootPath != canonicalPath {
            hasInitializedCustomDateRange = false
        }
        lastScannedRootPath = canonicalPath
        isScanning = true
        discoveredCount = 0

        let scannerRef = scanner
        scanTask = Task { [weak self] in
            let scanned = await scannerRef.scanLibrary(finalRoot: finalRoot) { [weak self] count in
                Task { @MainActor [weak self] in
                    self?.discoveredCount = count
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.withBatchCacheUpdate(itemsChanged: true) {
                self.allItems = scanned

                // Initialize custom date range ONLY on first load (or after resetFilters() / root switch),
                // preserving the user's chosen range across Cmd+R refreshes.
                if !self.hasInitializedCustomDateRange,
                   let oldest = scanned.map(\.captureDate).min(),
                   let newest = scanned.map(\.captureDate).max() {
                    self.customStartDate = oldest
                    self.customEndDate = newest
                    self.hasInitializedCustomDateRange = true
                }
            }
            self.isScanning = false
        }
    }

    public func resetFilters() {
        withBatchCacheUpdate(itemsChanged: false) {
            miscFilter = .all
            datePreset = .allTime
            searchQuery = ""
            if let oldest = allItems.map(\.captureDate).min(),
               let newest = allItems.map(\.captureDate).max() {
                customStartDate = oldest
                customEndDate = newest
                hasInitializedCustomDateRange = true
            } else {
                customStartDate = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
                customEndDate = Date()
                hasInitializedCustomDateRange = false
            }
        }
    }

    // MARK: - Counts, Filtering & Memoized Derived Caches

    private func withBatchCacheUpdate(itemsChanged: Bool, _ body: () -> Void) {
        let wasBatching = isBatchUpdatingCaches
        isBatchUpdatingCaches = true
        body()
        isBatchUpdatingCaches = wasBatching
        if !wasBatching {
            rebuildDerivedCaches(itemsChanged: itemsChanged)
        }
    }

    private func rebuildDerivedCaches(itemsChanged: Bool = true) {
        if itemsChanged {
            var finalCount = 0
            var miscCount = 0
            var dayCounts: [String: Int] = [:]
            var itemByID: [String: LibraryPhotoItem] = [:]
            itemByID.reserveCapacity(allItems.count)

            for item in allItems {
                if item.isMisc {
                    miscCount += 1
                } else {
                    finalCount += 1
                }
                dayCounts[item.dayKey, default: 0] += 1
                if itemByID[item.id] == nil {
                    itemByID[item.id] = item
                }
            }

            cachedFinalOnlyCount = finalCount
            cachedMiscOnlyCount = miscCount
            cachedPhotoCountByDayKey = dayCounts
            cachedAllItemByID = itemByID
        }

        let cal = Calendar.current
        let now = Date()
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let dateBounds: (Date, Date)? = {
            switch datePreset {
            case .allTime:
                return nil
            case .last7Days:
                let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -6, to: now) ?? now)
                return (start, Date.distantFuture)
            case .last30Days:
                let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -29, to: now) ?? now)
                return (start, Date.distantFuture)
            case .thisMonth:
                let comps = cal.dateComponents([.year, .month], from: now)
                let start = cal.date(from: comps) ?? now
                return (start, Date.distantFuture)
            case .thisYear:
                let comps = cal.dateComponents([.year], from: now)
                let start = cal.date(from: comps) ?? now
                return (start, Date.distantFuture)
            case .customRange:
                let lo = min(customStartDate, customEndDate)
                let hi = max(customStartDate, customEndDate)
                let start = cal.startOfDay(for: lo)
                let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: hi)) ?? hi
                return (start, end)
            }
        }()

        let filtered = allItems.filter { item in
            guard miscFilter.matches(isMisc: item.isMisc) else { return false }

            if let (start, end) = dateBounds {
                guard item.captureDate >= start && item.captureDate < end else { return false }
            }

            if !needle.isEmpty {
                let matchesName = item.fileName.lowercased().contains(needle)
                let matchesShoot = item.shootFolderLabel.lowercased().contains(needle)
                let matchesDay = item.dayKey.contains(needle)
                if !matchesName && !matchesShoot && !matchesDay { return false }
            }

            return true
        }

        let sorted = filtered.sorted { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return sortNewestFirst ? (lhs.captureDate > rhs.captureDate) : (lhs.captureDate < rhs.captureDate)
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }

        cachedFilteredItems = sorted

        var filteredIdxByID: [String: Int] = [:]
        filteredIdxByID.reserveCapacity(sorted.count)
        for (idx, item) in sorted.enumerated() {
            if filteredIdxByID[item.id] == nil {
                filteredIdxByID[item.id] = idx
            }
        }
        cachedFilteredIndexByID = filteredIdxByID

        guard !sorted.isEmpty else {
            cachedGroupedSections = []
            return
        }

        let displayFormatter = Self.sectionDateFormatter
        var sections: [LibraryDateSection] = []
        var currentKey = sorted[0].dayKey
        var currentBucket: [LibraryPhotoItem] = [sorted[0]]

        func flushBucket() {
            guard let first = currentBucket.first else { return }
            let shoots = Array(Set(currentBucket.map(\.shootFolderLabel))).sorted()
            sections.append(
                LibraryDateSection(
                    dayKey: currentKey,
                    displayTitle: displayFormatter.string(from: first.captureDate),
                    shootNames: shoots,
                    items: currentBucket
                )
            )
        }

        for item in sorted.dropFirst() {
            if item.dayKey == currentKey {
                currentBucket.append(item)
            } else {
                flushBucket()
                currentKey = item.dayKey
                currentBucket = [item]
            }
        }
        flushBucket()
        cachedGroupedSections = sections
    }

    public var totalFinalOnlyCount: Int {
        cachedFinalOnlyCount
    }

    public var totalMiscOnlyCount: Int {
        cachedMiscOnlyCount
    }

    /// Map of calendar day key (`YYYY-MM-DD`) to count of photos in the Final Library (for calendar photo dots).
    public var photoCountByDayKey: [String: Int] {
        cachedPhotoCountByDayKey
    }

    public var filteredItems: [LibraryPhotoItem] {
        cachedFilteredItems
    }

    public var groupedSections: [LibraryDateSection] {
        cachedGroupedSections
    }

    // MARK: - Lightbox Viewer

    public var currentLightboxItem: LibraryPhotoItem? {
        guard let lightboxItemID else { return nil }
        if let idx = cachedFilteredIndexByID[lightboxItemID], cachedFilteredItems.indices.contains(idx) {
            return cachedFilteredItems[idx]
        }
        return cachedAllItemByID[lightboxItemID]
    }

    public var lightboxZoomDisplayLabel: String {
        lightboxTransform.displayLabel(forFitScale: activeLightboxFitScale)
    }

    public func openLightbox(for item: LibraryPhotoItem) {
        cancelInFlightLightboxFullRes()
        lightboxItemID = item.id
        lightboxTransform = .fit
        loadLightboxAssets(for: item)
    }

    public func closeLightbox() {
        lightboxLoadTask?.cancel()
        cancelInFlightLightboxFullRes()
        lightboxItemID = nil
        lightboxDecodedImage = nil
        lightboxMetadata = nil
        lightboxTransform = .fit
    }

    public func updateLightboxTransform(_ transform: ViewportTransform) {
        applyLightboxTransform(transform, immediateFullRes: false)
    }

    public func zoomInLightbox() {
        let next = lightboxTransform.zoomedIn(fitScale: activeLightboxFitScale)
        applyLightboxTransform(next, immediateFullRes: false)
    }

    public func zoomOutLightbox() {
        let next = lightboxTransform.zoomedOut(fitScale: activeLightboxFitScale)
        applyLightboxTransform(next, immediateFullRes: false)
    }

    public func toggleLightboxFitAndOneToOne() {
        let target: ViewportTransform = lightboxTransform.isFitToView ? .oneToOne : .fit
        applyLightboxTransform(target, immediateFullRes: true)
    }

    public func resetLightboxZoomToFit() {
        applyLightboxTransform(.fit, immediateFullRes: false)
    }

    private func applyLightboxTransform(_ transform: ViewportTransform, immediateFullRes: Bool) {
        lightboxTransform = transform
        triggerLazyLightboxFullResIfNeeded(immediate: immediateFullRes)
    }

    private func cancelInFlightLightboxFullRes() {
        lightboxFullResDebounceTask?.cancel()
        lightboxFullResDebounceTask = nil
        lightboxFullResTask?.cancel()
        lightboxFullResTask = nil
        isUpgradingLightboxFullRes = false
        imagePipeline.cancelInFlightFullResolutionDecodes()
    }

    private func lightboxNeedsFullResUpgrade() -> Bool {
        guard currentLightboxItem != nil,
              let decoded = lightboxDecodedImage,
              !decoded.coversFullResolution,
              !lightboxTransform.isFitToView,
              lightboxFullResTask == nil else {
            return false
        }
        let renderedPixelWidth = decoded.nativePixelSize.width * lightboxTransform.scale
        return renderedPixelWidth > CGFloat(decoded.image.width) * 1.05
    }

    private func triggerLazyLightboxFullResIfNeeded(immediate: Bool = false) {
        lightboxFullResDebounceTask?.cancel()
        lightboxFullResDebounceTask = nil

        guard lightboxNeedsFullResUpgrade() else { return }

        if immediate {
            performLazyLightboxFullResIfNeeded()
            return
        }

        let expectedID = lightboxItemID
        let debounceNs = lightboxFullResDebounceNanoseconds
        lightboxFullResDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self, self.lightboxItemID == expectedID else { return }
            self.lightboxFullResDebounceTask = nil
            self.performLazyLightboxFullResIfNeeded()
        }
    }

    private func performLazyLightboxFullResIfNeeded() {
        guard let item = currentLightboxItem,
              let decoded = lightboxDecodedImage,
              !decoded.coversFullResolution,
              !lightboxTransform.isFitToView else {
            return
        }
        let renderedPixelWidth = decoded.nativePixelSize.width * lightboxTransform.scale
        guard renderedPixelWidth > CGFloat(decoded.image.width) * 1.05 else {
            return
        }

        if let cachedFull = imagePipeline.cachedFullImage(
            for: item.url,
            role: item.imageRole,
            lensCorrectionEnabled: true
        ) {
            lightboxDecodedImage = cachedFull
            isUpgradingLightboxFullRes = false
            return
        }

        guard lightboxFullResTask == nil else { return }
        isUpgradingLightboxFullRes = true
        let expectedID = item.id
        let pipeline = imagePipeline

        lightboxFullResTask = Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await pipeline.loadFullResolutionImage(
                    for: item.url,
                    role: item.imageRole,
                    lensCorrectionEnabled: true,
                    priority: .userInitiated
                )
                guard !Task.isCancelled, self.lightboxItemID == expectedID else { return }
                self.lightboxDecodedImage = full
                self.isUpgradingLightboxFullRes = false
                self.lightboxFullResTask = nil
            } catch {
                if !Task.isCancelled, self.lightboxItemID == expectedID {
                    self.isUpgradingLightboxFullRes = false
                    self.lightboxFullResTask = nil
                }
            }
        }
    }

    public func selectPreviousLightbox() {
        let list = cachedFilteredItems
        guard let id = lightboxItemID,
              let idx = cachedFilteredIndexByID[id],
              idx > 0 else { return }
        openLightbox(for: list[idx - 1])
    }

    public func selectNextLightbox() {
        let list = cachedFilteredItems
        guard let id = lightboxItemID,
              let idx = cachedFilteredIndexByID[id],
              idx + 1 < list.count else { return }
        openLightbox(for: list[idx + 1])
    }

    public func toggleFilmstrip() {
        isFilmstripVisible.toggle()
    }

    public func openFirstFilteredInLightboxIfNeeded() {
        if lightboxItemID == nil, let first = cachedFilteredItems.first {
            openLightbox(for: first)
        }
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func loadLightboxAssets(for item: LibraryPhotoItem) {
        lightboxLoadTask?.cancel()
        isLoadingLightboxImage = true
        lightboxMetadata = nil

        let expectedID = item.id
        let pipeline = imagePipeline
        let parser = metadataParser
        let maxPx = ImageCachePipeline.recommendedProxyMaxPixels(
            backingScale: NSScreen.main?.backingScaleFactor ?? 2.0
        )

        if let cached = pipeline.cachedBestImage(
            for: item.url,
            role: item.imageRole,
            lensCorrectionEnabled: true,
            proxyMaxPixels: maxPx
        ) {
            lightboxDecodedImage = cached
            isLoadingLightboxImage = false
        } else {
            lightboxDecodedImage = nil
        }

        lightboxLoadTask = Task { [weak self] in
            async let decodedTask = try? pipeline.loadProxyImage(
                for: item.url,
                role: item.imageRole,
                lensCorrectionEnabled: true,
                maxPixelSize: maxPx,
                priority: .userInitiated
            )
            async let metaTask: PhotoMetadata = Task.detached(priority: .userInitiated) {
                var m = parser.parseFile(at: item.url)
                if item.imageRole == .raw {
                    m.rawFileSizeBytes = item.fileSizeBytes
                } else {
                    m.jpegFileSizeBytes = item.fileSizeBytes
                }
                return m
            }.value

            let (decoded, meta) = await (decodedTask, metaTask)
            guard !Task.isCancelled, let self, self.lightboxItemID == expectedID else { return }
            if let decoded {
                self.lightboxDecodedImage = decoded
                self.triggerLazyLightboxFullResIfNeeded(immediate: true)
            }
            self.lightboxMetadata = meta
            self.isLoadingLightboxImage = false
        }
    }
}
