import Foundation

/// Groups consecutive `PhotoPair` items into continuous bursts using Fujifilm MakerNote
/// drive-mode / sequence-number tags (`0x1100`, `0x1101`, `0x1103`) first, falling back
/// to EXIF capture timestamp proximity (default `<= 1.5s`, configurable in Settings).
public struct BurstDetector: Sendable {
    public init() {}

    public func detectBursts(
        pairs: [PhotoPair],
        metadataByPairID: [String: PhotoMetadata],
        fallbackThresholdSeconds: Double = 1.5
    ) -> [BurstGroup] {
        guard pairs.count >= 2 else { return [] }

        var groups: [BurstGroup] = []
        var currentRun: [String] = [pairs[0].id]
        var currentRunUsedMakerNote = false

        for idx in 1..<pairs.count {
            let prev = pairs[idx - 1]
            let curr = pairs[idx]
            let prevMeta = metadataByPairID[prev.id]
            let currMeta = metadataByPairID[curr.id]

            let link = shouldLinkIntoSameBurst(
                prev: prevMeta,
                curr: currMeta,
                fallbackThresholdSeconds: fallbackThresholdSeconds
            )

            if link.sameBurst {
                currentRun.append(curr.id)
                if link.byMakerNote {
                    currentRunUsedMakerNote = true
                }
            } else {
                if currentRun.count >= 2, let lead = currentRun.first {
                    groups.append(
                        BurstGroup(
                            id: "burst-\(lead)",
                            pairIDs: currentRun,
                            detectedByMakerNote: currentRunUsedMakerNote
                        )
                    )
                }
                currentRun = [curr.id]
                currentRunUsedMakerNote = false
            }
        }

        if currentRun.count >= 2, let lead = currentRun.first {
            groups.append(
                BurstGroup(
                    id: "burst-\(lead)",
                    pairIDs: currentRun,
                    detectedByMakerNote: currentRunUsedMakerNote
                )
            )
        }

        return groups
    }

    private func shouldLinkIntoSameBurst(
        prev: PhotoMetadata?,
        curr: PhotoMetadata?,
        fallbackThresholdSeconds: Double
    ) -> (sameBurst: Bool, byMakerNote: Bool) {
        guard let prev, let curr else { return (false, false) }

        let timeDelta: TimeInterval? = {
            guard let t1 = prev.captureDate, let t2 = curr.captureDate else { return nil }
            return t2.timeIntervalSince(t1)
        }()

        // 1. Fujifilm MakerNote sequence progression (0x1100 drive mode / 0x1101 sequence number)
        let prevHasBurstDrive = (prev.driveMode ?? 0) != 0 || (prev.driveSettings ?? 0) != 0
        let currHasBurstDrive = (curr.driveMode ?? 0) != 0 || (curr.driveSettings ?? 0) != 0
        if let pSeq = prev.sequenceNumber, let cSeq = curr.sequenceNumber,
           prevHasBurstDrive, currHasBurstDrive {
            // Monotonic sequence advancement (e.g., 1 -> 2 -> 3) within reasonable time window
            if cSeq > pSeq && cSeq >= 2 {
                if let dt = timeDelta, (dt < -1.0 || dt > 12.0) {
                    return (false, false)
                }
                return (true, true)
            }
            // Explicit sequence reset back to frame 1 marks the start of a new shutter burst
            if cSeq == 1 && pSeq >= 2 {
                return (false, false)
            }
        }

        // 2. Fallback: EXIF capture timestamp proximity (default <= 1.5s, configurable)
        if let dt = timeDelta, dt >= 0, dt <= fallbackThresholdSeconds {
            return (true, false)
        }

        return (false, false)
    }
}
