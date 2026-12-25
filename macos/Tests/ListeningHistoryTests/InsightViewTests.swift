import AppKit
import XCTest
@testable import ListeningHistory

final class InsightViewTests: XCTestCase {
    func testPresentationHelpersAndRanking() throws {
        XCTAssertEqual(InsightPresentation.periodTitle(for: "2024"), "2024")
        XCTAssertEqual(InsightPresentation.periodTitle(for: "2024-03"), "Mar 2024")
        XCTAssertEqual(InsightPresentation.kindLabel("artist_momentum"), "Artist Momentum")
        XCTAssertEqual(InsightPresentation.replayCommand, "just replay")

        let archive = InsightTestSupport.archive()
        let march = try XCTUnwrap(archive.periods.first { $0.key == "2024-03" })
        let coverage = InsightCoverage(period: march)
        XCTAssertEqual(coverage.periodTitle, "Mar 2024")
        XCTAssertEqual(coverage.rangeText, "Mar 1 – Mar 15, 2024")
        XCTAssertEqual(coverage.recordedText, "1h 36m")
        XCTAssertEqual(coverage.activeDaysText, "6 / 15")
        XCTAssertEqual(coverage.activeDaysCaption, "Active days · partial")
        XCTAssertEqual(coverage.playsText, "57")
        XCTAssertEqual(coverage.artistsText, "6")
        XCTAssertEqual(coverage.songsText, "14")
        XCTAssertTrue(coverage.isPartial)
        XCTAssertFalse(InsightCoverage(period: try XCTUnwrap(archive.periods.first { $0.key == "2024-02" })).isPartial)

        let all = InsightTestSupport.insights()
        XCTAssertEqual(InsightPresentation.rankedInsights(all, periodKey: "2024-03").map(\.id), ["a", "c"])
        XCTAssertEqual(InsightPresentation.rankedInsights(all, periodKey: "2024-02").map(\.id), ["b"])
        XCTAssertTrue(InsightPresentation.rankedInsights(all, periodKey: "1999").isEmpty)

        let source = InsightPresentation.sourceSummary(
            sourcePath: "/tmp/dashboard.json", through: "2024-03-15", insightCount: 3
        )
        XCTAssertTrue(source.contains("replay.json"))
        XCTAssertTrue(source.contains("insights.json"))
        XCTAssertTrue(source.contains("dashboard.json"))
        XCTAssertTrue(source.contains("Mar 15, 2024"))
        XCTAssertTrue(source.contains("3 insights"))
    }

    func testArchiveLoadFiltersAndSortsSyntheticInsights() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        XCTAssertEqual(archive.periods.map(\.key), ["2023", "2023-12", "2024-01", "2024-02", "2024-03"])
        let insights = archive.insights(beside: dashboard)
        XCTAssertFalse(insights.contains { $0.id == "bad" })
        XCTAssertEqual(insights.map(\.id), ["a", "c", "b", "d", "e"])
        XCTAssertEqual(insights.map(\.score), insights.map(\.score).sorted(by: >))

        let mismatch = try InsightTestSupport.makeDirectory(insightsThrough: "2024-03-14")
        defer { try? FileManager.default.removeItem(at: mismatch) }
        let mismatchArchive = try XCTUnwrap(ReplayArchive.load(beside: mismatch.appendingPathComponent("dashboard.json").path))
        XCTAssertTrue(mismatchArchive.insights(beside: mismatch.appendingPathComponent("dashboard.json").path).isEmpty)
        XCTAssertNil(ReplayArchive.load(beside: nil))
    }

    @MainActor
    func testInsightsViewRanksCardsAndBrowsesPeriods() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)
        let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertNil(view.missingStateView)
        XCTAssertEqual(view.periodKeys, ["2023", "2023-12", "2024-01", "2024-02", "2024-03"])
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertEqual(view.cards.map(\.insight.id), ["a", "c"])
        XCTAssertEqual(view.cards.map(\.rank), [1, 2])
        XCTAssertEqual(view.cards[0].titleLabel.stringValue, "Artist 01 keeps rising")
        XCTAssertTrue(view.cards[0].evidenceLabel.stringValue.contains("18% to 29%"))
        XCTAssertNil(view.cards[0].comparisonView)
        XCTAssertEqual(view.cards[1].comparisonLabel?.stringValue, "+8.2 points vs February")
        XCTAssertEqual(view.coverageCard.periodLabel.stringValue, "Mar 2024")
        XCTAssertEqual(view.coverageCard.coverage?.activeDaysText, "6 / 15")
        XCTAssertEqual(view.coverageCard.sourceLabel.stringValue, "Through Mar 15, 2024 · 5 insights")
        XCTAssertFalse(view.coverageCard.sourceLabel.stringValue.contains(".json"))
        XCTAssertTrue(view.coverageCard.sourceLabel.toolTip?.contains("replay.json + insights.json") == true)
        XCTAssertTrue(view.cards.allSatisfy { $0.openButton.isHiddenOrHasHiddenAncestor || $0.openButton.superview == nil })
        XCTAssertTrue(view.coverageCard.isHidden)
        XCTAssertTrue(view.coverageSummary.stringValue.contains("6"))
        view.coverageDisclosure.performClick(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.coverageCard.isHidden)
        XCTAssertGreaterThan(view.coverageCard.frame.height, 90)
        view.coverageDisclosure.performClick(nil)
        XCTAssertTrue(view.coverageCard.isHidden)

        var opened: [String] = []
        view.onOpenReplay = { opened.append($0) }
        view.openReplayButton.performClick(nil)
        XCTAssertEqual(opened.last, "2024-03")

        XCTAssertTrue(view.stepPeriod(-1))
        XCTAssertEqual(view.selectedPeriodKey, "2024-02")
        XCTAssertEqual(view.cards.map(\.insight.id), ["b"])
        XCTAssertEqual(view.coverageCard.periodLabel.stringValue, "Feb 2024")
        XCTAssertTrue(view.previousButton.isEnabled)
        XCTAssertTrue(view.nextButton.isEnabled)
        XCTAssertFalse(view.cardsStack.isHidden)
        XCTAssertTrue(view.emptyPeriodCard.isHidden)
        view.openReplayButton.performClick(nil)
        XCTAssertEqual(opened.last, "2024-02")

        view.selectPeriod(key: "2023-12")
        XCTAssertEqual(view.selectedPeriodKey, "2023-12")
        XCTAssertTrue(view.cards.isEmpty)
        XCTAssertTrue(view.cardsStack.isHidden)
        XCTAssertFalse(view.emptyPeriodCard.isHidden)
        XCTAssertTrue(view.emptyPeriodTitle.stringValue.contains("Dec 2023"))
        XCTAssertEqual(view.coverageCard.periodLabel.stringValue, "Dec 2023")
        view.openReplayButton.performClick(nil)
        XCTAssertEqual(opened.last, "2023-12")

        view.selectPeriod(key: "2023")
        XCTAssertFalse(view.previousButton.isEnabled)
        XCTAssertTrue(view.nextButton.isEnabled)
        XCTAssertFalse(view.stepPeriod(-1))
        XCTAssertEqual(view.selectedPeriodKey, "2023")
        XCTAssertTrue(view.stepPeriod(1))
        XCTAssertEqual(view.selectedPeriodKey, "2023-12")

        view.selectPeriod(key: "2024-03")
        XCTAssertFalse(view.nextButton.isEnabled)
        XCTAssertFalse(view.stepPeriod(1))

        view.selectPeriod(key: "not-a-period")
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
    }

    @MainActor
    func testInsightsMissingStateShowsJustReplay() throws {
        let missingArchive = InsightsView(archive: nil, insights: [], sourcePath: "/tmp/dashboard.json")
        let (w1, _) = InsightTestSupport.host(missingArchive, size: NSSize(width: 900, height: 660))
        defer { w1.close() }
        let state = try XCTUnwrap(missingArchive.missingStateView)
        XCTAssertEqual(state.commandLabel.stringValue, "just replay")
        XCTAssertEqual(InsightMissingStateView.replayCommand, "just replay")
        XCTAssertTrue(state.commandLabel.isSelectable)
        XCTAssertTrue(state.titleText.contains("Replay"))
        XCTAssertTrue(state.messageText.contains("dashboard.json"))
        XCTAssertTrue(missingArchive.scrollView.superview == nil)
        state.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(state.bounds.width, 800)
        XCTAssertGreaterThan(state.bounds.height, 500)

        let emptyArchive = InsightTestSupport.archive()
        let noInsights = InsightsView(archive: emptyArchive, insights: [], sourcePath: "/tmp/dashboard.json")
        let (w2, _) = InsightTestSupport.host(noInsights, size: NSSize(width: 900, height: 660))
        defer { w2.close() }
        let emptyState = try XCTUnwrap(noInsights.missingStateView)
        XCTAssertEqual(emptyState.commandLabel.stringValue, "just replay")
        XCTAssertTrue(emptyState.titleText.contains("No ranked insights"))
    }

    @MainActor
    func testInsightsViewLayoutAtMinimumAndDefaultSizes() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)

        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(view.bounds.width, 900)
            XCTAssertGreaterThanOrEqual(view.bounds.height, 660)
            let clip = view.scrollView.contentView
            let doc = try XCTUnwrap(view.scrollView.documentView)
            XCTAssertEqual(doc.frame.width, clip.bounds.width, accuracy: 1)
            // Curated highlights can fit without scrolling. Check that both
            // ends of the content remain reachable at either window size.
            XCTAssertGreaterThan(doc.frame.height, 0)
            XCTAssertGreaterThanOrEqual(view.coverageCard.convert(view.coverageCard.bounds, to: doc).minY, 0)
            let stack = try XCTUnwrap(view.cardsStack.superview)
            XCTAssertLessThanOrEqual(stack.frame.width, 961)
            XCTAssertGreaterThanOrEqual(stack.frame.width, 800)
            XCTAssertGreaterThanOrEqual(stack.frame.width, min(view.bounds.width - 56, 960) - 1)
            XCTAssertGreaterThan(view.openReplayButton.frame.width, 70)
            XCTAssertTrue(view.coverageCard.isHidden)
            XCTAssertEqual(view.cards.count, 2)
            for card in view.cards {
                XCTAssertGreaterThanOrEqual(card.frame.height, card.fittingSize.height - 1)
                XCTAssertLessThanOrEqual(card.frame.width, doc.frame.width)
                XCTAssertLessThanOrEqual(card.disclosureButton.frame.maxX, card.bounds.width)
                XCTAssertGreaterThan(card.titleLabel.frame.height, 12)
                XCTAssertGreaterThan(card.disclosureButton.frame.height, 8)
            }
            XCTAssertGreaterThan(view.cards.first!.frame.maxY, view.cards.last!.frame.maxY)
            XCTAssertGreaterThanOrEqual(view.cards.last!.frame.minY, 0)
            XCTAssertLessThanOrEqual(view.cards.last!.convert(view.cards.last!.bounds, to: doc).maxY, doc.frame.height)
            XCTAssertFalse(view.hasAmbiguousLayout)
            for subview in [view.openReplayButton, view.previousButton, view.nextButton, view.periodButton, view.coverageCard] {
                XCTAssertFalse(subview.hasAmbiguousLayout)
                XCTAssertGreaterThan(subview.frame.width, 0)
                XCTAssertGreaterThan(subview.frame.height, 0)
            }
        }
    }

    // Writes synthetic preview PNGs when INSIGHTS_WRITE_PREVIEWS=1.
    #if AM_STATS_PREVIEWS
    @MainActor
    func testRenderSyntheticPreviewsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["INSIGHTS_WRITE_PREVIEWS"] == "1" else {
            throw XCTSkip("Set INSIGHTS_WRITE_PREVIEWS=1 to render layout previews.")
        }
        let envDir = ProcessInfo.processInfo.environment["INSIGHTS_PREVIEW_DIR"]
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = envDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("analysis/local/insights-previews")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)

        func snapshot(_ view: NSView, size: NSSize, name: String) throws {
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { return }
            try data.write(to: directory.appendingPathComponent(name))
        }

        for size in [NSSize(width: 708, height: 660), NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            let main = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            try snapshot(main, size: size, name: "insights-\(tag)-latest.png")

            let emptyPeriod = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            emptyPeriod.selectPeriod(key: "2023-12")
            try snapshot(emptyPeriod, size: size, name: "insights-\(tag)-empty-period.png")

            if size.width == 900 || size.width == 708 {
                let missing = InsightsView(archive: nil, insights: [], sourcePath: dashboard)
                try snapshot(missing, size: size, name: "insights-\(tag)-missing.png")
            }
        }
        print("Synthetic Insights previews written to \(directory.path)")
    }
    #endif

    @MainActor
    func testInsightsSidebarConstrainedWidthFiltersAndShortcuts() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)

        // Expanded sidebar width at 900x660 (900 - 192 = 708) and 1140x854 (948).
        for size in [NSSize(width: 708, height: 660), NSSize(width: 844, height: 660), NSSize(width: 948, height: 854)] {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            XCTAssertTrue(view.clipsToBounds)
            XCTAssertEqual(view.layer?.masksToBounds, true)
            XCTAssertFalse(view.hasAmbiguousLayout)
            let doc = try XCTUnwrap(view.scrollView.documentView)
            XCTAssertLessThanOrEqual(doc.frame.width, size.width + 0.5)
            XCTAssertGreaterThan(view.openReplayButton.frame.width, 90)
            XCTAssertGreaterThan(view.periodButton.frame.width, 100)
            for card in view.cards {
                XCTAssertLessThanOrEqual(card.frame.maxX, doc.frame.width + 0.5)
                XCTAssertGreaterThan(card.disclosureButton.frame.width, 70)
            }
        }

        // Reversible kind filter + period picker + keyboard arrows.
        let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        XCTAssertFalse(view.nextButton.isEnabled)
        XCTAssertEqual(view.cards.count, 2)

        view.setKindFilter("daily_rhythm")
        XCTAssertEqual(view.cards.map(\.insight.id), ["c"])
        // Clicking same filter again reverses it.
        view.setKindFilter("daily_rhythm")
        XCTAssertNil(view.selectedKindFilter)
        XCTAssertEqual(view.cards.count, 2)

        // Keyboard left/right arrows step periods cleanly.
        let left = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                    isARepeat: false, keyCode: 123)!
        let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: 124)!
        view.keyDown(with: left)
        XCTAssertEqual(view.selectedPeriodKey, "2024-02")
        XCTAssertTrue(view.nextButton.isEnabled)
        view.keyDown(with: right)
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertFalse(view.nextButton.isEnabled)

        // Coverage note & active fraction helpers (deduplicated partial label).
        let march = try XCTUnwrap(archive.periods.first { $0.key == "2024-03" })
        let marchCoverage = InsightCoverage(period: march)
        XCTAssertEqual(marchCoverage.activeFraction, 6.0 / 15.0, accuracy: 0.001)
        XCTAssertFalse(marchCoverage.coverageNote.lowercased().contains("partial"))
        XCTAssertTrue(marchCoverage.coverageNote.contains("40% active"))
        XCTAssertTrue(marchCoverage.coverageNote.contains("9 days without records"))

        // Card-level comparison & evidence tightening for partial months.
        XCTAssertEqual(
            InsightPresentation.displayComparison("+12% vs September | partial month", periodIsPartial: true),
            "+12% vs September · provisional"
        )
        XCTAssertNil(InsightPresentation.displayComparison("partial month", periodIsPartial: true))
        XCTAssertEqual(
            InsightPresentation.displayComparison("+8.2 points vs February", periodIsPartial: true),
            "+8.2 points vs February"
        )
        XCTAssertEqual(
            InsightPresentation.displayComparison("+12% vs September | partial month", periodIsPartial: false),
            "+12% vs September | partial month"
        )
        XCTAssertEqual(
            InsightPresentation.displayEvidence("Partial month through October 29; active days only.", periodIsPartial: true),
            "Through October 29; active days only."
        )
        XCTAssertEqual(
            InsightPresentation.displayEvidence("Partial month through October 29; active days only.", periodIsPartial: false),
            "Partial month through October 29; active days only."
        )

        let partialCard = InsightCardView(
            insight: ListeningInsight(
                id: "p1", kind: "artist_momentum", period: "2024-03",
                title: "Artist momentum shifted",
                detail: "Leading artist gained share during the month.",
                evidence: "Partial month through October 29; active days only.",
                score: 0.85, comparison: "+12% vs prior | partial month"
            ),
            rank: 1,
            periodIsPartial: true
        )
        XCTAssertEqual(partialCard.comparisonLabel?.stringValue, "+12% vs prior · provisional")
        XCTAssertEqual(partialCard.evidenceLabel.stringValue, "Through October 29; active days only.")
        XCTAssertFalse(partialCard.evidenceLabel.stringValue.lowercased().contains("partial month"))
        XCTAssertFalse(partialCard.comparisonLabel?.stringValue.lowercased().contains("partial month") ?? false)
    }

    #if AM_STATS_PREVIEWS
    @MainActor
    func testRenderPartialDeduplicationPreviewWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["INSIGHTS_WRITE_PREVIEWS"] == "1" else {
            throw XCTSkip("Set INSIGHTS_WRITE_PREVIEWS=1 to render layout previews.")
        }
        let envDir = ProcessInfo.processInfo.environment["INSIGHTS_PREVIEW_DIR"]
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = envDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("analysis/local/insights-previews")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let days = (1...24).map { d in
            ReplayDay(date: String(format: "2026-10-%02d", d), milliseconds: 1_800_000, plays: 8)
        }
        let oct = ReplayPeriod(
            key: "2026-10", firstDay: "2026-10-01", lastDay: "2026-10-29", partial: true,
            milliseconds: 43_200_000, plays: 192, skips: 12, activeDays: 24, artistCount: 18, songCount: 64,
            streakDays: 9, streakStart: "2026-10-05", streakEnd: "2026-10-13",
            artists: [ReplayRank(name: "Artist 01", milliseconds: 12_000_000, plays: 48)],
            songs: [ReplayRank(name: "Song 01", milliseconds: 3_000_000, plays: 12)],
            albums: [ReplayRank(name: "Album 01", milliseconds: 8_000_000, plays: nil)],
            genres: [ReplayRank(name: "Indie", milliseconds: 20_000_000, plays: nil)],
            daily: days, genreMilliseconds: 20_000_000
        )
        let archive = ReplayArchive(schemaVersion: 1, through: "2026-10-29", periods: [oct])
        let insights = [
            ListeningInsight(
                id: "oct-1", kind: "artist_momentum", period: "2026-10",
                title: "Artist 01 led October listening",
                detail: "Share rose steadily across recorded sessions compared with September.",
                evidence: "Partial month through October 29; active days only.",
                score: 0.91, comparison: "+14% vs Sep | partial month"
            )
        ]
        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660)] {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: "/tmp/dashboard.json")
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            try data.write(to: directory.appendingPathComponent("insights-partial-\(Int(size.width))x\(Int(size.height)).png"))
        }
    }
    #endif

    @MainActor
    func testLegacyHighlightsChooseDistinctTopicsAndKeepFullArchiveAvailable() throws {
        let kinds = ["active_day_intensity", "year_overview", "streak", "streak_record",
                     "rotation", "rotation", "weekday_rhythm", "volume_comparison", "artist_rank_change"]
        let insights = kinds.enumerated().map { index, kind in
            ListeningInsight(id: String(index), kind: kind, period: "2024-03", title: kind,
                             detail: "Detail", evidence: "Evidence", score: Double(90 - index), comparison: nil)
        }
        let view = InsightsView(archive: InsightTestSupport.archive(), insights: insights, sourcePath: nil)
        XCTAssertEqual(view.displayedInsights.map(\.id), ["8", "4", "6", "7"])
        let all = try XCTUnwrap(InsightTestSupport.allViews(view).compactMap { $0 as? InsightFilterPill }
            .first { $0.title == "All (9)" })
        all.performClick(nil)
        XCTAssertEqual(view.displayedInsights.map(\.id), insights.map(\.id))
        view.resetForReentry()
        XCTAssertEqual(view.displayedInsights.map(\.id), ["8", "4", "6", "7"])
        XCTAssertEqual(InsightPresentation.highlights(Array(insights.prefix(4))).map(\.id), ["2"])
    }

    @MainActor
    func testNineFilterKindsWrapWithoutClippingOrGrowingWindow() throws {
        let kinds = ["active_day_intensity", "artist_dominance", "breadth", "daily_consistency",
                     "streak", "top_five_share", "volume_comparison", "weekday_rhythm", "year_over_year"]
        let insights = kinds.map { kind in
            ListeningInsight(id: kind, kind: kind, period: "2024-03", title: "Example finding",
                             detail: "Detail", evidence: "Evidence", score: 1, comparison: nil)
        }
        let view = InsightsView(archive: InsightTestSupport.archive(), insights: insights, sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 948, height: 854))
        defer { window.close() }
        let row = try XCTUnwrap(InsightTestSupport.allViews(view).compactMap { $0 as? InsightFilterRow }.first)
        for width in [948, 652, 708, 948] {
            window.setContentSize(NSSize(width: width, height: 660))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.width, CGFloat(width), accuracy: 1)
            XCTAssertEqual(row.subviews.count, 11)
            for (index, button) in row.subviews.enumerated() {
                XCTAssertTrue(row.bounds.contains(button.frame))
                XCTAssertGreaterThanOrEqual(button.frame.width, button.intrinsicContentSize.width)
                XCTAssertFalse(row.subviews.prefix(index).contains { $0.frame.intersects(button.frame) })
            }
            let card = try XCTUnwrap(view.cards.first)
            XCTAssertGreaterThanOrEqual(card.convert(card.bounds, to: row).minY, row.bounds.maxY)
        }
    }

    @MainActor
    func testCompactVerticalHierarchyKeepsFirstHeadlineVisibleAndPreservesWideLayout() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)

        func measure(_ size: NSSize) throws -> (cardTop: CGFloat, headlineTop: CGFloat, headlineBottom: CGFloat, coverageHeight: CGFloat, view: InsightsView, window: NSWindow) {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            let (window, _) = InsightTestSupport.host(view, size: size)
            view.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            let first = try XCTUnwrap(view.cards.first)
            let doc = try XCTUnwrap(view.scrollView.documentView)
            let cardRect = first.convert(first.bounds, to: doc)
            let headlineRect = first.titleLabel.convert(first.titleLabel.bounds, to: doc)
            return (cardRect.minY, headlineRect.minY, headlineRect.maxY, view.coverageCard.frame.height, view, window)
        }

        // 900x660 expanded sidebar (708pt view) and 708 collapsed sidebar (652pt view) plus direct 708pt check.
        for (size, label) in [
            (NSSize(width: 708, height: 660), "900 expanded (708x660 view)"),
            (NSSize(width: 652, height: 660), "708 collapsed (652x660 view)")
        ] {
            let m = try measure(size)
            defer { m.window.close() }
            let viewportHeight = m.view.scrollView.contentView.bounds.height
            print("INSIGHTS_MEASURE [\(label)] coverageH=\(m.coverageHeight) cardTop=\(m.cardTop) headline=\(m.headlineTop)...\(m.headlineBottom) viewportH=\(viewportHeight)")
            XCTAssertLessThanOrEqual(m.cardTop, 360, "\(label) first card should start well above fold")
            XCTAssertLessThanOrEqual(m.headlineBottom, viewportHeight - 160, "\(label) first headline must be fully visible on open with room below")
            XCTAssertTrue(m.view.coverageCard.isHidden)
            XCTAssertLessThan(m.cardTop, 300)
            // Partial-period state, metrics, source info via tooltip/VoiceOver, and nav controls remain intact.
            XCTAssertEqual(m.view.coverageCard.coverage?.isPartial, true, label)
            XCTAssertEqual(m.view.coverageCard.coverage?.activeDaysText, "6 / 15", label)
            XCTAssertFalse(m.view.coverageCard.sourceLabel.stringValue.contains(".json"), label)
            XCTAssertEqual(m.view.coverageCard.sourceLabel.stringValue, "Through Mar 15, 2024 · 5 insights", label)
            XCTAssertTrue((m.view.coverageCard.sourceLabel.toolTip ?? "").contains("replay.json + insights.json"), label)
            XCTAssertTrue((m.view.coverageCard.toolTip ?? "").contains("replay.json"), label)
            XCTAssertTrue((m.view.coverageCard.rangeLabel.toolTip ?? "").contains("replay.json"), label)
            XCTAssertTrue((m.view.coverageCard.accessibilityLabel() ?? "").contains("partial"), label)
            XCTAssertTrue((m.view.coverageCard.accessibilityLabel() ?? "").contains("replay.json"), label)
            XCTAssertGreaterThan(m.view.openReplayButton.frame.width, 70, label)
            XCTAssertGreaterThan(m.view.periodButton.frame.width, 100, label)
            XCTAssertFalse(m.view.hasAmbiguousLayout, label)
        }

        // The same disclosure exposes the full coverage card at wide sizes.
        let wide = try measure(NSSize(width: 1140, height: 854))
        defer { wide.window.close() }
        print("INSIGHTS_MEASURE [1140x854 wide] coverageH=\(wide.coverageHeight) cardTop=\(wide.cardTop) headline=\(wide.headlineTop)...\(wide.headlineBottom)")
        XCTAssertTrue(wide.view.coverageCard.isHidden)
        wide.view.coverageDisclosure.performClick(nil)
        wide.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(wide.view.coverageCard.frame.height, 150)
        XCTAssertFalse(wide.view.coverageCard.sourceLabel.isHiddenInAncestor)
        XCTAssertFalse(wide.view.hasAmbiguousLayout)
    }

    @MainActor
    func testInsightsCompactWidthFitsWithoutOverflow() throws {
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        let insights = archive.insights(beside: dashboard)

        // 708pt with expanded sidebar and 652pt with collapsed navigation (708 - 56).
        for width in [CGFloat(708), 652] {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
            let (window, _) = InsightTestSupport.host(view, size: NSSize(width: width, height: 660))
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            let doc = try XCTUnwrap(view.scrollView.documentView)

            func assertFits(_ state: String) {
                view.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(view.fittingSize.width, width + 0.5, "InsightsView minimum width exceeded \(Int(width)) in \(state)")
                XCTAssertEqual(doc.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1, "Document width mismatch in \(state)")
                XCTAssertLessThanOrEqual(doc.frame.width, width + 0.5, "Document overflow in \(state)")
                XCTAssertFalse(view.hasAmbiguousLayout, "Ambiguous layout in \(state)")
                let coverageRect = view.coverageCard.convert(view.coverageCard.bounds, to: doc)
                XCTAssertLessThanOrEqual(coverageRect.maxX, doc.frame.width + 0.5, "Coverage card clipped in \(state)")
                XCTAssertGreaterThanOrEqual(coverageRect.minX, -0.5, "Coverage card escaped leading edge in \(state)")
                for metric in InsightTestSupport.allViews(view.coverageCard).compactMap({ $0 as? InsightMetricView }) {
                    let rect = metric.convert(metric.bounds, to: view.coverageCard)
                    XCTAssertGreaterThanOrEqual(rect.minX, -0.5, "Metric escaped coverage card in \(state)")
                    XCTAssertLessThanOrEqual(rect.maxX, view.coverageCard.bounds.width + 0.5, "Metric clipped in \(state)")
                    XCTAssertTrue((metric.accessibilityLabel() ?? "").contains(","), "Metric lost accessibility label in \(state)")
                }
                for card in view.cards {
                    XCTAssertLessThanOrEqual(card.frame.maxX, doc.frame.width + 0.5, "Card clipped in \(state)")
                }
            }

            assertFits("ranked")
            XCTAssertTrue((view.coverageCard.accessibilityLabel() ?? "").contains("Recorded coverage"))
            XCTAssertEqual(view.coverageCard.coverage?.activeDaysText, "6 / 15")

            view.selectPeriod(key: "2023-12")
            XCTAssertFalse(view.emptyPeriodCard.isHidden)
            assertFits("empty period")
            XCTAssertEqual(view.coverageCard.coverage?.activeDaysText, "5 / 31")
        }
    }
}

private extension NSView {
    var isHiddenInAncestor: Bool {
        var current: NSView? = self
        while let view = current {
            if view.isHidden { return true }
            current = view.superview
        }
        return false
    }
}
