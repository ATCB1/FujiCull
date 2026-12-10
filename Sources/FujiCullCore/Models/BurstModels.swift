import Foundation

/// Represents a group of 2 or more consecutive shots belonging to the same continuous burst.
public struct BurstGroup: Identifiable, Hashable, Sendable {
    /// Deterministic identifier anchored to the first pair in the burst.
    public let id: String
    public let pairIDs: [String]
    public let detectedByMakerNote: Bool

    public init(id: String, pairIDs: [String], detectedByMakerNote: Bool) {
        self.id = id
        self.pairIDs = pairIDs
        self.detectedByMakerNote = detectedByMakerNote
    }

    public var count: Int { pairIDs.count }
    public var leadPairID: String? { pairIDs.first }

    public func position(of pairID: String) -> Int? {
        pairIDs.firstIndex(of: pairID)
    }

    public func isFirst(_ pairID: String) -> Bool {
        pairIDs.first == pairID
    }

    public func isLast(_ pairID: String) -> Bool {
        pairIDs.last == pairID
    }
}
