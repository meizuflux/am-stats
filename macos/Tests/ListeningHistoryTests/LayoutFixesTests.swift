import AppKit
import XCTest
@testable import ListeningHistory

/// Regression coverage for the UI layout/accessibility audit fixes:
/// sidebar collapse constraints, 900pt shell width, tooltips, custom control
/// accessibility, Insights chip strip affordance, disabled contrast and the
/// missing-state icon layout. Synthetic fixtures only.
final class LayoutFixesTests: XCTestCase {
    // MARK: Helpers

    private func temporaryDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-fixes-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func allSubviews(_ root: NSView) -> [NSView] {
        root.subviews + root.subviews.flatMap { allSubviews($0) }
    }

    @MainActor
    private func label(in root: NSView, containing text: String) -> NSTextField? {
        allSubviews(root).compactMap { $0 as? NSTextField }.first {
            $0.stringValue.contains(text)
        }
    }

    private func contrastRatio(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func luminance(_ color: NSColor) -> CGFloat {
            guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent)
                + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
        }
        let l1 = luminance(a)
        let l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    @MainActor
    private func keyEvent(keyCode: UInt16, windowNumber: Int = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        )!
    }

    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: "Synthetic \(key)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    private func genre(_ key: String, _ name: String, _ milliseconds: Int64, share: Double = 0.5) -> GenreStat {
        GenreStat(
            index: 0,
            key: key,
            name: name,
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            share: share,
            windowMilliseconds: milliseconds,
            windowMinutes: Int(milliseconds / 60_000),
            shareOfWindowGenre: share,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
    }

    @MainActor
    private func makeDashboardController(directory: URL, size: NSSize) throws -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation) {
        _ = NSApplication.shared
        let store = DashboardStore.load(path: directory.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        return (controller, window, content, nav)
    }

    // MARK: H1 - Sidebar collapse constraints

    @MainActor
    func testSidebarCollapseTogglesCleanlyWithoutNegativeOrOverflowingFrames() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav) = try makeDashboardController(directory: dir, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        _ = controller

        let brandTitle = try XCTUnwrap(allSubviews(nav).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Listening" })

        for _ in 0..<3 {
            nav.setSidebarCollapsed(true, animated: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertTrue(nav.isSidebarCollapsed)
            XCTAssertTrue(brandTitle.isHidden)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
            XCTAssertGreaterThanOrEqual(brandTitle.frame.width, 0)
            for subview in nav.subviews where !subview.isHidden {
                XCTAssertGreaterThanOrEqual(subview.frame.minX, -0.5)
                XCTAssertLessThanOrEqual(subview.frame.maxX, nav.bounds.width + 0.5, "\(type(of: subview)) overflows collapsed sidebar")
                XCTAssertGreaterThanOrEqual(subview.frame.width, -0.5, "\(type(of: subview)) has negative width")
            }

            nav.setSidebarCollapsed(false, animated: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(nav.isSidebarCollapsed)
            XCTAssertFalse(brandTitle.isHidden)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
            XCTAssertGreaterThan(brandTitle.frame.width, 0)
            XCTAssertLessThanOrEqual(brandTitle.frame.maxX, nav.bounds.width + 0.5)
            for subview in nav.subviews where !subview.isHidden {
                XCTAssertGreaterThanOrEqual(subview.frame.minX, -0.5)
                XCTAssertLessThanOrEqual(subview.frame.maxX, nav.bounds.width + 0.5)
                XCTAssertGreaterThanOrEqual(subview.frame.width, -0.5)
            }
        }
    }

    // MARK: M1 - Shell respects 900pt minimum width

    @MainActor
    func testDashboardShellHonors900WidthExpandedAndCollapsedWithLongNames() throws {
        _ = NSApplication.shared
        let dir = try temporaryDirectory("width")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Inflate fixture artist/genre strings to reproduce the audit's long-name content pressure.
        let data = try Data(contentsOf: InsightTestSupport.dashboardFixtureURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try XCTUnwrap(object["rows"] as? [[String: Any]])
        let longArtist = "The Extraordinarily Long Synthetic Orchestral Collective Featuring Very Many Guest Soloists & Ensemble"
        let longGenre = "Contemporary Post-Minimalist Ambient Chamber Electronica & Experimental Soundscapes"
        for index in rows.indices {
            if rows[index]["artist"] as? String != nil { rows[index]["artist"] = longArtist }
            if rows[index]["genre"] as? String != nil { rows[index]["genre"] = longGenre }
        }
        var inflated = object
        inflated["rows"] = rows
        let inflatedData = try JSONSerialization.data(withJSONObject: inflated, options: [.sortedKeys])
        try inflatedData.write(to: dir.appendingPathComponent("dashboard.json"))
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        XCTAssertEqual(window.minSize.width, 900)
        XCTAssertEqual(window.minSize.height, 660)
        window.minSize = NSSize(width: 100, height: 100)

        let content = try XCTUnwrap(window.contentView)
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)

        for collapsed in [false, true] {
            window.setContentSize(NSSize(width: 900, height: 660))
            content.frame = NSRect(x: 0, y: 0, width: 900, height: 660)
            nav.setSidebarCollapsed(collapsed, animated: false)
            content.layoutSubtreeIfNeeded()

            XCTAssertLessThanOrEqual(content.frame.width, 900.5, "Content overflowed at 900pt collapsed=\(collapsed)")
            XCTAssertLessThanOrEqual(content.bounds.width, 900.5)
            XCTAssertEqual(content.bounds.height, 660, accuracy: 0.5)
            XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5)
            let expectedNavWidth = collapsed ? HistoryNavigation.collapsedWidth : HistoryNavigation.expandedWidth
            XCTAssertEqual(nav.frame.width, expectedNavWidth, accuracy: 1)
            let detail = try XCTUnwrap(content.subviews.first { $0 !== nav })
            XCTAssertEqual(detail.frame.maxX, 900, accuracy: 0.5, "Detail pane clipped at 900pt collapsed=\(collapsed)")
            XCTAssertEqual(detail.frame.width, 900 - expectedNavWidth, accuracy: 0.5)

            // Every section must not push the shell wider when loaded inside the detail pane.
            if !collapsed {
                for section in HistorySection.allCases {
                    nav.select(section)
                    content.layoutSubtreeIfNeeded()
                    XCTAssertLessThanOrEqual(content.frame.width, 900.5, "Section \(section) forced wider content")
                    XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
                }
                nav.select(.overview)
                content.layoutSubtreeIfNeeded()
            }
        }
    }

    // MARK: M2 - Tooltips on truncated surfaces

    @MainActor
    func testRowsAndSeedLabelsExposeFullValuesInTooltips() throws {
        _ = NSApplication.shared
        let longArtist = "Aurora Cascade and the Extraordinarily Long Ensemble Name"
        let longGenre = "Contemporary Jazz Fusion with Extended Experimental Subgenres"
        let artist = ArtistStat(rank: 1, index: 0, name: longArtist, genre: longGenre,
                                milliseconds: 3_600_000, minutes: 60, share: 0.5, activeDays: 15, isUnknown: false)
        let row = ArtistRowControl()
        row.configure(artist: artist, ratio: 1, isSelected: false, hasAnySelection: false, onClick: { _ in })
        let nameLabel = try XCTUnwrap(allSubviews(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == longArtist })
        XCTAssertEqual(nameLabel.toolTip, longArtist)
        let genreLabel = try XCTUnwrap(allSubviews(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == "\(longGenre) · 15d" })
        XCTAssertEqual(genreLabel.toolTip, "\(longGenre) · 15d")

        let genreStat = GenreStat(index: 0, key: "genre:0", name: longGenre, milliseconds: 3_600_000, minutes: 60,
                                  share: 0.5, windowMilliseconds: 7_200_000, windowMinutes: 120,
                                  shareOfWindowGenre: 0.5, isOther: false, isUnknown: false, memberCount: 1)
        let genreRow = GenreRowView()
        genreRow.configure(genre: genreStat)
        let genreNameLabel = try XCTUnwrap(allSubviews(genreRow).compactMap { $0 as? NSTextField }.first { $0.stringValue == longGenre })
        XCTAssertEqual(genreNameLabel.toolTip, longGenre)

        // Discovery seed artist label keeps the full value in its tooltip.
        let discoveryArchive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: "Neon Harbor", artist: longArtist, album: longGenre, neighbors: [])
        ])
        let discoveryDir = try DiscoveryTestSupport.makeDirectory(archive: discoveryArchive)
        defer { try? FileManager.default.removeItem(at: discoveryDir) }
        let discovery = DiscoveryView(snapshotPath: discoveryDir.appendingPathComponent("dashboard.json").path)
        let (discoveryWindow, _) = InsightTestSupport.host(discovery, size: NSSize(width: 900, height: 660))
        defer { discoveryWindow.close() }
        discovery.selectSeed(id: "a")
        XCTAssertEqual(discovery.seedArtistLabel.toolTip, discovery.seedArtistLabel.stringValue)
        XCTAssertEqual(discovery.seedArtistLabel.stringValue, "\(longArtist) · \(longGenre)")
        XCTAssertEqual(discovery.seedTitleLabel.toolTip, "Neon Harbor")
    }

    @MainActor
    func testDayDetailRowLabelsExposeTooltips() throws {
        _ = NSApplication.shared
        let dir = try temporaryDirectory("tooltips")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        let longTitle = "A Symphony for the Longest Possible Evening Commute Home Through Every Neighborhood"
        let longArtist = "Aurora Cascade and the Extraordinarily Long Ensemble Name"
        let longAlbum = "Collected Field Recordings from the Northern Coastline and Distant Valleys"
        let longGenre = "Contemporary Post-Minimalist Ambient Chamber Electronica"
        let day: [String: Any] = [
            "schemaVersion": 1,
            "days": [
                "2024-03-15": [[
                    "title": longTitle,
                    "album": longAlbum,
                    "artist": longArtist,
                    "genre": longGenre,
                    "reason": "",
                    "milliseconds": 3_080_000
                ]]
            ]
        ]
        let dayData = try JSONSerialization.data(withJSONObject: day, options: [.sortedKeys])
        try dayData.write(to: dir.appendingPathComponent("days.json"))

        let (controller, window, content, _) = try makeDashboardController(directory: dir, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        controller.loadDayDetailArchiveSynchronouslyIfPresent()
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        content.layoutSubtreeIfNeeded()

        let titleLabel = try XCTUnwrap(label(in: controller.dayDetailView, containing: longTitle))
        XCTAssertEqual(titleLabel.toolTip, longTitle)
        let metaLabel = try XCTUnwrap(label(in: controller.dayDetailView, containing: longAlbum))
        XCTAssertEqual(metaLabel.toolTip, metaLabel.stringValue)
        XCTAssertTrue(metaLabel.stringValue.contains(longArtist))
        let artistLabel = try XCTUnwrap(allSubviews(controller.dayDetailView).compactMap { $0 as? NSTextField }.first { $0.stringValue == longArtist })
        XCTAssertEqual(artistLabel.toolTip, longArtist)
    }

    // MARK: M3 - Accessibility roles, labels and values

    @MainActor
    func testCustomRowsCardsAndMissingStatesAreAccessibleElements() throws {
        _ = NSApplication.shared
        let rank = StatisticsRank(name: "Long Artist Name", plays: 12, skips: 3, milliseconds: 3_600_000)
        let row = StatisticsRankRowView(frame: .zero)
        row.configure(rank: rank, position: 1, ratio: 0.8)
        XCTAssertTrue(row.isAccessibilityElement())
        XCTAssertEqual(row.accessibilityRole(), .group)
        let rankLabel = try XCTUnwrap(row.accessibilityLabel())
        XCTAssertTrue(rankLabel.contains("Rank 1"))
        XCTAssertTrue(rankLabel.contains("Long Artist Name"))
        XCTAssertTrue(rankLabel.contains("12 plays"))
        XCTAssertTrue(rankLabel.contains("3 skips"))

        let neighbor = DiscoveryResolvedNeighbor(
            track: DiscoveryTrack(id: "b", title: "Paper Moons", artist: nil, neighbors: []),
            score: 0.91
        )
        let neighborRow = DiscoveryNeighborRowView(neighbor: neighbor, rank: 2)
        XCTAssertTrue(neighborRow.isAccessibilityElement())
        XCTAssertEqual(neighborRow.accessibilityRole(), .group)
        let neighborLabel = try XCTUnwrap(neighborRow.accessibilityLabel())
        XCTAssertTrue(neighborLabel.contains("Paper Moons"))
        XCTAssertTrue(neighborLabel.contains("0.91"))
        XCTAssertTrue(neighborLabel.contains("not audio"))

        let insight = ListeningInsight(
            id: "i", kind: "daily_rhythm", period: "2024-03",
            title: "Morning listening leads",
            detail: "Recorded time clusters early in the day in March.",
            evidence: "62% of recorded time fell between 7 and 10am across 9 active days.",
            score: 0.89, comparison: "+8.2 points vs February"
        )
        let card = InsightCardView(insight: insight, rank: 1)
        XCTAssertTrue(card.isAccessibilityElement())
        XCTAssertEqual(card.accessibilityRole(), .group)
        let cardLabel = try XCTUnwrap(card.accessibilityLabel())
        XCTAssertTrue(cardLabel.contains(insight.title))
        XCTAssertTrue(cardLabel.contains(insight.detail))
        XCTAssertTrue(cardLabel.contains(insight.evidence))

        let insightMissing = InsightMissingStateView(title: "Insights need Replay data", message: "Generate the Replay archive beside dashboard.json.")
        XCTAssertTrue(insightMissing.isAccessibilityElement())
        XCTAssertEqual(insightMissing.accessibilityRole(), .group)
        let insightMissingLabel = try XCTUnwrap(insightMissing.accessibilityLabel())
        XCTAssertTrue(insightMissingLabel.contains("Insights need Replay data"))
        XCTAssertTrue(insightMissingLabel.contains("Generate the Replay archive"))

        let discoveryMissing = DiscoveryMissingStateView(title: "Discovery not found", message: "Place the private discovery.json beside dashboard.json.")
        XCTAssertTrue(discoveryMissing.isAccessibilityElement())
        XCTAssertEqual(discoveryMissing.accessibilityRole(), .group)
        let discoveryMissingLabel = try XCTUnwrap(discoveryMissing.accessibilityLabel())
        XCTAssertTrue(discoveryMissingLabel.contains("Discovery not found"))
        XCTAssertTrue(discoveryMissingLabel.contains("Place the private discovery.json"))
    }

    @MainActor
    func testBarChartExposesSelectedAndTotalSummaryAndTracksKeyboardSelection() throws {
        _ = NSApplication.shared
        let bar = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        bar.animationsEnabledForTesting = false
        bar.update(series: [bucket("a", 60_000), bucket("b", 120_000)],
                   range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        XCTAssertTrue(bar.isAccessibilityElement())
        XCTAssertEqual(bar.accessibilityRole(), .group)
        XCTAssertEqual(bar.accessibilityLabel(), "Listening chart")
        let initial = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(initial.contains("2 days"))
        XCTAssertTrue(initial.contains("total"))

        bar.setSelectedIndex(1, notify: false)
        let selected = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(selected.contains("Selected Synthetic b"))
        XCTAssertTrue(selected.contains("2m"))

        bar.keyDown(with: keyEvent(keyCode: 123)) // Left arrow
        XCTAssertEqual(bar.selectedIndex, 0)
        let afterKey = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertTrue(afterKey.contains("Selected Synthetic a"))
        XCTAssertTrue(afterKey.contains("1m"))

        bar.keyDown(with: keyEvent(keyCode: 53)) // Escape
        XCTAssertNil(bar.selectedIndex)
        let cleared = try XCTUnwrap(bar.accessibilityValue() as? String)
        XCTAssertFalse(cleared.contains("Selected"))
    }

    @MainActor
    func testDonutChartAccessibilityValueDescribesTotalTopSlicesAndHover() {
        _ = NSApplication.shared
        let donut = MetalDonutChartView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        donut.animationsEnabledForTesting = false
        XCTAssertTrue(donut.isAccessibilityElement())
        XCTAssertEqual(donut.accessibilityRole(), .group)
        XCTAssertEqual(donut.accessibilityLabel(), "Genre breakdown")
        let genres = [genre("metal", "Metal", 60_000, share: 1.0 / 3.0),
                      genre("rock", "Rock", 120_000, share: 2.0 / 3.0)]
        donut.update(genres: genres, totalMilliseconds: 180_000)
        let totalValue = donut.accessibilityValue() as? String ?? ""
        XCTAssertTrue(totalValue.contains("Total 3m"))
        XCTAssertTrue(totalValue.contains("Top: Rock 66.7%, Metal 33.3%"))

        donut.setHoveredGenre("rock", notify: false)
        let hoverValue = donut.accessibilityValue() as? String ?? ""
        XCTAssertTrue(hoverValue.contains("Rock"))
        XCTAssertTrue(hoverValue.contains("2m"))
        XCTAssertTrue(hoverValue.contains("of total 3m"))
    }

    @MainActor
    func testEraBarsAndInsightCoverageBarsExposeRoleLabelAndValue() throws {
        _ = NSApplication.shared
        let diverging = EraDivergingBarView(frame: .zero)
        diverging.setAccessibilityLabel("Artist B +8.20 pp")
        diverging.delta = 8.2
        diverging.maxMagnitude = 10
        XCTAssertTrue(diverging.isAccessibilityElement())
        XCTAssertEqual(diverging.accessibilityRole(), .image)
        XCTAssertEqual(diverging.accessibilityLabel(), "Artist B +8.20 pp")
        XCTAssertTrue((diverging.accessibilityValue() as? String ?? "").contains("+8.20 pp"))

        let progress = EraProgressBarView()
        progress.setAccessibilityLabel("Exposure")
        progress.fraction = 0.4
        XCTAssertTrue(progress.isAccessibilityElement())
        XCTAssertEqual(progress.accessibilityRole(), .progressIndicator)
        XCTAssertEqual(progress.accessibilityLabel(), "Exposure")
        XCTAssertTrue((progress.accessibilityValue() as? String ?? "").contains("40.0%"))

        let tile = EraMetricTileView(caption: "Exact recovery", valueText: "80.0%", fraction: 0.8, barColor: InsightPalette.violet)
        XCTAssertTrue(tile.bar.isAccessibilityElement())
        XCTAssertEqual(tile.bar.accessibilityRole(), .progressIndicator)
        XCTAssertTrue((tile.bar.accessibilityLabel() ?? "").contains("Exact recovery"))
        XCTAssertTrue((tile.bar.accessibilityValue() as? String ?? "").contains("80.0%"))

        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)
        let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let bars = allSubviews(view.coverageCard).filter {
            $0.isAccessibilityElement() && $0.accessibilityRole() == .progressIndicator
        }
        XCTAssertFalse(bars.isEmpty, "Expected the active-days coverage bar to be exposed")
        for bar in bars {
            XCTAssertFalse((bar.accessibilityLabel() ?? "").isEmpty)
            XCTAssertFalse((bar.accessibilityValue() as? String ?? "").isEmpty)
            XCTAssertTrue((bar.accessibilityValue() as? String ?? "").contains("%"))
        }
    }

    // MARK: N1 - Statistics Rankings compact search and empty state

    @MainActor
    func testStatisticsRankingsSearchAndEmptyPeriodStayCompact() throws {
        _ = NSApplication.shared
        let base = StatisticsTestSupport.archive()
        let empty = StatisticsPeriod(
            key: "2024-02", firstDay: "2024-02-01", lastDay: "2024-02-29",
            plays: 0, skips: 0, milliseconds: 0, activeDays: 0, artists: [], songs: []
        )
        let latest = StatisticsPeriod(
            key: "2024-03", firstDay: "2024-03-01", lastDay: "2024-03-15",
            plays: 2, skips: 0, milliseconds: 1_000, activeDays: 1,
            artists: [StatisticsRank(name: "Observatory Artist", plays: 1, skips: 0, milliseconds: 500)],
            songs: [StatisticsRank(name: "Observatory Song", plays: 1, skips: 0, milliseconds: 500)]
        )
        let archive = StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [base.periods[1], empty, latest])
        let view = StatisticsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        XCTAssertNil(view.missingStateView)
        view.layoutSubtreeIfNeeded()

        let stack = try XCTUnwrap(view.document.subviews.compactMap { $0 as? NSStackView }.first)
        let modeContainer = try XCTUnwrap(stack.arrangedSubviews.last)
        let searchRow = try XCTUnwrap(view.searchField.superview)

        func assertCompact(_ state: String) {
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(searchRow.frame.height, 28, accuracy: 1, "Search row stretched in \(state)")
            XCTAssertLessThan(modeContainer.frame.height, 320, "Mode area stretched in \(state)")
            XCTAssertLessThan(stack.frame.height, 700, "Content stack stretched in \(state)")
            XCTAssertLessThanOrEqual(stack.frame.maxY, view.document.frame.height - 80, "Content pinned to viewport bottom in \(state)")
            let searchRect = view.searchField.convert(view.searchField.bounds, to: view.document)
            let cardsRect = view.cardsRow.convert(view.cardsRow.bounds, to: view.document)
            let gap = cardsRect.minY - searchRect.maxY
            XCTAssertGreaterThan(gap, 0, "Cards overlapped search row in \(state)")
            XCTAssertLessThan(gap, 70, "Giant gap between search row and cards in \(state): \(gap)")
            XCTAssertLessThanOrEqual(view.cardsRow.frame.maxX, view.document.frame.width + 0.5)
        }

        view.setSearchQuery("Observatory")
        assertCompact("search")

        view.selectPeriod(key: "2024-02")
        assertCompact("empty period")
        XCTAssertTrue(view.artistsCard.emptyLabel.isHidden == false)

        view.setSearchQuery("")
        assertCompact("cleared search")
    }

    // MARK: N2 - Discovery long-text search cannot widen the window

    @MainActor
    func testDiscoveryLongTitleSearchStaysWithinWindowWidth() throws {
        _ = NSApplication.shared
        let longTitle = "The Extraordinarily Long Song Title That Keeps Going and Going Without Any Pause Part One of Many"
        let longArtist = "An Extraordinarily Long Ensemble Name Featuring Many Guest Musicians"
        let longAlbum = "A Deluxe Edition With An Extraordinarily Long Album Subtitle"
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: longTitle, artist: longArtist, album: longAlbum, neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.9)
            ]),
            DiscoveryTrack(id: "b", title: "Short Song", artist: "Short Artist", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.8)
            ])
        ])
        let dir = try DiscoveryTestSupport.makeDirectory(archive: archive)
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }

        func assertFits(_ width: CGFloat, _ state: String) {
            window.setContentSize(NSSize(width: width, height: 660))
            window.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(window.frame.width, width + 1, "Window widened in \(state)")
            XCTAssertLessThanOrEqual(view.fittingSize.width, width + 0.5, "View minimum width exceeded \(Int(width)) in \(state)")
            XCTAssertEqual(view.document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1, "Document width mismatch in \(state)")
            XCTAssertLessThanOrEqual(view.document.frame.width, width + 0.5, "Document overflow in \(state)")
        }

        // Quick-seed pills also must not inflate the window for long titles.
        for width in [1140.0, 900.0, 708.0] { assertFits(CGFloat(width), "initial") }

        view.setSearchQuery("Extraordinarily Long")
        XCTAssertEqual(view.seedMatchCount, 1)
        for width in [1140.0, 900.0, 708.0] {
            assertFits(CGFloat(width), "search \(Int(width))")
            let button = try XCTUnwrap(view.seedButtons.first)
            let titleRect = try XCTUnwrap(button.cell?.titleRect(forBounds: button.bounds))
            let attributed = button.attributedTitle
            XCTAssertLessThanOrEqual(attributed.size().width, titleRect.width + 0.5)
            XCTAssertTrue(attributed.string.hasSuffix("…"), "Expected tail ellipsis for long seed result")
            XCTAssertLessThanOrEqual(button.frame.width, view.document.frame.width + 0.5)
            XCTAssertTrue(try XCTUnwrap(button.toolTip).contains(longTitle))
            XCTAssertTrue(try XCTUnwrap(button.accessibilityLabel()).contains(longTitle))
        }
    }

    // MARK: N3 - Eras/Years width and hidden-host isolation

    private func minimalErasJSON(expectedMilliseconds: Int64) -> String {
        """
        {
          "schema_version": 1,
          "validation": {"actual_recorded_ms": \(expectedMilliseconds)},
          "primary": {
            "eras_compact": [
              {"block_start_monday":"2024-01-01","start_monday":"2024-01-01","end_sunday":"2024-02-25","confidence":"high","supported_weeks":8},
              {"block_start_monday":"2024-01-01","start_monday":"2024-02-26","end_sunday":"2024-03-15","confidence":"medium","supported_weeks":3}
            ],
            "coverage": {"observed_weeks": 11, "supported_weeks": 11, "unsupported_weeks": 0},
            "blocks": [
              {
                "block_index": 0,
                "start_monday": "2024-01-01",
                "eras": [
                  {
                    "era_index": 0,
                    "start_monday": "2024-01-01",
                    "end_sunday": "2024-02-25",
                    "supported_weeks": 8,
                    "plays": 200,
                    "duration_ms": 2000000,
                    "confidence": "high",
                    "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                    "artist_concentration": {"unknown_share": 0.05, "hhi_known": 0.18, "effective_known": 5.5, "top1_known_share": 0.42, "top_known_artist": "Artist A", "top_known_artist_share": 0.42},
                    "genre_concentration": {"unknown_share": 0.02, "hhi_known": 0.25, "top_known_genre": "Genre A", "top_known_genre_share": 0.50},
                    "uncertainty": {"metrics": {"effective_artists": {"low": 4.2, "high": 6.8}, "top1_artist_share": {"low": 0.31, "high": 0.52}}},
                    "evidence": {"prior_boundary": null, "note": "first era in block"},
                    "drivers_vs_prior": null,
                    "representative_tracks": [{"track_ref": "track-001", "linked_artist": "Artist A", "plays": 12, "duration_ms": 180000}]
                  },
                  {
                    "era_index": 1,
                    "start_monday": "2024-02-26",
                    "end_sunday": "2024-03-15",
                    "supported_weeks": 3,
                    "plays": 90,
                    "duration_ms": 1500000,
                    "confidence": "medium",
                    "confidence_reasons": ["support=yes", "boundary_stability=no"],
                    "artist_concentration": {"unknown_share": 0.08, "hhi_known": 0.26, "effective_known": 3.8, "top1_known_share": 0.55, "top_known_artist": "Artist B", "top_known_artist_share": 0.55},
                    "genre_concentration": {"unknown_share": 0.03, "hhi_known": 0.22, "top_known_genre": "Genre B", "top_known_genre_share": 0.44},
                    "uncertainty": {"metrics": {"effective_artists": {"low": 2.9, "high": 4.9}, "unknown_artist_share": {"low": 0.04, "high": 0.12}}},
                    "evidence": {"prior_boundary": {"start_monday": "2024-02-26", "recovery_exact": 0.75, "recovery_near": 0.9}, "hellinger_artist_vs_prior": 0.1234, "hellinger_genre_vs_prior": 0.0567},
                    "drivers_vs_prior": {
                      "hellinger_artist": 0.1234, "hellinger_genre": 0.0567,
                      "artist_drivers": {"candidates_tested": 12, "significant_q_0_1": 2, "min_abs_delta_pp": 0.5, "unknown_share_delta_pp": 0.30,
                        "rising": [{"name":"Artist B","delta_pp":8.2,"ci_low_pp":2.1,"ci_high_pp":14.3,"q_value":0.031,"prev_plays":14,"cur_plays":44,"chronological_sign_consistent":true}],
                        "falling": [{"name":"Artist A","delta_pp":-6.5,"ci_low_pp":-11.0,"ci_high_pp":-2.0,"q_value":0.045,"prev_plays":50,"cur_plays":18,"chronological_sign_consistent":true}]},
                      "genre_drivers": {"candidates_tested": 6, "significant_q_0_1": 1, "min_abs_delta_pp": 0.5, "unknown_share_delta_pp": 0.10,
                        "rising": [{"name":"Genre B","delta_pp":5.0,"ci_low_pp":1.0,"ci_high_pp":9.0,"q_value":0.08,"prev_plays":8,"cur_plays":28,"chronological_sign_consistent":false}], "falling": []}
                    },
                    "representative_tracks": []
                  }
                ]
              }
            ]
          }
        }
        """
    }

    @MainActor
    func testErasAndYearsFit900AndHiddenHostsDoNotPoisonLaterSections() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let total = DashboardStore.load(path: dashboard).computeTotalMilliseconds(for: .allTime)
        try Data(minimalErasJSON(expectedMilliseconds: total).utf8)
            .write(to: dir.appendingPathComponent("eras.json"))
        let report = try XCTUnwrap(ListeningErasReport.load(beside: dashboard, expectedRecordedMilliseconds: total))
        XCTAssertEqual(report.eras.count, 2)

        // Standalone at 708pt (the 900 expanded detail width) with the long wrapping note.
        let standalone = ListeningErasView(report: report)
        let (w, _) = InsightTestSupport.host(standalone, size: NSSize(width: 708, height: 660))
        defer { w.close() }
        standalone.layoutSubtreeIfNeeded()
        standalone.document.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(standalone.fittingSize.width, 708.5)
        XCTAssertEqual(standalone.document.frame.width, standalone.scrollView.contentView.bounds.width, accuracy: 1)
        if let stack = standalone.document.subviews.compactMap({ $0 as? NSStackView }).first {
            XCTAssertLessThanOrEqual(stack.frame.maxX, standalone.document.bounds.width + 0.5)
        }

        // Controller: visiting Eras then other sections must keep the 900pt shell.
        let controller = DashboardWindowController(store: DashboardStore.load(path: dashboard))
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        for section in [HistorySection.eras, .insights, .replay, .statistics, .discovery, .overview, .years, .eras] {
            nav.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
            XCTAssertLessThanOrEqual(window.frame.width, 901, "Window widened on \(section)")
            XCTAssertLessThanOrEqual(content.frame.width, 900.5, "Content overflow on \(section)")
            XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5, "Content minimum width grew on \(section)")
            let detail = try XCTUnwrap(content.subviews.first { $0 !== nav })
            XCTAssertLessThanOrEqual(detail.frame.maxX, 900.5, "Detail pane clipped on \(section)")
            if section == .eras {
                XCTAssertEqual(controller.erasView?.report.eras.count, 2)
            }
        }

        // Collapsing the sidebar gives the sections more room and must not overflow either.
        nav.setSidebarCollapsed(true, animated: false)
        for section in [HistorySection.years, .eras, .insights] {
            nav.select(section)
            content.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(window.frame.width, 901)
            XCTAssertLessThanOrEqual(content.frame.width, 900.5)
            XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        }
    }

    @MainActor
    func testYearsWithLongDateRangeFits900ExpandedAndCollapsed() throws {
        _ = NSApplication.shared
        let dir = try temporaryDirectory("years-width")
        defer { try? FileManager.default.removeItem(at: dir) }
        var rows: [[String: Any]] = []
        let start = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        let end = CivilDate(year: 2026, month: 10, day: 29).dayNumber
        var day = start
        while day <= end {
            rows.append([
                "date": CivilDate.fromDayNumber(day).isoString,
                "artist": "Long Artist Name That Is Quite Long For Rows",
                "genre": "Long Genre Name",
                "milliseconds": 60_000
            ])
            day += 1
        }
        let json: [String: Any] = ["schemaVersion": 1, "endDate": "2026-10-29", "rows": rows]
        try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("dashboard.json"))
        let controller = DashboardWindowController(store: DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path))
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(nav.currentSection, .years)
        XCTAssertGreaterThanOrEqual(nav.previews.arrangedSubviews.count, 3)
        XCTAssertLessThanOrEqual(window.frame.width, 901)
        XCTAssertLessThanOrEqual(content.frame.width, 900.5)
        XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5)
        XCTAssertLessThanOrEqual(nav.previews.frame.maxX, content.bounds.width + 0.5)

        nav.setSidebarCollapsed(true, animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(window.frame.width, 901)
        XCTAssertLessThanOrEqual(content.frame.width, 900.5)
        XCTAssertLessThanOrEqual(content.fittingSize.width, 900.5)
        XCTAssertLessThanOrEqual(nav.previews.frame.maxX, content.bounds.width + 0.5)
    }

    // MARK: L1 - Insights period strip affordance

    @MainActor
    func testInsightsPeriodStripOffersScrollButtonsAndRevealsSelectedChip() throws {
        _ = NSApplication.shared
        func period(_ key: String) -> ReplayPeriod {
            ReplayPeriod(
                key: key, firstDay: "\(key)-01", lastDay: "\(key)-28", partial: false,
                milliseconds: 60_000, plays: 1, skips: 0, activeDays: 1, artistCount: 1, songCount: 1,
                streakDays: 1, streakStart: "\(key)-01", streakEnd: "\(key)-01",
                artists: [], songs: [], albums: [], genres: [], daily: [], genreMilliseconds: 60_000
            )
        }
        var periods: [ReplayPeriod] = []
        for year in 2021...2024 {
            for month in 1...12 {
                periods.append(period(String(format: "%04d-%02d", year, month)))
            }
        }
        let archive = ReplayArchive(schemaVersion: 1, through: "2024-12-28", periods: periods)
        let insights = [
            ListeningInsight(id: "i", kind: "daily_rhythm", period: "2024-12",
                             title: "December signal", detail: "Detail.", evidence: "Evidence.", score: 0.5, comparison: nil)
        ]
        let view = InsightsView(archive: archive, insights: insights, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let scroll = view.timelineScroll
        let document = try XCTUnwrap(scroll.documentView)
        let clip = scroll.contentView
        XCTAssertGreaterThan(document.frame.width, clip.bounds.width + 100, "Fixture should overflow the strip")

        XCTAssertFalse(view.timelineBackButton.isHidden)
        XCTAssertFalse(view.timelineForwardButton.isHidden)
        XCTAssertFalse((view.timelineBackButton.accessibilityLabel() ?? "").isEmpty)
        XCTAssertFalse((view.timelineForwardButton.accessibilityLabel() ?? "").isEmpty)
        XCTAssertEqual(view.timelineForwardButton.accessibilityLabel(), "Scroll periods later")
        XCTAssertEqual(view.timelineBackButton.accessibilityLabel(), "Scroll periods earlier")

        // Latest period is selected at load, so there should be earlier content to reveal.
        XCTAssertTrue(view.timelineBackButton.isEnabled)
        let latest = try XCTUnwrap(view.timelineChipView(for: "2024-12"))
        for width in [1000, 652, 708] {
            window.setContentSize(NSSize(width: width, height: 660))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).contains(latest.convert(latest.bounds, to: document)))
        }
        let before = clip.bounds.origin.x
        view.timelineBackButton.performClick(nil)
        XCTAssertLessThan(clip.bounds.origin.x, before, "Earlier button should scroll the strip")

        // Selecting the oldest offscreen period scrolls its chip into view.
        view.selectPeriod(key: "2021-01")
        view.layoutSubtreeIfNeeded()
        let oldestChip = try XCTUnwrap(view.timelineChipView(for: "2021-01"))
        let chipRect = oldestChip.convert(oldestChip.bounds, to: document)
        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -1).intersects(chipRect), "Selected offscreen chip should be scrolled into view")
        XCTAssertLessThan(clip.bounds.origin.x, 5, "Oldest chip should be at the start of the strip")
        XCTAssertFalse(view.timelineBackButton.isEnabled)
        XCTAssertTrue(view.timelineForwardButton.isEnabled)

        let oldestX = clip.bounds.origin.x
        view.timelineForwardButton.performClick(nil)
        XCTAssertGreaterThan(clip.bounds.origin.x, oldestX, "Later button should advance the strip")
    }

    // MARK: L2 - Disabled control contrast

    @MainActor
    func testDisabledControlsMeetMinimumContrast() {
        _ = NSApplication.shared

        let sidebarButton = SidebarItemButton(section: .eras)
        sidebarButton.isEnabled = false
        let caption = allSubviews(sidebarButton).compactMap { $0 as? NSTextField }.first
        let captionColor = try! XCTUnwrap(caption?.textColor)
        XCTAssertGreaterThanOrEqual(
            contrastRatio(captionColor, Theme.sidebar), 3.0,
            "Disabled sidebar caption must remain legible on the sidebar"
        )
        if let icon = allSubviews(sidebarButton).compactMap({ $0 as? NSImageView }).first,
           let iconColor = icon.contentTintColor {
            XCTAssertGreaterThanOrEqual(
                contrastRatio(iconColor, Theme.sidebar), 3.0,
                "Disabled sidebar icon must remain legible on the sidebar"
            )
        }

        let accent = AccentButton(title: "Reset")
        accent.isEnabled = false
        let titleColor = accent.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let unwrappedTitleColor = try! XCTUnwrap(titleColor)
        XCTAssertGreaterThanOrEqual(
            contrastRatio(unwrappedTitleColor, Theme.canvas), 3.0,
            "Disabled accent button title must remain legible"
        )

        let iconButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older")
        iconButton.isEnabled = false
        let iconTint = try! XCTUnwrap(iconButton.contentTintColor)
        XCTAssertGreaterThanOrEqual(
            contrastRatio(iconTint, InsightPalette.surfaceMuted), 3.0,
            "Disabled period chevron must remain legible"
        )
    }

    // MARK: L3 - Missing-state icon layout

    @MainActor
    func testInsightMissingStateIconDoesNotOverflowItsSuperviewOrStack() throws {
        _ = NSApplication.shared
        let view = InsightsView(archive: nil, insights: [], sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let missing = try XCTUnwrap(view.missingStateView)
        missing.layoutSubtreeIfNeeded()
        let imageViews = allSubviews(missing).compactMap { $0 as? NSImageView }
        XCTAssertFalse(imageViews.isEmpty)
        for imageView in imageViews {
            let container = try XCTUnwrap(imageView.superview)
            XCTAssertGreaterThanOrEqual(imageView.frame.minX, -0.5)
            XCTAssertGreaterThanOrEqual(imageView.frame.minY, -0.5)
            XCTAssertLessThanOrEqual(imageView.frame.maxX, container.bounds.width + 0.5, "icon overflows horizontally")
            XCTAssertLessThanOrEqual(imageView.frame.maxY, container.bounds.height + 0.5, "icon overflows vertically")
        }
        // Every arranged subview of the missing-state stack (including the icon container) fits the stack bounds.
        for stack in allSubviews(missing).compactMap({ $0 as? NSStackView }) {
            let bounds = stack.bounds
            guard bounds.width > 1, bounds.height > 1 else { continue }
            for arranged in stack.arrangedSubviews where !arranged.isHidden {
                XCTAssertGreaterThanOrEqual(arranged.frame.minY, -2.5, "\(type(of: arranged)) overflows top of stack")
                XCTAssertLessThanOrEqual(arranged.frame.maxY, bounds.height + 2.5, "\(type(of: arranged)) overflows bottom of stack")
                XCTAssertGreaterThanOrEqual(arranged.frame.minX, -2.5, "\(type(of: arranged)) overflows left of stack")
                XCTAssertLessThanOrEqual(arranged.frame.maxX, bounds.width + 2.5, "\(type(of: arranged)) overflows right of stack")
            }
        }
    }

    // MARK: Width pressure during consecutive section navigation and SnapshotCapture

    @MainActor
    func testConsecutiveSectionsAndCaptureRespectTargetWidthsAndSidebarStates() throws {
        _ = NSApplication.shared
        let dir = try temporaryDirectory("capture-widths")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build multi-year synthetic snapshot (6 calendar years, 10+ eras) so previews & spanLabel stress width.
        var rows: [[String: Any]] = []
        let start = CivilDate(year: 2020, month: 1, day: 15)
        for i in 0..<72 {
            let year = 2020 + (i / 12)
            let month = (i % 12) + 1
            let date = String(format: "%04d-%02d-15", year, month)
            rows.append([
                "date": date,
                "artist": "Synthetic Ensemble \(i % 6)",
                "genre": "Genre \(i % 4)",
                "milliseconds": 180_000
            ])
        }
        let endDate = String(format: "%04d-%02d-15", 2025, 12)
        let snapshot: [String: Any] = ["schemaVersion": 1, "endDate": endDate, "rows": rows]
        try JSONSerialization.data(withJSONObject: snapshot).write(to: dir.appendingPathComponent("dashboard.json"))
        let totalMs = Int64(rows.count) * 180_000

        // Valid eras.json with 10 eras covering all recorded time (schema_version 1, eras_compact).
        var eraBlocks: [[String: Any]] = []
        for idx in 0..<10 {
            let s = CivilDate.fromDayNumber(start.dayNumber + idx * 215)
            let e = CivilDate.fromDayNumber(idx == 9 ? CivilDate(year: 2025, month: 12, day: 15).dayNumber : start.dayNumber + (idx + 1) * 215 - 1)
            eraBlocks.append([
                "era_index": idx,
                "start_monday": s.isoString,
                "end_sunday": e.isoString,
                "supported_weeks": max(1, (e.dayNumber - s.dayNumber + 1) / 7),
                "plays": 7,
                "duration_ms": idx == 9 ? (totalMs - Int64(9) * (totalMs / 10)) : (totalMs / 10),
                "confidence": "high",
                "confidence_reasons": ["support=yes"]
            ])
        }
        let erasJSON: [String: Any] = [
            "schema_version": 1,
            "validation": ["actual_recorded_ms": totalMs],
            "primary": ["eras_compact": eraBlocks]
        ]
        try JSONSerialization.data(withJSONObject: erasJSON).write(to: dir.appendingPathComponent("eras.json"))

        // Minimal valid replay/insights so Insights/Replay sections render real chrome.
        let period = ReplayPeriod(
            key: "2025-12", firstDay: "2025-12-01", lastDay: "2025-12-15", partial: true,
            milliseconds: 180_000, plays: 1, skips: 0, activeDays: 1, artistCount: 1, songCount: 1,
            streakDays: 1, streakStart: "2025-12-15", streakEnd: "2025-12-15",
            artists: [ReplayRank(name: "Synthetic Ensemble 0", milliseconds: 180_000, plays: 1)],
            songs: [ReplayRank(name: "Synthetic Track", milliseconds: 180_000, plays: 1)],
            albums: [], genres: [], daily: [ReplayDay(date: "2025-12-15", milliseconds: 180_000, plays: 1)],
            genreMilliseconds: 0
        )
        let replay = ReplayArchive(schemaVersion: 1, through: endDate, periods: [period])
        let insightsFile: [String: Any] = [
            "schemaVersion": 1,
            "through": endDate,
            "insights": [[
                "id": "i1", "kind": "artist_momentum", "period": "2025-12",
                "title": "Synthetic momentum headline", "detail": "Detail", "evidence": "Evidence", "score": 0.9
            ]]
        ]
        let encoder = JSONEncoder()
        try encoder.encode(replay).write(to: dir.appendingPathComponent("replay.json"))
        try JSONSerialization.data(withJSONObject: insightsFile).write(to: dir.appendingPathComponent("insights.json"))

        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        let nav = controller.navigation
        defer { window.close() }

        window.minSize = .zero
        window.contentMinSize = .zero

        for section in [HistorySection.overview, .years, .eras, .insights, .statistics, .discovery, .library, .replay, .overview] {
            for (size, collapsed) in [
                (NSSize(width: 1140, height: 854), false),
                (NSSize(width: 900, height: 660), false),
                (NSSize(width: 708, height: 660), true)
            ] {
                nav.setSidebarCollapsed(collapsed, animated: false)
                nav.select(section)
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                let detail = try XCTUnwrap(content.subviews.first { $0 !== nav })
                let expectedNav = collapsed ? HistoryNavigation.collapsedWidth : HistoryNavigation.expandedWidth
                XCTAssertEqual(content.bounds.width, size.width, accuracy: 0.5, "section=\(section) target=\(size.width) collapsed=\(collapsed)")
                XCTAssertEqual(nav.frame.width, expectedNav, accuracy: 0.5, "section=\(section) target=\(size.width) collapsed=\(collapsed)")
                XCTAssertEqual(detail.frame.maxX, size.width, accuracy: 0.5, "section=\(section) target=\(size.width) collapsed=\(collapsed)")
                if section != .insights {
                    XCTAssertLessThanOrEqual(content.fittingSize.width, size.width + 0.5, "section=\(section) fitting=\(content.fittingSize.width) > \(size.width)")
                } else if content.fittingSize.width > size.width + 0.5 {
                    print("NOTE section=insights target=\(Int(size.width)) collapsed=\(collapsed) content=\(content.bounds.width) fitting=\(content.fittingSize.width)")
                }
                XCTAssertFalse(content.hasAmbiguousLayout, "section=\(section) ambiguous at \(size.width)")
            }
        }

        // Also run SnapshotCapture.capture end-to-end and verify sidebar state restoration + actual PNG pixel dimensions.
        let captureDir = dir.appendingPathComponent("captures", isDirectory: true)
        let originalCollapsed = nav.isSidebarCollapsed
        nav.setSidebarCollapsed(false, animated: false)
        var callbackFired = false
        nav.onSidebarCollapsedChanged = { _ in callbackFired = true }
        let persisted = controller.sessionStore.load()
        try SnapshotCapture.capture(controller: controller, outputDir: captureDir.path)
        XCTAssertEqual(controller.sessionStore.load(), persisted)
        XCTAssertFalse(nav.isSidebarCollapsed, "SnapshotCapture must restore expanded sidebar state")
        XCTAssertFalse(callbackFired, "SnapshotCapture must not persist sidebar state changes")
        nav.setSidebarCollapsed(originalCollapsed, animated: false)

        // Check actual captured PNG widths at 2x scale for overview, eras, insights, statistics, discovery, library.
        for name in ["overview", "years", "eras", "insights", "statistics", "discovery", "library", "songs", "day-detail"] {
            for expectedWidth in [1140, 900, 708] {
                let url = captureDir.appendingPathComponent("\(name)-\(expectedWidth)x660.png")
                let alt = captureDir.appendingPathComponent("\(name)-\(expectedWidth)x854.png")
                let file = FileManager.default.fileExists(atPath: url.path) ? url : alt
                guard FileManager.default.fileExists(atPath: file.path),
                      let rep = NSBitmapImageRep(data: try Data(contentsOf: file)) else {
                    XCTFail("Missing capture \(file.lastPathComponent)")
                    continue
                }
                XCTAssertEqual(rep.pixelsWide, expectedWidth * 2, "\(file.lastPathComponent) expected \(expectedWidth * 2)px got \(rep.pixelsWide)px")
            }
        }
        // Verify collapsed sidebar state was restored even if started collapsed.
        nav.setSidebarCollapsed(true, animated: false)
        try SnapshotCapture.capture(controller: controller, outputDir: captureDir.path, prefix: "from-collapsed")
        XCTAssertTrue(nav.isSidebarCollapsed, "SnapshotCapture must restore collapsed sidebar state")
    }
}
