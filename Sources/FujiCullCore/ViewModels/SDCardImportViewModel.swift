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

    // MARK: - Selection & Filtering (Step 1)
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var activeDateFilter: String? = nil // nil = All Dates, else "YYYY-MM-DD"
    @Published public var lastClickedItemID: String?

    // MARK: - Grouping State (Step 2)
    @Published public var step: ImportSheetStep = .selectPhotos
    @Published public var dayCutoffHour: Int
    @Published public var splitIndices: [Int] = []
    @Published public var groupDescriptions: [String] = [""]
    @Published public var appendSuffixOnDifferentConflict: Bool = false

    // MARK: - Execution State (Step 3)
    @Published public var copyProgress: ImportCopyProgress?
    @Published public var importResult: ImportExecutionResult?

    public let editingRoot: URL?
    public let imagePipeline: ImageCachePipeline
    private let scanner: SDCardScanner
    private let importEngine: SDCardImportEngine
    private let onDayCutoffChanged: (Int) -> Void

    private var scanTask: Task<Void, Never>?

    public init(
        editingRoot: URL?,
        dayCutoffHour: Int,
        imagePipeline: ImageCachePipeline,
        scanner: SDCardScanner = SDCardScanner(),
        importEngine: SDCardImportEngine = SDCardImportEngine(),
        onDayCutoffChanged: @escaping (Int) -> Void
    ) {
        self.editingRoot = editingRoot
        self.dayCutoffHour = dayCutoffHour
        self.imagePipeline = imagePipeline
        self.scanner = scanner
        self.importEngine = importEngine
        self.onDayCutoffChanged = onDayCutoffChanged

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
        activeDateFilter = nil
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
            // Default to all scanned photos selected for fast 1-click full-card imports
            self.selectedItemIDs = Set(scanned.map(\.id))
            self.isScanning = false
            self.rebuildDefaultGroupsFromSelection()
        }
    }

    public func cancelScan() {
        scanTask?.cancel()
        isScanning = false
    }

    // MARK: - Step 1 Selection & Date Filtering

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
        return ordered
    }

    public var filteredStep1Items: [ImportPhotoItem] {
        guard let activeDateFilter else { return allScannedItems }
        return allScannedItems.filter {
            ImportGroupingEngine.shootingDayString(for: $0.captureDate, cutoffHour: dayCutoffHour) == activeDateFilter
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
        } else if isCommandHeld || true {
            // Simple click toggles selection cleanly in the import staging picker
            if selectedItemIDs.contains(item.id) {
                selectedItemIDs.remove(item.id)
            } else {
                selectedItemIDs.insert(item.id)
            }
        }
        lastClickedItemID = item.id
    }

    // MARK: - Step 2 Grouping, Splitting, Merging & Draggable Separators

    public func proceedToGrouping() {
        guard !selectedItemIDs.isEmpty else { return }
        rebuildDefaultGroupsFromSelection()
        step = .organizeGroups
    }

    public func updateDayCutoffHour(_ hour: Int) {
        let clamped = min(max(hour, 0), 12)
        dayCutoffHour = clamped
        onDayCutoffChanged(clamped)
        if activeDateFilter != nil && !availableShootingDays.contains(activeDateFilter!) {
            activeDateFilter = nil
        }
        rebuildDefaultGroupsFromSelection()
    }

    public func rebuildDefaultGroupsFromSelection() {
        let selected = selectedItemsChronological
        let defaults = ImportGroupingEngine.defaultSplitIndices(for: selected, cutoffHour: dayCutoffHour)
        splitIndices = defaults
        groupDescriptions = Array(repeating: "", count: defaults.count + 1)
    }

    public var currentGroups: [ImportGroupSection] {
        ImportGroupingEngine.buildGroups(
            items: selectedItemsChronological,
            splitIndices: splitIndices,
            descriptions: groupDescriptions,
            cutoffHour: dayCutoffHour
        )
    }

    public func setDescription(_ text: String, forGroupIndex groupIndex: Int) {
        while groupDescriptions.count <= groupIndex {
            groupDescriptions.append("")
        }
        groupDescriptions[groupIndex] = text
    }

    /// Splits a group right before `globalItemIndex` (works both mid-row and at row boundaries!).
    public func splitBefore(globalItemIndex: Int) {
        let total = selectedItemsChronological.count
        guard globalItemIndex > 0, globalItemIndex < total else { return }
        guard !splitIndices.contains(globalItemIndex) else { return }

        let insertPos = splitIndices.firstIndex(where: { $0 > globalItemIndex }) ?? splitIndices.count
        splitIndices.insert(globalItemIndex, at: insertPos)
        // New lower group gets an empty custom description; upper group preserves its description
        let descPos = min(insertPos + 1, groupDescriptions.count)
        groupDescriptions.insert("", at: descPos)
    }

    /// Merges the group below `separatorIndex` into the group above it.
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
    }

    /// Moves separator `separatorIndex` to a new global photo index, clamping safely between neighboring
    /// separators so every group retains at least 1 photo.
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

    // MARK: - Step 3 Safe Copy-Only Execution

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
