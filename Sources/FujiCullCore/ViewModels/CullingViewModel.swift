import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
public final class CullingViewModel: ObservableObject {
    // MARK: - Folder Configuration
    @Published public var editingRoot: URL?
    @Published public var finalRoot: URL?
    @Published public var currentShootFolder: URL?
    @Published public var candidateShootFolders: [URL] = []
    @Published public var candidateShootSummaries: [ShootFolderSummary] = []

    // MARK: - Unified EDITING/ Workspace & Scanned Pairs
    /// All photo pairs discovered across the entire configured `EDITING/` root (excluding `EDITING/jpegs/`).
    @Published public var allWorkspacePairs: [PhotoPair] = []
    /// Relative folder paths selected in the Editing sidebar (`[]` = All Editing Folders).
    @Published public var selectedFolderPaths: Set<String> = []
    @Published public var showEditingFolderSidebar: Bool = true
    /// Optional browse filter inside the unified Editing workspace (`All` vs `JPEGs`).
    @Published public var editingMediaFilter: EditingMediaFilter = .all
    /// Pairs visible in the current folder scope + media filter (drives filmstrip, gallery, and viewer).
    @Published public var pairs: [PhotoPair] = []
    @Published public var selectedPairID: String?

    // MARK: - Staged Flagging, Confirmed Keep Both, Filtering & Undo
    @Published public var decisions: [String: CullFlag] = [:]
    /// Pair IDs whose `Keep Both` decision was previously executed and persisted in `.cull_state.json`.
    @Published public var confirmedKeepBothIDs: Set<String> = []
    @Published public var activeFilter: FilmstripFilter = .all
    @Published public var autoAdvanceOnFlag: Bool = true
    @Published public var isFilmstripExpanded: Bool = true
    @Published public private(set) var undoStack: [FlagUndoRecord] = []
    @Published public private(set) var redoStack: [FlagUndoRecord] = []

    // MARK: - Active Pair Decoded Images (Two-Stage Proxy + Lazy 1:1)
    @Published public var currentRAWDecoded: DecodedPhotoImage?
    @Published public var currentJPEGDecoded: DecodedPhotoImage?
    @Published public var isLoadingRAW: Bool = false
    @Published public var isLoadingJPEG: Bool = false
    @Published public var isUpgradingRAWFullRes: Bool = false
    @Published public var isUpgradingJPEGFullRes: Bool = false
    @Published public var rawLoadError: String?
    @Published public var jpegLoadError: String?

    // MARK: - Phase 1: Lens Corrections, Build Previews, Metadata & Canvas Darkness
    @Published public var lensCorrectionEnabled: Bool = true
    @Published public var canvasBackgroundLuminance: Double = 30.0 / 255.0
    @Published public var showMetadataInspector: Bool = false
    @Published public var visibleMetadataFields: Set<MetadataField> = MetadataField.defaultVisibleFields
    @Published public var currentMetadata: PhotoMetadata?
    @Published public var isLoadingMetadata: Bool = false

    @Published public var isBuildingPreviews: Bool = false
    @Published public var previewBuildProgress: PreviewBuildProgress?

    @Published public var burstThresholdSeconds: Double = 1.5
    @Published public var importDayCutoffHour: Int = 4

    // MARK: - V3 Appearance, Workflow Settings & Final Photo Library
    @Published public var appearanceMode: AppAppearanceMode = .dark
    @Published public var appendPassCounterOnExecute: Bool = true
    @Published public var deleteEmptyEditingFolders: Bool = true
    @Published public var preserveZoomAcrossBursts: Bool = true
    @Published public var showHUDNotifications: Bool = true
    @Published public var defaultLaunchView: DefaultLaunchView = .split
    @Published public var defaultSplitOrientation: SplitOrientation = .horizontal
    @Published public var miscMaxFileSizeMB: Double = 4.0
    @Published public var previewCacheMaxGB: Int = 2
    @Published public var importScrollSpanDays: Int = 3
    @Published public var isLibraryMode: Bool = false

    // MARK: - V3.1 Import Naming, Importer UI & Two-Tier Full-Screen Modes
    @Published public var importRenameMode: ImportRenameMode = .numberFirst
    @Published public var importZeroPadNumbers: Bool = false
    @Published public var importThumbnailWidth: Double = 160.0
    /// Tier 1 Full-Screen: hides top toolbar, inspector, and bottom filmstrip inside the FujiCull window (`F`).
    @Published public var isMaximizedViewer: Bool = false
    /// Tier 2 Full-Screen: native macOS full-screen (`NSWindow.toggleFullScreen`) with all chrome hidden (`⇧F` / `⌃⌘F`).
    @Published public var isSystemFullScreen: Bool = false
    /// Incremented whenever the user requests opening/focusing the resizable SD Card Importer window.
    @Published public var importWindowRequestCounter: Int = 0

    public var isFullCanvasChromeHidden: Bool {
        isMaximizedViewer || isSystemFullScreen
    }

    // MARK: - Phase 2: Gallery View & Burst Grouping
    @Published public var isGalleryMode: Bool = false
    @Published public var burstGroups: [BurstGroup] = []
    @Published public var burstGroupByPairID: [String: BurstGroup] = [:]
    @Published public var collapsedBurstIDs: Set<String> = []
    public var galleryColumnCount: Int = 4

    // MARK: - Viewer Modes & Layout
    @Published public var viewerMode: ViewerMode = .split
    @Published public var splitOrientation: SplitOrientation = .horizontal
    @Published public var splitRatio: CGFloat = 0.5
    @Published public var wipeFraction: CGFloat = 0.5

    // MARK: - Zoom & Pan
    @Published public var rawTransform: ViewportTransform = .fit
    @Published public var jpegTransform: ViewportTransform = .fit
    @Published public var isMirrorZoomPanEnabled: Bool = true
    public var activeFitScale: CGFloat = 0.4

    // MARK: - Review & Batch Execution (Single- or Multi-Folder)
    @Published public var showReviewSheet: Bool = false
    @Published public var activeExecutionPlan: ExecutionPlan?
    @Published public var activeMultiExecutionPlan: MultiFolderExecutionPlan?
    @Published public var isExecutingBatch: Bool = false
    @Published public var executionProgress: ExecutionProgress?
    @Published public var executionResult: BatchExecutionResult?
    @Published public var multiExecutionResult: MultiFolderBatchExecutionResult?

    // MARK: - Sheets & Popovers
    @Published public var showFolderSetupSheet: Bool = false
    @Published public var showSettingsSheet: Bool = false
    @Published public var showImportSheet: Bool = false
    @Published public var showBackgroundPopover: Bool = false
    @Published public var showShortcutsPopover: Bool = false
    @Published public var renameTargetSummary: ShootFolderSummary?
    @Published public var renameTargetUsesAutoNaming: Bool = false
    @Published public var showMergeFoldersSheet: Bool = false
    @Published public var mergeTargetSummaries: [ShootFolderSummary] = []
    @Published public var mergeSuggestedDateRange: (start: String, end: String)?
    @Published public var isRefreshingWorkspace: Bool = false
    @Published public var focusResignCounter: Int = 0
    @Published public var alertMessage: String?
    @Published public var hudMessage: String?

    // MARK: - Dependencies
    public let bookmarkStore: BookmarkStore
    public let scanner: FolderScanner
    public let imagePipeline: ImageCachePipeline
    public let metadataParser: MetadataParser
    public let burstDetector: BurstDetector
    public let statePersistence: CullStatePersistence
    public let executionEngine: BatchExecutionEngine
    public let folderManagementService: ShootFolderManagementService
    public let libraryViewModel: FinalLibraryViewModel

    private var refreshTask: Task<Void, Never>?

    private var rawProxyLoadTask: Task<Void, Never>?
    private var jpegProxyLoadTask: Task<Void, Never>?
    private var rawFullResTask: Task<Void, Never>?
    private var jpegFullResTask: Task<Void, Never>?
    private var metadataLoadTask: Task<Void, Never>?
    private var burstScanTask: Task<Void, Never>?
    private var previewBuildTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var metadataCache: [String: PhotoMetadata] = [:]
    private var keyMonitor: Any?
    private weak var primaryWindow: NSWindow?
    private var enterFullScreenObserver: NSObjectProtocol?
    private var exitFullScreenObserver: NSObjectProtocol?
    private var pendingSystemFullScreenRequest: Bool = false

    public init(
        bookmarkStore: BookmarkStore = BookmarkStore(),
        scanner: FolderScanner = FolderScanner(),
        imagePipeline: ImageCachePipeline = ImageCachePipeline(),
        metadataParser: MetadataParser = MetadataParser(),
        burstDetector: BurstDetector = BurstDetector(),
        statePersistence: CullStatePersistence = CullStatePersistence(),
        executionEngine: BatchExecutionEngine = BatchExecutionEngine(),
        folderManagementService: ShootFolderManagementService = ShootFolderManagementService()
    ) {
        self.bookmarkStore = bookmarkStore
        self.scanner = scanner
        self.imagePipeline = imagePipeline
        self.metadataParser = metadataParser
        self.burstDetector = burstDetector
        self.statePersistence = statePersistence
        self.executionEngine = executionEngine
        self.folderManagementService = folderManagementService
        self.libraryViewModel = FinalLibraryViewModel(
            imagePipeline: imagePipeline,
            metadataParser: metadataParser
        )

        self.appearanceMode = bookmarkStore.appearanceMode
        self.appendPassCounterOnExecute = bookmarkStore.appendPassCounterOnExecute
        self.deleteEmptyEditingFolders = bookmarkStore.deleteEmptyEditingFolders
        self.preserveZoomAcrossBursts = bookmarkStore.preserveZoomAcrossBursts
        self.showHUDNotifications = bookmarkStore.showHUDNotifications
        self.defaultLaunchView = bookmarkStore.defaultLaunchView
        self.defaultSplitOrientation = bookmarkStore.defaultSplitOrientation
        self.miscMaxFileSizeMB = bookmarkStore.miscMaxFileSizeMB
        self.previewCacheMaxGB = bookmarkStore.previewCacheMaxGB
        self.importScrollSpanDays = bookmarkStore.importScrollSpanDays
        self.importRenameMode = bookmarkStore.importRenameMode
        self.importZeroPadNumbers = bookmarkStore.importZeroPadNumbers
        self.importThumbnailWidth = bookmarkStore.importThumbnailWidth

        switch bookmarkStore.defaultLaunchView {
        case .split:
            self.viewerMode = .split
            self.isGalleryMode = false
        case .wipe:
            self.viewerMode = .wipe
            self.isGalleryMode = false
        case .rawOnly:
            self.viewerMode = .rawOnly
            self.isGalleryMode = false
        case .jpegOnly:
            self.viewerMode = .jpegOnly
            self.isGalleryMode = false
        case .gallery:
            self.viewerMode = .split
            self.isGalleryMode = true
        }
        self.splitOrientation = bookmarkStore.defaultSplitOrientation

        self.isMirrorZoomPanEnabled = bookmarkStore.mirrorZoomPan
        self.autoAdvanceOnFlag = bookmarkStore.autoAdvanceOnFlag
        self.lensCorrectionEnabled = bookmarkStore.lensCorrectionEnabled
        self.canvasBackgroundLuminance = bookmarkStore.canvasBackgroundLuminance
        self.showMetadataInspector = bookmarkStore.showMetadataInspector
        self.visibleMetadataFields = bookmarkStore.visibleMetadataFields
        self.burstThresholdSeconds = bookmarkStore.burstThresholdSeconds
        self.importDayCutoffHour = bookmarkStore.importDayCutoffHour
        self.editingRoot = bookmarkStore.loadEditingRoot()
        self.finalRoot = bookmarkStore.loadFinalRoot()

        if self.editingRoot != nil {
            loadEditingWorkspace(preservingSelection: false)
        }
    }

    // MARK: - Computed Properties

    public var proxyMaxPixels: Int {
        let backing = NSScreen.main?.backingScaleFactor ?? 2.0
        return ImageCachePipeline.recommendedProxyMaxPixels(backingScale: backing)
    }

    public var canvasBackgroundColor: Color {
        Color(white: canvasBackgroundLuminance)
    }

    public var nsCanvasBackgroundColor: NSColor {
        let v = CGFloat(canvasBackgroundLuminance)
        return NSColor(srgbRed: v, green: v, blue: v, alpha: 1.0)
    }

    public var rawLensCorrectionSupported: Bool? {
        currentRAWDecoded?.isLensCorrectionSupported
    }

    public var relativeShootPath: String? {
        if let pair = currentPair, !pair.relativeFolderPath.isEmpty {
            return pair.relativeFolderPath
        }
        guard let editingRoot, let currentShootFolder else { return nil }
        return PathMirrorService.relativePath(from: editingRoot, to: currentShootFolder)
    }

    public var activeScopeLabel: String {
        if selectedFolderPaths.isEmpty {
            return "All Editing Folders"
        }
        if selectedFolderPaths.count == 1, let only = selectedFolderPaths.first {
            return only
        }
        return "\(selectedFolderPaths.count) Shoot Folders"
    }

    public var isViewingMultipleFolders: Bool {
        if selectedFolderPaths.isEmpty {
            return candidateShootSummaries.count > 1
        }
        return selectedFolderPaths.count > 1
    }

    public var mirroredFinalDirectory: URL? {
        guard let editingRoot, let finalRoot else { return nil }
        let targetShoot = currentPair?.shootFolderURL ?? currentShootFolder
        guard let targetShoot else { return nil }
        return try? PathMirrorService.mirroredFinalDirectory(
            editingRoot: editingRoot,
            finalRoot: finalRoot,
            shootFolder: targetShoot
        )
    }

    public var filteredPairs: [PhotoPair] {
        if activeFilter == .all { return pairs }
        return pairs.filter { pair in
            activeFilter.matches(flag: flag(for: pair))
        }
    }

    public var currentPair: PhotoPair? {
        guard let selectedPairID else { return nil }
        return pairs.first(where: { $0.id == selectedPairID })
    }

    public var currentFilteredIndex: Int? {
        guard let selectedPairID else { return nil }
        return filteredPairs.firstIndex(where: { $0.id == selectedPairID })
    }

    public var currentAllIndex: Int? {
        guard let selectedPairID else { return nil }
        return pairs.firstIndex(where: { $0.id == selectedPairID })
    }

    public var currentFlag: CullFlag? {
        guard let selectedPairID else { return nil }
        if let staged = decisions[selectedPairID] { return staged }
        return confirmedKeepBothIDs.contains(selectedPairID) ? .keepBoth : nil
    }

    /// Pending staged actions within the currently active folder/filter scope.
    public var pendingActionCount: Int {
        let activeIDs = Set(pairs.map(\.id))
        return decisions.keys.reduce(into: 0) { if activeIDs.contains($1) { $0 += 1 } }
    }

    public func pendingActionCount(inRelativeFolder relativePath: String) -> Int {
        let prefix = "\(relativePath.lowercased())::"
        return decisions.keys.reduce(into: 0) { count, key in
            if key.hasPrefix(prefix) { count += 1 }
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var zoomDisplayLabel: String {
        let activeTransform = viewerMode == .jpegOnly ? jpegTransform : rawTransform
        return activeTransform.displayLabel(forFitScale: activeFitScale)
    }

    public func isConfirmedKeepBoth(_ pairID: String) -> Bool {
        decisions[pairID] == nil && confirmedKeepBothIDs.contains(pairID)
    }

    public func flag(for pair: PhotoPair) -> CullFlag? {
        if let staged = decisions[pair.id] { return staged }
        return confirmedKeepBothIDs.contains(pair.id) ? .keepBoth : nil
    }

    public func count(for flag: CullFlag) -> Int {
        let activeIDs = Set(pairs.map(\.id))
        return decisions.reduce(into: 0) { count, entry in
            if activeIDs.contains(entry.key) && entry.value == flag { count += 1 }
        }
    }

    public func count(for filter: FilmstripFilter) -> Int {
        switch filter {
        case .all:
            return pairs.count
        case .unreviewed:
            return pairs.reduce(into: 0) { count, pair in
                if flag(for: pair) == nil { count += 1 }
            }
        case .keepRAW:
            return count(for: CullFlag.keepRAW)
        case .keepJPEG:
            return count(for: CullFlag.keepJPEG)
        case .keepJPEGMisc:
            return count(for: CullFlag.keepJPEGMisc)
        case .keepRAWMisc:
            return count(for: CullFlag.keepRAWMisc)
        case .keepBoth:
            return pairs.reduce(into: 0) { count, pair in
                if flag(for: pair) == .keepBoth { count += 1 }
            }
        case .discard:
            return count(for: CullFlag.discard)
        }
    }

    // MARK: - Phase 1 Controls (Lens Corrections, Canvas Background, Metadata, Build Previews, Settings)

    public func toggleLensCorrection() {
        lensCorrectionEnabled.toggle()
        bookmarkStore.lensCorrectionEnabled = lensCorrectionEnabled
        showHUD(lensCorrectionEnabled ? "RAW Lens Corrections: ON" : "RAW Lens Corrections: OFF")

        // Immediately re-render current RAW with the updated cache key (never showing stale cached renders)
        reloadActiveRAWForLensCorrectionChange()
        updatePrefetchForActiveList()
    }

    public func setCanvasBackgroundLuminance(_ value: Double) {
        let clamped = min(max(value, 0.0), 1.0)
        canvasBackgroundLuminance = clamped
        bookmarkStore.canvasBackgroundLuminance = clamped
    }

    public func setAppearanceMode(_ mode: AppAppearanceMode) {
        let previousDefault = CullTheme.defaultCanvasLuminance(for: appearanceMode)
        let wasAtPreviousDefault = abs(canvasBackgroundLuminance - previousDefault) < 0.03
        appearanceMode = mode
        bookmarkStore.appearanceMode = mode
        if wasAtPreviousDefault {
            setCanvasBackgroundLuminance(CullTheme.defaultCanvasLuminance(for: mode))
        }
        applyAppearanceToWindows()
    }

    public func applyAppearanceToWindows() {
        let appearance = appearanceMode.nsAppearance
        NSApp?.appearance = appearance
        for window in NSApp?.windows ?? [] {
            window.appearance = appearance
            window.backgroundColor = CullTheme.nsCanvasBackground
        }
    }

    public func setAppendPassCounterOnExecute(_ enabled: Bool) {
        appendPassCounterOnExecute = enabled
        bookmarkStore.appendPassCounterOnExecute = enabled
    }

    public func setDeleteEmptyEditingFolders(_ enabled: Bool) {
        deleteEmptyEditingFolders = enabled
        bookmarkStore.deleteEmptyEditingFolders = enabled
    }

    public func setPreserveZoomAcrossBursts(_ enabled: Bool) {
        preserveZoomAcrossBursts = enabled
        bookmarkStore.preserveZoomAcrossBursts = enabled
    }

    public func setShowHUDNotifications(_ enabled: Bool) {
        showHUDNotifications = enabled
        bookmarkStore.showHUDNotifications = enabled
        if !enabled {
            hudDismissTask?.cancel()
            hudMessage = nil
        }
    }

    public func setDefaultLaunchView(_ view: DefaultLaunchView) {
        defaultLaunchView = view
        bookmarkStore.defaultLaunchView = view
    }

    public func setDefaultSplitOrientation(_ orientation: SplitOrientation) {
        defaultSplitOrientation = orientation
        bookmarkStore.defaultSplitOrientation = orientation
    }

    public func setMiscMaxFileSizeMB(_ mb: Double) {
        let clamped = min(max(mb, 2.0), 8.0)
        miscMaxFileSizeMB = clamped
        bookmarkStore.miscMaxFileSizeMB = clamped
    }

    public func setPreviewCacheMaxGB(_ gb: Int) {
        let clamped = min(max(gb, 1), 16)
        previewCacheMaxGB = clamped
        bookmarkStore.previewCacheMaxGB = clamped
        imagePipeline.diskCache.trimIfExceeding(maxBytes: Int64(clamped) * 1024 * 1024 * 1024)
    }

    public func setImportScrollSpanDays(_ days: Int) {
        let clamped = min(max(days, 1), 30)
        importScrollSpanDays = clamped
        bookmarkStore.importScrollSpanDays = clamped
    }

    public func setImportRenameMode(_ mode: ImportRenameMode) {
        importRenameMode = mode
        bookmarkStore.importRenameMode = mode
    }

    public func setImportZeroPadNumbers(_ enabled: Bool) {
        importZeroPadNumbers = enabled
        bookmarkStore.importZeroPadNumbers = enabled
    }

    public func setImportThumbnailWidth(_ width: Double) {
        let clamped = min(max(width, 100), 320)
        importThumbnailWidth = clamped
        bookmarkStore.importThumbnailWidth = clamped
    }

    public func requestOpenImportWindow() {
        importWindowRequestCounter += 1
    }

    // MARK: - V3.1 Two-Tier Full-Screen Controls (App-Relative Maximize & Native macOS Full-Screen)

    public func registerPrimaryWindow(_ window: NSWindow) {
        guard primaryWindow !== window else { return }
        if let obs = enterFullScreenObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = exitFullScreenObserver { NotificationCenter.default.removeObserver(obs) }
        primaryWindow = window
        isSystemFullScreen = window.styleMask.contains(.fullScreen)

        enterFullScreenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pendingSystemFullScreenRequest {
                    self.pendingSystemFullScreenRequest = false
                }
                self.isSystemFullScreen = true
            }
        }

        exitFullScreenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingSystemFullScreenRequest = false
                self.isSystemFullScreen = false
                self.isMaximizedViewer = false
            }
        }
    }

    /// Tier 1: Maximize viewer canvas inside the FujiCull window (`F`) — hides toolbar, inspector & filmstrip.
    public func toggleMaximizeViewer() {
        if isSystemFullScreen {
            // If currently in native macOS full-screen, pressing F exits full-screen cleanly back to normal chrome
            toggleSystemFullScreen()
            return
        }
        if isLibraryMode && !isMaximizedViewer {
            libraryViewModel.openFirstFilteredInLightboxIfNeeded()
        }
        isMaximizedViewer.toggle()
        showHUD(isMaximizedViewer ? "Maximized View (F or Esc to exit)" : "Restored Chrome")
    }

    /// Tier 2: Enter/exit native macOS full-screen (`⇧F` / `⌃⌘F`) AND hide all app chrome edge-to-edge.
    public func toggleSystemFullScreen() {
        guard let window = primaryWindow ?? NSApp?.mainWindow ?? NSApp?.keyWindow else {
            toggleMaximizeViewer()
            return
        }
        let currentlyNativeFS = window.styleMask.contains(.fullScreen)
        if currentlyNativeFS {
            pendingSystemFullScreenRequest = false
            isSystemFullScreen = false
            isMaximizedViewer = false
            window.toggleFullScreen(nil)
        } else {
            if isLibraryMode {
                libraryViewModel.openFirstFilteredInLightboxIfNeeded()
            }
            pendingSystemFullScreenRequest = true
            isSystemFullScreen = true
            window.toggleFullScreen(nil)
        }
    }

    /// Restores UI chrome from either Maximize Viewer or System Full-Screen cleanly.
    public func exitAnyFullScreenMode() {
        if isSystemFullScreen {
            if let window = primaryWindow ?? NSApp?.mainWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            isSystemFullScreen = false
            isMaximizedViewer = false
        } else if isMaximizedViewer {
            isMaximizedViewer = false
        }
    }

    public func toggleLibraryMode() {
        setLibraryMode(!isLibraryMode)
    }

    public func setLibraryMode(_ enabled: Bool) {
        guard isLibraryMode != enabled else { return }
        isLibraryMode = enabled
        if enabled {
            libraryViewModel.loadIfNeeded(finalRoot: finalRoot)
            showHUD("Final Photo Library")
        } else {
            libraryViewModel.closeLightbox()
            showHUD("Culling Workspace")
        }
    }

    public func toggleMetadataInspector() {
        showMetadataInspector.toggle()
        bookmarkStore.showMetadataInspector = showMetadataInspector
        if showMetadataInspector && currentMetadata == nil {
            loadMetadataForCurrentPair()
        }
    }

    public func toggleMetadataField(_ field: MetadataField) {
        if visibleMetadataFields.contains(field) {
            visibleMetadataFields.remove(field)
        } else {
            visibleMetadataFields.insert(field)
        }
        bookmarkStore.visibleMetadataFields = visibleMetadataFields
    }

    public func applyMetadataFieldPreset(_ fields: Set<MetadataField>) {
        visibleMetadataFields = fields
        bookmarkStore.visibleMetadataFields = fields
    }

    public func setBurstThresholdSeconds(_ seconds: Double) {
        burstThresholdSeconds = seconds
        bookmarkStore.burstThresholdSeconds = seconds
        recomputeBurstsFromMetadataCache()
    }

    // MARK: - Phase 2: Gallery View & Burst Stack Controls

    public func toggleGalleryMode() {
        isGalleryMode.toggle()
        showHUD(isGalleryMode ? "Gallery View" : viewerMode.fullTitle)
        if !isGalleryMode {
            loadImagesForCurrentPair()
        }
    }

    public func openPairInDetailedViewer(id: String) {
        if selectedPairID != id {
            selectPair(id: id)
        }
        isGalleryMode = false
        loadImagesForCurrentPair()
    }

    public func burstGroup(for pairID: String) -> BurstGroup? {
        burstGroupByPairID[pairID]
    }

    public func areInSameBurst(_ firstID: String?, _ secondID: String?) -> Bool {
        guard let firstID, let secondID,
              let g1 = burstGroupByPairID[firstID],
              let g2 = burstGroupByPairID[secondID] else {
            return false
        }
        return g1.id == g2.id
    }

    public func toggleBurstCollapsed(_ burstID: String) {
        if collapsedBurstIDs.contains(burstID) {
            collapsedBurstIDs.remove(burstID)
        } else {
            collapsedBurstIDs.insert(burstID)
        }
    }

    public func collapseAllBursts() {
        collapsedBurstIDs = Set(burstGroups.map(\.id))
    }

    public func expandAllBursts() {
        collapsedBurstIDs.removeAll()
    }

    /// Items shown in Gallery View, honoring both `activeFilter` and collapsed burst stacks.
    public var galleryDisplayItems: [GalleryDisplayItem] {
        var result: [GalleryDisplayItem] = []
        var emittedCollapsedBursts: Set<String> = []

        for pair in filteredPairs {
            if let burst = burstGroupByPairID[pair.id] {
                if collapsedBurstIDs.contains(burst.id) {
                    guard !emittedCollapsedBursts.contains(burst.id) else { continue }
                    emittedCollapsedBursts.insert(burst.id)
                    result.append(
                        GalleryDisplayItem(
                            pair: pair,
                            burstGroup: burst,
                            isCollapsedBurstStack: true,
                            burstPositionIndex: burst.position(of: pair.id)
                        )
                    )
                } else {
                    result.append(
                        GalleryDisplayItem(
                            pair: pair,
                            burstGroup: burst,
                            isCollapsedBurstStack: false,
                            burstPositionIndex: burst.position(of: pair.id)
                        )
                    )
                }
            } else {
                result.append(
                    GalleryDisplayItem(
                        pair: pair,
                        burstGroup: nil,
                        isCollapsedBurstStack: false,
                        burstPositionIndex: nil
                    )
                )
            }
        }
        return result
    }

    private func startBurstScanForCurrentFolder() {
        burstScanTask?.cancel()
        burstGroups = []
        burstGroupByPairID = [:]
        collapsedBurstIDs = []

        let pairsSnapshot = pairs
        guard pairsSnapshot.count >= 2 else { return }
        let parser = metadataParser
        let threshold = burstThresholdSeconds

        burstScanTask = Task.detached(priority: .utility) { [weak self] in
            var scannedMeta: [String: PhotoMetadata] = [:]
            scannedMeta.reserveCapacity(pairsSnapshot.count)

            await withTaskGroup(of: (String, PhotoMetadata).self) { group in
                let maxConcurrency = 6
                var nextIdx = 0

                func enqueue() {
                    guard nextIdx < pairsSnapshot.count, !Task.isCancelled else { return }
                    let p = pairsSnapshot[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        (p.id, parser.parsePair(p))
                    }
                }

                for _ in 0..<min(maxConcurrency, pairsSnapshot.count) {
                    enqueue()
                }

                while let (id, meta) = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    scannedMeta[id] = meta
                    enqueue()
                }
            }

            guard !Task.isCancelled else { return }
            let detector = BurstDetector()
            let detected = detector.detectBursts(
                pairs: pairsSnapshot,
                metadataByPairID: scannedMeta,
                fallbackThresholdSeconds: threshold
            )

            await MainActor.run { [weak self] in
                guard let self, self.pairs.map(\.id) == pairsSnapshot.map(\.id) else { return }
                for (id, meta) in scannedMeta where self.metadataCache[id] == nil {
                    self.metadataCache[id] = meta
                }
                if let currentID = self.selectedPairID, self.currentMetadata == nil {
                    self.currentMetadata = self.metadataCache[currentID]
                    self.isLoadingMetadata = false
                }
                self.applyDetectedBursts(detected)
            }
        }
    }

    private func recomputeBurstsFromMetadataCache() {
        let detected = burstDetector.detectBursts(
            pairs: pairs,
            metadataByPairID: metadataCache,
            fallbackThresholdSeconds: burstThresholdSeconds
        )
        applyDetectedBursts(detected)
    }

    public func applyDetectedBursts(_ groups: [BurstGroup]) {
        burstGroups = groups
        var lookup: [String: BurstGroup] = [:]
        for group in groups {
            for pid in group.pairIDs {
                lookup[pid] = group
            }
        }
        burstGroupByPairID = lookup
        collapsedBurstIDs = collapsedBurstIDs.intersection(Set(groups.map(\.id)))
    }

    public func setImportDayCutoffHour(_ hour: Int) {
        importDayCutoffHour = hour
        bookmarkStore.importDayCutoffHour = hour
    }

    public func startBuildingPreviews() {
        guard !isBuildingPreviews, !pairs.isEmpty else { return }
        isBuildingPreviews = true
        let pairsSnapshot = pairs
        let lensFlag = lensCorrectionEnabled
        let maxPx = proxyMaxPixels
        let maxCacheBytes = Int64(previewCacheMaxGB) * 1024 * 1024 * 1024
        let pipeline = imagePipeline

        previewBuildProgress = PreviewBuildProgress(
            completed: 0,
            total: pairsSnapshot.reduce(0) { $0 + ($1.hasRAW ? 1 : 0) + ($1.hasJPEG ? 1 : 0) },
            currentFileName: "Starting…"
        )

        previewBuildTask = Task { [weak self] in
            await pipeline.buildDiskPreviews(
                pairs: pairsSnapshot,
                lensCorrectionEnabled: lensFlag,
                proxyMaxPixels: maxPx,
                maxCacheBytes: maxCacheBytes
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.previewBuildProgress = progress
                }
            }
            guard let self else { return }
            let cancelled = Task.isCancelled
            self.isBuildingPreviews = false
            self.previewBuildProgress = nil
            self.previewBuildTask = nil
            self.showHUD(cancelled ? "Preview build cancelled" : "Previews built for \(pairsSnapshot.count) shots")
        }
    }

    public func cancelBuildingPreviews() {
        previewBuildTask?.cancel()
        previewBuildTask = nil
        isBuildingPreviews = false
        previewBuildProgress = nil
    }

    public func clearPreviewDiskCache() {
        cancelBuildingPreviews()
        imagePipeline.diskCache.clearCache()
        imagePipeline.clearMemoryCaches()
        showHUD("Preview cache cleared")
        loadImagesForCurrentPair()
    }

    // MARK: - Unified EDITING/ Workspace & Folder Management

    public func setEditingRoot(_ url: URL) {
        let canonical = PathMirrorService.canonicalDirectoryURL(url)
        editingRoot = canonical
        bookmarkStore.saveEditingRoot(canonical)
        selectedFolderPaths = []
        loadEditingWorkspace(preservingSelection: false)
    }

    public func setFinalRoot(_ url: URL) {
        let canonical = PathMirrorService.canonicalDirectoryURL(url)
        finalRoot = canonical
        bookmarkStore.saveFinalRoot(canonical)
        if isLibraryMode {
            libraryViewModel.refresh(finalRoot: canonical)
        }
    }

    public func toggleEditingFolderSidebar() {
        showEditingFolderSidebar.toggle()
    }

    /// Resigns AppKit field-editor focus and notifies SwiftUI `@FocusState` search boxes to drop focus
    /// immediately so single-key culling shortcuts work without closing the sidebar.
    public func resignTextInputFocus() {
        focusResignCounter += 1
        NSApp?.keyWindow?.makeFirstResponder(nil)
    }

    // MARK: - Post-Import Shoot Folder Rename & Merge

    public func presentRenameSheet(for summary: ShootFolderSummary) {
        resignTextInputFocus()
        guard let editingRoot else { return }
        renameTargetUsesAutoNaming = folderManagementService.folderUsesAutoNaming(
            shootFolder: summary.url,
            editingRoot: editingRoot
        )
        renameTargetSummary = summary
    }

    public func performRenameShootFolder(
        _ summary: ShootFolderSummary,
        newFolderName: String,
        renameFilesInside: Bool
    ) async -> String? {
        guard let editingRoot else {
            return "Configure your Editing Root folder first."
        }
        cancelBuildingPreviews()
        burstScanTask?.cancel()
        cancelAllImageLoadTasks()
        await imagePipeline.pauseAllDecodingForBatchExecution()

        do {
            let result = try await folderManagementService.renameShootFolder(
                shootFolder: summary.url,
                newFolderName: newFolderName,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                renameFilesInside: renameFilesInside,
                renameMode: importRenameMode,
                zeroPadNumbers: importZeroPadNumbers
            )
            await imagePipeline.resumeDecodingAfterBatchExecution()

            imagePipeline.invalidateCaches(underDirectory: summary.url)
            imagePipeline.invalidateCaches(underDirectory: result.newShootFolderURL)
            if let oldJPEGs = try? PathMirrorService.mirroredJPEGsDirectory(editingRoot: editingRoot, shootFolder: summary.url) {
                imagePipeline.invalidateCaches(underDirectory: oldJPEGs)
            }
            if let newJPEGs = try? PathMirrorService.mirroredJPEGsDirectory(editingRoot: editingRoot, shootFolder: result.newShootFolderURL) {
                imagePipeline.invalidateCaches(underDirectory: newJPEGs)
            }

            // Remap active sidebar selection so the renamed folder stays selected cleanly
            if selectedFolderPaths.contains(result.oldRelativePath) {
                selectedFolderPaths.remove(result.oldRelativePath)
                selectedFolderPaths.insert(result.newRelativePath)
            }
            if currentShootFolder == summary.url {
                currentShootFolder = result.newShootFolderURL
                bookmarkStore.saveLastShootFolder(result.newShootFolderURL)
            }

            loadEditingWorkspace(preservingSelection: false)
            if result.renamedFinalFolder, let finalRoot {
                libraryViewModel.refresh(finalRoot: finalRoot)
            }
            showHUD("Renamed folder to \"\(result.newShootFolderURL.lastPathComponent)\"")
            return nil
        } catch {
            await imagePipeline.resumeDecodingAfterBatchExecution()
            return error.localizedDescription
        }
    }

    public func presentMergeSelectedFoldersSheet() {
        resignTextInputFocus()
        guard let editingRoot else { return }
        let selected = candidateShootSummaries.filter { selectedFolderPaths.contains($0.relativePath) }
        guard selected.count >= 2 else { return }
        mergeTargetSummaries = selected
        mergeSuggestedDateRange = folderManagementService.computeCombinedDateRange(
            for: selected.map(\.url),
            editingRoot: editingRoot,
            dayCutoffHour: importDayCutoffHour
        )
        showMergeFoldersSheet = true
    }

    public func performMergeShootFolders(
        _ summaries: [ShootFolderSummary],
        mergedFolderName: String,
        renumberChronologically: Bool
    ) async -> String? {
        guard let editingRoot else {
            return "Configure your Editing Root folder first."
        }
        guard summaries.count >= 2 else {
            return ShootFolderManagementError.needAtLeastTwoFoldersToMerge.localizedDescription
        }

        cancelBuildingPreviews()
        burstScanTask?.cancel()
        cancelAllImageLoadTasks()
        await imagePipeline.pauseAllDecodingForBatchExecution()

        do {
            let result = try await folderManagementService.mergeShootFolders(
                sourceFolders: summaries.map(\.url),
                mergedFolderName: mergedFolderName,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                renumberChronologically: renumberChronologically,
                renameMode: importRenameMode,
                zeroPadNumbers: importZeroPadNumbers
            )
            await imagePipeline.resumeDecodingAfterBatchExecution()

            for summary in summaries {
                imagePipeline.invalidateCaches(underDirectory: summary.url)
            }
            imagePipeline.invalidateCaches(underDirectory: result.mergedShootFolderURL)

            selectedFolderPaths = [result.mergedRelativePath]
            currentShootFolder = result.mergedShootFolderURL
            bookmarkStore.saveLastShootFolder(result.mergedShootFolderURL)

            loadEditingWorkspace(preservingSelection: false)
            if result.movedFinalCount > 0, let finalRoot {
                libraryViewModel.refresh(finalRoot: finalRoot)
            }
            showHUD("Merged \(summaries.count) folders into \"\(result.mergedShootFolderURL.lastPathComponent)\"")
            return nil
        } catch {
            await imagePipeline.resumeDecodingAfterBatchExecution()
            return error.localizedDescription
        }
    }

    public func setEditingMediaFilter(_ filter: EditingMediaFilter) {
        guard editingMediaFilter != filter else { return }
        editingMediaFilter = filter
        recomputeScopedPairs(preserveCurrentSelection: true)
    }

    public func selectAllEditingFolders() {
        selectedFolderPaths = []
        bookmarkStore.saveLastShootFolder(nil)
        recomputeScopedPairs(preserveCurrentSelection: true)
    }

    public func selectSingleFolder(relativePath: String) {
        selectedFolderPaths = [relativePath]
        if let summary = candidateShootSummaries.first(where: { $0.relativePath == relativePath }) {
            bookmarkStore.saveLastShootFolder(summary.url)
        }
        recomputeScopedPairs(preserveCurrentSelection: true)
    }

    public func toggleFolderSelection(relativePath: String) {
        if selectedFolderPaths.contains(relativePath) {
            selectedFolderPaths.remove(relativePath)
        } else {
            selectedFolderPaths.insert(relativePath)
        }
        recomputeScopedPairs(preserveCurrentSelection: true)
    }

    public func setSelectedFolderPaths(_ paths: Set<String>) {
        selectedFolderPaths = paths
        recomputeScopedPairs(preserveCurrentSelection: true)
    }

    /// Automatically scans the entire configured `EDITING/` root (recursively excluding `EDITING/jpegs/`),
    /// loads per-folder `.cull_state.json` staged/confirmed flags, and populates the unified workspace.
    public func loadEditingWorkspace(preservingSelection: Bool = true) {
        guard let editingRoot else {
            closeCurrentShootFolder()
            return
        }

        cancelBuildingPreviews()
        let previousID = preservingSelection ? selectedPairID : nil
        let previousIndex = preservingSelection ? (currentAllIndex ?? 0) : 0

        let scanResult = scanner.scanAllShoots(inside: editingRoot)
        candidateShootSummaries = scanResult.summaries
        candidateShootFolders = scanResult.summaries.map(\.url)
        allWorkspacePairs = scanResult.pairs

        // Load each shoot folder's own `.cull_state.json` cleanly (single source of truth)
        var mergedDecisions: [String: CullFlag] = [:]
        var mergedConfirmed: Set<String> = []
        var pairsByFolderPath: [String: (url: URL, pairs: [PhotoPair])] = [:]
        for pair in scanResult.pairs {
            let folderURL = PathMirrorService.canonicalDirectoryURL(pair.shootFolderURL ?? editingRoot)
            var entry = pairsByFolderPath[folderURL.path] ?? (folderURL, [])
            entry.pairs.append(pair)
            pairsByFolderPath[folderURL.path] = entry
        }
        for (_, entry) in pairsByFolderPath {
            let state = statePersistence.loadState(from: entry.url, validPairs: entry.pairs)
            for (pid, flag) in state.decisions {
                mergedDecisions[pid] = flag
            }
            mergedConfirmed.formUnion(state.confirmedKeepBoth)
        }

        // Prune selectedFolderPaths to existing folders
        let existingPaths = Set(scanResult.summaries.map(\.relativePath))
        selectedFolderPaths = selectedFolderPaths.intersection(existingPaths)

        imagePipeline.clearMemoryCaches()
        metadataCache.removeAll()
        decisions = mergedDecisions
        confirmedKeepBothIDs = mergedConfirmed
        if !preservingSelection {
            activeFilter = .all
            undoStack.removeAll()
            redoStack.removeAll()
        }

        recomputeScopedPairs(
            preserveCurrentSelection: preservingSelection,
            preferredPairID: previousID,
            preferredIndex: previousIndex
        )
    }

    private func recomputeScopedPairs(
        preserveCurrentSelection: Bool,
        preferredPairID: String? = nil,
        preferredIndex: Int? = nil
    ) {
        let prevID = preferredPairID ?? (preserveCurrentSelection ? selectedPairID : nil)
        let prevIdx = preferredIndex ?? (preserveCurrentSelection ? (currentAllIndex ?? 0) : 0)

        var scoped = allWorkspacePairs
        if !selectedFolderPaths.isEmpty {
            scoped = scoped.filter { selectedFolderPaths.contains($0.relativeFolderPath) }
        }
        if editingMediaFilter == .jpegsOnly {
            scoped = scoped.filter(\.hasJPEG)
        }

        pairs = scoped

        if selectedFolderPaths.count == 1,
           let only = selectedFolderPaths.first,
           let summary = candidateShootSummaries.first(where: { $0.relativePath == only }) {
            currentShootFolder = summary.url
        } else {
            currentShootFolder = editingRoot
        }

        let visible = filteredPairs
        if let prevID, visible.contains(where: { $0.id == prevID }) {
            selectedPairID = prevID
        } else if !visible.isEmpty {
            selectedPairID = visible[min(max(prevIdx, 0), visible.count - 1)].id
        } else if !scoped.isEmpty {
            activeFilter = .all
            selectedPairID = scoped[min(max(prevIdx, 0), scoped.count - 1)].id
        } else {
            selectedPairID = nil
        }

        resetZoomToFit()
        loadImagesForCurrentPair()
        loadMetadataForCurrentPair()
        startBurstScanForCurrentFolder()
    }

    public func refreshCandidateShootFolders() {
        guard let editingRoot else {
            candidateShootFolders = []
            candidateShootSummaries = []
            return
        }
        let summaries = scanner.listCandidateShootFolderSummaries(inside: editingRoot)
        candidateShootSummaries = summaries
        candidateShootFolders = summaries.map(\.url)
    }

    public func promptAndOpenShootFolder() {
        guard let editingRoot else {
            showFolderSetupSheet = true
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Select Shoot Folder Inside Editing Root"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentShootFolder ?? editingRoot
        if panel.runModal() == .OK, let url = panel.url {
            openShootFolder(url)
        }
    }

    public func openShootFolder(_ folderURL: URL, showErrorOnFailure: Bool = true) {
        let canonical = PathMirrorService.canonicalDirectoryURL(folderURL)

        if let editingRoot {
            if PathMirrorService.isInsideMirroredJPEGsTree(canonical, editingRoot: editingRoot) {
                if showErrorOnFailure {
                    alertMessage = PathMirrorError.shootFolderInsideMirroredJPEGs(
                        shoot: canonical,
                        editingRoot: editingRoot
                    ).localizedDescription
                }
                return
            }
            guard let relPath = PathMirrorService.relativePath(from: editingRoot, to: canonical) else {
                if showErrorOnFailure {
                    alertMessage = PathMirrorError.shootFolderOutsideEditingRoot(
                        shoot: canonical,
                        editingRoot: editingRoot
                    ).localizedDescription
                }
                return
            }

            isLibraryMode = false
            selectedFolderPaths = relPath.isEmpty ? [] : [relPath]
            bookmarkStore.saveLastShootFolder(relPath.isEmpty ? nil : canonical)
            loadEditingWorkspace(preservingSelection: false)
            return
        }

        // Standalone fallback when editingRoot is not configured
        do {
            cancelBuildingPreviews()
            let scanned = try scanner.scan(shootFolder: canonical, editingRoot: nil)
            let restoredState = statePersistence.loadState(from: canonical, validPairs: scanned)

            imagePipeline.clearMemoryCaches()
            metadataCache.removeAll()
            isLibraryMode = false
            currentShootFolder = canonical
            allWorkspacePairs = scanned
            pairs = scanned
            decisions = restoredState.decisions
            confirmedKeepBothIDs = restoredState.confirmedKeepBoth
            activeFilter = .all
            undoStack.removeAll()
            redoStack.removeAll()
            selectedPairID = scanned.first?.id
            resetZoomToFit()
            loadImagesForCurrentPair()
            loadMetadataForCurrentPair()
            startBurstScanForCurrentFolder()
        } catch {
            if showErrorOnFailure {
                alertMessage = "Failed to scan folder \"\(canonical.lastPathComponent)\": \(error.localizedDescription)"
            }
        }
    }

    public func rescanCurrentFolder() {
        refreshWorkspaceAndLibrary()
    }

    /// Full off-main-thread rescan of `EDITING/` (excl. `EDITING/jpegs/`), `EDITING/jpegs/`, and `FINAL/` (incl. `misc/`).
    /// Recomputes shoot folders, pairings, counts, pastel-green status, reloads & prunes stale `.cull_state.json` entries,
    /// selectively evicts only modified/deleted cache entries, and preserves valid folder filters & active selection.
    public func refreshWorkspaceAndLibrary() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.refreshWorkspaceAndLibraryAsync()
        }
    }

    public func refreshWorkspaceAndLibraryAsync() async {
        guard !isRefreshingWorkspace else { return }
        isRefreshingWorkspace = true

        // Always refresh Final Library if configured (already runs off-main-thread)
        if let finalRoot {
            libraryViewModel.refresh(finalRoot: finalRoot)
        }

        guard let editingRoot else {
            if let standaloneFolder = currentShootFolder {
                openShootFolder(standaloneFolder, showErrorOnFailure: true)
            }
            isRefreshingWorkspace = false
            return
        }

        let previousID = selectedPairID
        let previousIndex = currentFilteredIndex ?? currentAllIndex ?? 0
        let scannerRef = scanner
        let persistenceRef = statePersistence
        let pipelineRef = imagePipeline

        struct BackgroundScanPayload: Sendable {
            let summaries: [ShootFolderSummary]
            let pairs: [PhotoPair]
            let decisions: [String: CullFlag]
            let confirmedKeepBoth: Set<String>
            let validPairIDs: Set<String>
            let evictedCacheCount: Int
        }

        let payload: BackgroundScanPayload = await withCheckedContinuation { continuation in
            BatchExecutionEngine.fileOperationsQueue.async {
                let result = autoreleasepool { () -> BackgroundScanPayload in
                    let scanResult = scannerRef.scanAllShoots(inside: editingRoot)

                    var mergedDecisions: [String: CullFlag] = [:]
                    var mergedConfirmed: Set<String> = []
                    var pairsByFolderPath: [String: (url: URL, pairs: [PhotoPair])] = [:]
                    for pair in scanResult.pairs {
                        let folderURL = PathMirrorService.canonicalDirectoryURL(pair.shootFolderURL ?? editingRoot)
                        var entry = pairsByFolderPath[folderURL.path] ?? (folderURL, [])
                        entry.pairs.append(pair)
                        pairsByFolderPath[folderURL.path] = entry
                    }
                    // Also check empty shoot folders that may still contain a stale `.cull_state.json`
                    for summary in scanResult.summaries {
                        let canonicalSummaryURL = PathMirrorService.canonicalDirectoryURL(summary.url)
                        if pairsByFolderPath[canonicalSummaryURL.path] == nil {
                            pairsByFolderPath[canonicalSummaryURL.path] = (canonicalSummaryURL, [])
                        }
                    }

                    for (_, entry) in pairsByFolderPath {
                        let state = persistenceRef.loadAndPruneState(from: entry.url, validPairs: entry.pairs)
                        for (pid, flag) in state.decisions {
                            mergedDecisions[pid] = flag
                        }
                        mergedConfirmed.formUnion(state.confirmedKeepBoth)
                    }

                    // Selectively evict ONLY files whose size/modDate changed or disappeared, keeping unchanged entries warm
                    let evicted = pipelineRef.invalidateStaleMemoryEntries()

                    return BackgroundScanPayload(
                        summaries: scanResult.summaries,
                        pairs: scanResult.pairs,
                        decisions: mergedDecisions,
                        confirmedKeepBoth: mergedConfirmed,
                        validPairIDs: Set(scanResult.pairs.map(\.id)),
                        evictedCacheCount: evicted
                    )
                }
                continuation.resume(returning: result)
            }
        }

        guard !Task.isCancelled else {
            isRefreshingWorkspace = false
            return
        }

        candidateShootSummaries = payload.summaries
        candidateShootFolders = payload.summaries.map(\.url)
        allWorkspacePairs = payload.pairs
        decisions = payload.decisions
        confirmedKeepBothIDs = payload.confirmedKeepBoth

        // Prune metadata cache only for deleted/changed entries so unchanged shots stay instant
        metadataCache = metadataCache.filter { payload.validPairIDs.contains($0.key) }
        if payload.evictedCacheCount > 0 {
            // Re-parse active pair metadata if anything on disk changed
            if let prev = previousID {
                metadataCache.removeValue(forKey: prev)
            }
        }

        // Preserve still-valid folder filters; drop folders deleted externally
        let existingPaths = Set(payload.summaries.map(\.relativePath))
        selectedFolderPaths = selectedFolderPaths.intersection(existingPaths)

        recomputeScopedPairs(
            preserveCurrentSelection: true,
            preferredPairID: previousID,
            preferredIndex: previousIndex
        )

        isRefreshingWorkspace = false
        showHUD("Refreshed Folders & Library")
    }

    private func closeCurrentShootFolder() {
        cancelBuildingPreviews()
        burstScanTask?.cancel()
        cancelAllImageLoadTasks()
        metadataLoadTask?.cancel()
        imagePipeline.clearMemoryCaches()
        metadataCache.removeAll()
        burstGroups = []
        burstGroupByPairID = [:]
        collapsedBurstIDs = []
        currentShootFolder = nil
        candidateShootFolders = []
        candidateShootSummaries = []
        selectedFolderPaths = []
        allWorkspacePairs = []
        pairs = []
        decisions = [:]
        confirmedKeepBothIDs = []
        undoStack.removeAll()
        redoStack.removeAll()
        activeFilter = .all
        selectedPairID = nil
        currentRAWDecoded = nil
        currentJPEGDecoded = nil
        currentMetadata = nil
        isLoadingRAW = false
        isLoadingJPEG = false
        isUpgradingRAWFullRes = false
        isUpgradingJPEGFullRes = false
        rawLoadError = nil
        jpegLoadError = nil
    }

    // MARK: - Staged Flagging, Filtering & Undo

    public func setFilter(_ filter: FilmstripFilter) {
        resignTextInputFocus()
        activeFilter = filter
        let visible = filteredPairs
        if let selectedPairID, visible.contains(where: { $0.id == selectedPairID }) {
            updatePrefetchForActiveList()
            return
        }
        if let first = visible.first {
            selectPair(id: first.id, previousBurstCompareID: nil)
        } else {
            clearActiveSelectionForEmptyFilter()
        }
    }

    public func toggleAutoAdvance() {
        autoAdvanceOnFlag.toggle()
        bookmarkStore.autoAdvanceOnFlag = autoAdvanceOnFlag
        showHUD(autoAdvanceOnFlag ? "Auto-Advance: ON" : "Auto-Advance: OFF")
    }

    public func toggleFilmstrip() {
        isFilmstripExpanded.toggle()
    }

    /// Clears `selectedPairID` and all in-flight/displayed images when the active filter has 0 matching shots
    /// so the UI displays a clean empty-filter state instead of leaving a stale photo on screen.
    private func clearActiveSelectionForEmptyFilter() {
        cancelAllImageLoadTasks()
        metadataLoadTask?.cancel()
        selectedPairID = nil
        currentRAWDecoded = nil
        currentJPEGDecoded = nil
        currentMetadata = nil
        isLoadingRAW = false
        isLoadingJPEG = false
        isLoadingMetadata = false
        rawLoadError = nil
        jpegLoadError = nil
        imagePipeline.updatePrefetchWindow(
            pairs: [],
            currentIndex: 0,
            lensCorrectionEnabled: lensCorrectionEnabled,
            proxyMaxPixels: proxyMaxPixels
        )
    }

    /// Active navigable list strictly honoring the current filter (and collapsed burst stacks in Gallery View).
    private var activeNavigablePairs: [PhotoPair] {
        if isGalleryMode && !collapsedBurstIDs.isEmpty {
            return galleryDisplayItems.map(\.pair)
        }
        return filteredPairs
    }

    public func stageFlag(_ flag: CullFlag) {
        guard let pair = currentPair else { return }

        if let reason = flag.incompatibilityReason(for: pair) {
            showHUD(reason)
            return
        }

        // 1. Snapshot active filtered list, current index, and pre-mutation photo BEFORE modifying state
        let oldFiltered = activeNavigablePairs
        let oldIndex = oldFiltered.firstIndex(where: { $0.id == pair.id })
        let preMutationPairID = pair.id

        let previousFlag = decisions[pair.id]
        let previousConfirmed = confirmedKeepBothIDs.contains(pair.id)

        // If already confirmed Keep Both in EDITING/jpegs/ and user presses 3 again, keep it cleanly confirmed
        if flag == .keepBoth && previousConfirmed && previousFlag == nil {
            showHUD("\(pair.baseName) → Already Kept (Both)")
            resolveSelectionAfterFlagMutation(
                mutatedPairID: preMutationPairID,
                oldIndex: oldIndex,
                shouldAutoAdvance: autoAdvanceOnFlag
            )
            return
        }

        // 2. Apply flag mutation and persist atomically
        if previousFlag != flag || previousConfirmed {
            decisions[pair.id] = flag
            confirmedKeepBothIDs.remove(pair.id)
            undoStack.append(
                FlagUndoRecord(
                    pairID: pair.id,
                    previousFlag: previousFlag,
                    newFlag: flag,
                    previousWasConfirmedKeepBoth: previousConfirmed,
                    newWasConfirmedKeepBoth: false
                )
            )
            redoStack.removeAll()
            persistDecisions(forPairID: pair.id)
        }

        showHUD("\(pair.baseName) → \(flag.title)")

        // 3. Deterministically select the next photo strictly from recomputed filteredPairs
        resolveSelectionAfterFlagMutation(
            mutatedPairID: preMutationPairID,
            oldIndex: oldIndex,
            shouldAutoAdvance: autoAdvanceOnFlag
        )
    }

    public func clearCurrentFlag() {
        guard let pair = currentPair else { return }
        let previousFlag = decisions[pair.id]
        let previousConfirmed = confirmedKeepBothIDs.contains(pair.id)
        guard previousFlag != nil || previousConfirmed else {
            showHUD("\(pair.baseName) is already Unreviewed")
            return
        }

        let oldFiltered = activeNavigablePairs
        let oldIndex = oldFiltered.firstIndex(where: { $0.id == pair.id })
        let preMutationPairID = pair.id

        decisions.removeValue(forKey: pair.id)
        confirmedKeepBothIDs.remove(pair.id)
        undoStack.append(
            FlagUndoRecord(
                pairID: pair.id,
                previousFlag: previousFlag,
                newFlag: nil,
                previousWasConfirmedKeepBoth: previousConfirmed,
                newWasConfirmedKeepBoth: false
            )
        )
        redoStack.removeAll()
        persistDecisions(forPairID: pair.id)
        showHUD("\(pair.baseName) → Unreviewed")

        // If clearing the flag caused the photo to drop out of an active flag filter (e.g. Keep RAW),
        // advance cleanly to the item now occupying `oldIndex` (or show empty-filter state if none left).
        resolveSelectionAfterFlagMutation(
            mutatedPairID: preMutationPairID,
            oldIndex: oldIndex,
            shouldAutoAdvance: false
        )
    }

    public func undoLastFlag() {
        guard let record = undoStack.popLast() else { return }
        let previousPairID = selectedPairID

        if let previous = record.previousFlag {
            decisions[record.pairID] = previous
        } else {
            decisions.removeValue(forKey: record.pairID)
        }
        if record.previousWasConfirmedKeepBoth {
            confirmedKeepBothIDs.insert(record.pairID)
        } else {
            confirmedKeepBothIDs.remove(record.pairID)
        }
        redoStack.append(record)
        persistDecisions(forPairID: record.pairID)

        if pairs.contains(where: { $0.id == record.pairID }) {
            // Keep activeFilter intact when the undone photo re-enters `filteredPairs` (e.g. Unreviewed filter).
            // Only fall back to `.all` if the undone photo still doesn't match the current filter.
            if !filteredPairs.contains(where: { $0.id == record.pairID }) {
                activeFilter = .all
            }
            selectPair(id: record.pairID, previousBurstCompareID: previousPairID)
        }

        let name = pairs.first(where: { $0.id == record.pairID })?.baseName ?? record.pairID
        let label = record.previousFlag?.title ?? (record.previousWasConfirmedKeepBoth ? "Keep Both (Kept)" : "Unreviewed")
        showHUD("Undo: \(name) → \(label)")
    }

    public func redoLastFlag() {
        guard let record = redoStack.popLast() else { return }
        let oldFiltered = activeNavigablePairs
        let oldIndex = oldFiltered.firstIndex(where: { $0.id == record.pairID })

        if let next = record.newFlag {
            decisions[record.pairID] = next
        } else {
            decisions.removeValue(forKey: record.pairID)
        }
        if record.newWasConfirmedKeepBoth {
            confirmedKeepBothIDs.insert(record.pairID)
        } else {
            confirmedKeepBothIDs.remove(record.pairID)
        }
        undoStack.append(record)
        persistDecisions(forPairID: record.pairID)

        if pairs.contains(where: { $0.id == record.pairID }) {
            if filteredPairs.contains(where: { $0.id == record.pairID }) {
                selectPair(id: record.pairID)
            } else {
                resolveSelectionAfterFlagMutation(
                    mutatedPairID: record.pairID,
                    oldIndex: oldIndex,
                    shouldAutoAdvance: false
                )
            }
        }

        let name = pairs.first(where: { $0.id == record.pairID })?.baseName ?? record.pairID
        let label = record.newFlag?.title ?? (record.newWasConfirmedKeepBoth ? "Keep Both (Kept)" : "Unreviewed")
        showHUD("Redo: \(name) → \(label)")
    }

    /// Deterministic post-flag selection strictly over recomputed `filteredPairs` (and Gallery items):
    /// - Empty `newFiltered` → `selectedPairID = nil` + clean empty-filter state.
    /// - Auto-Advance ON:
    ///   - Photo dropped out of `newFiltered` → select `newFiltered[min(oldIndex, count - 1)]` (never `+ 1`).
    ///   - Photo remained in `newFiltered` → select `newFiltered[min(newIndex + 1, count - 1)]`.
    /// - Auto-Advance OFF:
    ///   - Photo remained in `newFiltered` → keep selected.
    ///   - Photo dropped out of `newFiltered` → select `newFiltered[min(oldIndex, count - 1)]`.
    private func resolveSelectionAfterFlagMutation(
        mutatedPairID: String,
        oldIndex: Int?,
        shouldAutoAdvance: Bool
    ) {
        let newFiltered = activeNavigablePairs
        guard !newFiltered.isEmpty else {
            clearActiveSelectionForEmptyFilter()
            return
        }

        if let newIndex = newFiltered.firstIndex(where: { $0.id == mutatedPairID }) {
            // Photo remained in `newFiltered`
            if shouldAutoAdvance {
                let nextIdx = min(newIndex + 1, newFiltered.count - 1)
                let nextID = newFiltered[nextIdx].id
                if nextID != selectedPairID {
                    selectPair(id: nextID, previousBurstCompareID: mutatedPairID)
                } else {
                    updatePrefetchForActiveList()
                }
            } else {
                updatePrefetchForActiveList()
            }
        } else {
            // Photo dropped out of `newFiltered` — the next photo has already shifted into `oldIndex`
            let fallbackIndex = min(max(oldIndex ?? 0, 0), newFiltered.count - 1)
            let nextID = newFiltered[fallbackIndex].id
            selectPair(id: nextID, previousBurstCompareID: mutatedPairID)
        }
    }

    /// Persists staged & confirmed flags strictly to the individual shoot folder's own `.cull_state.json`.
    private func persistDecisions(forPairID pairID: String) {
        let targetFolder = allWorkspacePairs.first(where: { $0.id == pairID })?.shootFolderURL
            ?? pairs.first(where: { $0.id == pairID })?.shootFolderURL
            ?? currentShootFolder
        guard let targetFolder else { return }

        let canonicalTarget = PathMirrorService.canonicalDirectoryURL(targetFolder)
        let folderPairIDs = Set(
            allWorkspacePairs
                .filter { pair in
                    guard let url = pair.shootFolderURL else { return false }
                    return PathMirrorService.canonicalDirectoryURL(url) == canonicalTarget
                }
                .map(\.id)
        )
        let folderDecisions = decisions.filter { folderPairIDs.contains($0.key) }
        let folderConfirmed = confirmedKeepBothIDs.filter { folderPairIDs.contains($0) }

        do {
            try statePersistence.save(
                decisions: folderDecisions,
                confirmedKeepBoth: folderConfirmed,
                in: canonicalTarget
            )
        } catch {
            alertMessage = "Could not save .cull_state.json: \(error.localizedDescription)"
        }
    }

    // MARK: - Review & Safe Multi-Folder Batch Execution

    public func openReviewAndExecute() {
        guard editingRoot != nil || currentShootFolder != nil else { return }
        // Immediately stop background preview building, burst scans, and prefetches so Review & Execute is snappy
        cancelBuildingPreviews()
        burstScanTask?.cancel()
        imagePipeline.cancelBackgroundPrefetchesAndThumbnails()

        let activePairs = pairs
        let activeIDs = Set(activePairs.map(\.id))
        let activeDecisions = decisions.filter { activeIDs.contains($0.key) }

        let multiPlan = executionEngine.buildMultiFolderPlan(
            editingRoot: editingRoot,
            finalRoot: finalRoot,
            pairs: activePairs,
            decisions: activeDecisions,
            miscMaxFileSizeMB: miscMaxFileSizeMB
        )
        activeMultiExecutionPlan = multiPlan
        activeExecutionPlan = multiPlan.folderPlans.first
        executionProgress = nil
        executionResult = nil
        multiExecutionResult = nil
        isExecutingBatch = false
        showReviewSheet = true
    }

    public func runBatchExecution(conflictStrategy: ConflictResolutionStrategy) {
        guard let multiPlan = activeMultiExecutionPlan, !multiPlan.isEmpty, !isExecutingBatch else { return }
        isExecutingBatch = true

        // Immediately cancel and pause ALL background RAW decoding, thumbnail generation, prefetching,
        // preview building, and metadata/burst scans before touching files on disk.
        cancelBuildingPreviews()
        burstScanTask?.cancel()
        metadataLoadTask?.cancel()
        cancelAllImageLoadTasks()
        isLoadingRAW = false
        isLoadingJPEG = false

        executionProgress = ExecutionProgress(
            completed: 0,
            total: max(1, multiPlan.operations.count),
            currentFileName: "Pausing decoders & starting…"
        )
        executionResult = nil
        multiExecutionResult = nil

        let workspacePairsSnapshot = allWorkspacePairs
        let currentDecisions = decisions
        let currentConfirmedKeepBoth = confirmedKeepBothIDs
        let engine = executionEngine
        let pipeline = imagePipeline
        let editingRootSnapshot = editingRoot
        let lensFlag = lensCorrectionEnabled
        let miscMaxMB = miscMaxFileSizeMB
        let passCounterEnabled = appendPassCounterOnExecute
        let deleteEmptyEnabled = deleteEmptyEditingFolders

        Task { [weak self] in
            await pipeline.pauseAllDecodingForBatchExecution()
            let result = await engine.executeMultiFolder(
                plan: multiPlan,
                allPairs: workspacePairsSnapshot,
                decisions: currentDecisions,
                existingConfirmedKeepBoth: currentConfirmedKeepBoth,
                conflictStrategy: conflictStrategy,
                editingRoot: editingRootSnapshot,
                lensCorrectionEnabled: lensFlag,
                miscMaxFileSizeMB: miscMaxMB,
                appendPassCounter: passCounterEnabled,
                deleteEmptyEditingFolder: deleteEmptyEnabled
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.executionProgress = progress
                }
            }
            await pipeline.resumeDecodingAfterBatchExecution()

            guard let self else { return }
            self.isExecutingBatch = false
            self.multiExecutionResult = result
            self.executionResult = result.folderOutcomes.first?.result

            // Remap any selected folder paths that were renamed with a pass counter suffix (`1P` -> `2P`)
            // and drop any folders deleted because they became empty.
            if let root = self.editingRoot, !self.selectedFolderPaths.isEmpty {
                var updatedPaths: Set<String> = []
                for path in self.selectedFolderPaths {
                    let oldURL = PathMirrorService.canonicalDirectoryURL(root.appendingPathComponent(path, isDirectory: true))
                    if result.deletedFolders.contains(oldURL) {
                        continue
                    } else if let renamedURL = result.renamedFolders[oldURL],
                              let newRel = PathMirrorService.relativePath(from: root, to: renamedURL) {
                        updatedPaths.insert(newRel)
                    } else {
                        updatedPaths.insert(path)
                    }
                }
                self.selectedFolderPaths = updatedPaths
            }

            if self.editingRoot != nil {
                self.loadEditingWorkspace(preservingSelection: true)
            } else {
                self.rescanCurrentFolder()
            }

            if (result.movedToFinalCount > 0 || result.exportedToMiscCount > 0),
               let finalRoot = self.finalRoot {
                self.libraryViewModel.refresh(finalRoot: finalRoot)
            }
        }
    }

    // MARK: - Navigation (with Burst-Aware Zoom Persistence)

    public func selectPair(id: String, previousBurstCompareID: String? = nil) {
        guard selectedPairID != id else { return }
        let compareID = previousBurstCompareID ?? selectedPairID
        let stayInSameBurst = areInSameBurst(compareID, id)

        // Immediately cancel any in-flight Stage 2 1:1 full-resolution decodes when moving away
        cancelInFlightFullResolutionLoads()
        selectedPairID = id

        // Burst-Aware Zoom Persistence: preserve exact zoom & normalized pan focal point within the same burst
        // when enabled in Settings; otherwise reset cleanly to Fit-to-View.
        if !(preserveZoomAcrossBursts && stayInSameBurst) {
            resetZoomToFit()
        }

        if !isGalleryMode {
            loadImagesForCurrentPair()
        } else {
            updatePrefetchForActiveList()
        }
        loadMetadataForCurrentPair()
    }

    public func selectPreviousPair() {
        if isGalleryMode {
            navigateGallery(delta: -1)
            return
        }
        let visible = filteredPairs
        guard !visible.isEmpty else {
            clearActiveSelectionForEmptyFilter()
            return
        }
        guard let idx = currentFilteredIndex else {
            selectPair(id: visible[0].id)
            return
        }
        guard idx > 0 else { return }
        selectPair(id: visible[idx - 1].id)
    }

    public func selectNextPair() {
        if isGalleryMode {
            navigateGallery(delta: 1)
            return
        }
        let visible = filteredPairs
        guard !visible.isEmpty else {
            clearActiveSelectionForEmptyFilter()
            return
        }
        guard let idx = currentFilteredIndex else {
            selectPair(id: visible[0].id)
            return
        }
        guard idx + 1 < visible.count else { return }
        selectPair(id: visible[idx + 1].id)
    }

    public func navigateGallery(delta: Int) {
        let items = galleryDisplayItems
        guard !items.isEmpty else {
            clearActiveSelectionForEmptyFilter()
            return
        }
        guard let currentID = selectedPairID,
              let idx = items.firstIndex(where: { $0.id == currentID }) else {
            selectPair(id: items[0].pair.id)
            return
        }
        let target = min(max(idx + delta, 0), items.count - 1)
        selectPair(id: items[target].pair.id)
    }

    // MARK: - Two-Stage Progressive Decoding & Metadata Loading

    private func cancelAllImageLoadTasks() {
        rawProxyLoadTask?.cancel()
        jpegProxyLoadTask?.cancel()
        cancelInFlightFullResolutionLoads()
    }

    private func cancelInFlightFullResolutionLoads() {
        rawFullResTask?.cancel()
        jpegFullResTask?.cancel()
        rawFullResTask = nil
        jpegFullResTask = nil
        isUpgradingRAWFullRes = false
        isUpgradingJPEGFullRes = false
        imagePipeline.cancelInFlightFullResolutionDecodes()
    }

    private func updatePrefetchForActiveList() {
        let visible = filteredPairs
        let maxPx = proxyMaxPixels
        let lens = lensCorrectionEnabled
        if let idx = currentFilteredIndex, visible.indices.contains(idx) {
            imagePipeline.updatePrefetchWindow(
                pairs: visible,
                currentIndex: idx,
                lensCorrectionEnabled: lens,
                proxyMaxPixels: maxPx
            )
        } else if let allIdx = currentAllIndex, pairs.indices.contains(allIdx) {
            imagePipeline.updatePrefetchWindow(
                pairs: pairs,
                currentIndex: allIdx,
                lensCorrectionEnabled: lens,
                proxyMaxPixels: maxPx
            )
        }
    }

    public func loadImagesForCurrentPair() {
        cancelAllImageLoadTasks()
        rawLoadError = nil
        jpegLoadError = nil

        guard let pair = currentPair else {
            currentRAWDecoded = nil
            currentJPEGDecoded = nil
            isLoadingRAW = false
            isLoadingJPEG = false
            return
        }

        updatePrefetchForActiveList()
        loadStage1RAW(for: pair)
        loadStage1JPEG(for: pair)
    }

    private func reloadActiveRAWForLensCorrectionChange() {
        rawProxyLoadTask?.cancel()
        rawFullResTask?.cancel()
        rawFullResTask = nil
        isUpgradingRAWFullRes = false
        rawLoadError = nil
        guard let pair = currentPair else { return }
        loadStage1RAW(for: pair)
    }

    public func retryCurrentRAWDecode() {
        guard let pair = currentPair, let rawURL = pair.rawURL else { return }
        rawProxyLoadTask?.cancel()
        rawFullResTask?.cancel()
        rawFullResTask = nil
        isUpgradingRAWFullRes = false
        rawLoadError = nil
        currentRAWDecoded = nil
        imagePipeline.invalidateCaches(for: rawURL)
        loadStage1RAW(for: pair, forceFreshDecode: true)
    }

    public func retryCurrentJPEGDecode() {
        guard let pair = currentPair, let jpegURL = pair.jpegURL else { return }
        jpegProxyLoadTask?.cancel()
        jpegFullResTask?.cancel()
        jpegFullResTask = nil
        isUpgradingJPEGFullRes = false
        jpegLoadError = nil
        currentJPEGDecoded = nil
        imagePipeline.invalidateCaches(for: jpegURL)
        loadStage1JPEG(for: pair, forceFreshDecode: true)
    }

    private func loadStage1RAW(for pair: PhotoPair, forceFreshDecode: Bool = false) {
        guard let rawURL = pair.rawURL else {
            currentRAWDecoded = nil
            isLoadingRAW = false
            return
        }

        let lens = lensCorrectionEnabled
        let maxPx = proxyMaxPixels

        if !forceFreshDecode,
           let cached = imagePipeline.cachedBestImage(
               for: rawURL,
               role: .raw,
               lensCorrectionEnabled: lens,
               proxyMaxPixels: maxPx
           ) {
            currentRAWDecoded = cached
            isLoadingRAW = false
            triggerLazyFullResUpgradeIfNeeded()
            return
        }

        currentRAWDecoded = nil
        isLoadingRAW = true
        let expectedID = pair.id
        rawProxyLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let decoded = try await self.imagePipeline.loadProxyImage(
                    for: rawURL,
                    role: .raw,
                    lensCorrectionEnabled: lens,
                    maxPixelSize: maxPx,
                    priority: .userInitiated,
                    bypassMemoryCache: forceFreshDecode
                )
                guard !Task.isCancelled,
                      self.selectedPairID == expectedID,
                      self.lensCorrectionEnabled == lens else { return }
                self.currentRAWDecoded = decoded
                self.rawLoadError = nil
                self.isLoadingRAW = false
                self.triggerLazyFullResUpgradeIfNeeded()
            } catch is CancellationError {
                if self.selectedPairID == expectedID {
                    self.isLoadingRAW = false
                }
                return
            } catch {
                guard !Task.isCancelled, self.selectedPairID == expectedID else { return }
                self.isLoadingRAW = false
                self.rawLoadError = error.localizedDescription
                // Fall back cleanly to the embedded preview so the user is never stuck with a spinner
                if let fallback = await self.imagePipeline.loadEmbeddedRAWFallback(
                    for: rawURL,
                    maxPixelSize: maxPx
                ), !Task.isCancelled, self.selectedPairID == expectedID {
                    self.currentRAWDecoded = fallback
                }
            }
        }
    }

    private func loadStage1JPEG(for pair: PhotoPair, forceFreshDecode: Bool = false) {
        guard let jpegURL = pair.jpegURL else {
            currentJPEGDecoded = nil
            isLoadingJPEG = false
            return
        }

        let maxPx = proxyMaxPixels
        if !forceFreshDecode,
           let cached = imagePipeline.cachedBestImage(
               for: jpegURL,
               role: .jpeg,
               lensCorrectionEnabled: false,
               proxyMaxPixels: maxPx
           ) {
            currentJPEGDecoded = cached
            isLoadingJPEG = false
            triggerLazyFullResUpgradeIfNeeded()
            return
        }

        currentJPEGDecoded = nil
        isLoadingJPEG = true
        let expectedID = pair.id
        jpegProxyLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let decoded = try await self.imagePipeline.loadProxyImage(
                    for: jpegURL,
                    role: .jpeg,
                    lensCorrectionEnabled: false,
                    maxPixelSize: maxPx,
                    priority: .userInitiated,
                    bypassMemoryCache: forceFreshDecode
                )
                guard !Task.isCancelled, self.selectedPairID == expectedID else { return }
                self.currentJPEGDecoded = decoded
                self.jpegLoadError = nil
                self.isLoadingJPEG = false
                self.triggerLazyFullResUpgradeIfNeeded()
            } catch is CancellationError {
                if self.selectedPairID == expectedID {
                    self.isLoadingJPEG = false
                }
                return
            } catch {
                guard !Task.isCancelled, self.selectedPairID == expectedID else { return }
                self.jpegLoadError = error.localizedDescription
                self.isLoadingJPEG = false
            }
        }
    }

    /// Stage 2: Lazily decodes full 1:1 resolution ONLY when the user zooms past the Stage 1 proxy resolution.
    private func triggerLazyFullResUpgradeIfNeeded() {
        guard let pair = currentPair else { return }

        // Check RAW pane
        if let rawURL = pair.rawURL,
           let rawDecoded = currentRAWDecoded,
           !rawDecoded.coversFullResolution,
           viewerMode != .jpegOnly,
           needsFullResolution(decoded: rawDecoded, transform: rawTransform) {
            let lens = lensCorrectionEnabled
            if let cachedFull = imagePipeline.cachedFullImage(for: rawURL, role: .raw, lensCorrectionEnabled: lens) {
                currentRAWDecoded = cachedFull
                isUpgradingRAWFullRes = false
            } else if rawFullResTask == nil {
                isUpgradingRAWFullRes = true
                let expectedID = pair.id
                rawFullResTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let full = try await self.imagePipeline.loadFullResolutionImage(
                            for: rawURL,
                            role: .raw,
                            lensCorrectionEnabled: lens,
                            priority: .userInitiated
                        )
                        guard !Task.isCancelled,
                              self.selectedPairID == expectedID,
                              self.lensCorrectionEnabled == lens else { return }
                        self.currentRAWDecoded = full
                        self.isUpgradingRAWFullRes = false
                        self.rawFullResTask = nil
                    } catch {
                        if !Task.isCancelled, self.selectedPairID == expectedID {
                            self.isUpgradingRAWFullRes = false
                            self.rawFullResTask = nil
                        }
                    }
                }
            }
        }

        // Check JPEG pane
        let effectiveJPEGTransform = isMirrorZoomPanEnabled ? rawTransform : jpegTransform
        if let jpegURL = pair.jpegURL,
           let jpegDecoded = currentJPEGDecoded,
           !jpegDecoded.coversFullResolution,
           viewerMode != .rawOnly,
           needsFullResolution(decoded: jpegDecoded, transform: effectiveJPEGTransform) {
            if let cachedFull = imagePipeline.cachedFullImage(for: jpegURL, role: .jpeg, lensCorrectionEnabled: false) {
                currentJPEGDecoded = cachedFull
                isUpgradingJPEGFullRes = false
            } else if jpegFullResTask == nil {
                isUpgradingJPEGFullRes = true
                let expectedID = pair.id
                jpegFullResTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let full = try await self.imagePipeline.loadFullResolutionImage(
                            for: jpegURL,
                            role: .jpeg,
                            lensCorrectionEnabled: false,
                            priority: .userInitiated
                        )
                        guard !Task.isCancelled, self.selectedPairID == expectedID else { return }
                        self.currentJPEGDecoded = full
                        self.isUpgradingJPEGFullRes = false
                        self.jpegFullResTask = nil
                    } catch {
                        if !Task.isCancelled, self.selectedPairID == expectedID {
                            self.isUpgradingJPEGFullRes = false
                            self.jpegFullResTask = nil
                        }
                    }
                }
            }
        }
    }

    private func needsFullResolution(decoded: DecodedPhotoImage, transform: ViewportTransform) -> Bool {
        guard !transform.isFitToView else { return false }
        let renderedPixelWidth = decoded.nativePixelSize.width * transform.scale
        return renderedPixelWidth > CGFloat(decoded.image.width) * 1.05
    }

    public func loadMetadataForCurrentPair() {
        metadataLoadTask?.cancel()
        guard let pair = currentPair else {
            currentMetadata = nil
            isLoadingMetadata = false
            return
        }
        if let cached = metadataCache[pair.id] {
            currentMetadata = cached
            isLoadingMetadata = false
            return
        }

        currentMetadata = nil
        isLoadingMetadata = true
        let expectedID = pair.id
        let parser = metadataParser
        metadataLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let parsed = parser.parsePair(pair)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.metadataCache[expectedID] = parsed
                if self.selectedPairID == expectedID {
                    self.currentMetadata = parsed
                    self.isLoadingMetadata = false
                }
            }
        }
    }

    // MARK: - Viewer Controls & Mirrored Zoom/Pan

    public func setViewerMode(_ mode: ViewerMode) {
        let exitedGallery = isGalleryMode
        isGalleryMode = false
        viewerMode = mode
        showHUD(mode.fullTitle)
        if exitedGallery {
            loadImagesForCurrentPair()
        } else {
            triggerLazyFullResUpgradeIfNeeded()
        }
    }

    public func cycleViewerMode() {
        setViewerMode(viewerMode.nextMode())
    }

    public func toggleSplitOrientation() {
        splitOrientation = splitOrientation.toggled()
        showHUD(splitOrientation.title)
    }

    public func toggleMirrorZoomPan() {
        isMirrorZoomPanEnabled.toggle()
        bookmarkStore.mirrorZoomPan = isMirrorZoomPanEnabled
        if isMirrorZoomPanEnabled {
            jpegTransform = rawTransform
        }
        showHUD(isMirrorZoomPanEnabled ? "Sync Zoom & Pan: ON" : "Sync Zoom & Pan: OFF")
        triggerLazyFullResUpgradeIfNeeded()
    }

    public func updateRAWTransform(_ transform: ViewportTransform) {
        rawTransform = transform
        if isMirrorZoomPanEnabled {
            jpegTransform = transform
        }
        triggerLazyFullResUpgradeIfNeeded()
    }

    public func updateJPEGTransform(_ transform: ViewportTransform) {
        jpegTransform = transform
        if isMirrorZoomPanEnabled {
            rawTransform = transform
        }
        triggerLazyFullResUpgradeIfNeeded()
    }

    public func resetZoomToFit() {
        rawTransform = .fit
        jpegTransform = .fit
    }

    public func toggleFitAndOneToOne() {
        let reference = viewerMode == .jpegOnly ? jpegTransform : rawTransform
        let target: ViewportTransform = reference.isFitToView ? .oneToOne : .fit
        applyTransformToActivePanes(target)
        showHUD(target.isFitToView ? "Zoom: Fit" : "Zoom: 100% (1:1)")
    }

    public func zoomIn() {
        let reference = viewerMode == .jpegOnly ? jpegTransform : rawTransform
        let target = reference.zoomedIn(fitScale: activeFitScale)
        applyTransformToActivePanes(target)
    }

    public func zoomOut() {
        let reference = viewerMode == .jpegOnly ? jpegTransform : rawTransform
        let target = reference.zoomedOut(fitScale: activeFitScale)
        applyTransformToActivePanes(target)
    }

    private func applyTransformToActivePanes(_ transform: ViewportTransform) {
        switch viewerMode {
        case .rawOnly, .wipe:
            rawTransform = transform
            if isMirrorZoomPanEnabled { jpegTransform = transform }
        case .jpegOnly:
            jpegTransform = transform
            if isMirrorZoomPanEnabled { rawTransform = transform }
        case .split:
            rawTransform = transform
            jpegTransform = transform
        }
        triggerLazyFullResUpgradeIfNeeded()
    }

    public func showHUD(_ message: String) {
        guard showHUDNotifications else { return }
        hudDismissTask?.cancel()
        hudMessage = message
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.hudMessage = nil
        }
    }

    // MARK: - Reliable Window-Level Keyboard Shortcut Monitor

    public func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let characters = event.charactersIgnoringModifiers
            let handled = MainActor.assumeIsolated {
                self?.handleKeyDown(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    characters: characters
                ) ?? false
            }
            return handled ? nil : event
        }
    }

    public func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    public func handleKeyDown(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?
    ) -> Bool {
        if showFolderSetupSheet || showReviewSheet || showSettingsSheet || renameTargetSummary != nil || showMergeFoldersSheet {
            return false
        }
        // Ignore key events meant for secondary windows (such as the resizable SD Card Importer window)
        if let primary = primaryWindow, let keyWin = NSApp?.keyWindow, keyWin !== primary { return false }
        if NSApp?.keyWindow?.attachedSheet != nil { return false }

        // Whenever any text field / field editor is focused:
        // - Pass EVERY character, Backspace, Return, and modifier shortcut through untouched (`return false`),
        // - EXCEPT pressing Escape (keyCode 53) in the primary window (e.g., sidebar/library search box),
        //   which cleanly resigns text input focus without triggering AppKit word completion or closing the sidebar.
        if let responder = NSApp?.keyWindow?.firstResponder,
           responder is NSTextView || responder is NSTextField {
            if keyCode == 53 && modifiers.isEmpty {
                resignTextInputFocus()
                return true
            }
            return false
        }

        // Cmd+Ctrl+F -> Native macOS Full-Screen (Tier 2) in both Cull and Library modes
        if modifiers.contains(.command) && modifiers.contains(.control) && !modifiers.contains(.option) {
            if characters?.lowercased() == "f" {
                toggleSystemFullScreen()
                return true
            }
            return false
        }

        if modifiers.contains(.command) && !modifiers.contains(.control) && !modifiers.contains(.option) {
            if characters?.lowercased() == "z" && !isLibraryMode {
                if modifiers.contains(.shift) {
                    redoLastFlag()
                } else {
                    undoLastFlag()
                }
                return true
            }
            if characters?.lowercased() == "l" {
                toggleLibraryMode()
                return true
            }
            if characters?.lowercased() == "r" {
                refreshWorkspaceAndLibrary()
                return true
            }
            return false
        }

        guard !modifiers.contains(.control), !modifiers.contains(.option) else {
            return false
        }

        // Escape: first exit any full-screen/maximized mode; otherwise close Library Lightbox
        if keyCode == 53 {
            if isSystemFullScreen || isMaximizedViewer {
                exitAnyFullScreenMode()
                return true
            }
            if isLibraryMode && libraryViewModel.lightboxItemID != nil {
                libraryViewModel.closeLightbox()
                return true
            }
            return false
        }

        // Shift+F -> Native macOS Full-Screen (Tier 2); F -> Maximize Viewer in App (Tier 1)
        if characters?.lowercased() == "f" {
            if modifiers.contains(.shift) {
                toggleSystemFullScreen()
            } else {
                toggleMaximizeViewer()
            }
            return true
        }

        // B -> Toggle Bottom Filmstrip in BOTH Cull and Library modes
        if characters?.lowercased() == "b" && !modifiers.contains(.shift) {
            if isLibraryMode {
                libraryViewModel.toggleFilmstrip()
            } else {
                toggleFilmstrip()
            }
            return true
        }

        // In Final Photo Library mode, support Lightbox navigation (Left/Right, I, Z, +/-) without firing culling keys
        if isLibraryMode {
            switch keyCode {
            case 123: // Left Arrow in lightbox
                if libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.selectPreviousLightbox()
                    return true
                }
            case 124: // Right Arrow in lightbox
                if libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.selectNextLightbox()
                    return true
                }
            default:
                break
            }
            if let ch = characters?.lowercased() {
                if ch == "i" && libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.showLightboxInspector.toggle()
                    return true
                }
                if ch == "z" && libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.toggleLightboxFitAndOneToOne()
                    return true
                }
                if (ch == "+" || ch == "=") && libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.zoomInLightbox()
                    return true
                }
                if (ch == "-" || ch == "_") && libraryViewModel.lightboxItemID != nil {
                    libraryViewModel.zoomOutLightbox()
                    return true
                }
                if ch == "?" {
                    showShortcutsPopover.toggle()
                    return true
                }
            }
            return false
        }

        switch keyCode {
        case 123: // Left Arrow
            selectPreviousPair()
            return true
        case 124: // Right Arrow
            selectNextPair()
            return true
        case 126: // Up Arrow (Gallery row navigation)
            if isGalleryMode {
                navigateGallery(delta: -max(1, galleryColumnCount))
                return true
            }
        case 125: // Down Arrow (Gallery row navigation)
            if isGalleryMode {
                navigateGallery(delta: max(1, galleryColumnCount))
                return true
            }
        case 36, 76: // Return / Enter -> Open selected item in detailed viewer from Gallery
            if isGalleryMode, let id = selectedPairID {
                openPairInDetailedViewer(id: id)
                return true
            }
        case 51, 117: // Backspace / Forward Delete
            clearCurrentFlag()
            return true
        default:
            break
        }

        guard let chars = characters?.lowercased(), !chars.isEmpty else {
            return false
        }

        switch chars {
        case "1":
            stageFlag(.keepRAW)
            return true
        case "2":
            stageFlag(.keepJPEG)
            return true
        case "3":
            stageFlag(.keepBoth)
            return true
        case "4":
            stageFlag(.discard)
            return true
        case "5":
            stageFlag(.keepJPEGMisc)
            return true
        case "6":
            stageFlag(.keepRAWMisc)
            return true
        case "0":
            clearCurrentFlag()
            return true
        case "g":
            toggleGalleryMode()
            return true
        case "q":
            isGalleryMode = false
            setViewerMode(.rawOnly)
            return true
        case "w":
            isGalleryMode = false
            setViewerMode(.jpegOnly)
            return true
        case "e":
            isGalleryMode = false
            setViewerMode(.split)
            return true
        case "r":
            isGalleryMode = false
            setViewerMode(.wipe)
            return true
        case "v":
            cycleViewerMode()
            return true
        case "t":
            toggleSplitOrientation()
            return true
        case "m":
            toggleMirrorZoomPan()
            return true
        case "l":
            toggleLensCorrection()
            return true
        case "i":
            toggleMetadataInspector()
            return true
        case "z":
            toggleFitAndOneToOne()
            return true
        case "+", "=":
            zoomIn()
            return true
        case "-", "_":
            zoomOut()
            return true
        case "?":
            showShortcutsPopover.toggle()
            return true
        default:
            return false
        }
    }
}
