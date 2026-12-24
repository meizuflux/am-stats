import AppKit

/// Sections kept in a persistent top-level navigation. Indices 0..2 are
/// preserved for Overview, calendar Years and Listening eras.
enum HistorySection: Int, CaseIterable, Sendable {
    case overview = 0
    case years = 1
    case eras = 2
    case insights = 3
    case replay = 4
    case statistics = 5

    var isDashboard: Bool { self == .overview || self == .years || self == .eras }
}

/// Compact previews show total activity in equal slices of each period.
final class PeriodTile: NSButton {
    private var bars = [Int64](repeating: 0, count: 18)
    private let heading: String
    private let caption: String
    private var totals: [Int:Int64] = [:]
    private var recorded: Int64 = 0
    private let detail: String
    var selected = false { didSet { needsDisplay = true } }

    init(period: ListeningPeriod, store: DashboardStore) {
        let first = CivilDate.fromDayNumber(period.days.lowerBound)
        let last = CivilDate.fromDayNumber(period.days.upperBound)
        func month(_ d: CivilDate) -> String {
            "\(CivilDate.monthNames[d.month-1]) ’\(String(d.year).suffix(2))"
        }
        caption = period.kind == .era ? "\(month(first)) – \(month(last))" : period.note
        heading = period.title
        for entry in store.entries {
            let day = store.endDayNumber - entry.daysAgo
            guard period.days.contains(day) else { continue }
            recorded += entry.milliseconds
            bars[(day - period.days.lowerBound) * 18 / period.days.count] += entry.milliseconds
            if !store.artistIsUnknown[entry.artistIndex] {
                totals[entry.artistIndex, default: 0] += entry.milliseconds
            }
        }
        let counts = totals
        let leader = counts.keys.sorted {
            counts[$0] == counts[$1] ? $0 < $1 : counts[$0]! > counts[$1]!
        }.first
        detail = leader.map { store.artistNames[$0] } ?? "Unassigned"
        super.init(frame: .zero)
        isBordered = false
        title = heading
        toolTip = "\(period.span)\n\(period.note)\nTop artist   \(detail)\n\(FormatSupport.formatDuration(milliseconds: bars.reduce(0,+))) recorded"
        setAccessibilityLabel("\(heading), \(period.span), top artist \(detail)")
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func biggestGain(over earlier: PeriodTile, store: DashboardStore) -> String? {
        guard earlier.recorded > 0, recorded > 0 else { return nil }
        var best: (name: String, gain: Double)?
        for i in totals.keys.sorted() {
            let gain = Double(totals[i]!) / Double(recorded)
                - Double(earlier.totals[i, default: 0]) / Double(earlier.recorded)
            if gain > (best?.gain ?? 0.0005) { best = (store.artistNames[i], gain) }
        }
        guard let best else { return nil }
        return "\(best.name) gained the most since \(earlier.heading), up \(String(format: "%.1f", best.gain * 100)) percentage points of recorded time."
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 80, height: 105) }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        (selected ? InsightPalette.violet : isHighlighted ? InsightPalette.violetSoft : InsightPalette.surface).setFill()
        shape.fill()
        (selected ? InsightPalette.violetDeep : InsightPalette.border).setStroke()
        shape.stroke()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func text(_ value: String, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
            (value as NSString).draw(in: NSRect(x: 12, y: isFlipped ? y : bounds.height-y-18,
                width: max(1,bounds.width-24), height: 18), withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: size > 12 ? .semibold : .regular),
                    .foregroundColor: selected ? NSColor.white : color, .paragraphStyle: style])
        }
        text(heading, 9, 14, InsightPalette.graphite)
        text(caption, 27, 11, InsightPalette.secondary)
        text(detail, 46, 12, InsightPalette.graphite)
        let peak = Double(max(bars.max() ?? 0, 1))
        let step = (bounds.width - 24) / CGFloat(bars.count)
        for (index, ms) in bars.enumerated() {
            let height = max(2, 24 * sqrt(Double(ms) / peak))
            let bar = NSRect(x: 12 + CGFloat(index)*step, y: isFlipped ? bounds.height-12-height : 12,
                             width: max(1, step-1.5), height: height)
            (selected ? NSColor.white : InsightPalette.violet).withAlphaComponent(ms == 0 ? 0.2 : 0.85).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

final class HistoryNavigation: NSView {
    static let sectionTitles = ["Overview", "Years", "Listening eras", "Insights", "Replay", "Statistics"]

    let tabs = NSSegmentedControl(labels: sectionTitles, trackingMode: .selectOne,
                                  target: nil, action: nil)
    let artist = NSComboBox()
    let previews = NSStackView()
    let insight = NSTextField(labelWithString: "")
    var onPeriod: ((ListeningPeriod?) -> Void)?
    var onArtist: ((Int) -> Void)?
    var onSection: ((HistorySection) -> Void)?
    private let store: DashboardStore
    private lazy var years = ListeningPeriod.years(in: store)
    private lazy var eras = ListeningPeriod.eras(in: store)
    private var periods: [ListeningPeriod] = []
    private var tiles: [PeriodTile] = []
    private var artists: [ArtistStat] = []

    var currentSection: HistorySection {
        HistorySection(rawValue: tabs.selectedSegment) ?? .overview
    }

    init(store: DashboardStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = InsightPalette.surface.cgColor
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.selectedSegmentBezelColor = InsightPalette.violet
        tabs.font = InsightType.system(12.5, .medium)
        tabs.controlSize = .regular
        tabs.target = self
        tabs.action = #selector(switchSection)
        tabs.setAccessibilityLabel("History view")
        let widths: [CGFloat] = [82, 62, 112, 78, 70, 88]
        for (index, width) in widths.enumerated() { tabs.setWidth(width, forSegment: index) }
        tabs.setEnabled(!years.isEmpty, forSegment: HistorySection.years.rawValue)
        tabs.setEnabled(!eras.isEmpty, forSegment: HistorySection.eras.rawValue)
        if years.isEmpty { tabs.setToolTip("No dated records available yet.", forSegment: HistorySection.years.rawValue) }
        if eras.isEmpty { tabs.setToolTip("Generate a matching eras.json beside dashboard.json to explore eras.", forSegment: HistorySection.eras.rawValue) }
        tabs.setToolTip("Ranked signals and evidence from your Replay archive.", forSegment: HistorySection.insights.rawValue)
        tabs.setToolTip("Step through listening history as a visual story.", forSegment: HistorySection.replay.rawValue)
        tabs.setToolTip("Historical plays, skips and ranked artists and songs.", forSegment: HistorySection.statistics.rawValue)

        artist.placeholderString = "Find artist in this period"
        artist.setAccessibilityLabel("Find artist in this period")
        artist.completes = true
        artist.numberOfVisibleItems = 12
        artist.font = InsightType.system(12.5, .regular)
        artist.controlSize = .regular
        artist.target = self
        artist.action = #selector(filter)
        insight.isHidden = true
        insight.textColor = InsightPalette.violetDeep
        insight.font = InsightType.system(13, .medium)
        insight.lineBreakMode = .byTruncatingTail
        insight.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previews.distribution = .fillEqually
        previews.orientation = .horizontal
        previews.spacing = 8
        previews.isHidden = true
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = InsightPalette.borderSubtle.cgColor

        for view in [tabs, artist, line] as [NSView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 58),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            tabs.centerYAnchor.constraint(equalTo: centerYAnchor),
            artist.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            artist.centerYAnchor.constraint(equalTo: centerYAnchor),
            artist.widthAnchor.constraint(equalToConstant: 216),
            artist.leadingAnchor.constraint(greaterThanOrEqualTo: tabs.trailingAnchor, constant: 16),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Selects a section programmatically and runs the same transition path as a click.
    func select(_ section: HistorySection) {
        tabs.selectedSegment = section.rawValue
        switchSection()
    }

    @objc func switchSection() {
        let section = currentSection
        artist.isHidden = !section.isDashboard
        artist.isEnabled = section.isDashboard
        insight.isHidden = true
        onSection?(section)
        switch section {
        case .overview:
            setPeriods([])
            previews.isHidden = true
            onPeriod?(nil)
        case .years:
            setPeriods(years)
            previews.isHidden = periods.isEmpty
            onPeriod?(periods.last)
        case .eras:
            setPeriods(eras)
            previews.isHidden = periods.isEmpty
            onPeriod?(periods.last)
        case .insights, .replay, .statistics:
            setPeriods([])
            previews.isHidden = true
        }
    }

    private func setPeriods(_ newPeriods: [ListeningPeriod]) {
        periods = newPeriods
        for tile in tiles {
            previews.removeArrangedSubview(tile)
            tile.removeFromSuperview()
        }
        tiles = periods.enumerated().map { i, period in
            let tile = PeriodTile(period: period, store: store)
            tile.target = self
            tile.action = #selector(selectTile(_:))
            tile.tag = i
            previews.addArrangedSubview(tile)
            return tile
        }
    }

    @objc private func selectTile(_ button: NSButton) {
        onPeriod?(periods[button.tag])
    }

    @objc private func filter() {
        let text = artist.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let hit = artists.first(where: { $0.name.localizedCaseInsensitiveCompare(text) == .orderedSame })
                ?? artists.first(where: { $0.name.localizedStandardContains(text) }) else {
            artist.selectText(nil)
            return
        }
        onArtist?(hit.index)
        artist.stringValue = hit.name
    }

    func update(_ snapshot: DashboardSnapshot) {
        if currentSection.isDashboard && store.period == nil {
            tabs.selectedSegment = HistorySection.overview.rawValue
            previews.isHidden = true
        }
        for (tile, period) in zip(tiles, periods) {
            tile.selected = period == store.period
            tile.setAccessibilitySelected(tile.selected)
        }
        insight.isHidden = true
        if let current = store.period, current.kind == .era, let i = periods.firstIndex(of: current), i > 0,
           periods[i-1].days.upperBound + 1 == current.days.lowerBound,
           snapshot.selectedArtist == nil,
           let gain = tiles[i].biggestGain(over: tiles[i-1], store: store) {
            insight.stringValue = gain
            insight.toolTip = gain
            insight.isHidden = false
        }
        if artists.map(\.index) != snapshot.rankedArtists.map(\.index) {
            artists = snapshot.rankedArtists
            artist.removeAllItems()
            artist.addItems(withObjectValues: artists.map(\.name))
        }
        artist.stringValue = snapshot.selectedArtistIsUnknown ? "" : snapshot.selectedArtist ?? ""
    }
}
