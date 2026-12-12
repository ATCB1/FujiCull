import Foundation

/// Persists configured root directories, last active shoot folder, and all V3 preferences in UserDefaults,
/// using security-scoped bookmarks when sandboxed and standard bookmarks / paths for unsandboxed binaries.
@MainActor
public final class BookmarkStore {
    private enum Keys {
        static let editingRootBookmark = "FujiCull.editingRootBookmark"
        static let editingRootPath = "FujiCull.editingRootPath"
        static let finalRootBookmark = "FujiCull.finalRootBookmark"
        static let finalRootPath = "FujiCull.finalRootPath"
        static let lastShootBookmark = "FujiCull.lastShootBookmark"
        static let lastShootPath = "FujiCull.lastShootPath"
        static let autoAdvanceOnFlag = "FujiCull.autoAdvanceOnFlag"
        static let mirrorZoomPan = "FujiCull.mirrorZoomPan"
        static let lensCorrectionEnabled = "FujiCull.lensCorrectionEnabled"
        static let canvasBackgroundLuminance = "FujiCull.canvasBackgroundLuminance"
        static let showMetadataInspector = "FujiCull.showMetadataInspector"
        static let visibleMetadataFields = "FujiCull.visibleMetadataFields"
        static let burstThresholdSeconds = "FujiCull.burstThresholdSeconds"
        static let importDayCutoffHour = "FujiCull.importDayCutoffHour"
        // V3 Settings
        static let appearanceMode = "FujiCull.appearanceMode"
        static let appendPassCounterOnExecute = "FujiCull.appendPassCounterOnExecute"
        static let deleteEmptyEditingFolders = "FujiCull.deleteEmptyEditingFolders"
        static let preserveZoomAcrossBursts = "FujiCull.preserveZoomAcrossBursts"
        static let showHUDNotifications = "FujiCull.showHUDNotifications"
        static let defaultLaunchView = "FujiCull.defaultLaunchView"
        static let defaultSplitOrientation = "FujiCull.defaultSplitOrientation"
        static let miscMaxFileSizeMB = "FujiCull.miscMaxFileSizeMB"
        static let previewCacheMaxGB = "FujiCull.previewCacheMaxGB"
        static let importScrollSpanDays = "FujiCull.importScrollSpanDays"
        // V3.1 Settings
        static let importRenameMode = "FujiCull.importRenameMode"
        static let importZeroPadNumbers = "FujiCull.importZeroPadNumbers"
        static let importThumbnailWidth = "FujiCull.importThumbnailWidth"
        static let importWindowWidth = "FujiCull.importWindowWidth"
        static let importWindowHeight = "FujiCull.importWindowHeight"
    }

    private let defaults: UserDefaults
    private var activeSecurityScopedURLs: Set<URL> = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func saveEditingRoot(_ url: URL?) {
        saveURL(url, bookmarkKey: Keys.editingRootBookmark, pathKey: Keys.editingRootPath)
    }

    public func loadEditingRoot() -> URL? {
        loadURL(bookmarkKey: Keys.editingRootBookmark, pathKey: Keys.editingRootPath)
    }

    public func saveFinalRoot(_ url: URL?) {
        saveURL(url, bookmarkKey: Keys.finalRootBookmark, pathKey: Keys.finalRootPath)
    }

    public func loadFinalRoot() -> URL? {
        loadURL(bookmarkKey: Keys.finalRootBookmark, pathKey: Keys.finalRootPath)
    }

    public func saveLastShootFolder(_ url: URL?) {
        saveURL(url, bookmarkKey: Keys.lastShootBookmark, pathKey: Keys.lastShootPath)
    }

    public func loadLastShootFolder() -> URL? {
        loadURL(bookmarkKey: Keys.lastShootBookmark, pathKey: Keys.lastShootPath)
    }

    public var appearanceMode: AppAppearanceMode {
        get {
            guard let raw = defaults.string(forKey: Keys.appearanceMode),
                  let mode = AppAppearanceMode(rawValue: raw) else {
                return .dark
            }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.appearanceMode) }
    }

    public var appendPassCounterOnExecute: Bool {
        get {
            if defaults.object(forKey: Keys.appendPassCounterOnExecute) == nil { return true }
            return defaults.bool(forKey: Keys.appendPassCounterOnExecute)
        }
        set { defaults.set(newValue, forKey: Keys.appendPassCounterOnExecute) }
    }

    public var deleteEmptyEditingFolders: Bool {
        get {
            if defaults.object(forKey: Keys.deleteEmptyEditingFolders) == nil { return true }
            return defaults.bool(forKey: Keys.deleteEmptyEditingFolders)
        }
        set { defaults.set(newValue, forKey: Keys.deleteEmptyEditingFolders) }
    }

    public var preserveZoomAcrossBursts: Bool {
        get {
            if defaults.object(forKey: Keys.preserveZoomAcrossBursts) == nil { return true }
            return defaults.bool(forKey: Keys.preserveZoomAcrossBursts)
        }
        set { defaults.set(newValue, forKey: Keys.preserveZoomAcrossBursts) }
    }

    public var showHUDNotifications: Bool {
        get {
            if defaults.object(forKey: Keys.showHUDNotifications) == nil { return true }
            return defaults.bool(forKey: Keys.showHUDNotifications)
        }
        set { defaults.set(newValue, forKey: Keys.showHUDNotifications) }
    }

    public var defaultLaunchView: DefaultLaunchView {
        get {
            guard let raw = defaults.string(forKey: Keys.defaultLaunchView),
                  let view = DefaultLaunchView(rawValue: raw) else {
                return .split
            }
            return view
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.defaultLaunchView) }
    }

    public var defaultSplitOrientation: SplitOrientation {
        get {
            guard let raw = defaults.string(forKey: Keys.defaultSplitOrientation),
                  let orientation = SplitOrientation(rawValue: raw) else {
                return .horizontal
            }
            return orientation
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.defaultSplitOrientation) }
    }

    /// Maximum size ceiling in MB for Keep JPEG Misc / Keep RAW Misc smart compression (default 4.0 MB).
    public var miscMaxFileSizeMB: Double {
        get {
            if defaults.object(forKey: Keys.miscMaxFileSizeMB) == nil { return 4.0 }
            return min(max(defaults.double(forKey: Keys.miscMaxFileSizeMB), 2.0), 8.0)
        }
        set { defaults.set(min(max(newValue, 2.0), 8.0), forKey: Keys.miscMaxFileSizeMB) }
    }

    /// Disk cache size cap in GB for Application Support preview proxies (default 2 GB).
    public var previewCacheMaxGB: Int {
        get {
            if defaults.object(forKey: Keys.previewCacheMaxGB) == nil { return 2 }
            return min(max(defaults.integer(forKey: Keys.previewCacheMaxGB), 1), 16)
        }
        set { defaults.set(min(max(newValue, 1), 16), forKey: Keys.previewCacheMaxGB) }
    }

    /// Default discrete scroll-bucket span in days for the SD Card Importer (default 3 days).
    public var importScrollSpanDays: Int {
        get {
            if defaults.object(forKey: Keys.importScrollSpanDays) == nil { return 3 }
            return min(max(defaults.integer(forKey: Keys.importScrollSpanDays), 1), 30)
        }
        set { defaults.set(min(max(newValue, 1), 30), forKey: Keys.importScrollSpanDays) }
    }

    /// Chronological auto-renaming mode on SD card import (default: `1 - <Folder Name>`).
    public var importRenameMode: ImportRenameMode {
        get {
            guard let raw = defaults.string(forKey: Keys.importRenameMode),
                  let mode = ImportRenameMode(rawValue: raw) else {
                return .numberFirst
            }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.importRenameMode) }
    }

    /// Whether to zero-pad sequential numbers during SD card import (default OFF).
    public var importZeroPadNumbers: Bool {
        get { defaults.bool(forKey: Keys.importZeroPadNumbers) }
        set { defaults.set(newValue, forKey: Keys.importZeroPadNumbers) }
    }

    /// Persisted thumbnail width inside the SD Card Importer grid.
    public var importThumbnailWidth: Double {
        get {
            if defaults.object(forKey: Keys.importThumbnailWidth) == nil { return 160.0 }
            return min(max(defaults.double(forKey: Keys.importThumbnailWidth), 100.0), 320.0)
        }
        set { defaults.set(min(max(newValue, 100.0), 320.0), forKey: Keys.importThumbnailWidth) }
    }

    /// Persisted Importer window dimensions.
    public var importWindowSize: CGSize {
        get {
            let w = defaults.double(forKey: Keys.importWindowWidth)
            let h = defaults.double(forKey: Keys.importWindowHeight)
            return CGSize(
                width: w >= 860 ? w : 1120,
                height: h >= 600 ? h : 780
            )
        }
        set {
            defaults.set(max(Double(newValue.width), 860), forKey: Keys.importWindowWidth)
            defaults.set(max(Double(newValue.height), 600), forKey: Keys.importWindowHeight)
        }
    }

    public var autoAdvanceOnFlag: Bool {
        get {
            if defaults.object(forKey: Keys.autoAdvanceOnFlag) == nil { return true }
            return defaults.bool(forKey: Keys.autoAdvanceOnFlag)
        }
        set { defaults.set(newValue, forKey: Keys.autoAdvanceOnFlag) }
    }

    public var mirrorZoomPan: Bool {
        get {
            if defaults.object(forKey: Keys.mirrorZoomPan) == nil { return true }
            return defaults.bool(forKey: Keys.mirrorZoomPan)
        }
        set { defaults.set(newValue, forKey: Keys.mirrorZoomPan) }
    }

    public var lensCorrectionEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.lensCorrectionEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.lensCorrectionEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.lensCorrectionEnabled) }
    }

    /// Canvas background greyscale luminance in `[0.0, 1.0]` (`#000000` to `#FFFFFF`). Default: `#1E1E1E` (`30/255`).
    public var canvasBackgroundLuminance: Double {
        get {
            if defaults.object(forKey: Keys.canvasBackgroundLuminance) == nil {
                return 30.0 / 255.0
            }
            return min(max(defaults.double(forKey: Keys.canvasBackgroundLuminance), 0.0), 1.0)
        }
        set {
            defaults.set(min(max(newValue, 0.0), 1.0), forKey: Keys.canvasBackgroundLuminance)
        }
    }

    public var showMetadataInspector: Bool {
        get { defaults.bool(forKey: Keys.showMetadataInspector) }
        set { defaults.set(newValue, forKey: Keys.showMetadataInspector) }
    }

    public var visibleMetadataFields: Set<MetadataField> {
        get {
            guard let rawArray = defaults.stringArray(forKey: Keys.visibleMetadataFields) else {
                return MetadataField.defaultVisibleFields
            }
            return Set(rawArray.compactMap(MetadataField.init(rawValue:)))
        }
        set {
            defaults.set(newValue.map(\.rawValue).sorted(), forKey: Keys.visibleMetadataFields)
        }
    }

    public var burstThresholdSeconds: Double {
        get {
            if defaults.object(forKey: Keys.burstThresholdSeconds) == nil { return 1.5 }
            return min(max(defaults.double(forKey: Keys.burstThresholdSeconds), 0.2), 10.0)
        }
        set {
            defaults.set(min(max(newValue, 0.2), 10.0), forKey: Keys.burstThresholdSeconds)
        }
    }

    public var importDayCutoffHour: Int {
        get {
            if defaults.object(forKey: Keys.importDayCutoffHour) == nil { return 4 }
            return min(max(defaults.integer(forKey: Keys.importDayCutoffHour), 0), 12)
        }
        set {
            defaults.set(min(max(newValue, 0), 12), forKey: Keys.importDayCutoffHour)
        }
    }

    public func releaseAllSecurityScopedResources() {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs.removeAll()
    }

    // MARK: - Private Helpers

    private var isAppSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private func saveURL(_ url: URL?, bookmarkKey: String, pathKey: String) {
        guard let url else {
            defaults.removeObject(forKey: bookmarkKey)
            defaults.removeObject(forKey: pathKey)
            return
        }

        defaults.set(url.path, forKey: pathKey)

        if isAppSandboxed,
           let scopedData = try? url.bookmarkData(
               options: [.withSecurityScope],
               includingResourceValuesForKeys: nil,
               relativeTo: nil
           ) {
            defaults.set(scopedData, forKey: bookmarkKey)
        } else if let standardData = try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            defaults.set(standardData, forKey: bookmarkKey)
        } else {
            defaults.removeObject(forKey: bookmarkKey)
        }
    }

    private func loadURL(bookmarkKey: String, pathKey: String) -> URL? {
        if let data = defaults.data(forKey: bookmarkKey) {
            var isStale = false
            if isAppSandboxed,
               let resolved = try? URL(
                   resolvingBookmarkData: data,
                   options: [.withSecurityScope],
                   relativeTo: nil,
                   bookmarkDataIsStale: &isStale
               ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs.insert(resolved)
                }
                if isStale {
                    saveURL(resolved, bookmarkKey: bookmarkKey, pathKey: pathKey)
                }
                if FileManager.default.fileExists(atPath: resolved.path) {
                    return resolved
                }
            }

            isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if isStale {
                    saveURL(resolved, bookmarkKey: bookmarkKey, pathKey: pathKey)
                }
                if FileManager.default.fileExists(atPath: resolved.path) {
                    return resolved
                }
            }
        }

        if let path = defaults.string(forKey: pathKey) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        return nil
    }
}
