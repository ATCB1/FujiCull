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

    // MARK: - Step 1: Selection & V3 Scrollable Date-Range Selector
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var dateFilterMode: ImportDateFilterMode = .scrollBuckets
    @Published public var scrollSpanDays: Int
    @Published public var selectedBucketID: String? = nil // nil = All Dates
    @Published public var customSingleDate: Date = Date()
    @Published public var customRangeStart: Date = Date()
    @Published public var customRangeEnd: Date = Date()
    @Published public var lastClickedItemID: String?

    // MARK: - Step 2: Grouping State
    @Published public var step: ImportSheetStep = .selectPhotos
    @Published public var dayCutoffHour: Int
    @Published public var splitIndices: [Int] = []
    @Published public var groupDescriptions: [String] = [""]
    @Published public var collapsedGroupIndices: Set<Int> = []
    @Published public var appendSuffixOnDifferentConflict: Bool = false

    // MARK: - Step 3: Execution State
    @Published public var copyProgress: ImportCopyProgress?
    @Published public var importResult: ImportExecutionResult?

    public let editingRoot: URL?
    public let imagePipeline: ImageCachePipeline
    private let scanner: SDCardScanner
    private let importEngine: SDCardImportEngine
    private let onDayCutoffChanged: (Int) -> Void
    private let onScrollSpanChanged: (Int) -> Void

    private var scanTask: Task<Void, Never>?

    public init(
        editingRoot: URL?,
        dayCutoffHour: Int,
        scrollSpanDays: Int = 3,
        imagePipeline: ImageCachePipeline,
        scanner: SDCardScanner = SDCardScanner(),
        importEngine: SDCardImportEngine = SDCardImportEngine(),
        onDayCutoffChanged: @escaping (Int) -> Void,
        onScrollSpanChanged: @escaping (Int) -> Void = { _ in }
    ) {
        self.editingRoot = editingRoot
        self.dayCutoffHour = dayCutoffHour
        self.scrollSpanDays = min(max(scrollSpanDays, 1), 30)
        self.imagePipeline = imagePipeline
        self.scanner = scanner
        self.importEngine = importEngine
        self.onDayCutoffChanged = onDayCutoffChanged
        self.onScrollSpanChanged = onScrollSpanChanged

        refreshDetectedCards()
    }

    // MARK: - Source Detection & Scanning

    public func refreshDetectedCards() {
        detectedCards = scanner.detectRemovableDCIMVolumes()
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
        selectedSourceURL = url
        selectedSourceName = displayName
        isScanning = true
        scannedRawFileCount = 0
        allScannedItems = []
        selectedItemIDs = []
        selectedBucketID = nil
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
                self.customSingleDate = last.captureDate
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

    // MARK: - Step 1: Scrollable Date-Range Buckets, Single Date & Custom Range Filtering

    public var availableShootingDays: [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for item in allScannedItems {
            let day = ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour)
            if !seen.contains(day) {
                seen.insert(day)
                ordered.append(day)
            }
        }
        return ordered.sorted()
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
        // Reset bucket selection if old ID no longer matches new span
        if let selectedBucketID, !scrollBuckets.contains(where: { $0.id == selectedBucketID }) {
            self.selectedBucketID = nil
        }
    }

    /// Steps through `"All"` → bucket 0 → bucket 1 → … cleanly using prev/next buttons or scroll wheel.
    public func stepScrollBucket(delta: Int) {
        let buckets = scrollBuckets
        guard !buckets.isEmpty else { return }
        if let currentID = selectedBucketID,
           let idx = buckets.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = idx + delta
            if nextIdx < 0 {
                selectedBucketID = nil
            } else if nextIdx < buckets.count {
                selectedBucketID = buckets[nextIdx].id
            }
        } else {
            if delta > 0 {
                selectedBucketID = buckets.first?.id
            } else if delta < 0 {
                selectedBucketID = buckets.last?.id
            }
        }
    }

    /// Steps the Single Date picker to the previous or next shooting day that actually contains photos.
    public func stepSingleShootingDay(delta: Int) {
        let days = availableShootingDays
        guard !days.isEmpty else { return }
        let currentKey = ImportGroupingEngine.shootingDayString(for: customSingleDate, cutoffHour: 0)

        let targetKey: String
        if delta > 0 {
            targetKey = days.first(where: { $0 > currentKey }) ?? days.last!
        } else {
            targetKey = days.last(where: { $0 < currentKey }) ?? days.first!
        }
        if let targetDate = ImportGroupingEngine.date(fromDayKey: targetKey) {
            customSingleDate = targetDate
        }
    }

    public var filteredStep1Items: [ImportPhotoItem] {
        switch dateFilterMode {
        case .scrollBuckets:
            guard let selectedBucketID,
                  let bucket = scrollBuckets.first(where: { $0.id == selectedBucketID }) else {
                return allScannedItems
            }
            return allScannedItems.filter { item in
                let dayKey = ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour)
                return bucket.contains(dayKey: dayKey)
            }

        case .singleDate:
            let targetKey = ImportGroupingEngine.shootingDayString(for: customSingleDate, cutoffHour: 0)
            return allScannedItems.filter { item in
                ImportGroupingEngine.shootingDayString(for: item.captureDate, cutoffHour: dayCutoffHour) == targetKey
            }

        case .customRange:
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
        allScannedItems.filter { selectedItemIDs.contains($0.id) }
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
        if let selectedBucketID, !scrollBuckets.contains(where: { $0.id == selectedBucketID }) {
            self.selectedBucketID = nil
        }
        rebuildDefaultGroupsFromSelection()
    }

    public func rebuildDefaultGroupsFromSelection() {
        let selected = selectedItemsChronological
        let defaults = ImportGroupingEngine.defaultSplitIndices(for: selected, cutoffHour: dayCutoffHour)
        splitIndices = defaults
        groupDescriptions = Array(repeating: "", count: defaults.count + 1)
        collapsedGroupIndices.removeAll()
    }

    public var currentGroups: [ImportGroupSection] {
        ImportGroupingEngine.buildGroups(
            items: selectedItemsChronological,
            splitIndices: splitIndices,
            descriptions: groupDescriptions,
            cutoffHour: dayCutoffHour
        )
    }

    public func toggleGroupCollapsed(_ groupIndex: Int) {
        if collapsedGroupIndices.contains(groupIndex) {
            collapsedGroupIndices.remove(groupIndex)
        } else {
            collapsedGroupIndices.insert(groupIndex)
        }
    }

    public func collapseAllGroups() {
        collapsedGroupIndices = Set(currentGroups.map(\.groupIndex))
    }

    public func expandAllGroups() {
        collapsedGroupIndices.removeAll()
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
        collapsedGroupIndices.removeAll()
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
        collapsedGroupIndices.removeAll()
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

    // MARK: - Step 3: Safe Copy-Only Execution

    public func startCopyImport() {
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

        Task { [weak self] in
            let result = await engine.executeCopyImport(
                groups: groups,
                editingRoot: editingRoot,
                appendSuffixOnDifferentConflict: suffixFlag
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
