import Foundation

public struct CullStateDocument: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let updatedAt: Date
    public let decisions: [String: CullFlag]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        decisions: [String: CullFlag]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.decisions = decisions
    }
}

/// Persists staged culling flags inside the active shoot folder as a hidden `.cull_state.json` file
/// so work survives app restarts without ever modifying photo files on keystroke.
public struct CullStatePersistence: Sendable {
    public static let fileName = ".cull_state.json"

    public init() {}

    public func stateFileURL(for shootFolder: URL) -> URL {
        shootFolder.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// Loads staged flags from `<shootFolder>/.cull_state.json`, filtering out stale or incompatible entries.
    public func load(from shootFolder: URL, validPairs: [PhotoPair]) -> [String: CullFlag] {
        let url = stateFileURL(for: shootFolder)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return [:]
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(CullStateDocument.self, from: data) else {
            return [:]
        }

        let pairMap = Dictionary(uniqueKeysWithValues: validPairs.map { ($0.id, $0) })
        var sanitized: [String: CullFlag] = [:]
        for (pairID, flag) in document.decisions {
            guard let pair = pairMap[pairID], flag.isValid(for: pair) else {
                continue
            }
            sanitized[pairID] = flag
        }
        return sanitized
    }

    /// Atomically persists staged flags to `<shootFolder>/.cull_state.json`.
    /// Removes the hidden state file cleanly if all flags have been cleared.
    public func save(decisions: [String: CullFlag], in shootFolder: URL) throws {
        let url = stateFileURL(for: shootFolder)
        if decisions.isEmpty {
            removeStateFile(in: shootFolder)
            return
        }

        let document = CullStateDocument(decisions: decisions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(document)
        try data.write(to: url, options: [.atomic])
    }

    /// Removes ONLY the internal `.cull_state.json` session metadata file (never user photo files).
    public func removeStateFile(in shootFolder: URL) {
        let url = stateFileURL(for: shootFolder)
        guard url.lastPathComponent == Self.fileName,
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        // Safe: targets strictly our hidden `.cull_state.json` metadata file, never user photos.
        try? FileManager.default.removeItem(at: url)
    }
}
