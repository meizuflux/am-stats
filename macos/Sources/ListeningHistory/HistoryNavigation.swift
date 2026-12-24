import AppKit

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
        (selected ? Theme.raspberry : isHighlighted ? Theme.raspberryTint : Theme.surface).setFill()
        shape.fill()
        (selected ? Theme.raspberryDeep : Theme.border).setStroke()
        shape.stroke()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func text(_ value: String, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
            (value as NSString).draw(in: NSRect(x: 12, y: isFlipped ? y : bounds.height-y-18,
                width: max(1,bounds.width-24), height: 18), withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: size > 12 ? .semibold : .regular),
                    .foregroundColor: selected ? NSColor.white : color, .paragraphStyle: style])
        }
        text(heading, 9, 14, Theme.textPrimary)
        text(caption, 27, 11, Theme.textSecondary)
        text(detail, 46, 12, Theme.textPrimary)
        let peak = Double(max(bars.max() ?? 0, 1))
        let step = (bounds.width - 24) / CGFloat(bars.count)
        for (index, ms) in bars.enumerated() {
            let height = max(2, 24 * sqrt(Double(ms) / peak))
            let bar = NSRect(x: 12 + CGFloat(index)*step, y: isFlipped ? bounds.height-12-height : 12,
                             width: max(1, step-1.5), height: height)
            (selected ? NSColor.white : Theme.raspberry).withAlphaComponent(ms == 0 ? 0.2 : 0.85).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

final class HistoryNavigation: NSView {
    let tabs = NSSegmentedControl(labels: ["Overview", "Years", "Listening eras"], trackingMode: .selectOne,
                                  target: nil, action: nil)
    let artist = NSComboBox()
    let previews = NSStackView()
    let insight = NSTextField(labelWithString: "")
    var onPeriod: ((ListeningPeriod?) -> Void)?
    var onArtist: ((Int) -> Void)?
    private let store: DashboardStore
    private lazy var years = ListeningPeriod.years(in: store)
    private lazy var eras = ListeningPeriod.eras(in: store)
    private var periods: [ListeningPeriod] = []
    private var tiles: [PeriodTile] = []
    private var artists: [ArtistStat] = []

    init(store: DashboardStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.selectedSegmentBezelColor = Theme.raspberry
        tabs.target = self
        tabs.action = #selector(switchSection)
        tabs.setAccessibilityLabel("History view")
        tabs.setEnabled(!eras.isEmpty, forSegment: 2)
        tabs.setEnabled(!years.isEmpty, forSegment: 1)
        if eras.isEmpty { tabs.setToolTip("Generate a matching eras.json beside dashboard.json to explore eras.", forSegment: 2) }
        let icon = NSImageView(image: NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)!)
        icon.contentTintColor = Theme.raspberry
        icon.symbolConfiguration = .init(pointSize: 21, weight: .semibold)
        let brand = NSTextField(labelWithString: "Listening History")
        brand.font = .systemFont(ofSize: 15, weight: .bold)
        brand.textColor = Theme.textPrimary
        artist.placeholderString = "Find artist in this period"
        artist.setAccessibilityLabel("Find artist in this period")
        artist.completes = true
        artist.numberOfVisibleItems = 12
        artist.target = self
        artist.action = #selector(filter)
        insight.isHidden = true
        insight.textColor = Theme.raspberryDeep
        insight.font = .systemFont(ofSize: 13, weight: .medium)
        insight.lineBreakMode = .byTruncatingTail
        insight.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previews.distribution = .fillEqually
        previews.orientation = .horizontal
        previews.spacing = 8
        previews.isHidden = true
        let line = NSBox()
        line.boxType = .separator
        for view in [icon, brand, tabs, artist, line] as [NSView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 56),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            brand.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            brand.centerYAnchor.constraint(equalTo: centerYAnchor),
            tabs.centerXAnchor.constraint(equalTo: centerXAnchor),
            tabs.centerYAnchor.constraint(equalTo: centerYAnchor),
            artist.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            artist.centerYAnchor.constraint(equalTo: centerYAnchor),
            artist.widthAnchor.constraint(equalToConstant: 212),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func switchSection() {
        periods = tabs.selectedSegment == 2 ? eras : tabs.selectedSegment == 1 ? years : []
        for tile in tiles { tile.removeFromSuperview() }
        tiles = periods.enumerated().map { i, period in
            let tile = PeriodTile(period: period, store: store)
            tile.target = self
            tile.action = #selector(selectTile(_:))
            tile.tag = i
            previews.addArrangedSubview(tile)
            return tile
        }
        previews.isHidden = periods.isEmpty
        onPeriod?(periods.last)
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
        if store.period == nil {
            tabs.selectedSegment = 0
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
