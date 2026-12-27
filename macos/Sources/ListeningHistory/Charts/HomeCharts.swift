import AppKit

// MARK: - Home Activity Series Model

enum HomeActivityGranularity: String, Sendable, Equatable {
    case day
    case week
    case month
    case year

    var title: String {
        switch self {
        case .day: return "Daily"
        case .week: return "Weekly"
        case .month: return "Monthly"
        case .year: return "Yearly"
        }
    }
}

struct HomeActivityBucket: Sendable, Equatable {
    let key: String
    let isoStart: String
    let isoEnd: String
    let startDayNumber: Int
    let endDayNumber: Int
    let shortLabel: String
    let tooltipLabel: String
    let milliseconds: Int64
    /// Trustworthy Daily Tracks plays for the full bucket, or nil when any day lacks coverage.
    let plays: Int64?
    let topArtist: String?
    let isGap: Bool

    var minutes: Double { Double(milliseconds) / 60_000.0 }
}

struct HomeActivitySeries: Sendable, Equatable {
    let granularity: HomeActivityGranularity
    let buckets: [HomeActivityBucket]
    let spanLabel: String
    let trimmedNote: String?
    let canTrimLeading: Bool
    let maxMilliseconds: Int64
    let yAxisMaxMinutes: Double
    let yAxisStepMinutes: Double
    let usesHoursAxis: Bool
    let firstDateLabel: String
    let lastDateLabel: String
    let hasGaps: Bool
    let hasAnyListening: Bool

    static let empty = HomeActivitySeries(
        granularity: .day,
        buckets: [],
        spanLabel: "",
        trimmedNote: nil,
        canTrimLeading: false,
        maxMilliseconds: 0,
        yAxisMaxMinutes: 60,
        yAxisStepMinutes: 20,
        usesHoursAxis: false,
        firstDateLabel: "",
        lastDateLabel: "",
        hasGaps: false,
        hasAnyListening: false
    )
}

enum HomeActivitySeriesBuilder {
    static func granularity(for snapshot: DashboardSnapshot, period: ListeningPeriod?) -> HomeActivityGranularity {
        if let period {
            switch period.kind {
            case .month: return .day
            case .year: return .week
            case .era:
                if snapshot.dayCount <= 120 { return .day }
                if snapshot.dayCount <= 400 { return .week }
                return snapshot.dayCount <= 1826 ? .month : .year
            }
        }
        if snapshot.dayCount <= 120 { return .day }
        if snapshot.dayCount <= 400 { return .week }
        return snapshot.dayCount <= 1826 ? .month : .year
    }

    static func build(
        snapshot: DashboardSnapshot,
        period: ListeningPeriod?,
        trimLeadingSparse: Bool = true,
        dailyActivity: [ListeningDayActivity]? = nil
    ) -> HomeActivitySeries {
        let series: [DailyPoint]
        if let dailyActivity {
            let startDay = snapshot.windowStartDayNumber
            series = dailyActivity.enumerated().map { offset, day in
                let dayNum = startDay + offset
                let civil = CivilDate.fromDayNumber(dayNum)
                let ms = max(0, day.milliseconds ?? 0)
                return DailyPoint(
                    isoDay: day.date,
                    shortLabel: civil.shortMonthDay,
                    weekdayLabel: CivilDate.weekdayNames[civil.weekdayIndex],
                    tooltipLabel: civil.tooltipLabel,
                    milliseconds: ms,
                    minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                    topArtist: nil,
                    topArtistMilliseconds: 0,
                    topArtistMinutes: 0,
                    artistCount: 0,
                    hasUnknownArtist: false
                )
            }
        } else {
            series = snapshot.dailySeries
        }
        guard !series.isEmpty else { return .empty }

        let gran = granularity(for: snapshot, period: period)
        let startDay = snapshot.windowStartDayNumber
        let endDay = snapshot.endDayNumber
        let startCivil = CivilDate.fromDayNumber(startDay)
        let endCivil = CivilDate.fromDayNumber(endDay)
        let spansMultipleYears = startCivil.year != endCivil.year
        let playsByOffset: [Int64?]? = dailyActivity?.map(\.plays)
        func playsForDays(_ start: Int, _ end: Int) -> Int64? {
            guard let playsByOffset else { return nil }
            var total: Int64 = 0
            for day in start...end {
                let offset = day - startDay
                guard playsByOffset.indices.contains(offset), let value = playsByOffset[offset] else { return nil }
                total = SafeMath.saturatingAdd(total, value)
            }
            return total
        }

        let rawBuckets: [HomeActivityBucket]
        switch gran {
        case .day:
            rawBuckets = series.enumerated().map { offset, pt in
                let dayNum = startDay + offset
                let civil = CivilDate.fromDayNumber(dayNum)
                return HomeActivityBucket(
                    key: pt.isoDay,
                    isoStart: pt.isoDay,
                    isoEnd: pt.isoDay,
                    startDayNumber: dayNum,
                    endDayNumber: dayNum,
                    shortLabel: civil.shortMonthDay,
                    tooltipLabel: pt.tooltipLabel,
                    milliseconds: pt.milliseconds,
                    plays: playsForDays(dayNum, dayNum),
                    topArtist: pt.topArtist,
                    isGap: pt.milliseconds <= 0
                )
            }

        case .week:
            rawBuckets = buildWeeklyBuckets(series: series, startDay: startDay, spansMultipleYears: spansMultipleYears, plays: playsForDays)

        case .month:
            rawBuckets = buildCalendarBuckets(
                series: series,
                startDay: startDay,
                keyForDate: { String(format: "%04d-%02d", $0.year, $0.month) },
                shortLabelForDate: { civil in
                    let month = CivilDate.monthNames[civil.month - 1]
                    return spansMultipleYears
                        ? "\(month) ’\(String(format: "%02d", civil.year % 100))"
                        : month
                },
                plays: playsForDays
            )

        case .year:
            rawBuckets = buildCalendarBuckets(
                series: series,
                startDay: startDay,
                keyForDate: { String(format: "%04d", $0.year) },
                shortLabelForDate: { String(format: "%04d", $0.year) },
                plays: playsForDays
            )
        }

        // Detect sparse leading years/months (< 1% of total) so multi-year All Time
        // views don't waste half the plot on empty history.
        let trimStart = leadingSparseTrimIndex(buckets: rawBuckets, granularity: gran)
        let canTrim = trimStart > 0
        let activeTrim = canTrim && trimLeadingSparse
        let buckets = activeTrim ? Array(rawBuckets.dropFirst(trimStart)) : rawBuckets

        let trimmedNote: String? = {
            guard canTrim else { return nil }
            let earlierActive = rawBuckets.prefix(trimStart).filter { !$0.isGap }
            if earlierActive.isEmpty {
                return activeTrim ? "Empty earlier span trimmed" : nil
            }
            if gran == .year {
                let labels = earlierActive.map(\.shortLabel)
                let joined = labels.count <= 3 ? labels.joined(separator: ", ") : "\(labels.count) years"
                return activeTrim ? "Earlier: \(joined)" : nil
            }
            return activeTrim ? "Earlier: \(earlierActive.count) quiet \(earlierActive.count == 1 ? "period" : "periods")" : nil
        }()

        let effStart = buckets.first.map { CivilDate.fromDayNumber($0.startDayNumber) } ?? startCivil
        let effEnd = buckets.last.map { CivilDate.fromDayNumber($0.endDayNumber) } ?? endCivil
        let effSpanLabel = activeTrim ? TimeRange.rangeLabel(start: effStart, end: effEnd) : snapshot.dateSpanLabel
        let maxMs = buckets.map(\.milliseconds).max() ?? 0
        let maxMins = max(0, Double(maxMs) / 60_000.0)
        let (yMax, yStep, useHours) = niceYAxis(maxMinutes: maxMins)
        let firstLabel = formatEdgeDate(effStart, includeYear: effStart.year != effEnd.year && gran != .year, granularity: gran)
        let lastLabel = formatEdgeDate(effEnd, includeYear: effStart.year != effEnd.year && gran != .year, granularity: gran)

        return HomeActivitySeries(
            granularity: gran,
            buckets: buckets,
            spanLabel: effSpanLabel,
            trimmedNote: trimmedNote,
            canTrimLeading: canTrim,
            maxMilliseconds: maxMs,
            yAxisMaxMinutes: yMax,
            yAxisStepMinutes: yStep,
            usesHoursAxis: useHours,
            firstDateLabel: firstLabel,
            lastDateLabel: lastLabel,
            hasGaps: buckets.contains(where: \.isGap),
            hasAnyListening: maxMs > 0
        )
    }

    private static func leadingSparseTrimIndex(
        buckets: [HomeActivityBucket],
        granularity: HomeActivityGranularity
    ) -> Int {
        guard granularity == .year || granularity == .month, buckets.count >= 5 else { return 0 }
        let total = buckets.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
        guard total > 0 else { return 0 }
        let threshold = Double(total) * 0.015
        let maxTrim = buckets.count - 3
        var cumulative: Double = 0
        var lastTrim = 0
        for i in 0..<maxTrim {
            cumulative += Double(buckets[i].milliseconds)
            if cumulative <= threshold {
                // Only trim when we actually gain meaningful horizontal room (at least 2 buckets).
                lastTrim = i + 1
            } else {
                break
            }
        }
        return lastTrim >= 2 ? lastTrim : 0
    }

    private static func formatEdgeDate(
        _ civil: CivilDate,
        includeYear: Bool,
        granularity: HomeActivityGranularity
    ) -> String {
        switch granularity {
        case .year:
            return String(civil.year)
        case .month:
            let month = CivilDate.monthNames[civil.month - 1]
            return includeYear ? "\(month) ’\(String(format: "%02d", civil.year % 100))" : month
        case .day, .week:
            return includeYear ? civil.monthDayYear : civil.shortMonthDay
        }
    }

    private static func buildWeeklyBuckets(
        series: [DailyPoint],
        startDay: Int,
        spansMultipleYears: Bool,
        plays: (Int, Int) -> Int64?
    ) -> [HomeActivityBucket] {
        struct Accumulator {
            let key: String
            let startDay: Int
            var endDay: Int
            var ms: Int64 = 0
            var bestArtist: String?
            var bestArtistMs: Int64 = 0
        }
        var groups: [Accumulator] = []
        groups.reserveCapacity(series.count / 7 + 2)

        for (offset, pt) in series.enumerated() {
            let dayNum = startDay + offset
            let mondayOffset = ((dayNum + 3) % 7 + 7) % 7 // 0 = Mon .. 6 = Sun
            let weekMonday = dayNum - mondayOffset
            let weekKey = "w:\(weekMonday)"

            if var last = groups.last, last.key == weekKey {
                last.endDay = dayNum
                last.ms = SafeMath.saturatingAdd(last.ms, pt.milliseconds)
                if let artist = pt.topArtist, pt.topArtistMilliseconds > last.bestArtistMs {
                    last.bestArtist = artist
                    last.bestArtistMs = pt.topArtistMilliseconds
                }
                groups[groups.count - 1] = last
            } else {
                var acc = Accumulator(key: weekKey, startDay: dayNum, endDay: dayNum)
                acc.ms = pt.milliseconds
                acc.bestArtist = pt.topArtist
                acc.bestArtistMs = pt.topArtistMilliseconds
                groups.append(acc)
            }
        }

        return groups.map { acc in
            let sCivil = CivilDate.fromDayNumber(acc.startDay)
            let eCivil = CivilDate.fromDayNumber(acc.endDay)
            let short = spansMultipleYears
                ? "\(CivilDate.monthNames[sCivil.month - 1]) ’\(String(format: "%02d", sCivil.year % 100))"
                : sCivil.shortMonthDay
            return HomeActivityBucket(
                key: acc.key,
                isoStart: sCivil.isoString,
                isoEnd: eCivil.isoString,
                startDayNumber: acc.startDay,
                endDayNumber: acc.endDay,
                shortLabel: short,
                tooltipLabel: TimeRange.rangeLabel(start: sCivil, end: eCivil),
                milliseconds: acc.ms,
                plays: plays(acc.startDay, acc.endDay),
                topArtist: acc.bestArtist,
                isGap: acc.ms <= 0
            )
        }
    }

    private static func buildCalendarBuckets(
        series: [DailyPoint],
        startDay: Int,
        keyForDate: (CivilDate) -> String,
        shortLabelForDate: (CivilDate) -> String,
        plays: (Int, Int) -> Int64?
    ) -> [HomeActivityBucket] {
        struct Accumulator {
            let key: String
            let startDay: Int
            var endDay: Int
            let startCivil: CivilDate
            var endCivil: CivilDate
            var ms: Int64 = 0
            var bestArtist: String?
            var bestArtistMs: Int64 = 0
        }
        var groups: [Accumulator] = []

        for (offset, pt) in series.enumerated() {
            let dayNum = startDay + offset
            let civil = CivilDate.fromDayNumber(dayNum)
            let key = keyForDate(civil)

            if var last = groups.last, last.key == key {
                last.endDay = dayNum
                last.endCivil = civil
                last.ms = SafeMath.saturatingAdd(last.ms, pt.milliseconds)
                if let artist = pt.topArtist, pt.topArtistMilliseconds > last.bestArtistMs {
                    last.bestArtist = artist
                    last.bestArtistMs = pt.topArtistMilliseconds
                }
                groups[groups.count - 1] = last
            } else {
                var acc = Accumulator(key: key, startDay: dayNum, endDay: dayNum, startCivil: civil, endCivil: civil)
                acc.ms = pt.milliseconds
                acc.bestArtist = pt.topArtist
                acc.bestArtistMs = pt.topArtistMilliseconds
                groups.append(acc)
            }
        }

        return groups.map { acc in
            HomeActivityBucket(
                key: acc.key,
                isoStart: acc.startCivil.isoString,
                isoEnd: acc.endCivil.isoString,
                startDayNumber: acc.startDay,
                endDayNumber: acc.endDay,
                shortLabel: shortLabelForDate(acc.startCivil),
                tooltipLabel: TimeRange.rangeLabel(start: acc.startCivil, end: acc.endCivil),
                milliseconds: acc.ms,
                plays: plays(acc.startDay, acc.endDay),
                topArtist: acc.bestArtist,
                isGap: acc.ms <= 0
            )
        }
    }

    /// Chooses clean sparse ticks matching human duration scales (minutes for
    /// shorter scales, hours for longer weekly/monthly/yearly totals).
    static func niceYAxis(maxMinutes: Double) -> (upper: Double, step: Double, usesHours: Bool) {
        if maxMinutes <= 300 {
            let raw = max(maxMinutes * 1.12, 20)
            let step: Double
            if raw <= 40 { step = 10 }
            else if raw <= 100 { step = 20 }
            else if raw <= 200 { step = 40 }
            else if raw <= 280 { step = 50 }
            else { step = 60 }
            let upper = (raw / step).rounded(.up) * step
            return (upper, step, false)
        }
        let maxHours = maxMinutes / 60.0
        let rawHours = max(maxHours * 1.12, 1.0)
        let candidateSteps: [Double] = [1, 2, 3, 5, 10, 15, 20, 25, 50, 100, 150, 200, 250, 500, 1000]
        let stepHours = candidateSteps.first(where: { rawHours / $0 <= 5.0 }) ?? max(1, (rawHours / 4.0).rounded(.up))
        let upperHours = (rawHours / stepHours).rounded(.up) * stepHours
        return (upperHours * 60.0, stepHours * 60.0, true)
    }
}

// MARK: - Listening Activity Line + Area Chart (Native AppKit, Zero Scroll)

@MainActor
final class HomeActivityChartView: NSView {
    var onSelectBucket: ((HomeActivityBucket) -> Void)?
    var onOpenCalendar: (() -> Void)?
    var onToggleTrim: (() -> Void)?

    private(set) var series: HomeActivitySeries = .empty
    private(set) var presentation: HomeChartPresentation = .empty
    private var inputSeries: HomeActivitySeries = .empty
    private var activeIndex: Int?
    private var hoveredIndex: Int?
    private var selectedKey: String?
    private var trackingArea: NSTrackingArea?
    private var isKeyboardFocused = false
    private let calendarButton = HomeLinkButton(title: "Calendar", target: nil, action: nil)
    private let trimButton = HomeLinkButton(title: "Show all", target: nil, action: nil)
    private let tooltip = HomeGlassTooltipView()
    private let loadingWell = ObsidianLoadingWellView(pattern: .activityChart, accessibilityLabel: "Loading listening activity")
    private var isLoading = false
    var environmentOverride: HomeInteractionEnvironment?
    private var interactionEnvironment: HomeInteractionEnvironment { environmentOverride ?? .current }

    private let plotInsets = NSEdgeInsets(top: 10, left: 48, bottom: 24, right: 12)
    private let headerHeight: CGFloat = 38

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening activity chart")
        setAccessibilityHelp("Use Left and Right arrow keys to inspect periods, and Return to open in Calendar.")

        calendarButton.isBordered = false
        calendarButton.font = FontSupport.system(size: 12, weight: .medium)
        calendarButton.contentTintColor = Theme.raspberryDeep
        calendarButton.imagePosition = .imageTrailing
        calendarButton.imageHugsTitle = true
        calendarButton.focusRingType = .exterior
        if let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold)) {
            chevron.isTemplate = true
            calendarButton.image = chevron
        }
        calendarButton.target = self
        calendarButton.action = #selector(calendarPressed)
        calendarButton.setAccessibilityLabel("Open Calendar")
        calendarButton.translatesAutoresizingMaskIntoConstraints = false

        trimButton.isBordered = false
        trimButton.font = FontSupport.system(size: 11.5, weight: .medium)
        trimButton.contentTintColor = Theme.textSecondary
        trimButton.focusRingType = .exterior
        trimButton.target = self
        trimButton.action = #selector(trimPressed)
        trimButton.isHidden = true
        trimButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(trimButton)
        addSubview(calendarButton)
        loadingWell.isHidden = true
        addSubview(loadingWell)
        addSubview(tooltip)
        NSLayoutConstraint.activate([
            calendarButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            calendarButton.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            trimButton.trailingAnchor.constraint(equalTo: calendarButton.leadingAnchor, constant: -14),
            trimButton.centerYAnchor.constraint(equalTo: calendarButton.centerYAnchor)
        ])
    }

    @objc private func calendarPressed() { onOpenCalendar?() }
    @objc private func trimPressed() { onToggleTrim?() }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        if activeIndex == nil, !series.buckets.isEmpty {
            activeIndex = series.buckets.lastIndex(where: { !$0.isGap }) ?? (series.buckets.count - 1)
        }
        announceActiveBucket()
        syncTooltip()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        syncTooltip()
        needsDisplay = true
        return true
    }

    override func layout() {
        super.layout()
        loadingWell.frame = plotRect()
        loadingWell.needsLayout = true
        if presentation.width != plotRect().width { rebuildPresentation() }
        syncTooltip()
    }

    private func rebuildPresentation() {
        let labelFont = FontSupport.system(size: 10.5, weight: .regular)
        let input = inputSeries
        presentation = HomeChartPresentation.make(
            series: input,
            plotWidth: plotRect().width,
            measureLabel: { (($0 as NSString).size(withAttributes: [.font: labelFont])).width }
        )
        let buckets = presentation.buckets
        let maxMs = buckets.map(\.milliseconds).max() ?? 0
        let grouped = presentation.sourceIndices.contains { $0.count > 1 }
        let (yMax, yStep, hours) = grouped
            ? HomeActivitySeriesBuilder.niceYAxis(maxMinutes: max(0, Double(maxMs) / 60_000))
            : (input.yAxisMaxMinutes, input.yAxisStepMinutes, input.usesHoursAxis)
        series = HomeActivitySeries(
            granularity: displayGranularity, buckets: buckets, spanLabel: input.spanLabel,
            trimmedNote: input.trimmedNote, canTrimLeading: input.canTrimLeading,
            maxMilliseconds: grouped ? maxMs : input.maxMilliseconds,
            yAxisMaxMinutes: yMax, yAxisStepMinutes: yStep, usesHoursAxis: hours,
            firstDateLabel: input.firstDateLabel, lastDateLabel: input.lastDateLabel,
            hasGaps: buckets.contains(where: \.isGap), hasAnyListening: input.hasAnyListening
        )
        if let active = activeIndex, !buckets.indices.contains(active) { activeIndex = nil }
        if let hovered = hoveredIndex, !buckets.indices.contains(hovered) { hoveredIndex = nil }
    }

    private var displayGranularity: HomeActivityGranularity {
        switch presentation.resolution {
        case .single, .daily: return .day
        case .weekly: return .week
        case .monthly: return .month
        case .yearly: return .year
        }
    }

    func update(series next: HomeActivitySeries, selectedArtist: String?, selectedKey: String? = nil, loading: Bool = false) {
        self.selectedKey = selectedKey
        let changed = self.inputSeries != next
        self.inputSeries = next
        rebuildPresentation()
        let shouldShowLoading = loading && next.buckets.isEmpty
        if shouldShowLoading != isLoading || loadingWell.isHidden == shouldShowLoading {
            isLoading = shouldShowLoading
            loadingWell.isHidden = !shouldShowLoading
            loadingWell.setLoading(shouldShowLoading)
            if shouldShowLoading {
                loadingWell.frame = plotRect()
                loadingWell.needsLayout = true
                tooltip.hide()
                hoveredIndex = nil
            }
        }
        let artistNote = selectedArtist.map { " for \($0)" } ?? ""
        setAccessibilityLabel("Listening activity\(artistNote), \(presentation.resolution.title.lowercased())")
        if changed && !shouldShowLoading {
            revealChartUpdate()
        }
        updateAccessibilityValue()
        syncTooltip()
        needsDisplay = true
    }

    func refreshAppearance() {
        syncTooltip()
        needsDisplay = true
    }

    // MARK: - Geometry

    private func plotRect() -> NSRect {
        let top = headerHeight + plotInsets.top
        let height = max(40, bounds.height - top - plotInsets.bottom)
        let width = max(40, bounds.width - plotInsets.left - plotInsets.right)
        return NSRect(x: plotInsets.left, y: top, width: width, height: height)
    }

    private func xPosition(for index: Int, in plot: NSRect) -> CGFloat {
        guard let layout = presentation.layout(for: index), layout.isVisible else { return plot.midX }
        return plot.minX + layout.centerX
    }

    private func yPosition(for minutes: Double, in plot: NSRect) -> CGFloat {
        let upper = max(series.yAxisMaxMinutes, 1)
        let clamped = max(0, min(1, minutes / upper))
        return plot.maxY - CGFloat(clamped) * plot.height
    }

    private func nearestBucketIndex(at point: NSPoint) -> Int? {
        let plot = plotRect()
        guard !series.buckets.isEmpty, plot.insetBy(dx: -8, dy: -6).contains(point) else { return nil }
        return presentation.bucketIndex(atX: point.x - plot.minX)
    }

    // MARK: - Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HomeHoverTracker.refresh(
            on: self,
            replacing: &trackingArea,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
        if !inside && hoveredIndex != nil {
            clearHover()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil); clearHover() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window) }
    }

    @objc private func windowResignedKey() { clearHover(); tooltip.hide() }
    override func viewDidHide() { super.viewDidHide(); clearHover() }

    var suspendHover = false

    var isLoadingForTesting: Bool { isLoading }
    var loadingViewForTesting: ObsidianLoadingWellView { loadingWell }
    var hoveredIndexForTesting: Int? { hoveredIndex }
    var tooltipViewForTesting: HomeGlassTooltipView { tooltip }
    func plotRectForTesting() -> NSRect { plotRect() }
    func bucketPointForTesting(_ index: Int) -> NSPoint? {
        guard series.buckets.indices.contains(index),
              let layout = presentation.layout(for: index), layout.isVisible else { return nil }
        let plot = plotRect(), bucket = series.buckets[index]
        return NSPoint(x: xPosition(for: index, in: plot), y: bucket.isGap ? plot.maxY : yPosition(for: bucket.minutes, in: plot))
    }

    func clearHover() {
        if hoveredIndex != nil { hoveredIndex = nil; updateAccessibilityValue(); needsDisplay = true }
        tooltip.hide()
        if isKeyboardFocused { syncTooltip() }
    }

    private func syncTooltip() {
        guard let idx = hoveredIndex ?? (isKeyboardFocused ? activeIndex : nil), series.buckets.indices.contains(idx) else { tooltip.hide(); return }
        let plot = plotRect()
        guard plot.width > 20, plot.height > 20 else { tooltip.hide(); return }
        let bucket = series.buckets[idx]
        let duration = bucket.isGap ? "No records" : FormatSupport.formatDuration(milliseconds: bucket.milliseconds)
        var parts: [String] = []
        if !bucket.isGap, let artist = bucket.topArtist { parts.append("Top: \(artist)") }
        if let plays = bucket.plays { parts.append(HomeInteraction.playsLabel(plays)) }
        let size = tooltip.update(primary: "\(bucket.tooltipLabel) · \(duration)", secondary: parts.isEmpty ? nil : parts.joined(separator: " · "), maxWidth: plot.width - 4, environment: interactionEnvironment)
        let dotX = xPosition(for: idx, in: plot)
        let dotY = bucket.isGap ? plot.maxY : yPosition(for: bucket.minutes, in: plot)
        let halo = CGRect(x: dotX - 6, y: dotY - 6, width: 12, height: 12)
        tooltip.frame = HomeTooltipPlacement.frame(cell: halo, pointer: CGPoint(x: dotX, y: dotY), size: size, bounds: plot, clearance: HomeInteractionMetrics.activityTooltipClearance)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !suspendHover else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let hit = nearestBucketIndex(at: pt)
        if hit != hoveredIndex || isKeyboardFocused {
            hoveredIndex = hit
            isKeyboardFocused = false
            updateAccessibilityValue()
            syncTooltip()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let index = nearestBucketIndex(at: pt), series.buckets.indices.contains(index) else { return }
        activeIndex = index
        let bucket = series.buckets[index]
        onSelectBucket?(bucket)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let count = series.buckets.count
        guard count > 0 else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123: // Left
            isKeyboardFocused = true
            hoveredIndex = nil
            let current = activeIndex ?? count - 1
            activeIndex = max(0, current - 1)
            announceActiveBucket()
            syncTooltip()
            needsDisplay = true
        case 124: // Right
            isKeyboardFocused = true
            hoveredIndex = nil
            let current = activeIndex ?? 0
            activeIndex = min(count - 1, current + 1)
            announceActiveBucket()
            syncTooltip()
            needsDisplay = true
        case 115: // Home
            isKeyboardFocused = true
            hoveredIndex = nil
            activeIndex = 0
            announceActiveBucket()
            syncTooltip()
            needsDisplay = true
        case 119: // End
            isKeyboardFocused = true
            hoveredIndex = nil
            activeIndex = count - 1
            announceActiveBucket()
            syncTooltip()
            needsDisplay = true
        case 36, 49: // Return / Space
            if let activeIndex, series.buckets.indices.contains(activeIndex) {
                onSelectBucket?(series.buckets[activeIndex])
            }
        case 53: // Escape
            activeIndex = nil
            hoveredIndex = nil
            syncTooltip()
            window?.makeFirstResponder(nil)
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    override func resetCursorRects() {
        if !isLoading && !series.buckets.isEmpty && series.hasAnyListening {
            addCursorRect(plotRect(), cursor: .pointingHand)
        }
    }

    private func updateAccessibilityValue() {
        if isLoading {
            setAccessibilityValue("Loading listening activity")
            return
        }
        if let idx = hoveredIndex ?? (isKeyboardFocused ? activeIndex : nil),
           series.buckets.indices.contains(idx) {
            let b = series.buckets[idx]
            let duration = b.isGap ? "No recorded listening" : FormatSupport.formatDuration(milliseconds: b.milliseconds)
            setAccessibilityValue("\(b.tooltipLabel): \(duration)")
        } else {
            let total = series.buckets.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
            setAccessibilityValue("\(series.spanLabel), \(FormatSupport.formatDuration(milliseconds: total)) total")
        }
    }

    private func announceActiveBucket() {
        updateAccessibilityValue()
        guard let idx = activeIndex, series.buckets.indices.contains(idx) else { return }
        NSAccessibility.post(
            element: self,
            notification: .valueChanged
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 80, bounds.height > 80,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        drawHeader()
        let plot = plotRect()

        if isLoading {
            return
        }

        guard !series.buckets.isEmpty else {
            drawCenteredEmptyMessage("No listening activity in this period", in: plot)
            return
        }

        drawAxesAndGrid(in: plot, context: ctx)

        if !series.hasAnyListening {
            drawCenteredEmptyMessage("No recorded listening in this period", in: plot)
            return
        }

        // Quiet dashed horizontal average reference line over observed buckets.
        // Label lives in the header subtitle so it never collides with the line or hover pill.
        let observedMinutes = series.buckets.compactMap { $0.isGap ? nil : $0.minutes }
        if observedMinutes.count >= 2 {
            let avgMinutes = observedMinutes.reduce(0, +) / Double(observedMinutes.count)
            let avgY = yPosition(for: avgMinutes, in: plot)
            if avgY >= plot.minY + 8 && avgY <= plot.maxY - 6 {
                ctx.saveGState()
                ctx.setStrokeColor(resolvedCGColor(Theme.textTertiary.withAlphaComponent(0.32)))
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.move(to: CGPoint(x: plot.minX, y: avgY))
                ctx.addLine(to: CGPoint(x: plot.maxX, y: avgY))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        let inspected = hoveredIndex ?? (isKeyboardFocused ? activeIndex : nil)
        let selectedIndex = selectedKey.flatMap { key in series.buckets.firstIndex(where: { $0.key == key }) }

        // Presentation segments break at gaps and uncovered dates without inventing buckets.
        var gapPoints: [CGPoint] = []
        for layout in presentation.layouts where layout.isVisible {
            if series.buckets[layout.index].isGap {
                gapPoints.append(CGPoint(x: plot.minX + layout.centerX, y: plot.maxY))
            }
        }
        let segments: [[(index: Int, point: CGPoint)]] = presentation.segments.map { segment in
            segment.compactMap { index in
                guard let layout = presentation.layout(for: index) else { return nil }
                let bucket = series.buckets[index]
                return (index, CGPoint(x: plot.minX + layout.centerX, y: yPosition(for: bucket.minutes, in: plot)))
            }
        }

        let accent = Theme.raspberry
        let accentCG = resolvedCGColor(accent)

        // Subtle fading area fill under each contiguous segment.
        for seg in segments where seg.count >= 2 {
            let areaPath = CGMutablePath()
            areaPath.move(to: CGPoint(x: seg[0].point.x, y: plot.maxY))
            for item in seg {
                areaPath.addLine(to: item.point)
            }
            areaPath.addLine(to: CGPoint(x: seg[seg.count - 1].point.x, y: plot.maxY))
            areaPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(areaPath)
            ctx.clip()
            let colors = [
                resolvedCGColor(accent.withAlphaComponent(0.24)),
                resolvedCGColor(accent.withAlphaComponent(0.02))
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: plot.minY),
                    end: CGPoint(x: 0, y: plot.maxY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // Thin straight-segment line.
        ctx.saveGState()
        ctx.setStrokeColor(accentCG)
        ctx.setLineWidth(1.75)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        for seg in segments {
            if seg.count >= 2 {
                ctx.move(to: seg[0].point)
                for item in seg.dropFirst() {
                    ctx.addLine(to: item.point)
                }
                ctx.strokePath()
            } else if let solo = seg.first {
                // Single isolated observed day surrounded by gaps: subtle vertical stem so it reads clearly.
                ctx.setStrokeColor(resolvedCGColor(accent.withAlphaComponent(0.45)))
                ctx.setLineWidth(1.25)
                ctx.move(to: CGPoint(x: solo.point.x, y: plot.maxY))
                ctx.addLine(to: solo.point)
                ctx.strokePath()
                ctx.setStrokeColor(accentCG)
                ctx.setLineWidth(1.75)
            }
        }
        ctx.restoreGState()

        // Localized brighter red curve around the inspected point, feathered within ~26pt.
        if let active = inspected, series.buckets.indices.contains(active), !series.buckets[active].isGap,
           let seg = segments.first(where: { $0.contains(where: { $0.index == active }) }), seg.count >= 2 {
            let activeX = xPosition(for: active, in: plot)
            let local = CGMutablePath()
            local.move(to: seg[0].point)
            for item in seg.dropFirst() { local.addLine(to: item.point) }
            let bright = accent.blended(withFraction: 0.16, of: .white) ?? accent
            let radius = HomeInteractionMetrics.activityFeatherRadius
            let bands = HomeInteractionMetrics.activityFeatherBands
            ctx.saveGState()
            ctx.setStrokeColor(resolvedCGColor(bright))
            ctx.setLineWidth(2.6)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            for step in 1...bands {
                let r = radius * CGFloat(step) / CGFloat(bands)
                ctx.saveGState()
                ctx.clip(to: CGRect(x: activeX - r, y: plot.minY - 4, width: r * 2, height: plot.height + 8))
                ctx.addPath(local)
                ctx.setAlpha(HomeInteractionMetrics.activityFeatherAlpha)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // Mark empty gap buckets cleanly on baseline so gaps are distinct from continuous listening.
        if !gapPoints.isEmpty {
            let dotRadius: CGFloat = series.buckets.count <= 62 ? 2.0 : 1.25
            ctx.saveGState()
            ctx.setFillColor(resolvedCGColor(Theme.borderStrong.withAlphaComponent(0.65)))
            for gp in gapPoints {
                ctx.fillEllipse(in: CGRect(x: gp.x - dotRadius, y: gp.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
            }
            ctx.restoreGState()
        }

        // Hairline guide snapped to the nearest bucket, not the raw pointer x.
        if let active = inspected, series.buckets.indices.contains(active) {
            let x = xPosition(for: active, in: plot)
            ctx.saveGState()
            ctx.setStrokeColor(resolvedCGColor(Theme.textSecondary.withAlphaComponent(0.46)))
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: plot.minY))
            ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Small points on observed buckets (ringed with canvas center like reference).
        let showAllPoints = series.buckets.count <= 62
        let canvasCG = resolvedCGColor(Theme.canvas)
        for seg in segments {
            for item in seg {
                let isActive = item.index == inspected || item.index == selectedIndex
                guard showAllPoints || isActive else { continue }
                if item.index == inspected { continue }
                let radius: CGFloat = 2.5
                let rect = CGRect(x: item.point.x - radius, y: item.point.y - radius, width: radius * 2, height: radius * 2)
                ctx.setFillColor(canvasCG)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(accentCG)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: rect)
            }
        }

        // 4pt red dot with subtle halo for the inspected bucket.
        if let idx = inspected, series.buckets.indices.contains(idx) {
            let bucket = series.buckets[idx]
            let x = xPosition(for: idx, in: plot), y = bucket.isGap ? plot.maxY : yPosition(for: bucket.minutes, in: plot)
            let halo: CGFloat = 6, dot: CGFloat = 2
            ctx.setFillColor(resolvedCGColor(accent.withAlphaComponent(0.15)))
            ctx.fillEllipse(in: CGRect(x: x - halo, y: y - halo, width: halo * 2, height: halo * 2))
            let dotRect = CGRect(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2)
            ctx.setFillColor(resolvedCGColor(accent)); ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(canvasCG); ctx.setLineWidth(1.25); ctx.strokeEllipse(in: dotRect)
        }
    }

    private func drawHeader() {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 14.5, weight: .semibold),
            .foregroundColor: Theme.textPrimary
        ]
        ("Listening activity" as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: titleAttrs)

        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 11.5, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]
        var subParts: [String] = [presentation.resolution.title]
        let observedMinutes = series.buckets.compactMap { $0.isGap ? nil : $0.minutes }
        if observedMinutes.count >= 2 {
            let avgMinutes = observedMinutes.reduce(0, +) / Double(observedMinutes.count)
            let avgMs = Int64((avgMinutes * 60_000).rounded())
            subParts.append("Avg \(FormatSupport.formatDuration(milliseconds: avgMs))")
        }
        if let trimmed = series.trimmedNote { subParts.append(trimmed) }
        if series.hasGaps { subParts.append("Gaps broken") }
        let subtitleText = series.buckets.isEmpty ? "" : subParts.joined(separator: " · ")

        // Keep header controls visible during mouse sweep to avoid layout flicker.
        calendarButton.isHidden = false
        trimButton.isHidden = !series.canTrimLeading
        if series.canTrimLeading {
            trimButton.title = series.trimmedNote != nil ? "Show all" : "Trim empty"
            trimButton.setAccessibilityLabel(series.trimmedNote != nil ? "Show full time span" : "Trim empty leading years")
        }

        let controlsWidth = calendarButton.intrinsicContentSize.width + (trimButton.isHidden ? 12 : trimButton.intrinsicContentSize.width + 24)
        let maxSubWidth = max(60, bounds.width - min(controlsWidth, bounds.width * 0.48))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        var subAttrs = subtitleAttrs
        subAttrs[.paragraphStyle] = style
        (subtitleText as NSString).draw(
            in: NSRect(x: 0, y: 19, width: maxSubWidth, height: 16),
            withAttributes: subAttrs
        )
    }

    private func drawAxesAndGrid(in plot: NSRect, context ctx: CGContext) {
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 10.5, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]

        // Horizontal gridlines & Y ticks
        let upper = series.yAxisMaxMinutes
        let step = max(series.yAxisStepMinutes, 1)
        var value: Double = 0
        var ticks: [Double] = []
        while value <= upper + 0.01 {
            ticks.append(value)
            value += step
        }

        ctx.saveGState()
        for (i, tick) in ticks.enumerated() {
            let y = yPosition(for: tick, in: plot)
            let isBaseline = (i == 0)
            ctx.setStrokeColor(resolvedCGColor(isBaseline ? Theme.axisBaseline : Theme.hairline.withAlphaComponent(0.7)))
            ctx.setLineWidth(isBaseline ? 1.0 : 0.75)
            ctx.move(to: CGPoint(x: plot.minX, y: y))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.strokePath()

            let isTop = (i == ticks.count - 1)
            let text: String
            if series.usesHoursAxis {
                let hrs = Int((tick / 60.0).rounded())
                text = isTop ? "\(hrs) h" : "\(hrs)"
            } else {
                let mins = Int(tick.rounded())
                text = isTop ? "\(mins) min" : "\(mins)"
            }
            let size = (text as NSString).size(withAttributes: labelAttrs)
            (text as NSString).draw(
                at: NSPoint(x: max(0, plot.minX - size.width - 8), y: y - size.height * 0.5),
                withAttributes: labelAttrs
            )
        }
        ctx.restoreGState()

        // Real calendar boundary hairlines (month/week/year) and collision-free localized labels.
        ctx.saveGState()
        for marker in presentation.markers {
            let x = plot.minX + marker.x
            let alpha: CGFloat = marker.kind == .week ? 0.45 : 0.7
            ctx.setStrokeColor(resolvedCGColor(Theme.hairline.withAlphaComponent(alpha)))
            ctx.setLineWidth(marker.kind == .year ? 0.9 : 0.6)
            ctx.move(to: CGPoint(x: x, y: plot.minY))
            ctx.addLine(to: CGPoint(x: x, y: plot.maxY + 3))
            ctx.strokePath()
        }
        ctx.restoreGState()

        let xAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 10.5, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]
        for item in presentation.axisLabels {
            let x: CGFloat
            switch item.anchor {
            case .start: x = plot.minX + item.x
            case .center: x = plot.minX + item.x - item.width / 2
            case .end: x = plot.minX + item.x - item.width
            }
            (item.text as NSString).draw(at: NSPoint(x: x, y: plot.maxY + 7), withAttributes: xAttrs)
        }
    }

    private func drawCenteredEmptyMessage(_ text: String, in rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 12, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(
            at: NSPoint(x: rect.midX - size.width * 0.5, y: rect.midY - size.height * 0.5),
            withAttributes: attrs
        )
    }
}

// MARK: - When You Listen Heatmap (Mon–Sun × 24 Local Hours)

@MainActor
final class HomeHeatmapView: NSView {
    var onRequestAllTime: (() -> Void)?

    private enum Availability: Equatable {
        case available([[Int64?]], maxMs: Int64)
        case missingArchive
        case scopedUnavailable(reason: String, showAllTimeAction: Bool)
        case loading
    }

    private var availability: Availability = .missingArchive
    private var scopeSubtitle = "By day of week and local hour"
    private var hoveredCell: (day: Int, hour: Int)?
    private var hoverPointer: NSPoint?
    private var focusedCell: (day: Int, hour: Int)?
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    private let tooltip = HomeGlassTooltipView()
    private let loadingWell = ObsidianLoadingWellView(pattern: .heatmapGrid, accessibilityLabel: "Loading when you listen heatmap")
    var environmentOverride: HomeInteractionEnvironment?
    private var interactionEnvironment: HomeInteractionEnvironment { environmentOverride ?? .current }

    private let allTimeButton = AccentButton(title: "View All Time")
    private let weekdayLabels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private let fullWeekdayLabels = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    private let hourTickIndices = [0, 3, 6, 9, 12, 15, 18, 21]
    private let headerHeight: CGFloat = 38
    private let labelLeftWidth: CGFloat = 32
    private let axisBottomHeight: CGFloat = 20

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("When you listen heatmap")
        setAccessibilityHelp("Shows listening activity by weekday and local hour. Use arrow keys to inspect cells.")

        allTimeButton.activeStyle = true
        allTimeButton.target = self
        allTimeButton.action = #selector(viewAllTimePressed)
        allTimeButton.isHidden = true
        allTimeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(allTimeButton)
        loadingWell.isHidden = true
        addSubview(loadingWell)
        addSubview(tooltip)
        NSLayoutConstraint.activate([
            allTimeButton.centerXAnchor.constraint(equalTo: centerXAnchor, constant: 14),
            allTimeButton.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool {
        if case .available = availability { return true }
        return false
    }

    @objc private func viewAllTimePressed() {
        onRequestAllTime?()
    }

    func update(
        snapshot: DashboardSnapshot,
        period: ListeningPeriod?,
        archive: TopographyArchive?,
        database: HomeDatabaseState? = nil,
        loading: Bool = false
    ) {
        let nextSubtitle: String
        if let period {
            nextSubtitle = "\(period.title) · by day of week and local hour"
        } else if snapshot.range == .allTime {
            nextSubtitle = "All time · by day of week and local hour"
        } else {
            nextSubtitle = "By day of week and local hour"
        }

        let next: Availability
        if let database {
            let summary = database.current
            let heat = summary.heatmap
            guard heat.coverage != .none else {
                next = .scopedUnavailable(
                    reason: "No listening coverage in this range.",
                    showAllTimeAction: snapshot.range != .allTime && period?.kind != .era
                )
                apply(availability: next, subtitle: nextSubtitle, partial: false)
                return
            }
            let grid = heat.values
            guard grid.count == 7, grid.allSatisfy({ $0.count == 24 }) else {
                next = .scopedUnavailable(
                    reason: "Weekday × hour is unavailable for this range.",
                    showAllTimeAction: false
                )
                apply(availability: next, subtitle: nextSubtitle, partial: false)
                return
            }
            next = .available(grid, maxMs: heat.peakMilliseconds)
            apply(availability: next, subtitle: nextSubtitle, partial: heat.coverage == .partial)
            return
        }
        if snapshot.selectedArtistIndex != nil {
            next = .scopedUnavailable(
                reason: "Weekday × hour isn’t broken down by artist.",
                showAllTimeAction: false
            )
        } else if archiveGridIsApplicable(period: period, snapshot: snapshot),
                  let archive, archive.hasUsableShape {
            let grid: [[Int64]]?
            if let period {
                grid = archive.weekdayHourGrid(for: period)
            } else {
                grid = archive.byWeekdayHour
            }
            if let grid, grid.count == 7, grid.allSatisfy({ $0.count == 24 }) {
                let maxMs = grid.flatMap { $0 }.max() ?? 0
                if maxMs > 0 {
                    next = .available(grid.map { $0.map { Optional($0) } }, maxMs: maxMs)
                } else if let period {
                    next = .scopedUnavailable(
                        reason: "No local-hour listening recorded for \(period.title).",
                        showAllTimeAction: false
                    )
                } else if loading {
                    next = .loading
                } else {
                    next = .missingArchive
                }
            } else if let period {
                next = .scopedUnavailable(
                    reason: "Re-export topography for \(period.title) weekday × hour data.",
                    showAllTimeAction: true
                )
            } else if loading {
                next = .loading
            } else {
                next = .missingArchive
            }
        } else if loading {
            // A database or topography read is genuinely in flight for this scope;
            // keep a quiet obsidian loading well instead of unavailable fallback copy.
            next = .loading
        } else if let period, period.kind == .era {
            next = .scopedUnavailable(
                reason: "Weekday × hour is available for All Time, years, and months.",
                showAllTimeAction: true
            )
        } else if period == nil && snapshot.range != .allTime {
            next = .scopedUnavailable(
                reason: "Weekday × hour is available for All Time, years, and months.",
                showAllTimeAction: true
            )
        } else {
            next = .missingArchive
        }
        apply(availability: next, subtitle: nextSubtitle, partial: false)
    }

    /// Archive weekday×hour grids only describe all-time or calendar period scopes.
    private func archiveGridIsApplicable(period: ListeningPeriod?, snapshot: DashboardSnapshot) -> Bool {
        if let period { return period.kind != .era }
        return snapshot.range == .allTime
    }

    private func apply(availability next: Availability, subtitle nextSubtitle: String, partial: Bool) {
        let subtitle = partial ? "\(nextSubtitle) · partial coverage" : nextSubtitle
        let availabilityChanged = next != availability
        let subtitleChanged = subtitle != scopeSubtitle
        guard availabilityChanged || subtitleChanged else { return }

        scopeSubtitle = subtitle
        if availabilityChanged {
            availability = next
            let isLoadingNow: Bool
            if case .loading = next { isLoadingNow = true } else { isLoadingNow = false }
            loadingWell.setLoading(isLoadingNow)
            loadingWell.isHidden = !isLoadingNow
            if isLoadingNow {
                loadingWell.frame = gridRect()
                loadingWell.needsLayout = true
            }
            if case .scopedUnavailable(_, let showAction) = next {
                allTimeButton.isHidden = !showAction
            } else {
                allTimeButton.isHidden = true
            }
            if case .available = next {
                revealChartUpdate()
            } else {
                hoveredCell = nil
                hoverPointer = nil
                focusedCell = nil
                tooltip.hide()
            }
        }
        updateAccessibilityValue()
        syncTooltip()
        needsDisplay = true
    }

    func refreshAppearance() {
        syncTooltip()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if !loadingWell.isHidden {
            loadingWell.frame = gridRect()
            loadingWell.needsLayout = true
        }
        syncTooltip()
    }

    override func becomeFirstResponder() -> Bool {
        guard case .available = availability else { return false }
        isKeyboardFocused = true
        if focusedCell == nil { focusedCell = peakCell() ?? (0, 18) }
        announceFocusedCell()
        syncTooltip()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        syncTooltip()
        needsDisplay = true
        return true
    }

    private func peakCell() -> (day: Int, hour: Int)? {
        guard case .available(let grid, _) = availability else { return nil }
        var best: (day: Int, hour: Int, ms: Int64) = (0, 0, -1)
        for day in 0..<min(7, grid.count) {
            for hour in 0..<min(24, grid[day].count) {
                if let ms = grid[day][hour], ms > best.ms {
                    best = (day, hour, ms)
                }
            }
        }
        return best.ms >= 0 ? (best.day, best.hour) : nil
    }

    private func gridRect() -> NSRect {
        let top = headerHeight + 8
        let height = max(56, bounds.height - top - axisBottomHeight)
        let width = max(96, bounds.width - labelLeftWidth)
        return NSRect(x: labelLeftWidth, y: top, width: width, height: height)
    }

    private func cellFrame(day: Int, hour: Int, in grid: NSRect) -> NSRect {
        let gap: CGFloat = bounds.width < 360 ? 1.5 : 2.2
        let cellW = max(2, (grid.width - gap * 23) / 24.0)
        let cellH = max(4, (grid.height - gap * 6) / 7.0)
        let x = grid.minX + CGFloat(hour) * (cellW + gap)
        let y = grid.minY + CGFloat(day) * (cellH + gap)
        return NSRect(x: x, y: y, width: cellW, height: cellH)
    }

    private func cellAt(point: NSPoint) -> (day: Int, hour: Int)? {
        let grid = gridRect()
        guard grid.contains(point) else { return nil }
        let gap: CGFloat = bounds.width < 360 ? 1.5 : 2.2
        let cellW = max(2, (grid.width - gap * 23) / 24.0)
        let cellH = max(4, (grid.height - gap * 6) / 7.0)
        let hour = Int((point.x - grid.minX) / (cellW + gap))
        let day = Int((point.y - grid.minY) / (cellH + gap))
        guard (0..<24).contains(hour), (0..<7).contains(day) else { return nil }
        return (day, hour)
    }

    private func hourLabel(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        switch h {
        case 0: return "12 AM"
        case 12: return "12 PM"
        case 1...11: return "\(h) AM"
        default: return "\(h - 12) PM"
        }
    }

    private func hourRangeLabel(_ hour: Int) -> String { "\(hourLabel(hour))–\(hourLabel((hour + 1) % 24))" }
    private func durationLabel(for value: Int64?) -> String {
        guard let value else { return "No coverage" }
        return value > 0 ? FormatSupport.formatDuration(milliseconds: value) : "No listening"
    }

    // MARK: - Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HomeHoverTracker.refresh(
            on: self,
            replacing: &trackingArea,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
        if !inside && hoveredCell != nil {
            clearHover()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil); clearHover() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window) }
    }

    @objc private func windowResignedKey() { clearHover(); tooltip.hide() }
    override func viewDidHide() { super.viewDidHide(); clearHover() }

    var suspendHover = false

    var isLoadingForTesting: Bool {
        if case .loading = availability { return true }
        return false
    }
    var loadingViewForTesting: ObsidianLoadingWellView { loadingWell }
    var hoveredCellForTesting: (day: Int, hour: Int)? { hoveredCell }
    var tooltipViewForTesting: HomeGlassTooltipView { tooltip }
    func gridRectForTesting() -> NSRect { gridRect() }
    func cellRectForTesting(day: Int, hour: Int) -> NSRect? {
        guard (0..<7).contains(day), (0..<24).contains(hour) else { return nil }
        return cellFrame(day: day, hour: hour, in: gridRect())
    }
    func cellCenterForTesting(day: Int, hour: Int) -> NSPoint? {
        cellRectForTesting(day: day, hour: hour).map { NSPoint(x: $0.midX, y: $0.midY) }
    }

    func clearHover() {
        if hoveredCell != nil || hoverPointer != nil { hoveredCell = nil; hoverPointer = nil; updateAccessibilityValue(); needsDisplay = true }
        tooltip.hide()
        if isKeyboardFocused { syncTooltip() }
    }

    private func syncTooltip() {
        guard case .available(let matrix, _) = availability,
              let cell = hoveredCell ?? (isKeyboardFocused ? focusedCell : nil),
              matrix.indices.contains(cell.day), matrix[cell.day].indices.contains(cell.hour) else { tooltip.hide(); return }
        let grid = gridRect()
        guard grid.width > 20, grid.height > 20 else { tooltip.hide(); return }
        let cellRect = cellFrame(day: cell.day, hour: cell.hour, in: grid)
        let primary = "\(fullWeekdayLabels[cell.day]) · \(hourRangeLabel(cell.hour))"
        let size = tooltip.update(primary: primary, secondary: durationLabel(for: matrix[cell.day][cell.hour]), maxWidth: grid.width - 4, environment: interactionEnvironment)
        let pointer = hoverPointer ?? NSPoint(x: cellRect.midX, y: cellRect.midY)
        tooltip.frame = HomeTooltipPlacement.frame(cell: cellRect, pointer: pointer, size: size, bounds: grid, clearance: HomeInteractionMetrics.tooltipCellClearance)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !suspendHover else { return }
        guard case .available = availability else { return }
        let pt = convert(event.locationInWindow, from: nil)
        hoverPointer = pt
        let hit = cellAt(point: pt)
        if hit?.day != hoveredCell?.day || hit?.hour != hoveredCell?.hour || isKeyboardFocused {
            hoveredCell = hit
            isKeyboardFocused = false
            updateAccessibilityValue()
            syncTooltip()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func keyDown(with event: NSEvent) {
        guard case .available = availability else { super.keyDown(with: event); return }
        let cur = focusedCell ?? peakCell() ?? (0, 0)
        switch event.keyCode {
        case 123: focusedCell = (cur.day, max(0, cur.hour - 1)) // Left
        case 124: focusedCell = (cur.day, min(23, cur.hour + 1)) // Right
        case 126: focusedCell = (max(0, cur.day - 1), cur.hour) // Up
        case 125: focusedCell = (min(6, cur.day + 1), cur.hour) // Down
        case 115: focusedCell = (cur.day, 0) // Home
        case 119: focusedCell = (cur.day, 23) // End
        case 53:
            focusedCell = nil
            hoveredCell = nil
            hoverPointer = nil
            tooltip.hide()
            window?.makeFirstResponder(nil)
            needsDisplay = true
            return
        default:
            super.keyDown(with: event)
            return
        }
        isKeyboardFocused = true
        hoveredCell = nil
        hoverPointer = nil
        announceFocusedCell()
        syncTooltip()
        needsDisplay = true
    }

    private func updateAccessibilityValue() {
        guard case .available(let grid, _) = availability else {
            switch availability {
            case .missingArchive:
                setAccessibilityValue("Schedule data unavailable in this snapshot.")
            case .scopedUnavailable(let reason, _):
                setAccessibilityValue(reason)
            case .loading:
                setAccessibilityValue("Loading when you listen heatmap")
            case .available:
                break
            }
            return
        }
        if let cell = hoveredCell ?? (isKeyboardFocused ? focusedCell : nil) {
            setAccessibilityValue("\(fullWeekdayLabels[cell.day]), \(hourRangeLabel(cell.hour)): \(durationLabel(for: grid[cell.day][cell.hour]))")
        } else if let peak = peakCell() {
            let ms = grid[peak.day][peak.hour] ?? 0
            setAccessibilityValue("Peak: \(fullWeekdayLabels[peak.day]) at \(hourLabel(peak.hour)), \(FormatSupport.formatDuration(milliseconds: ms))")
        }
    }

    private func announceFocusedCell() {
        updateAccessibilityValue()
        guard case .available = availability, focusedCell != nil else { return }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 100, bounds.height > 80 else { return }
        drawHeader()
        let grid = gridRect()
        let active = hoveredCell ?? (isKeyboardFocused ? focusedCell : nil)

        // Weekday labels (subtly highlight active row during hover/focus).
        for day in 0..<7 {
            let isActiveDay = active?.day == day
            let dayAttrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 10.5, weight: isActiveDay ? .semibold : .medium),
                .foregroundColor: isActiveDay ? Theme.textPrimary : Theme.textSecondary
            ]
            let sample = cellFrame(day: day, hour: 0, in: grid)
            let label = weekdayLabels[day]
            let size = (label as NSString).size(withAttributes: dayAttrs)
            (label as NSString).draw(
                at: NSPoint(x: 0, y: sample.midY - size.height * 0.5),
                withAttributes: dayAttrs
            )
        }

        // Sparse hour labels (highlight active column tick during hover/focus).
        let showEverySix = bounds.width < 340
        let ticks = showEverySix ? [0, 6, 12, 18] : hourTickIndices
        let nearestTick: Int? = active.flatMap { cell in
            ticks.min(by: { abs($0 - cell.hour) < abs($1 - cell.hour) })
        }
        for hour in ticks {
            let isActiveTick = nearestTick == hour && active != nil
            let hourAttrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 10, weight: isActiveTick ? .semibold : .regular),
                .foregroundColor: isActiveTick ? Theme.textPrimary : Theme.textSecondary
            ]
            let cell = cellFrame(day: 6, hour: hour, in: grid)
            let text = hourLabel(hour)
            let size = (text as NSString).size(withAttributes: hourAttrs)
            let x = max(grid.minX - 6, min(bounds.width - size.width, cell.midX - size.width * 0.5))
            (text as NSString).draw(at: NSPoint(x: x, y: grid.maxY + 6), withAttributes: hourAttrs)
        }

        let neutralBase = Theme.surfaceSubtle

        switch availability {
        case .available(let matrix, let maxMs):
            var positiveValues: [Int64] = []
            positiveValues.reserveCapacity(168)
            for row in matrix { for ms in row.compactMap({ $0 }) where ms > 0 { positiveValues.append(ms) } }
            positiveValues.sort()

            func percentile(_ sorted: [Int64], p: Double) -> Int64 {
                guard !sorted.isEmpty else { return 0 }
                let idx = Int((Double(sorted.count - 1) * p).rounded())
                return sorted[max(0, min(sorted.count - 1, idx))]
            }

            // Use p5–p95 bounds for color mapping only so one outlier cell doesn't
            // crush the rest of the schedule or jump to pastel pink. Tooltips and
            // accessibility still report exact unclipped totals.
            let usePercentiles = positiveValues.count >= 12
            let pLow = usePercentiles ? percentile(positiveValues, p: 0.05) : (positiveValues.first ?? 0)
            let pHigh = usePercentiles ? percentile(positiveValues, p: 0.95) : maxMs
            let floorValue: Int64 = (pHigh > pLow) ? pLow : 0
            let ceilingValue: Int64 = (pHigh > floorValue) ? pHigh : maxMs
            let denom = max(1.0, Double(ceilingValue - floorValue))

            let darkFloor = Theme.canvas.blended(withFraction: 0.72, of: neutralBase) ?? neutralBase
            let lowTint = neutralBase.blended(withFraction: 0.42, of: Theme.raspberryBorder) ?? Theme.raspberryTint
            let hotPeak = Theme.raspberry.blended(withFraction: 0.22, of: Theme.raspberrySoft) ?? Theme.raspberry
            let rampStops: [(CGFloat, NSColor)] = [
                (0.00, darkFloor),
                (0.28, lowTint),
                (0.58, Theme.raspberryBorder),
                (0.86, Theme.raspberry),
                (1.00, hotPeak)
            ]

            func rampColor(for t: CGFloat) -> NSColor {
                let clamped = max(0, min(1, t))
                for i in 0..<(rampStops.count - 1) {
                    let a = rampStops[i]
                    let b = rampStops[i + 1]
                    if clamped >= a.0 && clamped <= b.0 {
                        let span = max(0.0001, b.0 - a.0)
                        let local = (clamped - a.0) / span
                        return a.1.blended(withFraction: local, of: b.1) ?? b.1
                    }
                }
                return rampStops[rampStops.count - 1].1
            }

            for day in 0..<7 {
                for hour in 0..<24 {
                    let rect = cellFrame(day: day, hour: hour, in: grid)
                    let radius = min(3.0, min(rect.width, rect.height) * 0.26)
                    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                    let isActive = active?.day == day && active?.hour == hour
                    let value = matrix[day][hour]
                    var color = Theme.canvas
                    if let ms = value {
                        if ms <= 0 { color = neutralBase.withAlphaComponent(0.22) }
                        else if ceilingValue == floorValue { color = Theme.raspberry }
                        else { color = rampColor(for: CGFloat(pow(max(0, min(1, Double(ms - floorValue) / denom)), 0.88))) }
                        color.setFill(); path.fill()
                        if isActive { NSColor.white.withAlphaComponent(0.14).setFill(); path.fill() }
                    } else {
                        // Missing coverage stays hollow, distinct from a covered zero cell.
                        Theme.surfaceSubtle.withAlphaComponent(0.06).setFill(); path.fill()
                        Theme.borderSubtle.withAlphaComponent(0.55).setStroke(); path.lineWidth = 0.75; path.stroke()
                    }
                    if isActive {
                        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: max(0, radius - 0.7), yRadius: max(0, radius - 0.7))
                        (value != nil ? HomeInteraction.contrastingRim(for: color) : Theme.textPrimary).setStroke()
                        rim.lineWidth = 1; rim.stroke()
                    }
                }
            }

        case .missingArchive:
            drawQuietLattice(in: grid, baseColor: neutralBase.withAlphaComponent(0.32))
            drawOverlayMessage("Schedule data unavailable in this snapshot.", in: grid, offsetY: 0)

        case .scopedUnavailable(let reason, let showAction):
            drawQuietLattice(in: grid, baseColor: neutralBase.withAlphaComponent(0.28))
            drawOverlayMessage(reason, in: grid, offsetY: showAction ? -14 : 0)

        case .loading:
            // The obsidian shimmer well child view owns the loading grid.
            break
        }
    }

    private func drawQuietLattice(in grid: NSRect, baseColor: NSColor) {
        baseColor.setFill()
        for day in 0..<7 {
            for hour in 0..<24 {
                let rect = cellFrame(day: day, hour: hour, in: grid)
                let radius = min(2.8, min(rect.width, rect.height) * 0.25)
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
        }
    }

    private func drawOverlayMessage(_ message: String, in grid: NSRect, offsetY: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 11.5, weight: .medium),
            .foregroundColor: Theme.textSecondary,
            .paragraphStyle: style
        ]
        let rect = NSRect(x: grid.minX + 12, y: grid.midY - 16 + offsetY, width: max(60, grid.width - 24), height: 34)
        (message as NSString).draw(in: rect, withAttributes: attrs)
    }

    private func drawHeader() {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 14.5, weight: .semibold),
            .foregroundColor: Theme.textPrimary
        ]
        ("When you listen" as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: titleAttrs)

        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 11.5, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]
        var subtitleMaxWidth = bounds.width

        if case .available(let matrix, let maxMs) = availability {
            if let cell = hoveredCell ?? (isKeyboardFocused ? focusedCell : nil) {
                let value = matrix[cell.day][cell.hour]
                let text = "\(weekdayLabels[cell.day]) · \(hourRangeLabel(cell.hour)) · \(durationLabel(for: value))"
                let readoutAttrs: [NSAttributedString.Key: Any] = [
                    .font: FontSupport.monospacedDigit(size: 11.5, weight: .medium),
                    .foregroundColor: (value ?? 0) > 0 ? Theme.textPrimary : Theme.textTertiary
                ]
                let size = (text as NSString).size(withAttributes: readoutAttrs)
                (text as NSString).draw(at: NSPoint(x: max(120, bounds.width - size.width), y: 2), withAttributes: readoutAttrs)
            } else if maxMs > 0, let peak = peakCell() {
                let peakMs = matrix[peak.day][peak.hour] ?? 0
                let text = "Peak: \(weekdayLabels[peak.day]) \(hourLabel(peak.hour)) · \(FormatSupport.formatDuration(milliseconds: peakMs))"
                let peakAttrs: [NSAttributedString.Key: Any] = [
                    .font: FontSupport.monospacedDigit(size: 11, weight: .medium),
                    .foregroundColor: Theme.textTertiary
                ]
                let size = (text as NSString).size(withAttributes: peakAttrs)
                if bounds.width - size.width > 125 {
                    (text as NSString).draw(at: NSPoint(x: bounds.width - size.width, y: 2), withAttributes: peakAttrs)
                }
            }

            // Compact intensity legend opposite the subtitle.
            if bounds.width >= 300 {
                let legendAttrs: [NSAttributedString.Key: Any] = [
                    .font: FontSupport.system(size: 9.5, weight: .regular),
                    .foregroundColor: Theme.textTertiary
                ]
                let moreSize = ("More" as NSString).size(withAttributes: legendAttrs)
                let lessSize = ("Less" as NSString).size(withAttributes: legendAttrs)
                let swatch: CGFloat = 7
                let gap: CGFloat = 2.5
                let neutralBase = Theme.surfaceSubtle
                let darkFloor = Theme.canvas.blended(withFraction: 0.72, of: neutralBase) ?? neutralBase
                let lowTint = neutralBase.blended(withFraction: 0.42, of: Theme.raspberryBorder) ?? Theme.raspberryTint
                let hotPeak = Theme.raspberry.blended(withFraction: 0.22, of: Theme.raspberrySoft) ?? Theme.raspberry
                let swatches: [NSColor] = [darkFloor, lowTint, Theme.raspberryBorder, Theme.raspberry, hotPeak]
                let totalW = lessSize.width + 5 + CGFloat(swatches.count) * swatch + CGFloat(swatches.count - 1) * gap + 5 + moreSize.width
                var x = bounds.width - totalW
                let y = CGFloat(20)
                if x > 140 {
                    subtitleMaxWidth = max(40, x - 10)
                    ("Less" as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: legendAttrs)
                    x += lessSize.width + 5
                    for c in swatches {
                        let r = NSRect(x: x, y: y + (moreSize.height - swatch) * 0.5, width: swatch, height: swatch)
                        c.setFill()
                        NSBezierPath(roundedRect: r, xRadius: 1.8, yRadius: 1.8).fill()
                        x += swatch + gap
                    }
                    x += 2.5
                    ("More" as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: legendAttrs)
                }
            }
        }

        let subStyle = NSMutableParagraphStyle()
        subStyle.lineBreakMode = .byTruncatingTail
        var boundedSubAttrs = subtitleAttrs
        boundedSubAttrs[.paragraphStyle] = subStyle
        (scopeSubtitle as NSString).draw(
            in: NSRect(x: 0, y: 19, width: subtitleMaxWidth, height: 16),
            withAttributes: boundedSubAttrs
        )
    }
}

// MARK: - Aligned 56 / 44 Split Container (~215pt high, stacks on narrow windows)

@MainActor
final class HomeChartsPairView: NSView {
    let activityChart = HomeActivityChartView(frame: .zero)
    let heatmap = HomeHeatmapView(frame: .zero)
    var topographyArchive: TopographyArchive?
    private(set) var trimLeadingSparse = true

    func toggleTrimLeadingSparse() {
        trimLeadingSparse.toggle()
        guard let snapshot = lastSnapshot else { return }
        let series = HomeActivitySeriesBuilder.build(
            snapshot: snapshot,
            period: lastPeriod,
            trimLeadingSparse: trimLeadingSparse,
            dailyActivity: dailyActivityOverride()
        )
        activityChart.update(
            series: series,
            selectedArtist: snapshot.selectedArtist,
            selectedKey: lastSelectedDayISO,
            loading: lastLoading
        )
    }
    private var lastSnapshot: DashboardSnapshot?
    private var lastPeriod: ListeningPeriod?
    private var lastSelectedDayISO: String?
    private var lastDatabaseState: HomeDatabaseState?
    private var lastLoading = false

    private var wideConstraints: [NSLayoutConstraint] = []
    private var stackedConstraints: [NSLayoutConstraint] = []
    private var isStacked = false
    static let stackThreshold: CGFloat = HomeLayout.chartsStackThreshold
    static let chartHeight: CGFloat = HomeLayout.chartsHeight

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        activityChart.translatesAutoresizingMaskIntoConstraints = false
        heatmap.translatesAutoresizingMaskIntoConstraints = false
        activityChart.onToggleTrim = { [weak self] in
            self?.toggleTrimLeadingSparse()
        }
        addSubview(activityChart)
        addSubview(heatmap)

        wideConstraints = [
            activityChart.leadingAnchor.constraint(equalTo: leadingAnchor),
            activityChart.topAnchor.constraint(equalTo: topAnchor),
            activityChart.bottomAnchor.constraint(equalTo: bottomAnchor),
            activityChart.heightAnchor.constraint(equalToConstant: Self.chartHeight),

            heatmap.leadingAnchor.constraint(equalTo: activityChart.trailingAnchor, constant: HomeLayout.chartsGutter),
            heatmap.trailingAnchor.constraint(equalTo: trailingAnchor),
            heatmap.topAnchor.constraint(equalTo: topAnchor),
            heatmap.bottomAnchor.constraint(equalTo: bottomAnchor),
            heatmap.heightAnchor.constraint(equalToConstant: Self.chartHeight),

            // 56 / 44 split of inner width (excluding 24pt gutter).
            activityChart.widthAnchor.constraint(equalTo: heatmap.widthAnchor, multiplier: 56.0 / 44.0)
        ]

        stackedConstraints = [
            activityChart.leadingAnchor.constraint(equalTo: leadingAnchor),
            activityChart.trailingAnchor.constraint(equalTo: trailingAnchor),
            activityChart.topAnchor.constraint(equalTo: topAnchor),
            activityChart.heightAnchor.constraint(equalToConstant: 196),

            heatmap.leadingAnchor.constraint(equalTo: leadingAnchor),
            heatmap.trailingAnchor.constraint(equalTo: trailingAnchor),
            heatmap.topAnchor.constraint(equalTo: activityChart.bottomAnchor, constant: 20),
            heatmap.bottomAnchor.constraint(equalTo: bottomAnchor),
            heatmap.heightAnchor.constraint(equalToConstant: 196)
        ]

        NSLayoutConstraint.activate(wideConstraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let shouldStack = bounds.width < Self.stackThreshold
        if shouldStack != isStacked {
            isStacked = shouldStack
            NSLayoutConstraint.deactivate(shouldStack ? wideConstraints : stackedConstraints)
            NSLayoutConstraint.activate(shouldStack ? stackedConstraints : wideConstraints)
            superview?.needsLayout = true
        }
    }

    private func dailyActivityOverride() -> [ListeningDayActivity]? {
        guard let database = lastDatabaseState,
              database.current.activityCoverage != .none,
              database.current.dailyActivity.count == (lastSnapshot?.dayCount ?? -1) else {
            return nil
        }
        return database.current.dailyActivity
    }

    func update(
        snapshot: DashboardSnapshot,
        period: ListeningPeriod?,
        selectedDayISO: String?,
        database: HomeDatabaseState? = nil,
        loading: Bool = false
    ) {
        lastSnapshot = snapshot
        lastPeriod = period
        lastSelectedDayISO = selectedDayISO
        lastDatabaseState = database
        lastLoading = loading
        let series = HomeActivitySeriesBuilder.build(
            snapshot: snapshot,
            period: period,
            trimLeadingSparse: trimLeadingSparse,
            dailyActivity: dailyActivityOverride()
        )
        activityChart.update(
            series: series,
            selectedArtist: snapshot.selectedArtist,
            selectedKey: selectedDayISO,
            loading: loading
        )
        heatmap.update(
            snapshot: snapshot,
            period: period,
            archive: topographyArchive,
            database: database,
            loading: loading
        )
    }

    func applyDatabase(_ state: HomeDatabaseState?, loading: Bool = false) {
        guard lastDatabaseState != state || lastLoading != loading else { return }
        lastDatabaseState = state
        lastLoading = loading
        guard let snapshot = lastSnapshot else { return }
        let series = HomeActivitySeriesBuilder.build(
            snapshot: snapshot,
            period: lastPeriod,
            trimLeadingSparse: trimLeadingSparse,
            dailyActivity: dailyActivityOverride()
        )
        activityChart.update(
            series: series,
            selectedArtist: snapshot.selectedArtist,
            selectedKey: lastSelectedDayISO,
            loading: loading
        )
        heatmap.update(
            snapshot: snapshot,
            period: lastPeriod,
            archive: topographyArchive,
            database: state,
            loading: loading
        )
    }

    func refreshAppearance() {
        activityChart.refreshAppearance()
        heatmap.refreshAppearance()
    }
}
