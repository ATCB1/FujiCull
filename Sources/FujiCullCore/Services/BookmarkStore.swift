import Foundation

/// Persists configured root directories, last active shoot folder, and V2 preferences in UserDefaults,
/// using security-scoped bookmarks when sandboxed and standard bookmarks / paths for unsandboxed SPM binaries.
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

    /// Canvas background greyscale luminance in `[0.0, 0.50]` (`#000000` to `#808080`). Default: `#1E1E1E` (`30/255`).
    public var canvasBackgroundLuminance: Double {
        get {
            if defaults.object(forKey: Keys.canvasBackgroundLuminance) == nil {
                return 30.0 / 255.0
            }
            return min(max(defaults.double(forKey: Keys.canvasBackgroundLuminance), 0.0), 0.50196)
        }
        set {
            defaults.set(min(max(newValue, 0.0), 0.50196), forKey: Keys.canvasBackgroundLuminance)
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

    /// Fallback capture-timestamp proximity threshold for burst grouping (default `1.5` seconds).
    public var burstThresholdSeconds: Double {
        get {
            if defaults.object(forKey: Keys.burstThresholdSeconds) == nil { return 1.5 }
            return min(max(defaults.double(forKey: Keys.burstThresholdSeconds), 0.2), 10.0)
        }
        set {
            defaults.set(min(max(newValue, 0.2), 10.0), forKey: Keys.burstThresholdSeconds)
        }
    }

    /// Day-cutoff hour for SD card import grouping (default `4` = 4:00 AM).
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
