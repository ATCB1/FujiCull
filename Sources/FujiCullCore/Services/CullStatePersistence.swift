import Foundation

public struct CullStateDocument: Codable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let updatedAt: Date
    public let decisions: [String: CullFlag]
    /// Pair IDs whose `Keep Both` decision has already been executed & confirmed (staying paired with `EDITING/jpegs/`).
    public let confirmedKeepBoth: Set<String>

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        decisions: [String: CullFlag],
        confirmedKeepBoth: Set<String> = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.decisions = decisions
        self.confirmedKeepBoth = confirmedKeepBoth
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case decisions
        case confirmedKeepBoth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.decisions = try container.decodeIfPresent([String: CullFlag].self, forKey: .decisions) ?? [:]
        let confirmedArray = try container.decodeIfPresent([String].self, forKey: .confirmedKeepBoth) ?? []
        self.confirmedKeepBoth = Set(confirmedArray)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(decisions, forKey: .decisions)
        if !confirmedKeepBoth.isEmpty {
            try container.encode(confirmedKeepBoth.sorted(), forKey: .confirmedKeepBoth)
        }
    }
}

public struct LoadedCullState: Sendable {
    public let decisions: [String: CullFlag]
    public let confirmedKeepBoth: Set<String>

    public init(decisions: [String: CullFlag], confirmedKeepBoth: Set<String>) {
        self.decisions = decisions
        self.confirmedKeepBoth = confirmedKeepBoth
    }
}

/// Persists staged culling flags and confirmed `Keep Both` selections inside the active shoot folder
/// as a hidden `.cull_state.json` file so sessions survive app restarts without modifying photo files on keystroke.
public struct CullStatePersistence: Sendable {
    static let fileNamePrefix = ".cull_state"
    public static let fileName = "\(fileNamePrefix).json"

    public init() {}

    public func stateFileURL(for shootFolder: URL) -> URL {
        shootFolder.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// Reads the stored document, or `nil` when there is none or this version cannot understand it.
    func readDocument(in shootFolder: URL) -> CullStateDocument? {
        guard let data = try? Data(contentsOf: stateFileURL(for: shootFolder)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(CullStateDocument.self, from: data),
              document.schemaVersion <= CullStateDocument.currentSchemaVersion else {
            return nil
        }
        return document
    }

    /// Loads staged flags and confirmed `Keep Both` records from `<shootFolder>/.cull_state.json`,
    /// filtering out stale or incompatible entries.
    public func loadState(from shootFolder: URL, validPairs: [PhotoPair]) -> LoadedCullState {
        guard let document = readDocument(in: shootFolder) else {
            return LoadedCullState(decisions: [:], confirmedKeepBoth: [])
        }

        let pairByID = Dictionary(uniqueKeysWithValues: validPairs.map { ($0.id, $0) })
        let pairByLocalKey = Dictionary(uniqueKeysWithValues: validPairs.map { ($0.localPairKey, $0) })

        var sanitizedDecisions: [String: CullFlag] = [:]
        for (storedKey, flag) in document.decisions {
            let localKey = PhotoPair.extractLocalKey(from: storedKey).lowercased()
            guard let pair = pairByID[storedKey] ?? pairByLocalKey[localKey],
                  flag.isValid(for: pair) else {
                continue
            }
            sanitizedDecisions[pair.id] = flag
        }

        var sanitizedConfirmed: Set<String> = []
        for storedKey in document.confirmedKeepBoth {
            let localKey = PhotoPair.extractLocalKey(from: storedKey).lowercased()
            guard let pair = pairByID[storedKey] ?? pairByLocalKey[localKey],
                  CullFlag.keepBoth.isValid(for: pair) else {
                continue
            }
            // If the user explicitly re-staged a new pending decision for this pair, staged wins.
            if sanitizedDecisions[pair.id] == nil {
                sanitizedConfirmed.insert(pair.id)
            }
        }

        return LoadedCullState(decisions: sanitizedDecisions, confirmedKeepBoth: sanitizedConfirmed)
    }

    /// Loads `.cull_state.json`, prunes any stale keys referencing files deleted externally on disk,
    /// and atomically rewrites (or removes if empty) `.cull_state.json` when stale entries were dropped.
    public func loadAndPruneState(from shootFolder: URL, validPairs: [PhotoPair]) -> LoadedCullState {
        guard let document = readDocument(in: shootFolder) else {
            return LoadedCullState(decisions: [:], confirmedKeepBoth: [])
        }

        let loaded = loadState(from: shootFolder, validPairs: validPairs)
        let originalDecisionCount = document.decisions.count
        let originalConfirmedCount = document.confirmedKeepBoth.count

        if loaded.decisions.count != originalDecisionCount
            || loaded.confirmedKeepBoth.count != originalConfirmedCount {
            try? save(
                decisions: loaded.decisions,
                confirmedKeepBoth: loaded.confirmedKeepBoth,
                in: shootFolder
            )
        }
        return loaded
    }

    /// Legacy convenience wrapper returning only pending staged flags.
    public func load(from shootFolder: URL, validPairs: [PhotoPair]) -> [String: CullFlag] {
        loadState(from: shootFolder, validPairs: validPairs).decisions
    }

    /// Atomically persists staged flags and confirmed `Keep Both` IDs to `<shootFolder>/.cull_state.json`.
    /// Removes the hidden state file cleanly only when both collections are empty.
    public func save(
        decisions: [String: CullFlag],
        confirmedKeepBoth: Set<String> = [],
        in shootFolder: URL
    ) throws {
        let url = stateFileURL(for: shootFolder)
        if decisions.isEmpty && confirmedKeepBoth.isEmpty {
            removeStateFile(in: shootFolder)
            return
        }

        // Always normalize stored keys to folder-local lowercase baseName keys so single-folder and
        // multi-folder unified workspace views read/write the exact same `.cull_state.json` schema.
        var normalizedDecisions: [String: CullFlag] = [:]
        for (key, flag) in decisions {
            normalizedDecisions[PhotoPair.extractLocalKey(from: key).lowercased()] = flag
        }
        let normalizedConfirmed = Set(confirmedKeepBoth.map { PhotoPair.extractLocalKey(from: $0).lowercased() })

        let document = CullStateDocument(
            decisions: normalizedDecisions,
            confirmedKeepBoth: normalizedConfirmed
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(document)
        try setAsideUnreadableStateFile(in: shootFolder)
        try data.write(to: url, options: [.atomic])
    }

    /// Renames a state file this version cannot read (damaged, or written by a newer FujiCull) so that saving
    /// never destroys the decisions inside it.
    private func setAsideUnreadableStateFile(in shootFolder: URL) throws {
        let url = stateFileURL(for: shootFolder)
        guard FileManager.default.fileExists(atPath: url.path), readDocument(in: shootFolder) == nil else { return }
        let backup = shootFolder.appendingPathComponent(
            "\(Self.fileNamePrefix).unreadable-\(UUID().uuidString.prefix(8)).json",
            isDirectory: false
        )
        try FileManager.default.moveItem(at: url, to: backup)
    }

    /// Removes ONLY the internal `.cull_state.json` session metadata file (never user photo files).
    public func removeStateFile(in shootFolder: URL) {
        let url = stateFileURL(for: shootFolder)
        guard url.lastPathComponent == Self.fileName,
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        guard readDocument(in: shootFolder) != nil else {
            try? setAsideUnreadableStateFile(in: shootFolder)
            return
        }
        // Safe: targets strictly our hidden `.cull_state.json` metadata file, never user photos.
        try? FileManager.default.removeItem(at: url)
    }
}
