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
        XCTAssertTrue(view.coverageCard.sourceLabel.stringValue.contains("replay.json + insights.json"))
        XCTAssertTrue(view.coverageCard.sourceLabel.stringValue.contains("through Mar 15, 2024"))
        XCTAssertTrue(view.cards.allSatisfy { $0.openButton.frame.width > 0 && $0.openButton.frame.height > 0 })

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
        view.cards[0].openButton.performClick(nil)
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
            XCTAssertGreaterThanOrEqual(doc.frame.height, clip.bounds.height)
            if size.height < 700 {
                XCTAssertGreaterThan(doc.frame.height, clip.bounds.height + 80)
            }
            let stack = try XCTUnwrap(view.cardsStack.superview)
            XCTAssertLessThanOrEqual(stack.frame.width, 961)
            XCTAssertGreaterThanOrEqual(stack.frame.width, 800)
            XCTAssertGreaterThanOrEqual(stack.frame.width, min(view.bounds.width - 56, 960) - 1)
            XCTAssertGreaterThan(view.openReplayButton.frame.width, 70)
            XCTAssertGreaterThan(view.coverageCard.frame.height, 90)
            XCTAssertEqual(view.cards.count, 2)
            for card in view.cards {
                XCTAssertGreaterThan(card.frame.height, 120)
                XCTAssertLessThanOrEqual(card.frame.width, doc.frame.width)
                XCTAssertGreaterThan(card.openButton.frame.minX, 0)
                XCTAssertLessThan(card.openButton.frame.maxX, card.bounds.width)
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
                XCTAssertGreaterThan(card.openButton.frame.width, 90)
            }
        }

        // Reversible kind filter + Latest button + keyboard arrows.
        let view = InsightsView(archive: archive, insights: insights, sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        XCTAssertTrue(view.latestButton.isHidden)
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
        XCTAssertFalse(view.latestButton.isHidden)
        view.keyDown(with: right)
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertTrue(view.latestButton.isHidden)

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
}
