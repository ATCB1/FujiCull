import Foundation

/// Remembers which photos have been imported before, so a card that was not wiped does not offer them all again.
public struct ImportHistoryStore: Sendable {
    private let fileURL: URL

    public init(directory: URL = AppSupportDirectory.url) {
        self.fileURL = directory.appendingPathComponent("import-history.json", isDirectory: false)
    }

    /// The IDs of those `items` that were imported before.
    public func previouslyImportedIDs(among items: [ImportPhotoItem]) -> Set<String> {
        let known = load()
        guard !known.isEmpty else { return [] }
        return Set(items.filter { known.contains(Self.fingerprint(of: $0)) }.map(\.id))
    }

    public func record(_ items: [ImportPhotoItem]) {
        guard !items.isEmpty else { return }
        let all = load().union(items.map(Self.fingerprint))
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? JSONEncoder().encode(all.sorted()).write(to: fileURL, options: [.atomic])
    }

    private func load() -> Set<String> {
        guard let data = try? Data(contentsOf: fileURL),
              let fingerprints = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(fingerprints)
    }

    /// Cameras reuse file numbers, so the name alone is not enough; the size and capture time tell reused numbers apart.
    private static func fingerprint(of item: ImportPhotoItem) -> String {
        "\(item.baseName.lowercased())|\(item.totalSizeBytes)|\(Int(item.captureDate.timeIntervalSince1970))"
    }
}
