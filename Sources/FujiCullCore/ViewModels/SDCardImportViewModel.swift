import AppKit
import Foundation
import SwiftUI

public enum ImportSheetStep: Equatable, Sendable {
    case selectPhotos
    case organizeGroups
    case importing
    case summary
}

@MainActor
public final class SDCardImportViewModel: ObservableObject {
    // MARK: - Source & Scan State
    @Published public var detectedCards: [DetectedSDCard] = []
    @Published public var selectedSourceURL: URL?
    @Published public var selectedSourceName: String?
    @Published public var isScanning: Bool = false
    @Published public var scannedRawFileCount: Int = 0
    @Published public var allScannedItems: [ImportPhotoItem] = [] {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildAllFromScannedItems()
            }
        }
    }

    // MARK: - Step 1: Selection, Thumbnail Size & Decoupled Date Roller / Date Range
    @Published public var selectedItemIDs: Set<String> = [] {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildSelectionCaches()
                rebuildCurrentGroupsCache()
            }
        }
    }
    @Published public var dateFilterMode: ImportDateFilterMode = .dateRoller {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildFilteredStep1ItemsCache()
            }
        }
    }
    @Published public var scrollSpanDays: Int {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildScrollBucketsCache()
                if dateFilterMode == .dateRoller {
                    rebuildFilteredStep1ItemsCache()
                }
            }
        }
    }
    /// Live immediate Date Roller highlight (`nil` = All Dates, or `ImportDateBucket.id`).
    /// Updates instantaneously during scrolling or chevron stepping so wheel animation stays responsive.
    @Published public var rollerDateID: String? = nil
    /// Debounced settled Date ID that actually drives `filteredStep1Items` and thumbnail decoding.
    @Published public private(set) var committedDateID: String? = nil {
        didSet {
            if !isBatchUpdatingCaches && dateFilterMode == .dateRoller {
                rebuildFilteredStep1ItemsCache()
            }
        }
    }
    @Published public var customRangeStart: Date = Date() {
        didSet {
            if !isBatchUpdatingCaches && dateFilterMode == .dateRange {
                rebuildFilteredStep1ItemsCache()
            }
        }
    }
    @Published public var customRangeEnd: Date = Date() {
        didSet {
            if !isBatchUpdatingCaches && dateFilterMode == .dateRange {
                rebuildFilteredStep1ItemsCache()
            }
        }
    }
    @Published public var lastClickedItemID: String?
    @Published public var thumbnailWidth: Double

    /// Convenience alias for `rollerDateID` (immediate UI selection).
    public var selectedBucketID: String? {
        get { rollerDateID }
        set { setRollerDateID(newValue, immediate: false) }
    }

    // MARK: - Step 2: Grouping & Chronological Auto-Renaming
    @Published public var step: ImportSheetStep = .selectPhotos
    @Published public var dayCutoffHour: Int {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildDayKeyCaches()
                rebuildScrollBucketsCache()
                rebuildFilteredStep1ItemsCache()
                rebuildCurrentGroupsCache()
            }
        }
    }
    @Published public var splitIndices: [Int] = [] {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildCurrentGroupsCache()
            }
        }
    }
    @Published public var groupDescriptions: [String] = [""] {
        didSet {
            if !isBatchUpdatingCaches && !isUpdatingSingleGroupDescription {
                refreshAllGroupDescriptionsInPlace()
            }
        }
    }
    /// Stable persistent UUID per group so background thumbnail loads NEVER recreate a group's `TextField` mid-edit.
    @Published public var groupIDs: [UUID] = [UUID()] {
        didSet {
            if !isBatchUpdatingCaches {
                rebuildCurrentGroupsCache()
            }
        }
    }
    @Published public var collapsedGroupIDs: Set<UUID> = []
    @Published public var appendSuffixOnDifferentConflict: Bool = false
    @Published public var renameMode: ImportRenameMode
    @Published public var zeroPadNumbers: Bool

    // MARK: - Step 2.5: Overlapping Date Detection Confirmation
    @Published public var pendingOverlapMatches: [ImportOverlapMatch] = []
    @Published public var overlapResolutions: [UUID: ImportOverlapChoice] = [:]
    @Published public var showOverlapConfirmationSheet: Bool = false

    // MARK: - Step 3: Execution State
    @Published public var copyProgress: ImportCopyProgress?
    @Published public var importResult: ImportExecutionResult?
    /// True between asking the import to stop and it finishing the shot it is on.
    @Published public private(set) var isStoppingImport: Bool = false
    /// How much more free space the selected photos need, if they may not fit.
    @Published public private(set) var spaceShortfallBytes: Int64?
    @Published public private(set) var isEjecting: Bool = false
    @Published public private(set) var ejectMessage: String?

    /// Shots on this card that FujiCull has already imported at some point.
    @Published public private(set) var previouslyImportedIDs: Set<String> = []

    @Published public var editingRoot: URL?
    @Published public var finalRoot: URL?
    public let imagePipeline: ImageCachePipeline
    private let scanner: SDCardScanner
    private let importEngine: SDCardImportEngine
    private let historyStore: ImportHistoryStore
    private var importCancellation = CancellationFlag()
    private let onDayCutoffChanged: (Int) -> Void
    private let onScrollSpanChanged: (Int) -> Void
    private let onThumbnailWidthChanged: (Double) -> Void

    // MARK: - Staged Memoized Derived Caches
    private static let bucketShortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static let bucketYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy"
        return formatter
    }()

    private var isBatchUpdatingCaches: Bool = false
    private var isUpdatingSingleGroupDescription: Bool = false
    private var cachedDayKeyByItemID: [String: String] = [:]
    private var cachedPhotoCountByDayKey: [String: Int] = [:]
    private var cachedAvailableShootingDays: [String] = []
    private var cachedScrollBuckets: [ImportDateBucket] = []
    private var cachedFilteredStep1Items: [ImportPhotoItem] = []
    private var cachedSelectedItemsChronological: [ImportPhotoItem] = []
    private var cachedSelectedTotalBytes: Int64 = 0
    private var cachedSelectedTotalFiles: Int = 0
    private var cachedCurrentGroups: [ImportGroupSection] = []

    private var scanTask: Task<Void, Never>?
    private var rollerDebounceTask: Task<Void, Never>?
    public let rollerDebounceNanoseconds: UInt64 = 200_000_000 // 200ms settle debounce

    public init(
        editingRoot: URL?,
        finalRoot: URL? = nil,
        dayCutoffHour: Int,
        scrollSpanDays: Int = 3,
        thumbnailWidth: Double = 160,
        renameMode: ImportRenameMode = .numberFirst,
        zeroPadNumbers: Bool = false,
        imagePipeline: ImageCachePipeline,
        scanner: SDCardScanner = SDCardScanner(),
        importEngine: SDCardImportEngine = SDCardImportEngine(),
        historyStore: ImportHistoryStore = ImportHistoryStore(),
        onDayCutoffChanged: @escaping (Int) -> Void,
        onScrollSpanChanged: @escaping (Int) -> Void = { _ in },
        onThumbnailWidthChanged: @escaping (Double) -> Void = { _ in }
    ) {
        self.editingRoot = editingRoot
        self.finalRoot = finalRoot
        self.dayCutoffHour = dayCutoffHour
        self.scrollSpanDays = min(max(scrollSpanDays, 1), 30)
        self.thumbnailWidth = min(max(thumbnailWidth, 100), 320)
        self.renameMode = renameMode
        self.zeroPadNumbers = zeroPadNumbers
        self.imagePipeline = imagePipeline
        self.scanner = scanner
        self.importEngine = importEngine
        self.historyStore = historyStore
        self.onDayCutoffChanged = onDayCutoffChanged
        self.onScrollSpanChanged = onScrollSpanChanged
        self.onThumbnailWidthChanged = onThumbnailWidthChanged

        refreshDetectedCards()
    }

    // MARK: - Source Detection & Scanning

    public func refreshDetectedCards() {
        detectedCards = scanner.detectRemovableDCIMVolumes()
    }

    /// Keeps up with cards being plugged in or pulled out, and opens the card straight away when there is only one.
    public func handleVolumesChanged() {
        refreshDetectedCards()
        if ejectableCard != nil { ejectMessage = nil }
        guard step == .selectPhotos || step == .organizeGroups else { return }

        if let selectedSourceURL, !FileManager.default.fileExists(atPath: selectedSourceURL.path) {
            closeSource()
        }
        if selectedSourceURL == nil, detectedCards.count == 1 {
            selectSDCard(detectedCards[0])
        }
    }

    /// A finished import is over once its window closes, so the next visit starts with a fresh look at the card.
    public func handleWindowClosed() {
        if step == .summary { closeSource() }
    }

    private func closeSource() {
        cancelScan()
        imagePipeline.cancelAllThumbnailLoads()
        selectedSourceURL = nil
        selectedSourceName = nil
        previouslyImportedIDs = []
        withBatchCacheUpdate {
            allScannedItems = []
            selectedItemIDs = []
            rollerDateID = nil
            committedDateID = nil
        }
        rebuildAllFromScannedItems()
        importResult = nil
        ejectMessage = nil
        step = .selectPhotos
    }

    /// The card the current photos came from, if it is one that can be ejected.
    public var ejectableCard: DetectedSDCard? {
        guard let card = detectedCards.first(where: { $0.dcimURL == selectedSourceURL }),
              let volume = try? card.volumeURL.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey]),
              volume.volumeIsEjectable == true || volume.volumeIsRemovable == true else { return nil }
        return card
    }

    public func ejectCard() {
        guard let card = ejectableCard, !isEjecting else { return }
        isEjecting = true
        ejectMessage = nil
        imagePipeline.cancelAllThumbnailLoads()
        Task { [weak self] in
            let failure = await Task.detached { () -> String? in
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: card.volumeURL)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            self.isEjecting = false
            self.ejectMessage = failure ?? "\"\(card.name)\" can be removed now."
            self.refreshDetectedCards()
        }
    }

    /// Invoked on `⌘R` when the Importer window is key: refreshes mounted SD cards and rescans active source.
    public func refreshMountedCardsAndActiveSource() {
        guard step != .importing else { return }
        refreshDetectedCards()
        if let activeURL = selectedSourceURL,
           let name = selectedSourceName,
           FileManager.default.fileExists(atPath: activeURL.path) {
            startScan(url: activeURL, displayName: name)
        }
    }

    public func selectSDCard(_ card: DetectedSDCard) {
        startScan(url: card.dcimURL, displayName: "\(card.name) (DCIM)")
    }

    public func chooseManualSourceFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select SD Card or Photo Folder to Import"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            startScan(url: url, displayName: url.lastPathComponent)
        }
    }

    public func startScan(url: URL, displayName: String) {
        scanTask?.cancel()
        rollerDebounceTask?.cancel()
        imagePipeline.cancelAllThumbnailLoads()
        selectedSourceURL = url
        selectedSourceName = displayName
        isScanning = true
        scannedRawFileCount = 0
        withBatchCacheUpdate {
            allScannedItems = []
            selectedItemIDs = []
            rollerDateID = nil
            committedDateID = nil
        }
        rebuildAllFromScannedItems()
        previouslyImportedIDs = []
        step = .selectPhotos
        importResult = nil
        ejectMessage = nil
        copyProgress = nil

        let scannerRef = scanner
        let history = historyStore
        scanTask = Task { [weak self] in
            let scanned = await scannerRef.scanSource(at: url) { [weak self] count in
                Task { @MainActor [weak self] in
                    self?.scannedRawFileCount = count
                }
            }
            let alreadyImported = await Task.detached { history.previouslyImportedIDs(among: scanned) }.value
            guard !Task.isCancelled, let self else { return }
            self.previouslyImportedIDs = alreadyImported
            self.withBatchCacheUpdate {
                self.allScannedItems = scanned
                self.selectedItemIDs = Set(scanned.map(\.id)).subtracting(alreadyImported)
                if let first = scanned.first, let last = scanned.last {
                    self.customRangeStart = first.captureDate
                    self.customRangeEnd = last.captureDate
                }
            }
            self.rebuildDayKeyCaches()
            self.rebuildScrollBucketsCache()
            self.rebuildFilteredStep1ItemsCache()
            self.rebuildSelectionCaches()
            self.isScanning = false
            self.rebuildDefaultGroupsFromSelection()
        }
    }

    public func cancelScan() {
        scanTask?.cancel()
        isScanning = false
    }

    public func updateThumbnailWidth(_ width: Double) {
        let clamped = min(max(width, 100), 320)
        thumbnailWidth = clamped
        onThumbnailWidthChanged(clamped)
    }

    // MARK: - Staged Memoized Cache Rebuilders

    private func withBatchCacheUpdate(_ body: () -> Void) {
        let wasBatching = isBatchUpdatingCaches
        isBatchUpdatingCaches = true
        body()
        isBatchUpdatingCaches = wasBatching
    }

    private func rebuildAllFromScannedItems() {
        rebuildDayKeyCaches()
        rebuildScrollBucketsCache()
        rebuildFilteredStep1ItemsCache()
        rebuildSelectionCaches()
        rebuildCurrentGroupsCache()
    }

    /// Stage A: day-key lookup, counts per logical shooting day, and sorted available days.
    private func rebuildDayKeyCaches() {
        var dayByID: [String: String] = [:]
        dayByID.reserveCapacity(allScannedItems.count)
        var counts: [String: Int] = [:]
        let cal = Calendar.current
        let cutoff = dayCutoffHour

        for item in allScannedItems {
            let key = ImportGroupingEngine.shootingDayString(
                for: item.captureDate,
                cutoffHour: cutoff,
                calendar: cal
            )
            dayByID[item.id] = key
            counts[key, default: 0] += 1
        }

        cachedDayKeyByItemID = dayByID
        cachedPhotoCountByDayKey = counts
        cachedAvailableShootingDays = counts.keys.sorted()
    }

    /// Stage B: discrete N-day scroll buckets using static `DateFormatter`s and Stage A counts.
    private func rebuildScrollBucketsCache() {
        let dayOrder = cachedAvailableShootingDays
        guard !dayOrder.isEmpty else {
            cachedScrollBuckets = []
            return
        }

        let clampedSpan = max(1, min(scrollSpanDays, 30))
        let cal = Calendar.current
        let shortFormatter = Self.bucketShortFormatter
        let yearFormatter = Self.bucketYearFormatter

        var buckets: [ImportDateBucket] = []
        var idx = 0

        while idx < dayOrder.count {
            let startKey = dayOrder[idx]
            guard let startDate = ImportGroupingEngine.date(fromDayKey: startKey, calendar: cal) else {
                let count = cachedPhotoCountByDayKey[startKey] ?? 0
                buckets.append(
                    ImportDateBucket(
                        startDayKey: startKey,
                        endDayKey: startKey,
                        displayLabel: startKey,
                        yearLabel: String(startKey.prefix(4)),
                        itemCount: count
                    )
                )
                idx += 1
                continue
            }

            let windowEndDate = cal.date(byAdding: .day, value: clampedSpan - 1, to: startDate) ?? startDate
            let windowMaxKey = ImportGroupingEngine.shootingDayString(for: windowEndDate, cutoffHour: 0, calendar: cal)

            var actualEndKey = startKey
            var actualEndDate = startDate
            var totalItems = 0

            while idx < dayOrder.count && dayOrder[idx] <= windowMaxKey {
                let key = dayOrder[idx]
                actualEndKey = key
                if let d = ImportGroupingEngine.date(fromDayKey: key, calendar: cal) {
                    actualEndDate = d
                }
                totalItems += cachedPhotoCountByDayKey[key] ?? 0
                idx += 1
            }

            let label: String
            if startKey == actualEndKey {
                label = shortFormatter.string(from: startDate)
            } else {
                label = "\(shortFormatter.string(from: startDate)) – \(shortFormatter.string(from: actualEndDate))"
            }

            buckets.append(
                ImportDateBucket(
                    startDayKey: startKey,
                    endDayKey: actualEndKey,
                    displayLabel: label,
                    yearLabel: yearFormatter.string(from: startDate),
                    itemCount: totalItems
                )
            )
        }

        cachedScrollBuckets = buckets
    }

    /// Stage C: Step 1 grid items driven strictly by the settled `committedDateID` or custom date range.
    private func rebuildFilteredStep1ItemsCache() {
        switch dateFilterMode {
        case .dateRoller:
            guard let committedDateID,
                  let bucket = cachedScrollBuckets.first(where: { $0.id == committedDateID }) else {
                cachedFilteredStep1Items = allScannedItems
                return
            }
            let cutoff = dayCutoffHour
            cachedFilteredStep1Items = allScannedItems.filter { item in
                let dayKey = cachedDayKeyByItemID[item.id]
                    ?? ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: cutoff)
                return bucket.contains(dayKey: dayKey)
            }

        case .dateRange:
            let lo = min(customRangeStart, customRangeEnd)
            let hi = max(customRangeStart, customRangeEnd)
            let startKey = ImportGroupingEngine.shootingDayString(for: lo, cutoffHour: 0)
            let endKey = ImportGroupingEngine.shootingDayString(for: hi, cutoffHour: 0)
            let cutoff = dayCutoffHour
            cachedFilteredStep1Items = allScannedItems.filter { item in
                let key = cachedDayKeyByItemID[item.id]
                    ?? ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: cutoff)
                return key >= startKey && key <= endKey
            }
        }
    }

    /// Stage D: Chronologically sorted selected items and aggregate byte/file totals.
    private func rebuildSelectionCaches() {
        let sorted = ImportNamingEngine.sortChronologically(
            allScannedItems.filter { selectedItemIDs.contains($0.id) }
        )
        cachedSelectedItemsChronological = sorted

        var bytes: Int64 = 0
        var files = 0
        for item in sorted {
            bytes += item.totalSizeBytes
            files += item.allSourceURLs.count
        }
        cachedSelectedTotalBytes = bytes
        cachedSelectedTotalFiles = files
    }

    /// Stage E (full): Rebuilds group slices from `cachedSelectedItemsChronological` and split boundaries.
    private func rebuildCurrentGroupsCache() {
        cachedCurrentGroups = ImportGroupingEngine.buildGroups(
            items: cachedSelectedItemsChronological,
            splitIndices: splitIndices,
            descriptions: groupDescriptions,
            groupIDs: groupIDs,
            cutoffHour: dayCutoffHour
        )
    }

    /// Stage E (description-only fast path): Refreshes ONLY folder name preview & description for one group
    /// without re-sorting `selectedItemsChronological` or recomputing `scrollBuckets` / `availableShootingDays`.
    private func refreshGroupDescriptionInPlace(at groupIndex: Int) {
        guard cachedCurrentGroups.indices.contains(groupIndex) else {
            if cachedCurrentGroups.isEmpty && !cachedSelectedItemsChronological.isEmpty {
                rebuildCurrentGroupsCache()
            }
            return
        }
        let existing = cachedCurrentGroups[groupIndex]
        let rawDesc = groupIndex < groupDescriptions.count ? groupDescriptions[groupIndex] : ""
        let sanitized = ImportGroupingEngine.sanitizeFolderDescription(rawDesc)
        let folderName = sanitized.isEmpty ? existing.dateRangeLabel : "\(existing.dateRangeLabel) - \(sanitized)"
        cachedCurrentGroups[groupIndex] = ImportGroupSection(
            id: existing.id,
            groupIndex: existing.groupIndex,
            startIndex: existing.startIndex,
            endIndex: existing.endIndex,
            startDayKey: existing.startDayKey,
            endDayKey: existing.endDayKey,
            items: existing.items,
            dateRangeLabel: existing.dateRangeLabel,
            customDescription: rawDesc,
            computedFolderName: folderName
        )
    }

    private func refreshAllGroupDescriptionsInPlace() {
        guard !cachedCurrentGroups.isEmpty else {
            if !cachedSelectedItemsChronological.isEmpty {
                rebuildCurrentGroupsCache()
            }
            return
        }
        for groupIndex in cachedCurrentGroups.indices {
            refreshGroupDescriptionInPlace(at: groupIndex)
        }
    }

    // MARK: - Step 1: Date Roller, Calendar Counts & Custom Date Range

    /// Map of logical shooting day (`YYYY-MM-DD`) to photo count on the scanned source.
    public var photoCountByDayKey: [String: Int] {
        cachedPhotoCountByDayKey
    }

    public var availableShootingDays: [String] {
        cachedAvailableShootingDays
    }

    public var scrollBuckets: [ImportDateBucket] {
        cachedScrollBuckets
    }

    public func updateScrollSpanDays(_ days: Int) {
        let clamped = min(max(days, 1), 30)
        scrollSpanDays = clamped
        onScrollSpanChanged(clamped)
        if let rollerDateID, !cachedScrollBuckets.contains(where: { $0.id == rollerDateID }) {
            setRollerDateID(nil, immediate: true)
        }
    }

    /// Updates the live Date Roller selection immediately, debouncing `committedDateID` by ~200ms
    /// (or committing immediately when picking from the expanded calendar popover).
    public func setRollerDateID(_ id: String?, immediate: Bool = false) {
        rollerDateID = id
        rollerDebounceTask?.cancel()
        rollerDebounceTask = nil

        if immediate {
            commitDateSelection(id)
            return
        }

        let debounceNs = rollerDebounceNanoseconds
        rollerDebounceTask = Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard !Task.isCancelled, let self, self.rollerDateID == id else { return }
                self.commitDateSelection(id)
            }
        }
    }

    private func commitDateSelection(_ id: String?) {
        guard committedDateID != id else { return }
        // Immediately cancel all in-flight thumbnail decodes from the previous date before loading the new date
        imagePipeline.cancelAllThumbnailLoads()
        committedDateID = id
    }

    /// Steps vertically through `"All Dates"` → bucket 0 → bucket 1 → … (debounced grid commit).
    public func stepScrollBucket(delta: Int) {
        let buckets = cachedScrollBuckets
        guard !buckets.isEmpty else { return }
        if let currentID = rollerDateID,
           let idx = buckets.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = idx + delta
            if nextIdx < 0 {
                setRollerDateID(nil, immediate: false)
            } else if nextIdx < buckets.count {
                setRollerDateID(buckets[nextIdx].id, immediate: false)
            }
        } else {
            if delta > 0 {
                setRollerDateID(buckets.first?.id, immediate: false)
            } else if delta < 0 {
                setRollerDateID(buckets.last?.id, immediate: false)
            }
        }
    }

    /// Jumps the Date Roller directly to the bucket containing `dayKey` and commits immediately (from Calendar Popover).
    public func jumpRollerToDayKey(_ dayKey: String) {
        let buckets = cachedScrollBuckets
        if let exact = buckets.first(where: { $0.contains(dayKey: dayKey) }) {
            dateFilterMode = .dateRoller
            setRollerDateID(exact.id, immediate: true)
            return
        }
        if let after = buckets.first(where: { $0.startDayKey >= dayKey }) {
            dateFilterMode = .dateRoller
            setRollerDateID(after.id, immediate: true)
        } else if let last = buckets.last {
            dateFilterMode = .dateRoller
            setRollerDateID(last.id, immediate: true)
        }
    }

    /// Grid items driven strictly by the settled `committedDateID` (never reloading on transient scroll states).
    public var filteredStep1Items: [ImportPhotoItem] {
        cachedFilteredStep1Items
    }

    public var selectedItemsChronological: [ImportPhotoItem] {
        cachedSelectedItemsChronological
    }

    public var selectedTotalBytes: Int64 {
        cachedSelectedTotalBytes
    }

    public var selectedTotalFiles: Int {
        cachedSelectedTotalFiles
    }

    public func selectAllVisible() {
        var updated = selectedItemIDs
        for item in cachedFilteredStep1Items {
            updated.insert(item.id)
        }
        selectedItemIDs = updated
    }

    public func deselectAllVisible() {
        var updated = selectedItemIDs
        for item in cachedFilteredStep1Items {
            updated.remove(item.id)
        }
        selectedItemIDs = updated
    }

    public func selectOnlyVisible() {
        selectedItemIDs = Set(cachedFilteredStep1Items.map(\.id))
    }

    /// Selects every shot that has not been imported before, across all dates.
    public func selectOnlyNew() {
        selectedItemIDs = Set(allScannedItems.map(\.id)).subtracting(previouslyImportedIDs)
    }

    /// Clears every selected photo across ALL dates in the current import session regardless of active filter.
    public func clearAllSelected() {
        selectedItemIDs = []
        lastClickedItemID = nil
    }

    public func handleItemClick(_ item: ImportPhotoItem, isShiftHeld: Bool, isCommandHeld: Bool) {
        let visible = cachedFilteredStep1Items
        if isShiftHeld,
           let anchorID = lastClickedItemID,
           let startIdx = visible.firstIndex(where: { $0.id == anchorID }),
           let endIdx = visible.firstIndex(where: { $0.id == item.id }) {
            let lo = min(startIdx, endIdx)
            let hi = max(startIdx, endIdx)
            let shouldSelect = !selectedItemIDs.contains(item.id)
            var updated = selectedItemIDs
            for idx in lo...hi {
                if shouldSelect {
                    updated.insert(visible[idx].id)
                } else {
                    updated.remove(visible[idx].id)
                }
            }
            selectedItemIDs = updated
        } else {
            if selectedItemIDs.contains(item.id) {
                selectedItemIDs.remove(item.id)
            } else {
                selectedItemIDs.insert(item.id)
            }
        }
        lastClickedItemID = item.id
    }

    // MARK: - Step 2: Grouping, Collapsing, Splitting, Merging & Draggable Separators

    public func proceedToGrouping() {
        guard !selectedItemIDs.isEmpty else { return }
        rebuildDefaultGroupsFromSelection()
        spaceShortfallBytes = editingRoot.flatMap {
            SDCardImportEngine.spaceShortfall(forImporting: selectedTotalBytes, from: selectedSourceURL, into: $0)
        }
        step = .organizeGroups
    }

    public func updateDayCutoffHour(_ hour: Int) {
        let clamped = min(max(hour, 0), 12)
        withBatchCacheUpdate {
            dayCutoffHour = clamped
        }
        rebuildDayKeyCaches()
        rebuildScrollBucketsCache()
        rebuildFilteredStep1ItemsCache()
        onDayCutoffChanged(clamped)
        if let rollerDateID, !cachedScrollBuckets.contains(where: { $0.id == rollerDateID }) {
            setRollerDateID(nil, immediate: true)
        }
        rebuildDefaultGroupsFromSelection()
    }

    public func rebuildDefaultGroupsFromSelection() {
        let selected = cachedSelectedItemsChronological
        let defaults = ImportGroupingEngine.defaultSplitIndices(for: selected, cutoffHour: dayCutoffHour)
        let groupCount = defaults.count + 1
        withBatchCacheUpdate {
            splitIndices = defaults
            groupDescriptions = Array(repeating: "", count: groupCount)
            groupIDs = (0..<groupCount).map { _ in UUID() }
        }
        collapsedGroupIDs.removeAll()
        rebuildCurrentGroupsCache()
    }

    public var currentGroups: [ImportGroupSection] {
        cachedCurrentGroups
    }

    public func toggleGroupCollapsed(_ groupID: UUID) {
        if collapsedGroupIDs.contains(groupID) {
            collapsedGroupIDs.remove(groupID)
        } else {
            collapsedGroupIDs.insert(groupID)
        }
    }

    public func collapseAllGroups() {
        collapsedGroupIDs = Set(cachedCurrentGroups.map(\.id))
    }

    public func expandAllGroups() {
        collapsedGroupIDs.removeAll()
    }

    public func description(forGroupID groupID: UUID) -> String {
        guard let idx = groupIDs.firstIndex(of: groupID), idx < groupDescriptions.count else {
            return ""
        }
        return groupDescriptions[idx]
    }

    public func setDescription(_ text: String, forGroupID groupID: UUID) {
        guard let idx = groupIDs.firstIndex(of: groupID) else { return }
        setDescription(text, forGroupIndex: idx)
    }

    public func setDescription(_ text: String, forGroupIndex groupIndex: Int) {
        isUpdatingSingleGroupDescription = true
        while groupDescriptions.count <= groupIndex {
            groupDescriptions.append("")
        }
        groupDescriptions[groupIndex] = text
        isUpdatingSingleGroupDescription = false
        refreshGroupDescriptionInPlace(at: groupIndex)
    }

    public func splitBefore(globalItemIndex: Int) {
        let total = cachedSelectedItemsChronological.count
        guard globalItemIndex > 0, globalItemIndex < total else { return }
        guard !splitIndices.contains(globalItemIndex) else { return }

        let insertPos = splitIndices.firstIndex(where: { $0 > globalItemIndex }) ?? splitIndices.count
        withBatchCacheUpdate {
            splitIndices.insert(globalItemIndex, at: insertPos)
            let descPos = min(insertPos + 1, groupDescriptions.count)
            groupDescriptions.insert("", at: descPos)
            let idPos = min(insertPos + 1, groupIDs.count)
            groupIDs.insert(UUID(), at: idPos)
        }
        collapsedGroupIDs.removeAll()
        rebuildCurrentGroupsCache()
    }

    public func mergeSeparator(at separatorIndex: Int) {
        guard splitIndices.indices.contains(separatorIndex) else { return }
        withBatchCacheUpdate {
            splitIndices.remove(at: separatorIndex)

            let upperIdx = separatorIndex
            let lowerIdx = separatorIndex + 1
            if groupDescriptions.indices.contains(lowerIdx) {
                let lowerDesc = groupDescriptions.remove(at: lowerIdx)
                if groupDescriptions.indices.contains(upperIdx),
                   groupDescriptions[upperIdx].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !lowerDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    groupDescriptions[upperIdx] = lowerDesc
                }
            }
            if groupIDs.indices.contains(lowerIdx) {
                let removedID = groupIDs.remove(at: lowerIdx)
                collapsedGroupIDs.remove(removedID)
            }
        }
        collapsedGroupIDs.removeAll()
        rebuildCurrentGroupsCache()
    }

    public func moveSeparator(at separatorIndex: Int, toGlobalIndex proposedIndex: Int) {
        guard splitIndices.indices.contains(separatorIndex) else { return }
        let total = cachedSelectedItemsChronological.count
        let minAllowed = (separatorIndex == 0 ? 1 : splitIndices[separatorIndex - 1] + 1)
        let maxAllowed = (separatorIndex == splitIndices.count - 1 ? total - 1 : splitIndices[separatorIndex + 1] - 1)
        guard minAllowed <= maxAllowed else { return }

        let clamped = min(max(proposedIndex, minAllowed), maxAllowed)
        if splitIndices[separatorIndex] != clamped {
            splitIndices[separatorIndex] = clamped
        }
    }

    public func nudgeSeparator(at separatorIndex: Int, by delta: Int) {
        guard splitIndices.indices.contains(separatorIndex) else { return }
        moveSeparator(at: separatorIndex, toGlobalIndex: splitIndices[separatorIndex] + delta)
    }

    // MARK: - Step 2.5 & 3: Overlap Check + Safe Copy-Only Execution into EDITING/<folder> + EDITING/jpegs/<folder>

    /// Checks every staged import group against existing shoot folders in `EDITING/`.
    /// If any date ranges overlap, presents the Overlapping Dates Detected confirmation sheet before copying;
    /// otherwise proceeds immediately with copy-only import.
    public func requestStartCopyImport() {
        guard let editingRoot else { return }
        let groups = currentGroups
        guard !groups.isEmpty else { return }

        let overlaps = ImportOverlapDetector.detectOverlaps(groups: groups, editingRoot: editingRoot)
        if !overlaps.isEmpty {
            pendingOverlapMatches = overlaps
            var defaults: [UUID: ImportOverlapChoice] = [:]
            for match in overlaps {
                if let firstExisting = match.overlappingExistingFolders.first {
                    defaults[match.group.id] = .mergeIntoExisting(targetFolderURL: firstExisting.url)
                } else {
                    defaults[match.group.id] = .createSeparateFolder
                }
            }
            overlapResolutions = defaults
            showOverlapConfirmationSheet = true
            return
        }

        startCopyImport(overlapResolutions: [:])
    }

    public func confirmOverlapsAndStartImport() {
        showOverlapConfirmationSheet = false
        startCopyImport(overlapResolutions: overlapResolutions)
    }

    public func startCopyImport(overlapResolutions resolutions: [UUID: ImportOverlapChoice] = [:]) {
        guard let editingRoot else { return }
        let groups = currentGroups
        guard !groups.isEmpty else { return }

        step = .importing
        copyProgress = ImportCopyProgress(
            completedFiles: 0,
            totalFiles: groups.reduce(0) { $0 + $1.totalFileCount },
            currentFileName: "Preparing…",
            currentDestinationFolderName: groups[0].computedFolderName
        )
        importResult = nil
        isStoppingImport = false
        let cancellation = CancellationFlag()
        importCancellation = cancellation

        let engine = importEngine
        let history = historyStore
        let suffixFlag = appendSuffixOnDifferentConflict
        let mode = renameMode
        let pad = zeroPadNumbers
        let finalRootSnapshot = finalRoot

        Task { [weak self] in
            let result = await engine.executeCopyImport(
                groups: groups,
                editingRoot: editingRoot,
                finalRoot: finalRootSnapshot,
                renameMode: mode,
                zeroPadNumbers: pad,
                appendSuffixOnDifferentConflict: suffixFlag,
                overlapResolutions: resolutions,
                cancellation: cancellation
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.copyProgress = progress
                }
            }
            let imported = groups.flatMap(\.items).filter { result.completedItemIDs.contains($0.id) }
            await Task.detached { history.record(imported) }.value
            guard let self else { return }
            self.isStoppingImport = false
            self.importResult = result
            self.step = .summary
            self.refreshDetectedCards()
        }
    }

    /// Stops after the shot being copied, so no RAW is left without its JPEG. Photos already copied are kept.
    public func stopImport() {
        guard step == .importing else { return }
        isStoppingImport = true
        importCancellation.cancel()
    }
}
