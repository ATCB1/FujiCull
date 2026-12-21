import AppKit
import SwiftUI

// MARK: - Window Frame & Resize Persistence Helper

/// Attaches to the hosting `NSWindow` of the resizable Importer window so minimum dimensions,
/// appearance mode, and resized window dimensions persist cleanly across sessions.
///
/// SwiftUI keeps this window's view alive after it is closed, so closing has to be observed here.
public struct ImportWindowConfigurator: NSViewRepresentable {
    public let minSize: NSSize
    public let appearanceMode: AppAppearanceMode
    public let onSizeChanged: (CGSize) -> Void
    public let onClosed: () -> Void

    public init(
        minSize: NSSize = NSSize(width: 860, height: 600),
        appearanceMode: AppAppearanceMode,
        onSizeChanged: @escaping (CGSize) -> Void,
        onClosed: @escaping () -> Void = {}
    ) {
        self.minSize = minSize
        self.appearanceMode = appearanceMode
        self.onSizeChanged = onSizeChanged
        self.onClosed = onClosed
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onSizeChanged: onSizeChanged, onClosed: onClosed)
    }

    public func makeNSView(context: Context) -> NSView {
        let view = WindowAttachmentView()
        view.onAttached = { [coordinator = context.coordinator] window in
            configure(window: window, coordinator: coordinator)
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
        // Ensure the Importer window reliably activates and becomes key so TextFields accept typing immediately.
        NSApp?.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Reports the window once there is one: SwiftUI creates this view well before putting it in a window.
    private final class WindowAttachmentView: NSView {
        var onAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // After the current layout pass, since the handler brings the window to the front.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.onAttached?(window)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject {
        var onSizeChanged: (CGSize) -> Void
        private let onClosed: () -> Void
        private weak var observedWindow: NSWindow?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(
            onSizeChanged: @escaping (CGSize) -> Void,
            onClosed: @escaping () -> Void
        ) {
            self.onSizeChanged = onSizeChanged
            self.onClosed = onClosed
        }

        func observe(window: NSWindow) {
            guard observedWindow !== window else { return }
            observers.forEach(NotificationCenter.default.removeObserver)
            observedWindow = window
            observers = [
                on(NSWindow.didEndLiveResizeNotification, of: window) { coordinator in
                    guard let window = coordinator.observedWindow else { return }
                    coordinator.onSizeChanged(window.contentLayoutRect.size)
                },
                on(NSWindow.willCloseNotification, of: window) { $0.onClosed() }
            ]
        }

        private func on(
            _ name: Notification.Name,
            of window: NSWindow,
            perform action: @escaping @MainActor (Coordinator) -> Void
        ) -> NSObjectProtocol {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self)
                }
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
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
                    .accessibilityLabel("Previous date window")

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
                    .accessibilityLabel("Open expanded month calendar")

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
                    .accessibilityLabel("Next date window")
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    scrollProxy.scrollTo(activeSlotID, anchor: .center)
                }
            }
            .onDisappear {
                programmaticResetTask?.cancel()
                programmaticResetTask = nil
                manualSnapTask?.cancel()
                manualSnapTask = nil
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

// MARK: - Spacious Fluid Custom Single-Month Calendar (Shared by Importer & Final Photo Library)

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
    public let showEditableRangeInputs: Bool
    public let initialFocusedField: EditableRangeField?
    public let onRequestClose: (() -> Void)?

    public enum EditableRangeField: Hashable, Sendable {
        case start
        case end
    }

    @ViewState private var displayedMonthStart: Date
    @ViewState private var monthTransitionDirection: Int = 1
    @ViewState private var pendingRangeAnchorKey: String? = nil

    // Plain Backspace-editable text buffers for Start & End dates (never auto-overwrite while typing)
    @ViewState private var startText: String = ""
    @ViewState private var endText: String = ""
    @ViewState private var startInvalid: Bool = false
    @ViewState private var endInvalid: Bool = false
    @FocusState private var focusedField: EditableRangeField?

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // Sunday
        return cal
    }()

    private static let monthNames = Calendar(identifier: .gregorian).monthSymbols
    private static let weekdaySymbols = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
    private static let shortMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM yy"
        return f
    }()

    public init(
        mode: Mode,
        photoCountByDayKey: [String: Int],
        appearanceMode: AppAppearanceMode,
        showEditableRangeInputs: Bool = false,
        initialFocusedField: EditableRangeField? = nil,
        onRequestClose: (() -> Void)? = nil
    ) {
        self.mode = mode
        self.photoCountByDayKey = photoCountByDayKey
        self.appearanceMode = appearanceMode
        self.showEditableRangeInputs = showEditableRangeInputs
        self.initialFocusedField = initialFocusedField
        self.onRequestClose = onRequestClose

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
            case .rangeSelection(let start, let end):
                return min(start.wrappedValue, end.wrappedValue)
            }
        }()
        let comps = cal.dateComponents([.year, .month], from: seedDate)
        self._displayedMonthStart = ViewState(initialValue: cal.date(from: comps) ?? Date())

        if case .rangeSelection(let start, let end) = mode {
            let lo = min(start.wrappedValue, end.wrappedValue)
            let hi = max(start.wrappedValue, end.wrappedValue)
            self._startText = ViewState(initialValue: ShootDateRangeFormatter.formatEditableUserDate(lo, calendar: cal))
            self._endText = ViewState(initialValue: ShootDateRangeFormatter.formatEditableUserDate(hi, calendar: cal))
        }
    }

    private var displayedMonthIndex: Int {
        calendar.component(.month, from: displayedMonthStart)
    }

    private var displayedYear: Int {
        calendar.component(.year, from: displayedMonthStart)
    }

    private var selectableYears: [Int] {
        var years = Set<Int>()
        let currentYear = calendar.component(.year, from: Date())
        for y in (currentYear - 10)...(currentYear + 2) {
            years.insert(y)
        }
        years.insert(displayedYear)
        for dayKey in photoCountByDayKey.keys {
            if let y = Int(dayKey.prefix(4)) {
                years.insert(y)
            }
        }
        return years.sorted()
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

        VStack(alignment: .leading, spacing: 12) {
            // Optional plain Backspace-editable Start & End date fields at top of popover
            if showEditableRangeInputs, case .rangeSelection = mode {
                editableRangeInputBar
                Divider().overlay(CullTheme.hairlineBorder)
            }

            // Fluid Month & Year Navigation Header
            HStack(spacing: 8) {
                Button {
                    shiftMonth(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(CullTheme.elevatedSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Previous month")
                .accessibilityLabel("Previous month")

                Spacer()

                HStack(spacing: 4) {
                    // Quick Month dropdown menu
                    Menu {
                        ForEach(1...12, id: \.self) { monthNum in
                            Button(Self.monthNames[monthNum - 1]) {
                                jumpTo(year: displayedYear, month: monthNum)
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(Self.monthNames[max(0, min(11, displayedMonthIndex - 1))])
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(CullTheme.primaryText)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(CullTheme.mutedText)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface.opacity(0.65)))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    // Quick Year dropdown menu
                    Menu {
                        ForEach(selectableYears.reversed(), id: \.self) { yr in
                            Button("\(yr)") {
                                jumpTo(year: yr, month: displayedMonthIndex)
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(String(displayedYear))
                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(CullTheme.primaryText)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(CullTheme.mutedText)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(CullTheme.elevatedSurface.opacity(0.65)))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Spacer()

                Button {
                    shiftMonth(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(CullTheme.elevatedSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Next month")
                .accessibilityLabel("Next month")
            }

            // Quick month jump chips when photos span multiple months
            let months = availableMonths
            if months.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(months, id: \.self) { mDate in
                            let isCurrent = calendar.isDate(mDate, equalTo: displayedMonthStart, toGranularity: .month)
                            Button {
                                navigateToMonth(mDate)
                            } label: {
                                Text(shortMonthLabel(mDate))
                                    .font(.system(size: 10, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(isCurrent ? CullTheme.primaryText : CullTheme.secondaryText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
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
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(CullTheme.mutedText)
                        .frame(maxWidth: .infinity)
                }
            }

            // Spacious calendar week rows (~36pt tall cells, smooth animated month transitions)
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
                                            .frame(height: 30)
                                        }

                                        // Endpoint circle highlight
                                        if isStart || isEnd {
                                            Circle()
                                                .fill(accent)
                                                .frame(width: 30, height: 30)
                                        }

                                        VStack(spacing: 2) {
                                            Text("\(dayNum)")
                                                .font(.system(size: 12, weight: (isStart || isEnd) ? .bold : (shotCount > 0 ? .semibold : .regular), design: .rounded))
                                                .foregroundStyle(
                                                    (isStart || isEnd)
                                                        ? Color.white
                                                        : (shotCount > 0 ? CullTheme.primaryText : CullTheme.mutedText)
                                                )

                                            if shotCount > 0 {
                                                Circle()
                                                    .fill((isStart || isEnd) ? Color.white.opacity(0.92) : photoDotColor)
                                                    .frame(width: 4.5, height: 4.5)
                                            } else {
                                                Color.clear.frame(width: 4.5, height: 4.5)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(shotCount > 0 ? "\(dayKey) · \(shotCount) photo\(shotCount == 1 ? "" : "s")" : dayKey)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                            }
                        }
                    }
                }
            }
            .id(displayedMonthStart)
            .transition(
                .asymmetric(
                    insertion: .move(edge: monthTransitionDirection >= 0 ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: monthTransitionDirection >= 0 ? .leading : .trailing).combined(with: .opacity)
                )
            )
            .clipped()

            Divider().overlay(CullTheme.hairlineBorder)

            // Footer hint & photo indicator legend
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(photoDotColor)
                        .frame(width: 5.5, height: 5.5)
                    Text("Has photos")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.secondaryText)
                }

                Spacer()

                switch mode {
                case .jumpToDate:
                    Text("Click any date to jump")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CullTheme.mutedText)
                case .rangeSelection:
                    Text(pendingRangeAnchorKey != nil ? "Click end date to finish range" : "Click start, then end date")
                        .font(.system(size: 10.5, weight: pendingRangeAnchorKey != nil ? .semibold : .regular))
                        .foregroundStyle(pendingRangeAnchorKey != nil ? accent : CullTheme.mutedText)
                }
            }
        }
        .padding(16)
        .frame(width: 348)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .onAppear {
            if let initialFocusedField, showEditableRangeInputs {
                DispatchQueue.main.async {
                    focusedField = initialFocusedField
                }
            }
        }
        .onChange(of: focusedField) { oldField, newField in
            if oldField == .start && newField != .start {
                commitTypedStartDate()
            }
            if oldField == .end && newField != .end {
                commitTypedEndDate()
            }
        }
    }

    // MARK: - Plain Backspace-Editable Start / End Date Inputs

    private var editableRangeInputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Start Date")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(CullTheme.mutedText)
                    TextField("DD/MM/YYYY", text: $startText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                        .focused($focusedField, equals: .start)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(CullTheme.canvasBackground)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(
                                            startInvalid
                                                ? Color.red.opacity(0.85)
                                                : (focusedField == .start ? CullFlag.keepRAW.badgeColor : CullTheme.hairlineBorder),
                                            lineWidth: startInvalid || focusedField == .start ? 1.25 : 1
                                        )
                                )
                        )
                        .onChange(of: startText) { _, _ in
                            if startInvalid { startInvalid = false }
                        }
                        .onSubmit {
                            commitTypedStartDate()
                            focusedField = .end
                        }
                        .onExitCommand {
                            focusedField = nil
                            onRequestClose?()
                        }
                }

                Text("→")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CullTheme.mutedText)
                    .padding(.top, 14)

                VStack(alignment: .leading, spacing: 3) {
                    Text("End Date")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(CullTheme.mutedText)
                    TextField("DD/MM/YYYY", text: $endText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(CullTheme.primaryText)
                        .focused($focusedField, equals: .end)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(CullTheme.canvasBackground)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(
                                            endInvalid
                                                ? Color.red.opacity(0.85)
                                                : (focusedField == .end ? CullFlag.keepRAW.badgeColor : CullTheme.hairlineBorder),
                                            lineWidth: endInvalid || focusedField == .end ? 1.25 : 1
                                        )
                                )
                        )
                        .onChange(of: endText) { _, _ in
                            if endInvalid { endInvalid = false }
                        }
                        .onSubmit {
                            commitTypedEndDate()
                            focusedField = nil
                        }
                        .onExitCommand {
                            focusedField = nil
                            onRequestClose?()
                        }
                }
            }

            if startInvalid || endInvalid {
                Text("Use DD/MM/YYYY, D/M/YYYY, or YYYY-MM-DD")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.red.opacity(0.88))
            }
        }
    }

    private func commitTypedStartDate() {
        guard case .rangeSelection(let startBinding, let endBinding) = mode else { return }
        guard let parsed = ShootDateRangeFormatter.parseFlexibleUserDate(startText, calendar: calendar) else {
            startInvalid = true
            return
        }
        startInvalid = false
        pendingRangeAnchorKey = nil
        let currentEnd = endBinding.wrappedValue
        if parsed > currentEnd {
            startBinding.wrappedValue = currentEnd
            endBinding.wrappedValue = parsed
            startText = ShootDateRangeFormatter.formatEditableUserDate(currentEnd, calendar: calendar)
            endText = ShootDateRangeFormatter.formatEditableUserDate(parsed, calendar: calendar)
        } else {
            startBinding.wrappedValue = parsed
            startText = ShootDateRangeFormatter.formatEditableUserDate(parsed, calendar: calendar)
        }
        navigateToMonth(parsed)
    }

    private func commitTypedEndDate() {
        guard case .rangeSelection(let startBinding, let endBinding) = mode else { return }
        guard let parsed = ShootDateRangeFormatter.parseFlexibleUserDate(endText, calendar: calendar) else {
            endInvalid = true
            return
        }
        endInvalid = false
        pendingRangeAnchorKey = nil
        let currentStart = startBinding.wrappedValue
        if parsed < currentStart {
            startBinding.wrappedValue = parsed
            endBinding.wrappedValue = currentStart
            startText = ShootDateRangeFormatter.formatEditableUserDate(parsed, calendar: calendar)
            endText = ShootDateRangeFormatter.formatEditableUserDate(currentStart, calendar: calendar)
        } else {
            endBinding.wrappedValue = parsed
            endText = ShootDateRangeFormatter.formatEditableUserDate(parsed, calendar: calendar)
        }
        navigateToMonth(parsed)
    }

    private func handleDayTap(date: Date, dayKey: String) {
        focusedField = nil
        switch mode {
        case .jumpToDate(_, _, let onSelectDayKey):
            onSelectDayKey(dayKey)

        case .rangeSelection(let startBinding, let endBinding):
            startInvalid = false
            endInvalid = false
            if let anchorKey = pendingRangeAnchorKey,
               let anchorDate = ImportGroupingEngine.date(fromDayKey: anchorKey, calendar: calendar) {
                let lo = min(anchorDate, date)
                let hi = max(anchorDate, date)
                startBinding.wrappedValue = lo
                endBinding.wrappedValue = hi
                startText = ShootDateRangeFormatter.formatEditableUserDate(lo, calendar: calendar)
                endText = ShootDateRangeFormatter.formatEditableUserDate(hi, calendar: calendar)
                pendingRangeAnchorKey = nil
            } else {
                pendingRangeAnchorKey = dayKey
                startBinding.wrappedValue = date
                endBinding.wrappedValue = date
                startText = ShootDateRangeFormatter.formatEditableUserDate(date, calendar: calendar)
                endText = ShootDateRangeFormatter.formatEditableUserDate(date, calendar: calendar)
            }
        }
    }

    private func shiftMonth(by delta: Int) {
        monthTransitionDirection = delta >= 0 ? 1 : -1
        if let next = calendar.date(byAdding: .month, value: delta, to: displayedMonthStart) {
            withAnimation(.easeInOut(duration: 0.2)) {
                displayedMonthStart = next
            }
        }
    }

    private func jumpTo(year: Int, month: Int) {
        guard let target = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else {
            return
        }
        navigateToMonth(target)
    }

    private func navigateToMonth(_ date: Date) {
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard let targetStart = calendar.date(from: comps) else { return }
        monthTransitionDirection = targetStart >= displayedMonthStart ? 1 : -1
        withAnimation(.easeInOut(duration: 0.2)) {
            displayedMonthStart = targetStart
        }
    }

    private func shortMonthLabel(_ date: Date) -> String {
        Self.shortMonthFormatter.string(from: date)
    }
}

// MARK: - Shared Editable Date Range Control (Plain Backspace-Editable Fields + Fluid Calendar Popover)

/// Replaces native macOS `DatePicker` controls everywhere (Final Library toolbar & Importer Date Range mode).
/// Displays two plain Backspace-editable date fields (`DD/MM/YYYY`, `D/M/YYYY`, or `YYYY-MM-DD`) paired with a
/// fluid custom single-calendar popover. Clicking either field or the calendar icon opens the calendar popover
/// cleanly without trapping keyboard focus after closing.
public struct EditableDateRangeControl: View {
    @Binding public var startDate: Date
    @Binding public var endDate: Date
    public let photoCountByDayKey: [String: Int]
    public let appearanceMode: AppAppearanceMode

    @ViewState private var showPopover: Bool = false
    @ViewState private var popoverFocusField: PhotoMonthCalendarView.EditableRangeField? = nil

    public init(
        startDate: Binding<Date>,
        endDate: Binding<Date>,
        photoCountByDayKey: [String: Int],
        appearanceMode: AppAppearanceMode
    ) {
        self._startDate = startDate
        self._endDate = endDate
        self.photoCountByDayKey = photoCountByDayKey
        self.appearanceMode = appearanceMode
    }

    private var formattedStart: String {
        ShootDateRangeFormatter.formatEditableUserDate(min(startDate, endDate))
    }

    private var formattedEnd: String {
        ShootDateRangeFormatter.formatEditableUserDate(max(startDate, endDate))
    }

    public var body: some View {
        HStack(spacing: 4) {
            Button {
                popoverFocusField = nil
                showPopover.toggle()
            } label: {
                Image(systemName: "calendar")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CullFlag.keepRAW.badgeColor)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Open custom date range calendar")
            .accessibilityLabel("Open custom date range calendar")

            Button {
                popoverFocusField = .start
                showPopover = true
            } label: {
                Text(formattedStart)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(CullTheme.elevatedSurface.opacity(0.85))
                    )
            }
            .buttonStyle(.plain)
            .help("Click to type start date or pick from calendar")

            Text("→")
                .font(.system(size: 10.5))
                .foregroundStyle(CullTheme.mutedText)

            Button {
                popoverFocusField = .end
                showPopover = true
            } label: {
                Text(formattedEnd)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(CullTheme.primaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(CullTheme.elevatedSurface.opacity(0.85))
                    )
            }
            .buttonStyle(.plain)
            .help("Click to type end date or pick from calendar")
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(CullTheme.canvasBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(showPopover ? CullFlag.keepRAW.badgeColor : CullTheme.hairlineBorder, lineWidth: 1)
                )
        )
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            PhotoMonthCalendarView(
                mode: .rangeSelection(
                    startDate: $startDate,
                    endDate: $endDate
                ),
                photoCountByDayKey: photoCountByDayKey,
                appearanceMode: appearanceMode,
                showEditableRangeInputs: true,
                initialFocusedField: popoverFocusField,
                onRequestClose: {
                    showPopover = false
                }
            )
        }
        .onChange(of: showPopover) { _, isOpen in
            if !isOpen {
                popoverFocusField = nil
                NSApp?.keyWindow?.makeFirstResponder(nil)
            }
        }
    }
}
