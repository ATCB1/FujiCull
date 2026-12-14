import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
public final class FinalLibraryViewModel: ObservableObject {
    @Published public var allItems: [LibraryPhotoItem] = []
    @Published public var isScanning: Bool = false
    @Published public var discoveredCount: Int = 0
    @Published public var lastScannedRootPath: String?

    // Filters & Display
    @Published public var miscFilter: LibraryMiscFilter = .all
    @Published public var datePreset: LibraryDatePreset = .allTime
    @Published public var customStartDate: Date = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published public var customEndDate: Date = Date()
    @Published public var searchQuery: String = ""
    @Published public var sortNewestFirst: Bool = true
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

    public let imagePipeline: ImageCachePipeline
    private let scanner: FinalLibraryScanner
    private let metadataParser: MetadataParser

    private var scanTask: Task<Void, Never>?
    private var lightboxLoadTask: Task<Void, Never>?
    private var lightboxFullResTask: Task<Void, Never>?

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
            isScanning = false
            return
        }
        let canonicalPath = PathMirrorService.canonicalDirectoryURL(finalRoot).path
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
            self.allItems = scanned
            self.isScanning = false

            // Initialize custom range nicely to actual library date span when first scanned
            if let oldest = scanned.map(\.captureDate).min(),
               let newest = scanned.map(\.captureDate).max() {
                self.customStartDate = oldest
                self.customEndDate = newest
            }
        }
    }

    // MARK: - Counts & Filtering

    public var totalFinalOnlyCount: Int {
        allItems.reduce(into: 0) { if !$1.isMisc { $0 += 1 } }
    }

    public var totalMiscOnlyCount: Int {
        allItems.reduce(into: 0) { if $1.isMisc { $0 += 1 } }
    }

    /// Map of calendar day key (`YYYY-MM-DD`) to count of photos in the Final Library (for calendar photo dots).
    public var photoCountByDayKey: [String: Int] {
        var counts: [String: Int] = [:]
        for item in allItems {
            counts[item.dayKey, default: 0] += 1
        }
        return counts
    }

    public var filteredItems: [LibraryPhotoItem] {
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

        return filtered.sorted { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return sortNewestFirst ? (lhs.captureDate > rhs.captureDate) : (lhs.captureDate < rhs.captureDate)
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
    }

    public var groupedSections: [LibraryDateSection] {
        let items = filteredItems
        guard !items.isEmpty else { return [] }

        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .full
        displayFormatter.timeStyle = .none

        var sections: [LibraryDateSection] = []
        var currentKey = items[0].dayKey
        var currentBucket: [LibraryPhotoItem] = [items[0]]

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

        for item in items.dropFirst() {
            if item.dayKey == currentKey {
                currentBucket.append(item)
            } else {
                flushBucket()
                currentKey = item.dayKey
                currentBucket = [item]
            }
        }
        flushBucket()
        return sections
    }

    // MARK: - Lightbox Viewer

    public var currentLightboxItem: LibraryPhotoItem? {
        guard let lightboxItemID else { return nil }
        return filteredItems.first(where: { $0.id == lightboxItemID })
            ?? allItems.first(where: { $0.id == lightboxItemID })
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
        lightboxTransform = transform
        triggerLazyLightboxFullResIfNeeded()
    }

    public func zoomInLightbox() {
        let next = lightboxTransform.zoomedIn(fitScale: activeLightboxFitScale)
        updateLightboxTransform(next)
    }

    public func zoomOutLightbox() {
        let next = lightboxTransform.zoomedOut(fitScale: activeLightboxFitScale)
        updateLightboxTransform(next)
    }

    public func toggleLightboxFitAndOneToOne() {
        let target: ViewportTransform = lightboxTransform.isFitToView ? .oneToOne : .fit
        updateLightboxTransform(target)
    }

    public func resetLightboxZoomToFit() {
        updateLightboxTransform(.fit)
    }

    private func cancelInFlightLightboxFullRes() {
        lightboxFullResTask?.cancel()
        lightboxFullResTask = nil
        isUpgradingLightboxFullRes = false
        imagePipeline.cancelInFlightFullResolutionDecodes()
    }

    private func triggerLazyLightboxFullResIfNeeded() {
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
        let list = filteredItems
        guard let id = lightboxItemID,
              let idx = list.firstIndex(where: { $0.id == id }),
              idx > 0 else { return }
        openLightbox(for: list[idx - 1])
    }

    public func selectNextLightbox() {
        let list = filteredItems
        guard let id = lightboxItemID,
              let idx = list.firstIndex(where: { $0.id == id }),
              idx + 1 < list.count else { return }
        openLightbox(for: list[idx + 1])
    }

    public func toggleFilmstrip() {
        isFilmstripVisible.toggle()
    }

    public func openFirstFilteredInLightboxIfNeeded() {
        if lightboxItemID == nil, let first = filteredItems.first {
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
                self.triggerLazyLightboxFullResIfNeeded()
            }
            self.lightboxMetadata = meta
            self.isLoadingLightboxImage = false
        }
    }
}
