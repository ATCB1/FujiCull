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
    @Published public var allScannedItems: [ImportPhotoItem] = []

    // MARK: - Step 1: Selection, Thumbnail Size & Decoupled Date Roller / Date Range
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var dateFilterMode: ImportDateFilterMode = .dateRoller
    @Published public var scrollSpanDays: Int
    /// Live immediate Date Roller highlight (`nil` = All Dates, or `ImportDateBucket.id`).
    /// Updates instantaneously during scrolling or chevron stepping so wheel animation stays responsive.
    @Published public var rollerDateID: String? = nil
    /// Debounced settled Date ID that actually drives `filteredStep1Items` and thumbnail decoding.
    @Published public private(set) var committedDateID: String? = nil
    @Published public var customRangeStart: Date = Date()
    @Published public var customRangeEnd: Date = Date()
    @Published public var lastClickedItemID: String?
    @Published public var thumbnailWidth: Double

    /// Convenience alias for `rollerDateID` (immediate UI selection).
    public var selectedBucketID: String? {
        get { rollerDateID }
        set { setRollerDateID(newValue, immediate: false) }
    }

    // MARK: - Step 2: Grouping & Chronological Auto-Renaming
    @Published public var step: ImportSheetStep = .selectPhotos
    @Published public var dayCutoffHour: Int
    @Published public var splitIndices: [Int] = []
    @Published public var groupDescriptions: [String] = [""]
    /// Stable persistent UUID per group so background thumbnail loads NEVER recreate a group's `TextField` mid-edit.
    @Published public var groupIDs: [UUID] = [UUID()]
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

    @Published public var editingRoot: URL?
    @Published public var finalRoot: URL?
    public let imagePipeline: ImageCachePipeline
    private let scanner: SDCardScanner
    private let importEngine: SDCardImportEngine
    private let onDayCutoffChanged: (Int) -> Void
    private let onScrollSpanChanged: (Int) -> Void
    private let onThumbnailWidthChanged: (Double) -> Void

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
        self.onDayCutoffChanged = onDayCutoffChanged
        self.onScrollSpanChanged = onScrollSpanChanged
        self.onThumbnailWidthChanged = onThumbnailWidthChanged

        refreshDetectedCards()
    }

    // MARK: - Source Detection & Scanning

    public func refreshDetectedCards() {
        detectedCards = scanner.detectRemovableDCIMVolumes()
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
        allScannedItems = []
        selectedItemIDs = []
        rollerDateID = nil
        committedDateID = nil
        step = .selectPhotos
        importResult = nil
        copyProgress = nil

        let scannerRef = scanner
        scanTask = Task { [weak self] in
            let scanned = await scannerRef.scanSource(at: url) { [weak self] count in
                Task { @MainActor [weak self] in
                    self?.scannedRawFileCount = count
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.allScannedItems = scanned
            self.selectedItemIDs = Set(scanned.map(\.id))
            self.isScanning = false

            if let first = scanned.first, let last = scanned.last {
                self.customRangeStart = first.captureDate
                self.customRangeEnd = last.captureDate
            }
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

    // MARK: - Step 1: Date Roller, Calendar Counts & Custom Date Range

    /// Map of logical shooting day (`YYYY-MM-DD`) to photo count on the scanned source.
    public var photoCountByDayKey: [String: Int] {
        var counts: [String: Int] = [:]
        for item in allScannedItems {
            let key = ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour)
            counts[key, default: 0] += 1
        }
        return counts
    }

    public var availableShootingDays: [String] {
        photoCountByDayKey.keys.sorted()
    }

    public var scrollBuckets: [ImportDateBucket] {
        ImportGroupingEngine.buildScrollDateBuckets(
            for: allScannedItems,
            cutoffHour: dayCutoffHour,
            spanDays: scrollSpanDays
        )
    }

    public func updateScrollSpanDays(_ days: Int) {
        let clamped = min(max(days, 1), 30)
        scrollSpanDays = clamped
        onScrollSpanChanged(clamped)
        if let rollerDateID, !scrollBuckets.contains(where: { $0.id == rollerDateID }) {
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
        rollerDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self else { return }
            self.commitDateSelection(id)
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
        let buckets = scrollBuckets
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
        let buckets = scrollBuckets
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
        switch dateFilterMode {
        case .dateRoller:
            guard let committedDateID,
                  let bucket = scrollBuckets.first(where: { $0.id == committedDateID }) else {
                return allScannedItems
            }
            return allScannedItems.filter { item in
                let dayKey = ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour)
                return bucket.contains(dayKey: dayKey)
            }

        case .dateRange:
            let lo = min(customRangeStart, customRangeEnd)
            let hi = max(customRangeStart, customRangeEnd)
            let startKey = ImportGroupingEngine.shootingDayString(for: lo, cutoffHour: 0)
            let endKey = ImportGroupingEngine.shootingDayString(for: hi, cutoffHour: 0)
            return allScannedItems.filter { item in
                let key = ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour)
                return key >= startKey && key <= endKey
            }
        }
    }

    public var selectedItemsChronological: [ImportPhotoItem] {
        ImportNamingEngine.sortChronologically(
            allScannedItems.filter { selectedItemIDs.contains($0.id) }
        )
    }

    public var selectedTotalBytes: Int64 {
        selectedItemsChronological.reduce(0) { $0 + $1.totalSizeBytes }
    }

    public var selectedTotalFiles: Int {
        selectedItemsChronological.reduce(0) { $0 + $1.allSourceURLs.count }
    }

    public func selectAllVisible() {
        for item in filteredStep1Items {
            selectedItemIDs.insert(item.id)
        }
    }

    public func deselectAllVisible() {
        for item in filteredStep1Items {
            selectedItemIDs.remove(item.id)
        }
    }

    public func selectOnlyVisible() {
        selectedItemIDs = Set(filteredStep1Items.map(\.id))
    }

    /// Clears every selected photo across ALL dates in the current import session regardless of active filter.
    public func clearAllSelected() {
        selectedItemIDs.removeAll()
        lastClickedItemID = nil
    }

    public func handleItemClick(_ item: ImportPhotoItem, isShiftHeld: Bool, isCommandHeld: Bool) {
        let visible = filteredStep1Items
        if isShiftHeld,
           let anchorID = lastClickedItemID,
           let startIdx = visible.firstIndex(where: { $0.id == anchorID }),
           let endIdx = visible.firstIndex(where: { $0.id == item.id }) {
            let lo = min(startIdx, endIdx)
            let hi = max(startIdx, endIdx)
            let shouldSelect = !selectedItemIDs.contains(item.id)
            for idx in lo...hi {
                if shouldSelect {
                    selectedItemIDs.insert(visible[idx].id)
                } else {
                    selectedItemIDs.remove(visible[idx].id)
                }
            }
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
        step = .organizeGroups
    }

    public func updateDayCutoffHour(_ hour: Int) {
        let clamped = min(max(hour, 0), 12)
        dayCutoffHour = clamped
        onDayCutoffChanged(clamped)
        if let rollerDateID, !scrollBuckets.contains(where: { $0.id == rollerDateID }) {
            setRollerDateID(nil, immediate: true)
        }
        rebuildDefaultGroupsFromSelection()
    }

    public func rebuildDefaultGroupsFromSelection() {
        let selected = selectedItemsChronological
        let defaults = ImportGroupingEngine.defaultSplitIndices(for: selected, cutoffHour: dayCutoffHour)
        let groupCount = defaults.count + 1
        splitIndices = defaults
        groupDescriptions = Array(repeating: "", count: groupCount)
        groupIDs = (0..<groupCount).map { _ in UUID() }
        collapsedGroupIDs.removeAll()
    }

    public var currentGroups: [ImportGroupSection] {
        ImportGroupingEngine.buildGroups(
            items: selectedItemsChronological,
            splitIndices: splitIndices,
            descriptions: groupDescriptions,
            groupIDs: groupIDs,
            cutoffHour: dayCutoffHour
        )
    }

    public func toggleGroupCollapsed(_ groupID: UUID) {
        if collapsedGroupIDs.contains(groupID) {
            collapsedGroupIDs.remove(groupID)
        } else {
            collapsedGroupIDs.insert(groupID)
        }
    }

    public func collapseAllGroups() {
        collapsedGroupIDs = Set(currentGroups.map(\.id))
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
        while groupDescriptions.count <= groupIndex {
            groupDescriptions.append("")
        }
        groupDescriptions[groupIndex] = text
    }

    public func splitBefore(globalItemIndex: Int) {
        let total = selectedItemsChronological.count
        guard globalItemIndex > 0, globalItemIndex < total else { return }
        guard !splitIndices.contains(globalItemIndex) else { return }

        let insertPos = splitIndices.firstIndex(where: { $0 > globalItemIndex }) ?? splitIndices.count
        splitIndices.insert(globalItemIndex, at: insertPos)
        let descPos = min(insertPos + 1, groupDescriptions.count)
        groupDescriptions.insert("", at: descPos)
        let idPos = min(insertPos + 1, groupIDs.count)
        groupIDs.insert(UUID(), at: idPos)
        collapsedGroupIDs.removeAll()
    }

    public func mergeSeparator(at separatorIndex: Int) {
        guard splitIndices.indices.contains(separatorIndex) else { return }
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
        collapsedGroupIDs.removeAll()
    }

    public func moveSeparator(at separatorIndex: Int, toGlobalIndex proposedIndex: Int) {
        guard splitIndices.indices.contains(separatorIndex) else { return }
        let total = selectedItemsChronological.count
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

        let engine = importEngine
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
                overlapResolutions: resolutions
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.copyProgress = progress
                }
            }
            guard let self else { return }
            self.importResult = result
            self.step = .summary
        }
    }
}
