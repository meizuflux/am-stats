import AppKit

/// Four-tab extended analytics panel (`Growth · Playlists · Composition · Health`)
/// backed by `library_insights.json` `extended`.
@MainActor
final class LibraryExtendedTabsView: NSView {
    enum Tab: Int, CaseIterable {
        case growth = 0
        case playlists = 1
        case composition = 2
        case health = 3

        var title: String {
            switch self {
            case .growth: return "Growth"
            case .playlists: return "Playlists"
            case .composition: return "Composition"
            case .health: return "Health"
            }
        }
    }

    let tabControl = LibraryPillControl(
        titles: Tab.allCases.map(\.title),
        accessibilityLabel: "Library analysis sections",
        toolTip: "Switch between Growth, Playlists, Composition, and Health"
    )
    private let growthStack = NSStackView()
    private let playlistsStack = NSStackView()
    private let compositionStack = NSStackView()
    private let healthStack = NSStackView()
    private let rootStack = NSStackView()
    private(set) var selectedTab: Tab = .growth
    private var configured: LibraryExtendedInsights?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func selectTab(_ tab: Tab) {
        selectedTab = tab
        tabControl.selectedSegment = tab.rawValue
        updateVisibility()
    }

    func configure(with ext: LibraryExtendedInsights) {
        guard configured != ext else { return }
        configured = ext
        populateGrowth(ext.growth)
        populatePlaylists(ext.playlistEcosystem)
        populateComposition(ext.composition, devices: ext.devices)
        populateHealth(ext.health)
        updateVisibility()
    }

    private func buildUI() {
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))
        tabControl.selectedSegment = 0

        let barRow = NSView()
        barRow.translatesAutoresizingMaskIntoConstraints = false
        barRow.addSubview(tabControl)
        NSLayoutConstraint.activate([
            tabControl.leadingAnchor.constraint(equalTo: barRow.leadingAnchor),
            tabControl.topAnchor.constraint(equalTo: barRow.topAnchor),
            tabControl.bottomAnchor.constraint(equalTo: barRow.bottomAnchor),
            tabControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 360)
        ])

        for stack in [growthStack, playlistsStack, compositionStack, healthStack] {
            stack.orientation = .vertical
            stack.alignment = .width
            stack.spacing = 14
            stack.translatesAutoresizingMaskIntoConstraints = false
        }

        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [barRow, growthStack, playlistsStack, compositionStack, healthStack] as [NSView] {
            rootStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        updateVisibility()
    }

    @objc private func tabChanged(_ sender: Any?) {
        guard let tab = Tab(rawValue: tabControl.selectedSegment) else { return }
        selectedTab = tab
        updateVisibility()
    }

    private func updateVisibility() {
        growthStack.isHidden = selectedTab != .growth
        playlistsStack.isHidden = selectedTab != .playlists
        compositionStack.isHidden = selectedTab != .composition
        healthStack.isHidden = selectedTab != .health
    }

    // MARK: - Helpers

    private func clear(_ stack: NSStackView) {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
    }

    private func makeCard(title: String, subtitle: String? = nil, trailing: String? = nil) -> (InsightSurfaceView, NSStackView) {
        let card = InsightSurfaceView()
        card.cornerRadius = 16
        card.fillColor = InsightPalette.surface
        card.borderColor = Theme.hairline
        card.borderWidth = 0.5
        card.shadowOpacity = 0.032
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = InsightType.system(15.5, .semibold)
        titleLbl.textColor = InsightPalette.graphite
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleLbl)
        NSLayoutConstraint.activate([
            titleLbl.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleLbl.topAnchor.constraint(equalTo: header.topAnchor),
            titleLbl.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])
        if let trailing {
            let pill = InsightBadgeLabel(
                text: trailing,
                textColor: InsightPalette.secondary,
                background: NSColor(white: 1.0, alpha: 0.08),
                font: FontSupport.monospacedDigit(size: 10.5, weight: .medium),
                horizontalInset: 8, verticalInset: 3
            )
            pill.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(pill)
            NSLayoutConstraint.activate([
                pill.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                pill.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
                pill.leadingAnchor.constraint(greaterThanOrEqualTo: titleLbl.trailingAnchor, constant: 10)
            ])
        } else {
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor).isActive = true
        }
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let subtitle {
            let sub = NSTextField(wrappingLabelWithString: subtitle)
            sub.font = InsightType.system(12, .regular)
            sub.textColor = InsightPalette.secondary
            sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(sub)
            sub.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return (card, stack)
    }

    private func makeRow(label: String, value: String, detail: String? = nil, color: NSColor? = nil) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: label)
        name.font = FontSupport.system(size: 12.5, weight: .medium)
        name.textColor = color ?? InsightPalette.graphite
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.translatesAutoresizingMaskIntoConstraints = false

        let right = NSTextField(labelWithString: detail.map { "\(value) · \($0)" } ?? value)
        right.font = FontSupport.monospacedDigit(size: 12, weight: .semibold)
        right.textColor = InsightPalette.secondary
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        right.setContentHuggingPriority(.required, for: .horizontal)
        right.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(name)
        row.addSubview(right)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            name.topAnchor.constraint(equalTo: row.topAnchor, constant: 3),
            name.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -3),
            name.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            right.centerYAnchor.constraint(equalTo: name.centerYAnchor)
        ])
        return row
    }

    private func twoColumn(_ left: NSView, _ right: NSView) -> NSStackView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fillEqually
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func addFull(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: - Tab 1: Growth

    private func populateGrowth(_ g: LibraryExtendedInsights.Growth) {
        clear(growthStack)

        let (churnCard, churnStack) = makeCard(
            title: "Library growth & monthly churn",
            subtitle: "Cumulative saved tracks with monthly additions (coral) and purges (amber). Hover any month for details.",
            trailing: String(format: "%.1f hrs saved", g.totalHours)
        )
        let churnChart = LibraryGrowthChurnChartView()
        churnChart.heightAnchor.constraint(equalToConstant: 210).isActive = true
        churnChart.configure(points: g.cumulativeByMonth)
        addFull(churnChart, to: churnStack)
        addFull(churnCard, to: growthStack)

        let (streamCard, streamStack) = makeCard(
            title: "Library growth by genre",
            subtitle: "Cumulative saved tracks by top genres over time.",
            trailing: "\(g.cumulativeByMonth.count) months"
        )
        let streamChart = LibraryStreamgraphView()
        streamChart.heightAnchor.constraint(equalToConstant: 220).isActive = true
        streamChart.configure(g.genreStreamgraph)
        addFull(streamChart, to: streamStack)
        addFull(streamCard, to: growthStack)

        let (daysCard, daysStack) = makeCard(title: "Biggest single-day imports", subtitle: "Largest track-add bursts.")
        for d in g.peakAddDays.prefix(8) {
            addFull(makeRow(label: d.date, value: "+\(d.count) tracks"), to: daysStack)
        }
        let (purgeCard, purgeStack) = makeCard(title: "Biggest purge months", subtitle: "Months with the most removed tracks.")
        for p in g.peakPurgeMonths.prefix(8) {
            let netSign = p.net >= 0 ? "+\(p.net)" : "\(p.net)"
            addFull(makeRow(label: p.month, value: "-\(p.purged)", detail: "+\(p.added) (net \(netSign))"), to: purgeStack)
        }
        addFull(twoColumn(daysCard, purgeCard), to: growthStack)
    }

    // MARK: - Tab 2: Playlists

    private func populatePlaylists(_ pe: LibraryExtendedInsights.PlaylistEcosystem) {
        clear(playlistsStack)

        let (linesCard, linesStack) = makeCard(
            title: "Playlist growth over time",
            subtitle: "Reconstructed from updateContainer snapshots and appendContainerItems logs.",
            trailing: "\(pe.freshness.modifiedIn2026)/\(pe.freshness.totalNonFolder) active in 2026"
        )
        let linesChart = PlaylistGrowthLinesView()
        linesChart.heightAnchor.constraint(equalToConstant: 220).isActive = true
        linesChart.configure(pe.growth.playlists)
        addFull(linesChart, to: linesStack)
        addFull(linesCard, to: playlistsStack)

        let (chordCard, chordStack) = makeCard(
            title: "Playlist ecosystem & track overlap",
            subtitle: "Hover any playlist arc to inspect shared tracks with other collections.",
            trailing: "\(Int((pe.overlap.inTwoPlusShare * 100).rounded()))% in 2+ playlists"
        )
        let chord = PlaylistChordDiagramView()
        chord.heightAnchor.constraint(equalToConstant: 280).isActive = true
        chord.configure(pe.chordMatrix)
        addFull(chord, to: chordStack)
        addFull(chordCard, to: playlistsStack)

        let (ovCard, ovStack) = makeCard(
            title: "Overlap distribution",
            subtitle: "\(pe.overlap.uniqueTracksInPlaylists) unique tracks across playlists · max \(pe.overlap.maxPlaylistsPerTrack) playlists for one track."
        )
        for b in pe.overlap.distribution {
            let label = b.playlists == "1" ? "1 playlist" : "\(b.playlists) playlists"
            addFull(makeRow(label: label, value: "\(b.count)"), to: ovStack)
        }
        if pe.collaborations.total > 0 {
            addFull(makeRow(label: "Collaboration events", value: "\(pe.collaborations.total)"), to: ovStack)
        }

        let (freshCard, freshStack) = makeCard(
            title: "Playlist growth & freshness",
            subtitle: "\(pe.growth.totalTrackedPlaylists) tracked · \(pe.freshness.dormantBefore2025) untouched since <2025."
        )
        for (idx, pl) in pe.growth.playlists.prefix(8).enumerated() {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.layer?.backgroundColor = (pl.isActive2026 ? NSColor.systemGreen : InsightPalette.tertiary).cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            let title = NSTextField(labelWithString: pl.title)
            title.font = FontSupport.system(size: 12, weight: .medium)
            title.textColor = InsightPalette.graphite
            title.lineBreakMode = .byTruncatingTail
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.translatesAutoresizingMaskIntoConstraints = false
            let meta = NSTextField(labelWithString: "\(pl.currentCount) · \(pl.editCount) edits")
            meta.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
            meta.textColor = InsightPalette.secondary
            meta.setContentCompressionResistancePriority(.required, for: .horizontal)
            meta.translatesAutoresizingMaskIntoConstraints = false
            let spark = PlaylistSparklineView()
            spark.configure(values: pl.monthlyPoints.map(\.count), color: LibraryChartPalette.color(at: idx))
            row.addSubview(dot); row.addSubview(title); row.addSubview(meta); row.addSubview(spark)
            NSLayoutConstraint.activate([
                dot.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                dot.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 7),
                dot.heightAnchor.constraint(equalToConstant: 7),
                title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
                title.topAnchor.constraint(equalTo: row.topAnchor, constant: 4),
                title.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -4),
                title.trailingAnchor.constraint(lessThanOrEqualTo: meta.leadingAnchor, constant: -8),
                meta.trailingAnchor.constraint(equalTo: spark.leadingAnchor, constant: -8),
                meta.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                spark.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                spark.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                spark.widthAnchor.constraint(equalToConstant: 56),
                spark.heightAnchor.constraint(equalToConstant: 18)
            ])
            addFull(row, to: freshStack)
        }
        addFull(twoColumn(ovCard, freshCard), to: playlistsStack)
    }

    // MARK: - Tab 3: Composition

    private func populateComposition(_ c: LibraryExtendedInsights.Composition, devices: LibraryExtendedInsights.Devices) {
        clear(compositionStack)

        let (decCard, decStack) = makeCard(
            title: "Release decades & digging depth",
            subtitle: String(
                format: "Median age when saved: %dy · %.1f%% same release year · %.1f%% 10+ yrs old.",
                c.musicAge.medianAgeYears ?? 0,
                c.musicAge.sameYearShare * 100,
                c.musicAge.tenPlusYearsShare * 100
            ),
            trailing: String(format: "%.1f%% back-catalog", c.musicAge.tenPlusYearsShare * 100)
        )
        let colChart = LibraryColumnChartView()
        colChart.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let decadeBars = c.releaseDecades
            .filter { $0.decade != "Unknown" }
            .sorted { $0.decade < $1.decade }
        let maxCount = decadeBars.map(\.count).max() ?? 0
        colChart.configure(decadeBars.map {
            LibraryColumnChartView.Bar(label: $0.decade, value: $0.count, highlight: $0.count == maxCount)
        })
        addFull(colChart, to: decStack)
        addFull(decCard, to: compositionStack)

        let (genreCard, genreStack) = makeCard(title: "Saved genres", subtitle: "Share of all saved tracks.")
        for (idx, g) in c.genres.prefix(10).enumerated() {
            addFull(makeRow(
                label: g.genre,
                value: String(format: "%.1f%%", g.share * 100),
                detail: "\(g.count)",
                color: idx < 6 ? LibraryChartPalette.color(at: idx) : InsightPalette.graphite
            ), to: genreStack)
        }

        let (artCard, artStack) = makeCard(
            title: "Top saved artists & breadth",
            subtitle: String(
                format: "%d of %d artists (%.1f%%) have just 1 saved track.",
                c.artistBreadth.oneTrackArtists,
                c.artistBreadth.totalArtists,
                c.artistBreadth.oneTrackShare * 100
            )
        )
        for a in c.topSavedArtists.prefix(10) {
            addFull(makeRow(label: a.artist, value: "\(a.trackCount) tracks", detail: "\(a.albumCount) alb"), to: artStack)
        }
        addFull(twoColumn(genreCard, artCard), to: compositionStack)

        let (fmtCard, fmtStack) = makeCard(title: "File formats", subtitle: "Extension metadata in your saved library.")
        for f in c.formats.prefix(6) {
            addFull(makeRow(label: f.extensionName, value: "\(f.count)", detail: String(format: "%.1f%%", f.share * 100)), to: fmtStack)
        }
        let (devCard, devStack) = makeCard(title: "Curation devices", subtitle: "\(devices.totalTransactions) activity transactions.")
        for d in devices.byModel.prefix(6) {
            addFull(makeRow(label: d.model, value: "\(d.count) tx", detail: String(format: "%.1f%%", d.share * 100)), to: devStack)
        }
        addFull(twoColumn(fmtCard, devCard), to: compositionStack)
    }

    // MARK: - Tab 4: Health

    private func populateHealth(_ h: LibraryExtendedInsights.Health) {
        clear(healthStack)

        let eng = h.playActivityEngagement
        let (dustCard, dustStack) = makeCard(
            title: "Library engagement & dust",
            subtitle: "Cross-checked against Play Activity (Apple's Library Track Play Count reports \(h.libraryMetadataPlayCounts.buckets.first?.count ?? 0) unplayed — stale).",
            trailing: String(format: "%.1f%% played", eng.playedShare * 100)
        )
        let strip = LibraryStackedStripView()
        strip.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let bucketColors: [NSColor] = [
            NSColor(srgbRed: 0.30, green: 0.32, blue: 0.38, alpha: 1.0),
            NSColor(srgbRed: 0.96, green: 0.45, blue: 0.56, alpha: 1.0),
            NSColor(srgbRed: 0.96, green: 0.55, blue: 0.36, alpha: 1.0),
            NSColor(srgbRed: 0.96, green: 0.69, blue: 0.28, alpha: 1.0),
            NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1.0),
            NSColor(srgbRed: 0.62, green: 0.48, blue: 0.98, alpha: 1.0),
        ]
        strip.configure(eng.playBuckets.enumerated().map { idx, b in
            LibraryStackedStripView.Segment(label: b.label, fraction: b.share, color: bucketColors[idx % bucketColors.count])
        })
        addFull(strip, to: dustStack)
        for (idx, b) in eng.playBuckets.enumerated() {
            addFull(makeRow(
                label: b.label,
                value: "\(b.count) tracks",
                detail: String(format: "%.1f%%", b.share * 100),
                color: bucketColors[idx % bucketColors.count]
            ), to: dustStack)
        }
        addFull(makeRow(
            label: "Played, untouched 180+ days / 365+ days",
            value: "\(eng.playedNotTouched180Days) / \(eng.playedNotTouched365Days)"
        ), to: dustStack)
        addFull(dustCard, to: healthStack)

        let (ratioCard, ratioStack) = makeCard(
            title: "Saved vs listened genres",
            subtitle: "Ratio > 1.0× means you listen more than you save; < 1.0× means you save more than you play."
        )
        for row in h.genreListeningVsLibrary.prefix(10) {
            let ratioText = row.listenToSaveRatio.map { String(format: "%.2f×", $0) } ?? "—"
            addFull(makeRow(
                label: row.genre,
                value: ratioText,
                detail: String(format: "saved %.1f%% · played %.1f%%", row.libraryShare * 100, row.listeningShare * 100)
            ), to: ratioStack)
        }

        let (favCard, favStack) = makeCard(
            title: "Favorites momentum",
            subtitle: "Cumulative favorite songs over time.",
            trailing: "\(h.favoritesCumulativeByMonth.last?.cumulative ?? 0) total"
        )
        let favChart = LibraryColumnChartView()
        favChart.heightAnchor.constraint(equalToConstant: 150).isActive = true
        let recent = Array(h.favoritesCumulativeByMonth.suffix(12))
        favChart.configure(recent.map {
            LibraryColumnChartView.Bar(label: String($0.month.suffix(2)), value: $0.cumulative, highlight: $0.month == recent.last?.month)
        }, accent: NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 1.0))
        addFull(favChart, to: favStack)
        addFull(twoColumn(ratioCard, favCard), to: healthStack)
    }
}
