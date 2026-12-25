import AppKit
import XCTest
@testable import ListeningHistory

enum StatisticsTestSupport {
    static let through = "2024-03-15"

    static func rank(_ name: String, plays: Int, skips: Int = 0, ms: Int64) -> StatisticsRank {
        StatisticsRank(name: name, plays: plays, skips: skips, milliseconds: ms)
    }

    static func archive() -> StatisticsArchive {
        let allArtists = [
            rank("Artist 01", plays: 50, skips: 3, ms: 4_000_000),
            rank("Artist 02", plays: 40, skips: 2, ms: 3_000_000),
            rank("Artist 03", plays: 30, skips: 8, ms: 2_000_000)
        ]
        let allSongs = [
            rank("Song 01", plays: 22, skips: 2, ms: 1_800_000),
            rank("Song 02", plays: 18, skips: 1, ms: 1_500_000)
        ]
        return StatisticsArchive(
            schemaVersion: 1,
            through: through,
            periods: [
                StatisticsPeriod(key: "2024-03", firstDay: "2024-03-01", lastDay: "2024-03-15",
                                 plays: 45, skips: 4, milliseconds: 3_500_000, activeDays: 6,
                                 artists: Array(allArtists.prefix(2)), songs: Array(allSongs.prefix(1))),
                StatisticsPeriod(key: "all", firstDay: "2023-12-16", lastDay: "2024-03-15",
                                 plays: 150, skips: 12, milliseconds: 12_000_000, activeDays: 20,
                                 artists: allArtists, songs: allSongs),
                StatisticsPeriod(key: "2024", firstDay: "2024-01-01", lastDay: "2024-03-15",
                                 plays: 105, skips: 8, milliseconds: 8_500_000, activeDays: 14,
                                 artists: allArtists, songs: allSongs)
            ]
        )
    }

    static func write(_ archive: StatisticsArchive = archive(), to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(archive).write(to: dir.appendingPathComponent("statistics.json"))
    }

    static func makeDirectory(includeStatistics: Bool = true) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("statistics-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        if includeStatistics { try write(to: dir) }
        return dir
    }
}

final class StatisticsModelTests: XCTestCase {
    func testLoadsSiblingV1AndNormalizesOrdering() throws {
        let dir = try StatisticsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(StatisticsArchive.load(beside: dashboard))
        XCTAssertEqual(archive.through, "2024-03-15")
        XCTAssertEqual(archive.periods.map(\.key), ["all", "2024", "2024-03"])
        XCTAssertEqual(archive.periods[0].plays, 150)
        XCTAssertEqual(archive.periods[0].skips, 12)
        XCTAssertEqual(archive.periods[0].milliseconds, 12_000_000)
        XCTAssertEqual(archive.periods[0].activeDays, 20)
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "all"), "All time")
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "2024"), "2024")
        XCTAssertEqual(StatisticsPresentation.periodTitle(for: "2024-03"), "Mar 2024")
        XCTAssertEqual(StatisticsPresentation.rangeLabel(for: archive.periods[0]), "Dec 16, 2023 – Mar 15, 2024")

        XCTAssertNil(StatisticsArchive.load(beside: nil))
        XCTAssertNil(StatisticsArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testTop100DropsExtraRanksAndTieBreaksByMillisecondsThenName() throws {
        var ranks = [
            StatisticsTestSupport.rank("Zeta", plays: 10, ms: 500),
            StatisticsTestSupport.rank("Alpha", plays: 10, ms: 500),
            StatisticsTestSupport.rank("Long", plays: 10, ms: 900),
            StatisticsTestSupport.rank("Lower", plays: 9, ms: 9999)
        ]
        for i in 0..<105 {
            ranks.append(StatisticsTestSupport.rank(String(format: "Fill %03d", i), plays: 1, ms: Int64(i)))
        }
        let period = StatisticsPeriod(
            key: "all", firstDay: "2024-01-01", lastDay: "2024-03-15",
            plays: 200, skips: 2, milliseconds: 1_000_000, activeDays: 3,
            artists: ranks, songs: ranks
        )
        let archive = StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [period])
        let normalized = try XCTUnwrap(StatisticsArchive.normalized(archive))
        let artists = normalized.periods[0].artists
        XCTAssertEqual(artists.count, 100)
        XCTAssertEqual(Array(artists.prefix(4)).map(\.name), ["Long", "Alpha", "Zeta", "Lower"])
        XCTAssertFalse(artists.contains { $0.name == "Fill 000" })
        XCTAssertEqual(normalized.periods[0].songs.count, 100)
    }

    func testRejectsInvalidContracts() {
        let base = StatisticsTestSupport.archive()
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 2, through: base.through, periods: base.periods)))
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: base.through, periods: [])))
        XCTAssertNil(StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: "2024-02-30", periods: base.periods)))

        func mutate(_ key: String, first: String, last: String, plays: Int = 1, milliseconds: Int64 = 1,
                    artists: [StatisticsRank] = [], through: String = StatisticsTestSupport.through) -> StatisticsArchive? {
            let period = StatisticsPeriod(key: key, firstDay: first, lastDay: last, plays: plays, skips: 0,
                                          milliseconds: milliseconds, activeDays: 1, artists: artists, songs: [])
            return StatisticsArchive.normalized(StatisticsArchive(schemaVersion: 1, through: through, periods: [period]))
        }
        XCTAssertNil(mutate("2024", first: "2023-01-01", last: "2023-12-31"))
        XCTAssertNil(mutate("2024-13", first: "2024-01-01", last: "2024-01-31"))
        XCTAssertNil(mutate("all", first: "2024-03-10", last: "2024-03-01"))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-20"))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10", plays: -1))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10", milliseconds: -1))
        XCTAssertNil(mutate("all", first: "2024-03-01", last: "2024-03-10",
                            artists: [StatisticsRank(name: "  ", plays: 1, skips: 0, milliseconds: 1)]))
        // Duplicate period keys are rejected.
        let duplicate = StatisticsArchive(schemaVersion: 1, through: base.through, periods: [base.periods[0], base.periods[0]])
        XCTAssertNil(StatisticsArchive.normalized(duplicate))
    }

    func testSortWithinDisplayedResults() {
        let ranks = [
            StatisticsTestSupport.rank("Beta", plays: 5, skips: 1, ms: 300),
            StatisticsTestSupport.rank("Alpha", plays: 3, skips: 4, ms: 100),
            StatisticsTestSupport.rank("Gamma", plays: 8, skips: 2, ms: 200)
        ]
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .plays).map(\.name), ["Gamma", "Beta", "Alpha"])
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .time).map(\.name), ["Beta", "Gamma", "Alpha"])
        XCTAssertEqual(StatisticsPresentation.sort(ranks, by: .skips).map(\.name), ["Alpha", "Gamma", "Beta"])
    }
}

final class StatisticsViewTests: XCTestCase {
    @MainActor
    func testViewRendersPeriodsSummaryAndSortsDisplayedResults() throws {
        let view = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertNil(view.missingStateView)
        XCTAssertEqual(view.periodKeys, ["all", "2024", "2024-03"])
        XCTAssertEqual(view.selectedPeriodKey, "all")
        XCTAssertEqual(view.summaryCard.periodLabel.stringValue, "All time")
        XCTAssertEqual(view.summaryCard.rangeLabel.stringValue, "Dec 16, 2023 – Mar 15, 2024")
        XCTAssertEqual(view.summaryCard.timeMetric.valueLabel.stringValue, "3h 20m")
        XCTAssertEqual(view.summaryCard.playsMetric.valueLabel.stringValue, "150")
        XCTAssertEqual(view.summaryCard.skipsMetric.valueLabel.stringValue, "12")
        XCTAssertEqual(view.summaryCard.activeMetric.valueLabel.stringValue, "20")
        XCTAssertEqual(view.summaryCard.sourceLabel.stringValue, "Through Mar 15, 2024 · 3 periods")
        XCTAssertFalse(view.summaryCard.sourceLabel.stringValue.contains(".json"))
        let sourceTooltip = try XCTUnwrap(view.summaryCard.sourceLabel.toolTip)
        XCTAssertTrue(sourceTooltip.contains("statistics.json"))
        XCTAssertTrue(sourceTooltip.contains("dashboard.json"))
        XCTAssertTrue(sourceTooltip.contains("Mar 15, 2024"))
        XCTAssertEqual(view.summaryCard.timeMetric.footnoteLabel.maximumNumberOfLines, 2)
        XCTAssertEqual(view.summaryCard.timeMetric.footnoteLabel.lineBreakMode, .byWordWrapping)
        XCTAssertFalse((view.summaryCard.timeMetric.footnoteLabel.toolTip ?? "").isEmpty)
        XCTAssertFalse((view.summaryCard.playsMetric.footnoteLabel.toolTip ?? "").isEmpty)
        XCTAssertFalse((view.summaryCard.skipsMetric.footnoteLabel.toolTip ?? "").isEmpty)
        XCTAssertFalse((view.summaryCard.activeMetric.footnoteLabel.toolTip ?? "").isEmpty)
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 01", "Artist 02", "Artist 03"])
        XCTAssertEqual(view.artistsCard.rows.count, 3)
        XCTAssertEqual(view.artistsCard.rows[0].nameLabel.stringValue, "Artist 01")
        XCTAssertEqual(view.artistsCard.rows[0].rankLabel.stringValue, "1")
        XCTAssertTrue(view.artistsCard.rows[0].metricsLabel.stringValue.contains("50 plays"))
        XCTAssertEqual(view.songsCard.rows.count, 2)
        XCTAssertFalse(view.previousButton.isEnabled)
        XCTAssertTrue(view.nextButton.isEnabled)
        XCTAssertEqual(view.periodPositionLabel.stringValue, "Period 1 of 3")

        // Period browsing: all -> 2024 -> 2024-03 and back.
        XCTAssertTrue(view.stepPeriod(1))
        XCTAssertEqual(view.selectedPeriodKey, "2024")
        XCTAssertEqual(view.summaryCard.periodLabel.stringValue, "2024")
        XCTAssertEqual(view.summaryCard.playsMetric.valueLabel.stringValue, "105")
        XCTAssertTrue(view.previousButton.isEnabled)
        XCTAssertTrue(view.nextButton.isEnabled)
        XCTAssertTrue(view.stepPeriod(1))
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertEqual(view.summaryCard.periodLabel.stringValue, "Mar 2024")
        XCTAssertEqual(view.songsCard.rows.count, 1)
        XCTAssertFalse(view.nextButton.isEnabled)
        XCTAssertFalse(view.stepPeriod(1))
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertTrue(view.stepPeriod(-1))
        view.selectPeriod(key: "all")
        XCTAssertEqual(view.selectedPeriodKey, "all")
        view.selectPeriod(key: "nope")
        XCTAssertEqual(view.selectedPeriodKey, "all")
        XCTAssertFalse(view.stepPeriod(-1))

        // Sort only within the displayed top results.
        view.setSort(.time)
        XCTAssertEqual(view.sort, .time)
        XCTAssertEqual(view.sortControl.selectedSegment, StatisticsSort.time.rawValue)
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 01", "Artist 02", "Artist 03"])
        view.setSort(.skips)
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 03", "Artist 01", "Artist 02"])
        view.setSort(.plays)
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 01", "Artist 02", "Artist 03"])
        view.sortControl.selectedSegment = StatisticsSort.time.rawValue
        view.sortControl.sendAction(view.sortControl.action, to: view.sortControl.target)
        XCTAssertEqual(view.sort, .time)

        view.selectPeriod(key: "2024-03")
        view.setSort(.time)
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 01", "Artist 02"])
        XCTAssertEqual(view.songsCard.rows.count, 1)
    }

    @MainActor
    func testSearchFiltersRankedListsAndReportsAccurateEmptyStates() throws {
        let view = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        view.setSearchQuery("artist 02")
        XCTAssertEqual(view.searchQuery, "artist 02")
        XCTAssertEqual(view.searchField.stringValue, "artist 02")
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 02"])
        XCTAssertEqual(view.songsCard.rows.count, 0)
        XCTAssertEqual(view.songsCard.emptyLabel.stringValue, "No ranked songs match \"artist 02\" for All time. Search covers the top 100 ranked songs.")
        XCTAssertEqual(view.songsCard.countLabel.stringValue, "0 of 2 entries")
        XCTAssertEqual(view.artistsCard.countLabel.stringValue, "1 of 3 entries")

        // Actions (typing or clicking the native clear button) follow the field.
        view.searchField.stringValue = "song 02"
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.displayedArtists.map(\.name), [])
        XCTAssertEqual(view.displayedSongs.map(\.name), ["Song 02"])
        XCTAssertEqual(view.artistsCard.emptyLabel.stringValue, "No ranked artists match \"song 02\" for All time. Search covers the top 100 ranked artists.")

        view.searchField.stringValue = "  "
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.searchQuery, "")
        XCTAssertEqual(view.displayedArtists.count, 3)
        XCTAssertEqual(view.displayedSongs.count, 2)
        XCTAssertEqual(view.rankingCountLabel.stringValue, "Top 3 artists · Top 2 songs · sorted in displayed results")

        // Absence of source ranks is not described as a search miss.
        let emptyPeriod = StatisticsPeriod(
            key: "all", firstDay: "2024-01-01", lastDay: "2024-03-15",
            plays: 0, skips: 0, milliseconds: 0, activeDays: 0, artists: [], songs: []
        )
        let emptyView = StatisticsView(
            archive: StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [emptyPeriod]),
            sourcePath: nil
        )
        emptyView.setSearchQuery("missing")
        XCTAssertEqual(emptyView.artistsCard.emptyLabel.stringValue, "No ranked artists for All time.")
        XCTAssertEqual(emptyView.songsCard.emptyLabel.stringValue, "No ranked songs for All time.")
        XCTAssertEqual(emptyView.artistsCard.countLabel.stringValue, "0 entries")

        // Case and diacritic insensitive matching.
        let accented = StatisticsTestSupport.rank("Café Sol", plays: 4, ms: 1000)
        let period = StatisticsPeriod(
            key: "all", firstDay: "2024-01-01", lastDay: "2024-03-15",
            plays: 4, skips: 0, milliseconds: 1000, activeDays: 1, artists: [accented], songs: [accented]
        )
        let accentedView = StatisticsView(
            archive: StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [period]),
            sourcePath: nil
        )
        accentedView.setSearchQuery("CAFE")
        XCTAssertEqual(accentedView.displayedArtists.map(\.name), ["Café Sol"])
        XCTAssertEqual(accentedView.displayedSongs.map(\.name), ["Café Sol"])
    }

    @MainActor
    func testSearchPreservesSortPeriodAndClearsCleanly() throws {
        let view = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        view.setSort(.skips)
        view.setSearchQuery("Artist")
        XCTAssertEqual(view.sort, .skips)
        XCTAssertEqual(view.sortControl.selectedSegment, StatisticsSort.skips.rawValue)
        XCTAssertEqual(view.selectedPeriodKey, "all")
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 03", "Artist 01", "Artist 02"])
        XCTAssertEqual(view.rankingCountLabel.stringValue, "3 of 3 artists · 0 of 2 songs · search within top 100")
        XCTAssertEqual(view.songsCard.emptyLabel.stringValue, "No ranked songs match \"Artist\" for All time. Search covers the top 100 ranked songs.")

        // Changing periods keeps both the chosen sort and active query.
        view.selectPeriod(key: "2024")
        XCTAssertEqual(view.sort, .skips)
        XCTAssertEqual(view.selectedPeriodKey, "2024")
        XCTAssertEqual(view.searchQuery, "Artist")
        XCTAssertEqual(view.searchField.stringValue, "Artist")
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 03", "Artist 01", "Artist 02"])

        view.clearSearch()
        XCTAssertEqual(view.searchQuery, "")
        XCTAssertEqual(view.searchField.stringValue, "")
        XCTAssertEqual(view.sort, .skips)
        XCTAssertEqual(view.selectedPeriodKey, "2024")
        XCTAssertEqual(view.displayedArtists.map(\.name), ["Artist 03", "Artist 01", "Artist 02"])
        XCTAssertEqual(view.displayedSongs.map(\.name), ["Song 01", "Song 02"])
        XCTAssertTrue(view.artistsCard.emptyLabel.isHidden)
        XCTAssertEqual(view.rankingCountLabel.stringValue, "Top 3 artists · Top 2 songs · sorted in displayed results")
    }

    @MainActor
    func testSearchLayoutAtMinimumAndDefaultSizesDoesNotCollide() throws {
        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let view = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            view.setSearchQuery("Artist 01")
            view.layoutSubtreeIfNeeded()
            let searchRect = view.convert(view.searchField.bounds, from: view.searchField)
            let sortRect = view.convert(view.sortControl.bounds, from: view.sortControl)
            XCTAssertGreaterThanOrEqual(view.searchField.frame.width, 220)
            XCTAssertEqual(view.searchField.frame.height, 28, accuracy: 1)
            XCTAssertFalse(searchRect.intersects(sortRect))
            XCTAssertLessThanOrEqual(searchRect.maxX, view.cardsRow.frame.maxX + 0.5)
            XCTAssertFalse(view.hasAmbiguousLayout)
            XCTAssertFalse(view.artistsCard.hasAmbiguousLayout)
            XCTAssertFalse(view.songsCard.hasAmbiguousLayout)
        }
    }

    @MainActor
    func testViewLayoutAtMinimumAndDefaultSizesAndReduceMotionNavigation() throws {
        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let view = StatisticsView(archive: StatisticsTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            let clip = view.scrollView.contentView
            let doc = try XCTUnwrap(view.scrollView.documentView)
            XCTAssertEqual(doc.frame.width, clip.bounds.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(doc.frame.height, clip.bounds.height)
            XCTAssertGreaterThanOrEqual(view.summaryCard.frame.width, 800)
            XCTAssertGreaterThan(view.summaryCard.frame.height, 110)
            XCTAssertEqual(view.artistsCard.frame.width, view.songsCard.frame.width, accuracy: 1)
            XCTAssertGreaterThan(view.artistsCard.frame.height, 150)
            XCTAssertGreaterThan(view.songsCard.frame.height, 100)
            XCTAssertGreaterThanOrEqual(view.sortControl.frame.width, 180)
            XCTAssertGreaterThan(view.periodButton.frame.width, 80)
            XCTAssertLessThanOrEqual(view.cardsRow.frame.maxX, doc.frame.width + 0.5)
            for row in view.artistsCard.rows {
                XCTAssertGreaterThan(row.frame.width, 300)
                XCTAssertLessThanOrEqual(row.frame.maxX, view.artistsCard.bounds.width + 0.5)
                XCTAssertLessThanOrEqual(row.timeLabel.frame.maxX, row.bounds.width + 0.5)
            }
            XCTAssertFalse(view.hasAmbiguousLayout)
            XCTAssertFalse(view.artistsCard.hasAmbiguousLayout)
            XCTAssertFalse(view.songsCard.hasAmbiguousLayout)
        }
    }

    @MainActor
    func testSummaryMetricsFitLargeDurationAndFiveDigitCountersWithoutTruncation() throws {
        // 3370h 55m = 12,135,300,000 ms (synthetic large duration matching reported truncation).
        let ms: Int64 = (3370 * 60 + 55) * 60_000
        let period = StatisticsPeriod(
            key: "all", firstDay: "2020-01-01", lastDay: "2024-03-15",
            plays: 98_765, skips: 12_345, milliseconds: ms, activeDays: 1_536,
            artists: [StatisticsTestSupport.rank("Artist 01", plays: 1000, skips: 50, ms: 36_000_000)],
            songs: [StatisticsTestSupport.rank("Song 01", plays: 500, skips: 25, ms: 18_000_000)]
        )
        let archive = StatisticsArchive(schemaVersion: 1, through: "2024-03-15", periods: [period])
        let dir = try StatisticsTestSupport.makeDirectory(includeStatistics: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try StatisticsTestSupport.write(archive, to: dir)

        let (controller, window, content, nav, _) = try makeController(size: NSSize(width: 900, height: 660), directory: dir)
        defer { window.close() }
        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(controller.statisticsView)

        func assertMetricsFit(in view: StatisticsView, label: String, expectEqualColumns: Bool = false) throws {
            let card = view.summaryCard
            let metrics: [(StatisticsMetricView, String, CGFloat)] = [
                (card.timeMetric, "3370h 55m", 24),
                (card.playsMetric, "98,765", 21),
                (card.skipsMetric, "12,345", 21),
                (card.activeMetric, "1,536", 21)
            ]
            for (metric, expectedValue, expectedPointSize) in metrics {
                XCTAssertEqual(metric.valueLabel.stringValue, expectedValue, label)
                XCTAssertEqual(metric.valueLabel.font?.pointSize ?? 0, expectedPointSize, accuracy: 0.01, "\(label) \(metric.caption) font")
                XCTAssertTrue((metric.valueLabel.accessibilityLabel() ?? "").contains(expectedValue), "\(label) \(metric.caption) value a11y")
                XCTAssertTrue((metric.accessibilityLabel() ?? "").contains(expectedValue), "\(label) \(metric.caption) metric a11y")
                let cell = try XCTUnwrap(metric.valueLabel.cell)
                let neededWidth = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)).width
                XCTAssertGreaterThanOrEqual(
                    metric.valueLabel.bounds.width + 0.5,
                    neededWidth,
                    "\(label) \(metric.caption) '\(expectedValue)' truncated: bounds=\(metric.valueLabel.bounds.width), needed=\(neededWidth)"
                )
                XCTAssertLessThanOrEqual(metric.convert(metric.valueLabel.bounds, to: card).maxX, card.bounds.width + 0.5, label)
                XCTAssertFalse(metric.hasAmbiguousLayout, "\(label) \(metric.caption) ambiguous")
            }
            XCTAssertTrue((card.accessibilityLabel() ?? "").contains("3370h 55m"), label)
            XCTAssertFalse(view.hasAmbiguousLayout, "\(label) view ambiguous")
            XCTAssertFalse(card.hasAmbiguousLayout, "\(label) summaryCard ambiguous")
            if expectEqualColumns {
                XCTAssertEqual(card.timeMetric.frame.width, card.playsMetric.frame.width, accuracy: 1)
                XCTAssertEqual(card.playsMetric.frame.width, card.skipsMetric.frame.width, accuracy: 1)
                XCTAssertEqual(card.skipsMetric.frame.width, card.activeMetric.frame.width, accuracy: 1)
            }
        }

        // Window-hosted checks: 900x660 expanded (708pt view) and 1140x854 expanded (948pt view, equal columns).
        let windowCases: [(NSSize, Bool, CGFloat, Bool, String)] = [
            (NSSize(width: 900, height: 660), false, 708, false, "900 expanded"),
            (NSSize(width: 1140, height: 854), false, 948, true, "1140 expanded")
        ]
        for (size, collapsed, expectedViewWidth, expectEqual, label) in windowCases {
            nav.setSidebarCollapsed(collapsed, animated: false)
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.width, expectedViewWidth, accuracy: 1, label)
            try assertMetricsFit(in: view, label: label, expectEqualColumns: expectEqual)
        }

        // Direct view-width checks: 708pt and 652pt (708pt window minus 56pt collapsed sidebar).
        for width in [CGFloat(708), CGFloat(652)] {
            let narrow = StatisticsView(archive: archive, sourcePath: dir.appendingPathComponent("dashboard.json").path)
            let (narrowWindow, _) = InsightTestSupport.host(narrow, size: NSSize(width: width, height: 660))
            defer { narrowWindow.close() }
            narrow.layoutSubtreeIfNeeded()
            XCTAssertEqual(narrow.bounds.width, width, accuracy: 1)
            try assertMetricsFit(in: narrow, label: "view \(Int(width))pt")
        }
    }

    @MainActor
    func testMissingStateOffersGuidance() throws {
        let view = StatisticsView(archive: nil, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let state = try XCTUnwrap(view.missingStateView)
        XCTAssertEqual(state.titleText, "Statistics not found")
        XCTAssertTrue(state.messageText.contains("statistics.json"))
        XCTAssertTrue(state.messageText.contains("Daily Tracks audio"))
        XCTAssertTrue(state.messageText.contains("explicit Apple radio stations"))
        XCTAssertEqual(state.pathLabel.stringValue, "analysis/local/statistics.json")
        XCTAssertTrue(state.pathLabel.isSelectable)
        XCTAssertTrue(view.scrollView.superview == nil)
        XCTAssertGreaterThan(state.bounds.width, 800)
        XCTAssertGreaterThan(state.bounds.height, 500)

        let invalid = StatisticsView(archive: StatisticsArchive(schemaVersion: 9, through: "2024-03-15", periods: []), sourcePath: nil)
        XCTAssertTrue(try XCTUnwrap(invalid.missingStateView).titleText.contains("unavailable"))
    }

    @MainActor
    private func waitForDiscoveryView(
        _ controller: DashboardWindowController,
        timeoutNanoseconds: UInt64 = 5_000_000_000
    ) async -> DiscoveryView? {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while controller.discoveryView == nil, DispatchTime.now().uptimeNanoseconds < deadline {
            await Task.yield()
        }
        return controller.discoveryView
    }

    @MainActor
    private func makeController(
        size: NSSize = NSSize(width: 1140, height: 854), directory: URL
    ) throws -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation, NSScrollView) {
        _ = NSApplication.shared
        let store = DashboardStore.load(path: directory.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        let scroll = try XCTUnwrap((window as? DashboardWindow)?.dashboardScrollView)
        return (controller, window, content, nav, scroll)
    }

    @MainActor
    func testNavigationIntegrationPreservesIndicesAndShowsStatistics() async throws {
        let dir = try StatisticsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }

        XCTAssertEqual(nav.sectionButtons.count, 11)
        XCTAssertEqual(nav.button(for: .overview)?.section.rawValue, 0)
        XCTAssertEqual(nav.button(for: .insights)?.section.rawValue, 3)
        XCTAssertEqual(nav.button(for: .replay)?.section.rawValue, 4)
        XCTAssertEqual(nav.button(for: .statistics)?.section.rawValue, 5)
        XCTAssertEqual(nav.button(for: .songs)?.section.rawValue, 8)
        XCTAssertEqual(nav.button(for: .discovery)?.section.rawValue, 6)
        XCTAssertEqual(nav.button(for: .library)?.section.rawValue, 7)

        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .statistics)
        XCTAssertEqual(nav.currentSection, .statistics)
        XCTAssertTrue(scroll.isHidden)
        XCTAssertTrue(nav.artist.isHidden)
        XCTAssertTrue(nav.previews.isHidden)
        let view = try XCTUnwrap(controller.statisticsView)
        XCTAssertNil(view.missingStateView)
        XCTAssertEqual(view.selectedPeriodKey, "all")

        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            let host = try XCTUnwrap(view.superview)
            XCTAssertFalse(host.isHidden)
            XCTAssertEqual(host.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
            XCTAssertEqual(host.frame.height, content.bounds.height, accuracy: 1)
            XCTAssertEqual(host.convert(host.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
            XCTAssertEqual(view.frame, host.bounds)
            XCTAssertEqual(nav.currentSection, .statistics)
            XCTAssertEqual(controller.currentSection, .statistics)
            XCTAssertFalse(view.hasAmbiguousLayout)
        }

        // Discovery wires cleanly through the sidebar.
        nav.select(.discovery)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .discovery)
        _ = await waitForDiscoveryView(controller)
        XCTAssertNotNil(controller.discoveryView, "Discovery did not become ready before timeout")
        XCTAssertTrue(view.superview?.isHidden ?? true)

        // Other sections keep working and hide statistics again.
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .insights)
        XCTAssertTrue(view.superview?.isHidden ?? true)

        // Escape pops the section history stack back to Overview.
        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        for expected in [HistorySection.insights, .discovery, .statistics, .overview] {
            window.keyDown(with: escape)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.currentSection, expected)
            XCTAssertEqual(nav.currentSection, expected)
        }
        XCTAssertFalse(scroll.isHidden)
        XCTAssertFalse(nav.artist.isHidden)

        // Range shortcuts from Statistics restore the dashboard.
        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let cmd1 = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "1",
            charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18)!
        XCTAssertTrue(window.performKeyEquivalent(with: cmd1))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .overview)
        XCTAssertEqual(controller.store.snapshot.range, .days7)
    }

    @MainActor
    func testNavigationShowsMissingStatisticsGuidance() throws {
        let dir = try StatisticsTestSupport.makeDirectory(includeStatistics: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, _) = try makeController(directory: dir)
        defer { window.close() }
        nav.select(.statistics)
        content.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(controller.statisticsView)
        let state = try XCTUnwrap(view.missingStateView)
        XCTAssertEqual(state.titleText, "Statistics not found")
        XCTAssertTrue(state.messageText.contains("statistics.json"))
        XCTAssertTrue(view.frame.width > 800)
    }

    @MainActor
    func testProgressiveDisclosureBalancesImbalancedCardsWithSongsAsSeparateDestination() throws {
        let artists = (1...48).map { StatisticsTestSupport.rank(String(format: "Artist %02d", $0), plays: 100 - $0, skips: $0 % 5, ms: Int64(1_000_000 - $0 * 5_000)) }
        let songs = (1...72).map { StatisticsTestSupport.rank(String(format: "Longer Track Title Number %02d (Remix)", $0), plays: 120 - $0, skips: $0 % 4, ms: Int64(900_000 - $0 * 3_000)) }
        let archive = StatisticsArchive(
            schemaVersion: 1,
            through: "2024-03-15",
            periods: [
                StatisticsPeriod(key: "all", firstDay: "2023-01-01", lastDay: "2024-03-15",
                                 plays: 3200, skips: 210, milliseconds: 520_000_000, activeDays: 240,
                                 artists: artists, songs: songs),
                StatisticsPeriod(key: "2024", firstDay: "2024-01-01", lastDay: "2024-03-15",
                                 plays: 900, skips: 60, milliseconds: 140_000_000, activeDays: 60,
                                 artists: Array(artists.prefix(30)), songs: Array(songs.prefix(50)))
            ]
        )
        let songsArchive = SongTestSupport.archive(count: 150)
        let view = StatisticsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.artistsCard.rows.count, 20)
        XCTAssertEqual(view.songsCard.rows.count, 20)
        XCTAssertEqual(view.artistsCard.countLabel.stringValue, "Top 20 of 48")
        XCTAssertEqual(view.songsCard.countLabel.stringValue, "Top 20 of 72")
        XCTAssertEqual(view.artistsCard.frame.height, view.songsCard.frame.height, accuracy: 1,
                       "Collapsed cards should have balanced heights despite 48 vs 72 entries")
        XCTAssertLessThan(view.document.frame.height, 1800,
                          "Rankings mode must stay compact instead of stretching past 4,000pt")

        // Expanding songs card shows all 72 entries and preserves artist card at 20.
        view.songsCard.toggleButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.songsExpanded)
        XCTAssertFalse(view.artistsExpanded)
        XCTAssertEqual(view.songsCard.rows.count, 72)
        XCTAssertEqual(view.artistsCard.rows.count, 20)
        XCTAssertEqual(view.songsCard.countLabel.stringValue, "72 entries")

        // Searching shows all matching rows without top-20 truncation.
        view.setSongsExpanded(false)
        view.setSearchQuery("Track Title")
        XCTAssertEqual(view.songsCard.rows.count, 72)
        XCTAssertEqual(view.artistsCard.rows.count, 0)

        // Switching period resets expansion to compact top-20 default.
        view.clearSearch()
        view.setArtistsExpanded(true)
        XCTAssertEqual(view.artistsCard.rows.count, 48)
        view.selectPeriod(key: "2024")
        XCTAssertFalse(view.artistsExpanded)
        XCTAssertFalse(view.songsExpanded)
        XCTAssertEqual(view.artistsCard.rows.count, 20)
        XCTAssertEqual(view.songsCard.rows.count, 20)

        // Song explorer now lives in its own Songs destination with full-area space.
        let songsView = SongsView(archive: songsArchive, sourcePath: "/tmp/dashboard.json")
        let (songsWindow, _) = InsightTestSupport.host(songsView, size: NSSize(width: 1140, height: 854))
        defer { songsWindow.close() }
        songsView.layoutSubtreeIfNeeded()
        songsView.document.layoutSubtreeIfNeeded()
        XCTAssertEqual(songsView.explorer.displayedSongs.count, 150)
        let explorerTopY = songsView.explorer.convert(songsView.explorer.bounds, to: songsView.document).minY
        XCTAssertLessThan(explorerTopY, 160, "Song explorer should sit directly below the Songs header")
        XCTAssertGreaterThanOrEqual(songsView.explorer.bodyView.bounds.height, 420)
        XCTAssertLessThan(songsView.document.frame.height, 1100)
        XCTAssertFalse(songsView.hasAmbiguousLayout)

        // Escape inside search clears query and resigns focus; on empty search bubbles.
        view.layoutSubtreeIfNeeded()
        view.setSearchQuery("Artist 01")
        let editor = NSTextView()
        let consumed = view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(consumed)
        XCTAssertEqual(view.searchQuery, "")
        let bubbled = view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(bubbled)
    }

    @MainActor
    func testSongsDestinationLoadsAsyncWithoutBlockingStatistics() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-destination-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SongTestSupport.write(SongTestSupport.archive(count: 150), to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let view = SongsView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        XCTAssertTrue(view.explorer.isLoading)

        let deadline = Date().addingTimeInterval(3)
        while view.explorer.displayedSongs.isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(view.explorer.isLoading)
        XCTAssertEqual(view.explorer.displayedSongs.count, 150)
    }

    // Writes synthetic preview PNGs when VISUAL_PREVIEW_DIR is set.
    #if AM_STATS_PREVIEWS
    @MainActor
    func testRenderSyntheticVisualPreviewsWhenRequested() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["VISUAL_PREVIEW_DIR"], !outputPath.isEmpty else {
            throw XCTSkip("Set VISUAL_PREVIEW_DIR to render synthetic layout previews.")
        }
        let outputDir = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        func save(_ view: NSView, name: String) throws {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { return }
            try data.write(to: outputDir.appendingPathComponent(name))
        }

        // Rich synthetic statistics archive with imbalanced counts (48 artists, 72 songs)
        let baseArtists = [
            "Aurora Lane", "Glass Harbor", "Moss & Co", "Café Sol", "Northbound Static",
            "Velvet Echo", "Silver Pine", "Harbor Signals", "Golden Meridian", "Quiet Orchard"
        ]
        var artists: [StatisticsRank] = []
        for i in 0..<48 {
            let name = i < baseArtists.count ? baseArtists[i] : String(format: "Independent Artist %02d", i + 1)
            artists.append(StatisticsTestSupport.rank(
                name,
                plays: max(4, 184 - i * 4),
                skips: (i * 3) % 19,
                ms: Int64(max(600_000, 34_800_000 - i * 680_000))
            ))
        }
        var songs: [StatisticsRank] = [
            StatisticsTestSupport.rank("Neon Harbor", plays: 64, skips: 2, ms: 12_960_000),
            StatisticsTestSupport.rank("Paper Moons (Late Night Acoustic Version With Extra Long Subtitle)", plays: 52, skips: 1, ms: 11_240_000),
            StatisticsTestSupport.rank("Velvet Static", plays: 48, skips: 5, ms: 9_120_000),
            StatisticsTestSupport.rank("Quiet Tides", plays: 39, skips: 0, ms: 8_420_000),
            StatisticsTestSupport.rank("Morning Light Through Curtains", plays: 33, skips: 7, ms: 6_350_000),
            StatisticsTestSupport.rank("Amber Signal", plays: 27, skips: 3, ms: 5_100_000)
        ]
        for i in 6..<72 {
            songs.append(StatisticsTestSupport.rank(
                String(format: "Synthetic Track %02d", i + 1),
                plays: max(2, 26 - (i - 6) / 3),
                skips: i % 6,
                ms: Int64(max(240_000, 4_800_000 - (i - 6) * 65_000))
            ))
        }
        let statsArchive = StatisticsArchive(
            schemaVersion: 1,
            through: "2024-03-15",
            periods: [
                StatisticsPeriod(key: "all", firstDay: "2023-06-01", lastDay: "2024-03-15",
                                 plays: 1482, skips: 118, milliseconds: 268_200_000, activeDays: 184,
                                 artists: artists, songs: songs),
                StatisticsPeriod(key: "2024", firstDay: "2024-01-01", lastDay: "2024-03-15",
                                 plays: 412, skips: 34, milliseconds: 74_400_000, activeDays: 52,
                                 artists: Array(artists.prefix(5)), songs: Array(songs.prefix(5))),
                StatisticsPeriod(key: "2024-03", firstDay: "2024-03-01", lastDay: "2024-03-15",
                                 plays: 96, skips: 8, milliseconds: 17_800_000, activeDays: 12,
                                 artists: Array(artists.prefix(4)), songs: Array(songs.prefix(4)))
            ]
        )

        // Rich synthetic songs archive (120 songs including multi-month history)
        var allSongs: [SongRecord] = [
            SongRecord(id: "s-001", title: "Neon Harbor (The Very Long Song Title That Keeps Going Across Two Lines)", artist: "Aurora Lane", months: [
                SongMonth(month: "2023-10", plays: 6, skips: 0, milliseconds: 1_210_000),
                SongMonth(month: "2023-11", plays: 11, skips: 1, milliseconds: 2_240_000),
                SongMonth(month: "2023-12", plays: 14, skips: 0, milliseconds: 2_820_000),
                SongMonth(month: "2024-01", plays: 8, skips: 1, milliseconds: 1_610_000),
                SongMonth(month: "2024-02", plays: 15, skips: 0, milliseconds: 3_040_000),
                SongMonth(month: "2024-03", plays: 10, skips: 0, milliseconds: 2_040_000)
            ]),
            SongRecord(id: "s-002", title: "Paper Moons (Late Night Acoustic Version)", artist: nil, months: [
                SongMonth(month: "2023-12", plays: 22, skips: 0, milliseconds: 4_760_000),
                SongMonth(month: "2024-01", plays: 18, skips: 1, milliseconds: 3_880_000),
                SongMonth(month: "2024-03", plays: 12, skips: 0, milliseconds: 2_600_000)
            ]),
            SongRecord(id: "s-003", title: "Café Beyond", artist: "Hidden Ensemble", months: [
                SongMonth(month: "2024-01", plays: 19, skips: 2, milliseconds: 3_950_000),
                SongMonth(month: "2024-02", plays: 9, skips: 0, milliseconds: 1_840_000)
            ])
        ]
        for i in 4...120 {
            allSongs.append(SongRecord(
                id: String(format: "s-%03d", i),
                title: "Synthetic Track \(i)",
                artist: i % 5 == 0 ? nil : "Artist \(i % 12)",
                months: [SongMonth(month: "2024-02", plays: max(1, 35 - (i / 4)), skips: i % 3, milliseconds: Int64(180_000 * max(1, 15 - (i / 10))))]
            ))
        }
        let songsArchive = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: allSongs)

        // Rich synthetic discovery directory
        let discoveryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("visual-preview-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: discoveryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: discoveryDir) }
        try Data("{}".utf8).write(to: discoveryDir.appendingPathComponent("dashboard.json"))
        let discoveryArchive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: "Neon Harbor", artist: "Aurora Lane", album: "Night Drive", neighbors: [
                DiscoveryNeighbor(id: "c", score: 0.91),
                DiscoveryNeighbor(id: "b", score: 0.72),
                DiscoveryNeighbor(id: "e", score: 0.64),
                DiscoveryNeighbor(id: "f", score: 0.58),
                DiscoveryNeighbor(id: "d", score: 0.45)
            ]),
            DiscoveryTrack(id: "a2", title: "neon harbor", artist: "aurorá lane", album: "Acoustic Sessions", neighbors: [
                DiscoveryNeighbor(id: "c", score: 0.67)
            ]),
            DiscoveryTrack(id: "b", title: "Paper Moons", artist: nil, album: "Late Night Tape", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.72),
                DiscoveryNeighbor(id: "c", score: 0.30)
            ]),
            DiscoveryTrack(id: "c", title: "Velvet Static", artist: "Aurora Lane", album: "Night Drive", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.91),
                DiscoveryNeighbor(id: "e", score: 0.51)
            ]),
            DiscoveryTrack(id: "d", title: "Quiet Tides", artist: "Moss & Co", album: "Harbor Lights", neighbors: []),
            DiscoveryTrack(id: "e", title: "Morning Light Through Curtains", artist: "Glass Harbor", album: "First Light", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.64)
            ]),
            DiscoveryTrack(id: "f", title: "Café Beyond", artist: "Hidden Ensemble", album: "Midnight EP", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.58)
            ])
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(discoveryArchive).write(to: discoveryDir.appendingPathComponent("discovery.json"))

        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let tag = "\(Int(size.width))x\(Int(size.height))"

            // Rankings mode (default, imbalanced 48 artists vs 72 songs -> balanced top 20!)
            let statsView = StatisticsView(archive: statsArchive, sourcePath: "/tmp/analysis/local/dashboard.json")
            let (sw, _) = InsightTestSupport.host(statsView, size: size)
            sw.appearance = NSAppearance(named: .darkAqua)
            statsView.layoutSubtreeIfNeeded()
            try save(statsView, name: "stats-rankings-top-\(tag).png")

            // Scroll to bottom of Rankings mode to inspect balanced footer toggle buttons.
            let maxRankingsY = max(0, statsView.document.bounds.height - statsView.scrollView.contentView.bounds.height)
            statsView.scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxRankingsY))
            statsView.scrollView.reflectScrolledClipView(statsView.scrollView.contentView)
            try save(statsView, name: "stats-rankings-bottom-\(tag).png")
            sw.close()

            // Statistics missing state
            let statsMissing = StatisticsView(archive: nil, sourcePath: "/tmp/analysis/local/dashboard.json")
            let (smw, _) = InsightTestSupport.host(statsMissing, size: size)
            smw.appearance = NSAppearance(named: .darkAqua)
            try save(statsMissing, name: "stats-missing-\(tag).png")
            smw.close()

            // Songs destination loaded
            let songsView = SongsView(archive: songsArchive, sourcePath: "/tmp/analysis/local/dashboard.json")
            let (sow, _) = InsightTestSupport.host(songsView, size: size)
            sow.appearance = NSAppearance(named: .darkAqua)
            songsView.layoutSubtreeIfNeeded()
            try save(songsView, name: "stats-songs-loaded-\(tag).png")
            sow.close()

            // Songs destination missing
            let songsMissing = SongsView(archive: nil, sourcePath: "/tmp/analysis/local/dashboard.json")
            let (snmw, _) = InsightTestSupport.host(songsMissing, size: size)
            snmw.appearance = NSAppearance(named: .darkAqua)
            songsMissing.layoutSubtreeIfNeeded()
            try save(songsMissing, name: "stats-songs-missing-\(tag).png")
            snmw.close()

            // Songs destination empty (songs: [])
            let emptySongs = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [])
            let songsEmpty = SongsView(archive: emptySongs, sourcePath: "/tmp/analysis/local/dashboard.json")
            let (sew, _) = InsightTestSupport.host(songsEmpty, size: size)
            sew.appearance = NSAppearance(named: .darkAqua)
            songsEmpty.layoutSubtreeIfNeeded()
            try save(songsEmpty, name: "stats-songs-empty-\(tag).png")
            sew.close()
        }
        print("Synthetic visual previews written to \(outputDir.path)")
    }
    #endif
}
