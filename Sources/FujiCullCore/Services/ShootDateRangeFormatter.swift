import Foundation

/// Parsed date range, optional custom description, and pass counter extracted from a shoot folder name.
public struct ParsedShootFolderName: Equatable, Hashable, Sendable {
    public let rawFolderName: String
    /// Normalized start shooting day (`YYYY-MM-DD`).
    public let startDayKey: String
    /// Normalized end shooting day (`YYYY-MM-DD`). Equal to `startDayKey` for single-day folders.
    public let endDayKey: String
    /// Custom description suffix with any pass counter stripped (empty if none).
    public let customDescription: String
    /// Trailing pass counter (`0` if none, `2` for `... 2P`).
    public let passCount: Int

    public init(
        rawFolderName: String,
        startDayKey: String,
        endDayKey: String,
        customDescription: String,
        passCount: Int
    ) {
        self.rawFolderName = rawFolderName
        self.startDayKey = min(startDayKey, endDayKey)
        self.endDayKey = max(startDayKey, endDayKey)
        self.customDescription = customDescription
        self.passCount = passCount
    }

    public var compactDateLabel: String {
        ShootDateRangeFormatter.format(startDayKey: startDayKey, endDayKey: endDayKey)
    }
}

/// Shared compact multi-day date range formatter, parser, overlap detector, and flexible typed-date parser
/// used consistently across the Importer, post-import Rename, post-import Merge, and Library date controls.
public struct ShootDateRangeFormatter: Sendable {
    public init() {}

    // MARK: - Compact Date Range Formatting

    /// Formats a start and end day key (`YYYY-MM-DD`) using compact multi-day rules:
    /// - Single day: `YYYY-MM-DD` (e.g., `2026-10-01`)
    /// - Same year, same month: `YYYY-MM-DD to DD` (e.g., `2026-10-07 to 08`)
    /// - Same year, different month: `YYYY-MM-DD to MM-DD` (e.g., `2026-11-29 to 12-01`)
    /// - Different year: `YYYY-MM-DD to YYYY-MM-DD` (e.g., `2026-12-30 to 2027-01-02`)
    public static func format(startDayKey: String, endDayKey: String) -> String {
        let lo = min(startDayKey, endDayKey)
        let hi = max(startDayKey, endDayKey)
        guard lo != hi else { return lo }

        guard let startParts = parseDayKeyComponents(lo),
              let endParts = parseDayKeyComponents(hi) else {
            return "\(lo) to \(hi)"
        }

        if startParts.year == endParts.year && startParts.month == endParts.month {
            return String(format: "%@ to %02d", lo, endParts.day)
        } else if startParts.year == endParts.year {
            return String(format: "%@ to %02d-%02d", lo, endParts.month, endParts.day)
        } else {
            return "\(lo) to \(hi)"
        }
    }

    /// Formats a complete shoot folder name from compact date range, optional custom description, and optional pass count.
    public static func buildFolderName(
        startDayKey: String,
        endDayKey: String,
        customDescription: String = "",
        passCount: Int = 0
    ) -> String {
        let datePart = format(startDayKey: startDayKey, endDayKey: endDayKey)
        let cleanDesc = ImportGroupingEngine.sanitizeFolderDescription(customDescription)
        var result = cleanDesc.isEmpty ? datePart : "\(datePart) - \(cleanDesc)"
        if passCount > 0 {
            result += " \(passCount)P"
        }
        return result
    }

    // MARK: - Compact Date Range Parsing

    /// Parses all four date-range folder formats (plus optional custom description and ` NP` pass suffix),
    /// inferring omitted end year and/or month from the start date.
    ///
    /// Supported leading date prefixes:
    /// 1. `YYYY-MM-DD to YYYY-MM-DD`
    /// 2. `YYYY-MM-DD to MM-DD`
    /// 3. `YYYY-MM-DD to DD`
    /// 4. `YYYY-MM-DD`
    public static func parse(folderName: String) -> ParsedShootFolderName? {
        let passCount = PathMirrorService.passCount(ofFolderName: folderName)
        let withoutPass = PathMirrorService.strippingPassSuffix(fromFolderName: folderName)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Match ordered from most specific to least specific so `YYYY-MM-DD to YYYY-MM-DD` doesn't stop at `DD`.
        let patterns: [(regex: String, kind: RangeKind)] = [
            (#"^(\d{4})-(\d{2})-(\d{2})\s+to\s+(\d{4})-(\d{2})-(\d{2})(.*)$"#, .fullYearMonthDay),
            (#"^(\d{4})-(\d{2})-(\d{2})\s+to\s+(\d{2})-(\d{2})(.*)$"#, .sameYearMonthDay),
            (#"^(\d{4})-(\d{2})-(\d{2})\s+to\s+(\d{2})(.*)$"#, .sameMonthDay),
            (#"^(\d{4})-(\d{2})-(\d{2})(.*)$"#, .singleDay)
        ]

        let ns = withoutPass as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for (pattern, kind) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: withoutPass, options: [], range: fullRange) else {
                continue
            }

            func group(_ index: Int) -> String {
                ns.substring(with: match.range(at: index))
            }

            guard let sYear = Int(group(1)),
                  let sMonth = Int(group(2)),
                  let sDay = Int(group(3)),
                  isValidCalendarDate(year: sYear, month: sMonth, day: sDay) else {
                continue
            }

            let startKey = String(format: "%04d-%02d-%02d", sYear, sMonth, sDay)
            let endKey: String
            let trailingRaw: String

            switch kind {
            case .fullYearMonthDay:
                guard let eYear = Int(group(4)),
                      let eMonth = Int(group(5)),
                      let eDay = Int(group(6)),
                      isValidCalendarDate(year: eYear, month: eMonth, day: eDay) else {
                    continue
                }
                endKey = String(format: "%04d-%02d-%02d", eYear, eMonth, eDay)
                trailingRaw = group(7)

            case .sameYearMonthDay:
                guard let eMonth = Int(group(4)),
                      let eDay = Int(group(5)),
                      isValidCalendarDate(year: sYear, month: eMonth, day: eDay) else {
                    continue
                }
                // Check boundary so `YYYY-MM-DD to 12-01` isn't falsely matched inside `YYYY-MM-DD to 2027-01-02`
                // (already avoided by ordering, plus verify trailing starts with separator or end).
                let candidateTrailing = group(6)
                guard isCleanSuffixBoundary(candidateTrailing) else { continue }
                let inferredYear = (eMonth < sMonth || (eMonth == sMonth && eDay < sDay)) ? (sYear + 1) : sYear
                endKey = String(format: "%04d-%02d-%02d", inferredYear, eMonth, eDay)
                trailingRaw = candidateTrailing

            case .sameMonthDay:
                guard let eDay = Int(group(4)),
                      isValidCalendarDate(year: sYear, month: sMonth, day: eDay) else {
                    continue
                }
                let candidateTrailing = group(5)
                guard isCleanSuffixBoundary(candidateTrailing) else { continue }
                endKey = String(format: "%04d-%02d-%02d", sYear, sMonth, eDay)
                trailingRaw = candidateTrailing

            case .singleDay:
                let candidateTrailing = group(4)
                guard isCleanSuffixBoundary(candidateTrailing) else { continue }
                endKey = startKey
                trailingRaw = candidateTrailing
            }

            let customDescription = extractDescription(fromTrailing: trailingRaw)
            return ParsedShootFolderName(
                rawFolderName: folderName,
                startDayKey: startKey,
                endDayKey: endKey,
                customDescription: customDescription,
                passCount: passCount
            )
        }

        return nil
    }

    /// Returns true if two inclusive `YYYY-MM-DD` date ranges overlap by at least one calendar day.
    public static func rangesOverlap(
        startA: String,
        endA: String,
        startB: String,
        endB: String
    ) -> Bool {
        let aLo = min(startA, endA)
        let aHi = max(startA, endA)
        let bLo = min(startB, endB)
        let bHi = max(startB, endB)
        return aLo <= bHi && bLo <= aHi
    }

    /// Computes the union `(minStart, maxEnd)` across one or more `YYYY-MM-DD` ranges.
    public static func unionRange(_ ranges: [(start: String, end: String)]) -> (start: String, end: String)? {
        guard let first = ranges.first else { return nil }
        var lo = min(first.start, first.end)
        var hi = max(first.start, first.end)
        for r in ranges.dropFirst() {
            lo = min(lo, min(r.start, r.end))
            hi = max(hi, max(r.start, r.end))
        }
        return (lo, hi)
    }

    // MARK: - Flexible User-Typed Date Parsing (Library & Importer Plain TextFields)

    /// Parses user-typed dates in `DD/MM/YYYY`, `D/M/YYYY`, or `YYYY-MM-DD` formats (also allowing `-` or `.` separators).
    public static func parseFlexibleUserDate(_ rawInput: String, calendar: Calendar = .current) -> Date? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. ISO `YYYY-MM-DD` (or `YYYY/MM/DD`)
        if let iso = matchThreeInts(trimmed, pattern: #"^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})$"#) {
            guard isValidCalendarDate(year: iso.0, month: iso.1, day: iso.2) else { return nil }
            return calendar.date(from: DateComponents(year: iso.0, month: iso.1, day: iso.2))
        }

        // 2. Day-first `DD/MM/YYYY` or `D/M/YYYY` (also accepts `-` or `.`)
        if let dmy = matchThreeInts(trimmed, pattern: #"^(\d{1,2})[/\-\.](\d{1,2})[/\-\.](\d{4})$"#) {
            guard isValidCalendarDate(year: dmy.2, month: dmy.1, day: dmy.0) else { return nil }
            return calendar.date(from: DateComponents(year: dmy.2, month: dmy.1, day: dmy.0))
        }

        return nil
    }

    /// Formats a `Date` cleanly for plain editable date `TextField`s (`DD/MM/YYYY`).
    public static func formatEditableUserDate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let d = comps.day ?? 1
        let m = comps.month ?? 1
        let y = comps.year ?? 1970
        return String(format: "%02d/%02d/%04d", d, m, y)
    }

    // MARK: - Private Helpers

    private enum RangeKind {
        case fullYearMonthDay
        case sameYearMonthDay
        case sameMonthDay
        case singleDay
    }

    private static func parseDayKeyComponents(_ dayKey: String) -> (year: Int, month: Int, day: Int)? {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, isValidCalendarDate(year: parts[0], month: parts[1], day: parts[2]) else {
            return nil
        }
        return (parts[0], parts[1], parts[2])
    }

    private static func isValidCalendarDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = cal.date(from: comps) else { return false }
        let verify = cal.dateComponents([.year, .month, .day], from: date)
        return verify.year == year && verify.month == month && verify.day == day
    }

    private static func isCleanSuffixBoundary(_ trailing: String) -> Bool {
        guard let first = trailing.first else { return true }
        return first == " " || first == "-" || first == "_" || first == "–" || first == "—"
    }

    private static func extractDescription(fromTrailing trailing: String) -> String {
        var s = trailing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("-") || s.hasPrefix("–") || s.hasPrefix("—") || s.hasPrefix("_") {
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchThreeInts(_ input: String, pattern: String) -> (Int, Int, Int)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: input, range: NSRange(location: 0, length: (input as NSString).length)),
              match.numberOfRanges == 4 else {
            return nil
        }
        let ns = input as NSString
        guard let a = Int(ns.substring(with: match.range(at: 1))),
              let b = Int(ns.substring(with: match.range(at: 2))),
              let c = Int(ns.substring(with: match.range(at: 3))) else {
            return nil
        }
        return (a, b, c)
    }
}
