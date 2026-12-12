import AppKit
import SwiftUI

// MARK: - Window Frame & Resize Persistence Helper

/// Attaches to the hosting `NSWindow` of the resizable Importer window so minimum dimensions,
/// appearance mode, and resized window dimensions persist cleanly across sessions.
public struct ImportWindowConfigurator: NSViewRepresentable {
    public let minSize: NSSize
    public let appearanceMode: AppAppearanceMode
    public let onSizeChanged: (CGSize) -> Void

    public init(
        minSize: NSSize = NSSize(width: 860, height: 600),
        appearanceMode: AppAppearanceMode,
        onSizeChanged: @escaping (CGSize) -> Void
    ) {
        self.minSize = minSize
        self.appearanceMode = appearanceMode
        self.onSizeChanged = onSizeChanged
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onSizeChanged: onSizeChanged)
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            configure(window: window, coordinator: context.coordinator)
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSizeChanged = onSizeChanged
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            window.appearance = appearanceMode.nsAppearance
            window.minSize = minSize
        }
    }

    private func configure(window: NSWindow, coordinator: Coordinator) {
        window.minSize = minSize
        window.appearance = appearanceMode.nsAppearance
        window.backgroundColor = CullTheme.nsSurfaceBackground
        window.styleMask.insert(.resizable)
        coordinator.observe(window: window)
    }

    @MainActor
    public final class Coordinator: NSObject {
        var onSizeChanged: (CGSize) -> Void
        private weak var observedWindow: NSWindow?
        nonisolated(unsafe) private var observer: NSObjectProtocol?

        init(onSizeChanged: @escaping (CGSize) -> Void) {
            self.onSizeChanged = onSizeChanged
        }

        func observe(window: NSWindow) {
            guard observedWindow !== window else { return }
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observedWindow = window
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.observedWindow else { return }
                    let size = window.contentLayoutRect.size
                    self.onSizeChanged(size)
                }
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

// MARK: - Vertical Scrolling Date Roller (`▶ [ Date ] ◀` Mathematically Centered Geometry + Spring Pop-Out + Click-to-Expand Calendar)

private struct RollerRowCenterPreferenceKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

public struct VerticalDateRollerView: View {
    public struct RollerSlot: Identifiable, Hashable {
        public let id: String          // "ALL_DATES" or ImportDateBucket.id
        public let bucketID: String?   // nil for All Dates
        public let title: String
        public let subtitle: String
        public let startDayKey: String?
        public let endDayKey: String?
    }

    public let slots: [RollerSlot]
    /// Live immediate centered slot ID (`nil` = All Dates, or `ImportDateBucket.id`).
    public let rollerDateID: String?
    public let isSettling: Bool
    public let photoCountByDayKey: [String: Int]
    public let appearanceMode: AppAppearanceMode
    public let onRollerDateChanged: (String?, Bool) -> Void
    public let onJumpToDayKey: (String) -> Void

    @ViewState private var showCalendarPopover: Bool = false
    @ViewState private var isProgrammaticScroll: Bool = false
    @ViewState private var lastManualRollerID: String? = nil
    @ViewState private var programmaticResetTask: Task<Void, Never>?
    @ViewState private var manualSnapTask: Task<Void, Never>?

    /// Exact integer-multiple geometry so every row (including first & last) centers mathematically
    /// inside the middle slot (`44..<88` of the `132pt` viewport).
    private let rowHeight: CGFloat = 44
    private var containerHeight: CGFloat { rowHeight * 3 } // 132pt
    private var verticalInset: CGFloat { (containerHeight - rowHeight) / 2.0 } // 44pt top & 44pt bottom

    public init(
        slots: [RollerSlot],
        rollerDateID: String?,
        isSettling: Bool = false,
        photoCountByDayKey: [String: Int],
        appearanceMode: AppAppearanceMode,
        onRollerDateChanged: @escaping (String?, Bool) -> Void,
        onJumpToDayKey: @escaping (String) -> Void
    ) {
        self.slots = slots
        self.rollerDateID = rollerDateID
        self.isSettling = isSettling
        self.photoCountByDayKey = photoCountByDayKey
        self.appearanceMode = appearanceMode
        self.onRollerDateChanged = onRollerDateChanged
        self.onJumpToDayKey = onJumpToDayKey
    }

    private var activeSlotID: String {
        rollerDateID ?? "ALL_DATES"
    }

    private var activeSlotIndex: Int {
        slots.firstIndex(where: { $0.id == activeSlotID }) ?? 0
    }

    private var activeSlot: RollerSlot? {
        slots.first(where: { $0.id == activeSlotID }) ?? slots.first
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            HStack(spacing: 8) {
                // Vertical scroll-snapping roller drum (exact 132pt height = 3 * 44pt rows)
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CullTheme.canvasBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                        )

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: verticalInset)

                            VStack(spacing: 0) {
                                ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                                    let distance = abs(index - activeSlotIndex)
                                    let isCentered = (slot.id == activeSlotID)
                                    let scale: CGFloat = isCentered ? 1.06 : (distance == 1 ? 0.88 : 0.78)
                                    let opacity: Double = isCentered ? 1.0 : (distance == 1 ? 0.56 : 0.25)

                                    Button {
                                        if isCentered {
                                            showCalendarPopover.toggle()
                                        } else {
                                            scrollToCenteredSlot(slot, proxy: scrollProxy, immediateCommit: false)
                                        }
                                    } label: {
                                        HStack(spacing: 7) {
                                            Text(slot.title)
                                                .font(.system(size: isCentered ? 13 : 11.5, weight: isCentered ? .semibold : .regular))
                                                .foregroundStyle(isCentered ? CullTheme.primaryText : CullTheme.secondaryText)
                                                .lineLimit(1)

                                            Text("·")
                                                .font(.system(size: 10))
                                                .foregroundStyle(CullTheme.mutedText)

                                            Text(slot.subtitle)
                                                .font(.system(size: isCentered ? 10.5 : 9.5, design: .monospaced))
                                                .foregroundStyle(isCentered ? CullTheme.secondaryText : CullTheme.mutedText)
                                                .lineLimit(1)

                                            if isCentered {
                                                Image(systemName: isSettling ? "clock" : "calendar")
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundStyle(CullTheme.secondaryText)
                                                    .padding(.leading, 2)
                                            }
                                        }
                                        .padding(.horizontal, 20)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: rowHeight)
                                        .background(
                                            GeometryReader { rowGeo in
                                                Color.clear.preference(
                                                    key: RollerRowCenterPreferenceKey.self,
                                                    value: [slot.id: rowGeo.frame(in: .named("DateRollerViewport")).midY]
                                                )
                                            }
                                        )
                                        .contentShape(Rectangle())
                                        .scaleEffect(scale)
                                        .opacity(opacity)
                                        .animation(.spring(response: 0.26, dampingFraction: 0.72), value: activeSlotID)
                                    }
                                    .buttonStyle(.plain)
                                    .id(slot.id)
                                    .help(isCentered ? "Click to open full calendar view" : "Click to jump to \(slot.title)")
                                }
                            }
                            .scrollTargetLayout()

                            Color.clear.frame(height: verticalInset)
                        }
                    }
                    .coordinateSpace(name: "DateRollerViewport")
                    .frame(height: containerHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onPreferenceChange(RollerRowCenterPreferenceKey.self) { centers in
                        guard !isProgrammaticScroll, !centers.isEmpty else { return }
                        let targetCenterY = containerHeight / 2.0 // 66pt
                        guard let closest = centers.min(by: { abs($0.value - targetCenterY) < abs($1.value - targetCenterY) }) else {
                            return
                        }
                        if closest.key != activeSlotID,
                           let matchedSlot = slots.first(where: { $0.id == closest.key }) {
                            lastManualRollerID = closest.key
                            onRollerDateChanged(matchedSlot.bucketID, false)
                        }
                        // Gently center-snap once manual trackpad/wheel momentum pauses
                        let offsetFromCenter = abs(closest.value - targetCenterY)
                        if offsetFromCenter > 1.0 {
                            scheduleManualCenterSnap(targetID: closest.key, proxy: scrollProxy)
                        }
                    }

                    // Centered Active Slot Frame: Top & bottom crisp horizontal lines + inward triangles (`▶ [ Date ] ◀`)
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(CullTheme.strongBorder)
                            .frame(height: 1)

                        HStack {
                            Image(systemName: "arrowtriangle.right.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(CullTheme.primaryText.opacity(0.88))
                                .padding(.leading, 8)

                            Spacer()

                            Image(systemName: "arrowtriangle.left.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(CullTheme.primaryText.opacity(0.88))
                                .padding(.trailing, 8)
                        }
                        .frame(height: rowHeight)
                        .background(CullTheme.controlActive.opacity(0.24))

                        Rectangle()
                            .fill(CullTheme.strongBorder)
                            .frame(height: 1)
                    }
                    .padding(.horizontal, 1)
                    .allowsHitTesting(false)
                }
                .frame(minWidth: 320, maxWidth: 430, minHeight: containerHeight, maxHeight: containerHeight)
                .popover(isPresented: $showCalendarPopover, arrowEdge: .bottom) {
                    PhotoMonthCalendarView(
                        mode: .jumpToDate(
                            highlightedStartKey: activeSlot?.startDayKey,
                            highlightedEndKey: activeSlot?.endDayKey,
                            onSelectDayKey: { dayKey in
                                onJumpToDayKey(dayKey)
                                showCalendarPopover = false
                            }
                        ),
                        photoCountByDayKey: photoCountByDayKey,
                        appearanceMode: appearanceMode
                    )
                }

                // Compact vertical up / calendar / down stepper column (matching 132pt drum height)
                VStack(spacing: 5) {
                    Button {
                        step(by: -1, proxy: scrollProxy)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(activeSlotIndex > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                            .frame(width: 26, height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(CullTheme.elevatedSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(activeSlotIndex <= 0)
                    .help("Previous date window")

                    Button {
                        showCalendarPopover.toggle()
                    } label: {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(showCalendarPopover ? CullTheme.primaryText : CullTheme.secondaryText)
                            .frame(width: 26, height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(showCalendarPopover ? CullTheme.controlActive : CullTheme.elevatedSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(showCalendarPopover ? CullTheme.strongBorder : CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Open expanded month calendar")

                    Button {
                        step(by: 1, proxy: scrollProxy)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(activeSlotIndex < slots.count - 1 ? CullTheme.primaryText : CullTheme.mutedText)
                            .frame(width: 26, height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(CullTheme.elevatedSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(activeSlotIndex >= slots.count - 1)
                    .help("Next date window")
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    scrollProxy.scrollTo(activeSlotID, anchor: .center)
                }
            }
            .onChange(of: rollerDateID) { _, newBucket in
                let targetID = newBucket ?? "ALL_DATES"
                if targetID == lastManualRollerID {
                    lastManualRollerID = nil
                    return
                }
                if !isProgrammaticScroll {
                    // External jump (e.g., Calendar Popover pick or Step Span reset) -> center cleanly
                    manualSnapTask?.cancel()
                    animateScrollToCenter(targetID: targetID, proxy: scrollProxy)
                }
            }
        }
    }

    private func step(by delta: Int, proxy: ScrollViewProxy) {
        guard !slots.isEmpty else { return }
        let next = min(max(activeSlotIndex + delta, 0), slots.count - 1)
        let target = slots[next]
        scrollToCenteredSlot(target, proxy: proxy, immediateCommit: false)
    }

    private func scrollToCenteredSlot(_ slot: RollerSlot, proxy: ScrollViewProxy, immediateCommit: Bool) {
        manualSnapTask?.cancel()
        onRollerDateChanged(slot.bucketID, immediateCommit)
        animateScrollToCenter(targetID: slot.id, proxy: proxy)
    }

    private func scheduleManualCenterSnap(targetID: String, proxy: ScrollViewProxy) {
        manualSnapTask?.cancel()
        manualSnapTask = Task {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                animateScrollToCenter(targetID: targetID, proxy: proxy)
            }
        }
    }

    private func animateScrollToCenter(targetID: String, proxy: ScrollViewProxy) {
        programmaticResetTask?.cancel()
        isProgrammaticScroll = true
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
        programmaticResetTask = Task {
            try? await Task.sleep(nanoseconds: 340_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isProgrammaticScroll = false
            }
        }
    }
}

// MARK: - Single Interactive Month Calendar (Shared by Roller Click-to-Expand & Custom Date Range)

public struct PhotoMonthCalendarView: View {
    public enum Mode {
        case jumpToDate(
            highlightedStartKey: String?,
            highlightedEndKey: String?,
            onSelectDayKey: (String) -> Void
        )
        case rangeSelection(
            startDate: Binding<Date>,
            endDate: Binding<Date>
        )
    }

    public let mode: Mode
    public let photoCountByDayKey: [String: Int]
    public let appearanceMode: AppAppearanceMode

    @ViewState private var displayedMonthStart: Date
    @ViewState private var pendingRangeAnchorKey: String? = nil

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // Sunday
        return cal
    }()

    private static let monthTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    private static let weekdaySymbols = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]

    public init(
        mode: Mode,
        photoCountByDayKey: [String: Int],
        appearanceMode: AppAppearanceMode
    ) {
        self.mode = mode
        self.photoCountByDayKey = photoCountByDayKey
        self.appearanceMode = appearanceMode

        let cal = Calendar(identifier: .gregorian)
        let seedDate: Date = {
            switch mode {
            case .jumpToDate(let startKey, _, _):
                if let startKey, let d = ImportGroupingEngine.date(fromDayKey: startKey, calendar: cal) {
                    return d
                }
                if let latestKey = photoCountByDayKey.keys.sorted().last,
                   let d = ImportGroupingEngine.date(fromDayKey: latestKey, calendar: cal) {
                    return d
                }
                return Date()
            case .rangeSelection(let start, _):
                return start.wrappedValue
            }
        }()
        let comps = cal.dateComponents([.year, .month], from: seedDate)
        self._displayedMonthStart = ViewState(initialValue: cal.date(from: comps) ?? Date())
    }

    private var activeRangeKeys: (start: String?, end: String?) {
        switch mode {
        case .jumpToDate(let s, let e, _):
            return (s, e)
        case .rangeSelection(let startBinding, let endBinding):
            if let anchor = pendingRangeAnchorKey {
                return (anchor, anchor)
            }
            let lo = min(startBinding.wrappedValue, endBinding.wrappedValue)
            let hi = max(startBinding.wrappedValue, endBinding.wrappedValue)
            return (
                ImportGroupingEngine.shootingDayString(for: lo, cutoffHour: 0, calendar: calendar),
                ImportGroupingEngine.shootingDayString(for: hi, cutoffHour: 0, calendar: calendar)
            )
        }
    }

    private var availableMonths: [Date] {
        var seen: Set<String> = []
        var months: [Date] = []
        for dayKey in photoCountByDayKey.keys.sorted() {
            let ym = String(dayKey.prefix(7))
            if !seen.contains(ym), let d = ImportGroupingEngine.date(fromDayKey: "\(ym)-01", calendar: calendar) {
                seen.insert(ym)
                months.append(d)
            }
        }
        return months
    }

    private var calendarCells: [Date?] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: displayedMonthStart),
              let daysRange = calendar.range(of: .day, in: .month, for: displayedMonthStart) else {
            return []
        }
        let firstWeekday = calendar.component(.weekday, from: monthInterval.start)
        let leadingBlanks = (firstWeekday - calendar.firstWeekday + 7) % 7

        var cells: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for day in daysRange {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: monthInterval.start) {
                cells.append(date)
            }
        }
        while cells.count % 7 != 0 {
            cells.append(nil)
        }
        return cells
    }

    public var body: some View {
        let range = activeRangeKeys
        let cells = calendarCells
        let accent = CullFlag.keepRAW.badgeColor
        let photoDotColor = CullFlag.keepJPEG.badgeColor

        VStack(alignment: .leading, spacing: 10) {
            // Month navigation header
            HStack(spacing: 8) {
                Button {
                    shiftMonth(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface))
                }
                .buttonStyle(.plain)

                Spacer()

                Text(Self.monthTitleFormatter.string(from: displayedMonthStart))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)

                Spacer()

                Button {
                    shiftMonth(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface))
                }
                .buttonStyle(.plain)
            }

            // Quick month jump chips when photos span multiple months
            if availableMonths.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(availableMonths, id: \.self) { mDate in
                            let isCurrent = calendar.isDate(mDate, equalTo: displayedMonthStart, toGranularity: .month)
                            Button {
                                displayedMonthStart = mDate
                            } label: {
                                Text(shortMonthLabel(mDate))
                                    .font(.system(size: 9.5, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(isCurrent ? CullTheme.primaryText : CullTheme.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isCurrent ? CullTheme.controlActive : CullTheme.canvasBackground)
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .stroke(CullTheme.hairlineBorder, lineWidth: 0.75)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Weekday header row
            HStack(spacing: 0) {
                ForEach(Self.weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CullTheme.mutedText)
                        .frame(maxWidth: .infinity)
                }
            }

            // Calendar week rows (zero horizontal spacing so connecting range bands join seamlessly!)
            let weekCount = cells.count / 7
            VStack(spacing: 4) {
                ForEach(0..<weekCount, id: \.self) { weekIdx in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { colIdx in
                            let cellDate = cells[weekIdx * 7 + colIdx]
                            if let cellDate {
                                let dayKey = ImportGroupingEngine.shootingDayString(for: cellDate, cutoffHour: 0, calendar: calendar)
                                let dayNum = calendar.component(.day, from: cellDate)
                                let shotCount = photoCountByDayKey[dayKey] ?? 0
                                let isStart = (range.start == dayKey)
                                let isEnd = (range.end == dayKey)
                                let isSingleEndpoint = isStart && isEnd
                                let isInBetween: Bool = {
                                    guard let s = range.start, let e = range.end else { return false }
                                    return dayKey > s && dayKey < e
                                }()

                                Button {
                                    handleDayTap(date: cellDate, dayKey: dayKey)
                                } label: {
                                    ZStack {
                                        // Continuous connecting band spanning between start and end endpoints
                                        if !isSingleEndpoint && (isStart || isEnd || isInBetween) {
                                            HStack(spacing: 0) {
                                                Rectangle()
                                                    .fill((isEnd || isInBetween) ? accent.opacity(0.28) : Color.clear)
                                                Rectangle()
                                                    .fill((isStart || isInBetween) ? accent.opacity(0.28) : Color.clear)
                                            }
                                            .frame(height: 28)
                                        }

                                        // Endpoint circle highlight
                                        if isStart || isEnd {
                                            Circle()
                                                .fill(accent)
                                                .frame(width: 28, height: 28)
                                        }

                                        VStack(spacing: 1.5) {
                                            Text("\(dayNum)")
                                                .font(.system(size: 11.5, weight: (isStart || isEnd) ? .bold : (shotCount > 0 ? .semibold : .regular), design: .rounded))
                                                .foregroundStyle(
                                                    (isStart || isEnd)
                                                        ? Color.white
                                                        : (shotCount > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                                                )

                                            if shotCount > 0 {
                                                Circle()
                                                    .fill((isStart || isEnd) ? Color.white.opacity(0.9) : photoDotColor)
                                                    .frame(width: 4, height: 4)
                                            } else {
                                                Color.clear.frame(width: 4, height: 4)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(shotCount > 0 ? "\(dayKey) · \(shotCount) shot\(shotCount == 1 ? "" : "s")" : dayKey)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                            }
                        }
                    }
                }
            }

            Divider().overlay(CullTheme.hairlineBorder)

            // Footer hint & photo indicator legend
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(photoDotColor)
                        .frame(width: 5, height: 5)
                    Text("Has photos")
                        .font(.system(size: 10))
                        .foregroundStyle(CullTheme.secondaryText)
                }

                Spacer()

                switch mode {
                case .jumpToDate:
                    Text("Click any date to jump")
                        .font(.system(size: 10))
                        .foregroundStyle(CullTheme.mutedText)
                case .rangeSelection:
                    Text(pendingRangeAnchorKey != nil ? "Click end date to finish range" : "Click start, then end date")
                        .font(.system(size: 10, weight: pendingRangeAnchorKey != nil ? .semibold : .regular))
                        .foregroundStyle(pendingRangeAnchorKey != nil ? accent : CullTheme.mutedText)
                }
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func handleDayTap(date: Date, dayKey: String) {
        switch mode {
        case .jumpToDate(_, _, let onSelectDayKey):
            onSelectDayKey(dayKey)

        case .rangeSelection(let startBinding, let endBinding):
            if let anchorKey = pendingRangeAnchorKey,
               let anchorDate = ImportGroupingEngine.date(fromDayKey: anchorKey, calendar: calendar) {
                let lo = min(anchorDate, date)
                let hi = max(anchorDate, date)
                startBinding.wrappedValue = lo
                endBinding.wrappedValue = hi
                pendingRangeAnchorKey = nil
            } else {
                pendingRangeAnchorKey = dayKey
                startBinding.wrappedValue = date
                endBinding.wrappedValue = date
            }
        }
    }

    private func shiftMonth(by delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: displayedMonthStart) {
            displayedMonthStart = next
        }
    }

    private func shortMonthLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM yy"
        return f.string(from: date)
    }
}
