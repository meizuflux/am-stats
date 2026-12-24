import AppKit
import XCTest
@testable import ListeningHistory

/// Regression coverage for UX walkthrough #3 findings:
/// M1 readable hero/utility metadata + tooltips, M2 compact Song Explorer
/// detail reveal, L1 Imported caption, L2 selection band alpha, L3 insight
/// pluralization, L4 Import recovery actions, and non-animated sidebar expand.
@MainActor
final class UX3FixesTests: XCTestCase {
    private func allSubviews(_ root: NSView) -> [NSView] {
        root.subviews + root.subviews.flatMap { allSubviews($0) }
    }

    private func textWidth(_ label: NSTextField) -> CGFloat {
        label.attributedStringValue.size().width
    }

    private func hostWindow(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func makeController(size: NSSize) throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        return (controller, window, content, dir)
    }

    // MARK: M1 - Hero/utility metadata at 900pt expanded and other layouts

    func testHeroAndUtilityMetadataHasTooltipsAndNoHardClippingAt900() throws {
        let (controller, window, content, dir) = try makeController(size: NSSize(width: 900, height: 660))
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(controller.navigation.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)

        controller.setRange(.allTime)
        content.layoutSubtreeIfNeeded()
        content.layoutSubtreeIfNeeded()

        let band = try XCTUnwrap(controller.heroBandView)
        XCTAssertTrue(band.isCompactLayout, "900pt expanded should reflow the hero band")
        XCTAssertLessThanOrEqual(band.frame.maxX, band.superview!.bounds.width + 0.5)

        let heroLabels = [controller.heroTotal.eyebrowLabel,
                          controller.heroTotal.valueLabel,
                          controller.heroTotal.footnoteLabel]
        for label in heroLabels {
            XCTAssertFalse(label.stringValue.isEmpty)
            XCTAssertEqual(label.toolTip, label.stringValue, "Hero label must expose its full value as a tooltip")
            XCTAssertNotEqual(label.lineBreakMode, .byClipping)
        }
        XCTAssertTrue(controller.heroTotal.footnoteLabel.stringValue.contains("across"))
        XCTAssertEqual(controller.heroTotal.footnoteLabel.maximumNumberOfLines, 1)
        XCTAssertEqual(controller.heroTotal.footnoteLabel.lineBreakMode, .byTruncatingTail)
        XCTAssertLessThanOrEqual(textWidth(controller.heroTotal.footnoteLabel),
                                 controller.heroTotal.footnoteLabel.frame.width + 1.0,
                                 "Hero footnote should be fully readable at 900 expanded")

        for metric in [controller.metricArtists, controller.metricAverage, controller.metricPeak] {
            for label in [metric.titleLabel, metric.valueLabel, metric.suffixLabel, metric.footnoteLabel] {
                XCTAssertNotEqual(label.lineBreakMode, .byClipping,
                                  "\(label.stringValue) must ellipsize or wrap, never hard-clip")
                if !label.stringValue.isEmpty {
                    XCTAssertEqual(label.toolTip, label.stringValue,
                                   "\(label.stringValue) must expose a full-value tooltip")
                }
            }
            XCTAssertEqual(metric.footnoteLabel.lineBreakMode, .byTruncatingTail)
            XCTAssertEqual(metric.footnoteLabel.maximumNumberOfLines, 1)
            XCTAssertLessThanOrEqual(textWidth(metric.footnoteLabel), metric.footnoteLabel.frame.width + 1.0,
                                     "Metric footnote should be fully readable at 900 expanded: \(metric.footnoteLabel.stringValue)")
        }
        let peak = controller.metricPeak
        XCTAssertFalse(peak.valueLabel.stringValue.isEmpty)
        XCTAssertLessThanOrEqual(textWidth(peak.valueLabel), peak.valueLabel.frame.width + 1.0,
                                 "Peak day value must fit at 900pt expanded or ellipsize with tooltip")
        XCTAssertEqual(peak.valueLabel.toolTip, peak.valueLabel.stringValue)
        XCTAssertLessThanOrEqual(textWidth(peak.footnoteLabel), peak.footnoteLabel.frame.width + 1.0)

        // Utility bar: full date span stays readable and exposes tooltip.
        XCTAssertFalse(controller.spanLabel.stringValue.isEmpty)
        XCTAssertEqual(controller.spanLabel.toolTip, controller.spanLabel.stringValue)
        XCTAssertLessThanOrEqual(textWidth(controller.spanLabel), controller.spanLabel.frame.width + 1.0,
                                 "All Time date span should be readable at 900pt expanded")
        if !controller.subtitleTail.stringValue.isEmpty {
            XCTAssertEqual(controller.subtitleTail.toolTip, controller.subtitleTail.stringValue)
        }

        // Filtered utility date: keep span readable and chip tooltip descriptive.
        controller.toggleArtist(index: 0)
        content.layoutSubtreeIfNeeded()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.spanLabel.toolTip, controller.spanLabel.stringValue)
        XCTAssertLessThanOrEqual(textWidth(controller.spanLabel), controller.spanLabel.frame.width + 1.0,
                                 "Filtered date span should be readable at 900pt expanded")
        let chip = try XCTUnwrap(allSubviews(content).compactMap { $0 as? FilterChipButton }.first { !$0.isHidden })
        XCTAssertTrue(try XCTUnwrap(chip.toolTip).contains(controller.store.snapshot.selectedArtist ?? ""))
        XCTAssertTrue(allSubviews(chip).compactMap { $0 as? NSTextField }.allSatisfy { $0.lineBreakMode != .byClipping })
    }

    func testYearsPeakDayAndHeroSubtitleExposeFullValuesAt900() throws {
        let (controller, window, content, dir) = try makeController(size: NSSize(width: 900, height: 660))
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        controller.navigation.select(.years)
        content.layoutSubtreeIfNeeded()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.navigation.currentSection, .years)

        let peak = controller.metricPeak
        XCTAssertEqual(peak.titleLabel.stringValue, "PEAK DAY")
        XCTAssertFalse(peak.valueLabel.stringValue.isEmpty)
        XCTAssertEqual(peak.valueLabel.toolTip, peak.valueLabel.stringValue)
        XCTAssertEqual(peak.totalLineBreakModeForTesting, .byTruncatingTail)
        XCTAssertTrue(
            peak.valueLabel.frame.width + 1.0 >= textWidth(peak.valueLabel) || !(peak.valueLabel.toolTip ?? "").isEmpty,
            "Peak Day date must fit or expose its full value in a tooltip"
        )
        let hero = controller.heroTotal
        XCTAssertEqual(hero.footnoteLabel.toolTip, hero.footnoteLabel.stringValue)
        XCTAssertEqual(hero.footnoteLabel.lineBreakMode, .byTruncatingTail)
        XCTAssertTrue(hero.footnoteLabel.stringValue.contains("across"))
        XCTAssertLessThanOrEqual(textWidth(hero.footnoteLabel), hero.footnoteLabel.frame.width + 1.0,
                                 "Years hero subtitle should be fully readable at 900 expanded")
        XCTAssertEqual(hero.eyebrowLabel.toolTip, hero.eyebrowLabel.stringValue)
        XCTAssertEqual(hero.valueLabel.toolTip, hero.valueLabel.stringValue)
        XCTAssertLessThanOrEqual(controller.navigation.frame.width, HistoryNavigation.expandedWidth + 0.5)
    }

    func testHeroBandAndMetadataRemainReadableAt1140Expanded900CollapsedAnd708() throws {
        let layouts: [(String, NSSize, Bool)] = [
            ("1140 expanded", NSSize(width: 1140, height: 854), false),
            ("900 collapsed", NSSize(width: 900, height: 660), true)
        ]
        for (name, size, collapsed) in layouts {
            let (controller, window, content, dir) = try makeController(size: size)
            defer { window.close(); try? FileManager.default.removeItem(at: dir) }
            if collapsed {
                controller.navigation.setSidebarCollapsed(true, animated: false)
                content.layoutSubtreeIfNeeded()
            }
            controller.setRange(.allTime)
            content.layoutSubtreeIfNeeded()
            content.layoutSubtreeIfNeeded()
            let band = try XCTUnwrap(controller.heroBandView)
            XCTAssertLessThanOrEqual(band.frame.maxX, band.superview!.bounds.width + 0.5, name)
            XCTAssertEqual(controller.spanLabel.toolTip, controller.spanLabel.stringValue, name)
            XCTAssertEqual(controller.heroTotal.footnoteLabel.toolTip, controller.heroTotal.footnoteLabel.stringValue, name)
            XCTAssertNotEqual(controller.metricPeak.valueLabel.lineBreakMode, .byClipping, name)
            XCTAssertEqual(controller.metricPeak.valueLabel.toolTip, controller.metricPeak.valueLabel.stringValue, name)
            for metric in [controller.metricArtists, controller.metricAverage, controller.metricPeak] {
                XCTAssertFalse((metric.footnoteLabel.toolTip ?? "").isEmpty, name)
                XCTAssertNotEqual(metric.footnoteLabel.lineBreakMode, .byClipping, name)
            }
            XCTAssertLessThanOrEqual(textWidth(controller.metricPeak.valueLabel),
                                     controller.metricPeak.valueLabel.frame.width + 1.0, "\(name) peak")
            XCTAssertLessThanOrEqual(textWidth(controller.metricAverage.footnoteLabel),
                                     controller.metricAverage.footnoteLabel.frame.width + 1.0, "\(name) avg footnote")
            XCTAssertLessThanOrEqual(textWidth(controller.heroTotal.footnoteLabel),
                                     controller.heroTotal.footnoteLabel.frame.width + 1.0, "\(name) hero footnote")
            if size.width == 1140 {
                XCTAssertFalse(band.isCompactLayout, "1140 expanded should keep the side-by-side hero layout")
            }
        }

        // 708pt standalone stress width (the 900 expanded detail pane size).
        let standalone = HeroBandView(
            heroTotal: HeroTotalView(),
            metricArtists: QuietMetricView(title: "ARTISTS"),
            metricAverage: QuietMetricView(title: "DAILY AVG"),
            metricPeak: QuietMetricView(title: "PEAK DAY")
        )
        standalone.heroTotal.update(eyebrow: "YEAR 2026", value: "260h 46m",
                                    footnote: "14,646 minutes across 302 days · 302 active")
        standalone.metricArtists.update(value: "132", footnote: "Across 12 genres")
        standalone.metricAverage.update(value: "48m", suffix: "/ day", footnote: "302/302 active · 100%")
        standalone.metricPeak.update(value: "Jul 9, 2026", footnote: "1,240 minutes")
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 708, height: 300))
        standalone.frame = NSRect(x: 28, y: 0, width: 652, height: 200)
        host.addSubview(standalone)
        host.layoutSubtreeIfNeeded()
        standalone.layoutSubtreeIfNeeded()
        XCTAssertTrue(standalone.isCompactLayout)
        XCTAssertFalse(standalone.hasAmbiguousLayout)
        XCTAssertLessThanOrEqual(standalone.metricPeak.valueLabel.frame.maxX, standalone.bounds.width + 0.5)
        XCTAssertEqual(standalone.metricPeak.valueLabel.toolTip, "Jul 9, 2026")
        XCTAssertNotEqual(standalone.metricPeak.valueLabel.lineBreakMode, .byClipping)
        XCTAssertGreaterThan(standalone.metricPeak.valueLabel.frame.height, 0)
    }

    // MARK: M2 - Compact Song Explorer reveals selected detail

    private func longSongArchive() -> SongsArchive {
        SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongTestSupport.song("s01", "Very Long Song Title One", artist: "Artist One",
                                 months: [SongTestSupport.month("2024-03", plays: 12, ms: 600_000)]),
            SongTestSupport.song("s02", "Very Long Song Title Two", artist: "Artist Two",
                                 months: [SongTestSupport.month("2024-03", plays: 10, ms: 500_000)]),
            SongTestSupport.song("s03", "Very Long Song Title Three", artist: "Artist Three",
                                 months: [SongTestSupport.month("2024-03", plays: 8, ms: 400_000)])
        ])
    }

    func testSongExplorerCompactSelectionRevealsDetailAt900PaneWidth() throws {
        let view = StatisticsView(
            archive: StatisticsTestSupport.archive(),
            sourcePath: "/tmp/dashboard.json",
            songsArchive: longSongArchive()
        )
        view.setMode(.songExplorer)
        let window = hostWindow(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        let explorer = view.songExplorer
        explorer.reduceMotionOverride = true
        explorer.setSearchQuery("Very Long")
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()

        XCTAssertTrue(explorer.bodyView.isCompact)
        XCTAssertEqual(explorer.displayedSongs.count, 3)
        XCTAssertGreaterThan(view.document.frame.height - view.scrollView.contentView.bounds.height, 200)

        let before = view.scrollView.documentVisibleRect
        let row = 1
        explorer.listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        explorer.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification,
                                                          object: explorer.listTable))
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()

        XCTAssertEqual(explorer.selectedSongID, explorer.displayedSongs[row].id)
        XCTAssertEqual(explorer.detailView.song?.id, explorer.displayedSongs[row].id)
        let visible = view.scrollView.documentVisibleRect
        let detailRect = explorer.detailView.convert(explorer.detailView.bounds, to: view.document)
        XCTAssertGreaterThan(visible.minY, before.minY, "Selecting in compact mode should scroll down to the detail card")
        XCTAssertGreaterThanOrEqual(detailRect.minY, visible.minY - 0.5)
        XCTAssertLessThanOrEqual(detailRect.maxY, visible.maxY + 0.5,
                                 "The selected detail card should be fully inside the viewport after selection")
        XCTAssertFalse(explorer.detailView.isHidden)
        XCTAssertFalse(view.hasAmbiguousLayout)

        // Already-visible detail must not fight the user's scroll position.
        let settledOrigin = view.scrollView.contentView.bounds.origin
        explorer.revealSelectedDetailIfNeeded(animated: false)
        XCTAssertEqual(view.scrollView.contentView.bounds.origin.y, settledOrigin.y, accuracy: 0.5)
    }

    func testSongExplorerWideSplitLayoutKeepsSelectionUnscrolled() throws {
        let view = StatisticsView(
            archive: StatisticsTestSupport.archive(),
            sourcePath: "/tmp/dashboard.json",
            songsArchive: longSongArchive()
        )
        view.setMode(.songExplorer)
        let window = hostWindow(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        let explorer = view.songExplorer
        explorer.reduceMotionOverride = true
        explorer.setSearchQuery("Very Long")
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        XCTAssertFalse(explorer.bodyView.isCompact)

        let before = view.scrollView.documentVisibleRect.minY
        explorer.listTable.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        explorer.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification,
                                                          object: explorer.listTable))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.scrollView.documentVisibleRect.minY, before, accuracy: 0.5)
        let listRect = explorer.listContainer.convert(explorer.listContainer.bounds, to: explorer.bodyView)
        let detailRect = explorer.detailView.convert(explorer.detailView.bounds, to: explorer.bodyView)
        XCTAssertGreaterThan(detailRect.minX, listRect.maxX)
    }

    // MARK: L1 - Library Imported caption

    func testLibraryImportedTileCaptionFitsAtDefault1140() throws {
        _ = NSApplication.shared
        let dir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = LibraryInsightsView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let window = hostWindow(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
        }
        let tile = try XCTUnwrap(view.metricGrid.tiles.first { $0.captionLabel.stringValue == "IMPORTED" })
        XCTAssertEqual(tile.detailLabel.stringValue, "From imports")
        XCTAssertEqual(tile.detailLabel.toolTip, "From imports")
        XCTAssertEqual(tile.accessibilityLabel(), "Imported: 320, From imports")
        XCTAssertLessThanOrEqual(textWidth(tile.detailLabel), tile.detailLabel.frame.width + 0.5,
                                 "Imported tile caption must not truncate at 1140")
    }

    // MARK: L2 - Selection/hover bands read as non-data

    func testBarChartSelectionAndHoverBandsAreSubtleNonDataEmphasis() {
        let chart = MetalBarChartView()
        XCTAssertGreaterThan(chart.selectedBandAlpha, chart.hoverBandAlpha)
        XCTAssertLessThanOrEqual(chart.selectedBandAlpha, 0.4)
        XCTAssertLessThanOrEqual(chart.hoverBandAlpha, 0.4)
        XCTAssertGreaterThanOrEqual(chart.hoverBandAlpha, 0.2)
        XCTAssertGreaterThan(chart.selectedIndicatorAlpha, chart.selectedBandAlpha)
    }

    @MainActor
    func testSelectedDayStillIdentifiableWithSubtleBand() throws {
        let (controller, window, content, dir) = try makeController(size: NSSize(width: 900, height: 660))
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let s = controller.store.snapshot
        let day = try XCTUnwrap(s.chartBuckets.first?.key)
        XCTAssertTrue(controller.selectDay(day))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.selectedDayISO, day)
        XCTAssertEqual(controller.barChartView.selectedIndex, 0)
        XCTAssertFalse((controller.barChartView.accessibilityValue() as? String ?? "").isEmpty)
    }

    // MARK: L3 - Insight filtered heading pluralization

    func testInsightSignalPluralizationHelper() {
        XCTAssertEqual(InsightPresentation.pluralized(0, singular: "signal"), "0 signals")
        XCTAssertEqual(InsightPresentation.pluralized(1, singular: "signal"), "1 signal")
        XCTAssertEqual(InsightPresentation.pluralized(2, singular: "signal"), "2 signals")
        XCTAssertEqual(
            InsightPresentation.sectionCountText(displayed: 1, total: 2, filterName: "Genre Concentration", title: "Oct 2026"),
            "1 of 2 genre concentration signals for Oct 2026"
        )
        XCTAssertEqual(
            InsightPresentation.sectionCountText(displayed: 1, total: 1, filterName: "Genre Concentration", title: "Oct 2026"),
            "1 of 1 genre concentration signal for Oct 2026"
        )
        XCTAssertEqual(
            InsightPresentation.sectionCountText(displayed: 0, total: 2, filterName: "Genre Concentration", title: "Oct 2026"),
            "0 of 2 genre concentration signals for Oct 2026"
        )
        XCTAssertEqual(
            InsightPresentation.sectionCountText(displayed: 0, total: 2, filterName: nil, title: "Oct 2026"),
            "0 signals for Oct 2026"
        )
    }

    @MainActor
    func testInsightsFilteredHeadingUsesPluralForOneOfTwoSignals() throws {
        let archive = InsightTestSupport.archive()
        let insights = [
            ListeningInsight(id: "g1", kind: "genre_concentration", period: "2024-03",
                             title: "One genre carried March", detail: "Detail.", evidence: "Evidence.",
                             score: 0.9, comparison: nil),
            ListeningInsight(id: "d1", kind: "daily_rhythm", period: "2024-03",
                             title: "Evening listening leads", detail: "Detail.", evidence: "Evidence.",
                             score: 0.7, comparison: nil)
        ]
        let view = InsightsView(archive: archive, insights: insights, sourcePath: "/tmp/dashboard.json")
        let window = hostWindow(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.setKindFilter("genre_concentration")
        let texts = allSubviews(view).compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertTrue(texts.contains("1 of 2 genre concentration signals for Mar 2024"), "\(texts)")
        view.setKindFilter(nil)
        let textsAll = allSubviews(view).compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertTrue(textsAll.contains("2 signals for Mar 2024"), "\(textsAll)")
    }

    // MARK: L4 - Import failed/cancelled recovery paths

    private func configuredImportView() -> ImportView {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        view.configure(
            steps: [
                ImportView.Step(id: "dashboard", title: "Dashboard + days", isOptional: false),
                ImportView.Step(id: "replay", title: "Replay archive", isOptional: false),
                ImportView.Step(id: "discovery", title: "Discovery (optional)", isOptional: true)
            ],
            inputPath: "/tmp/export",
            dataDir: "/tmp/data"
        )
        return view
    }

    func testImportFailedAndCancelledOfferRecoveryActionsAndCallbacks() throws {
        _ = NSApplication.shared
        let view = configuredImportView()
        var events: [String] = []
        view.onRetry = { events.append("retry") }
        view.onChooseAnotherFolder = { events.append("choose") }
        view.onBackToWelcome = { events.append("welcome") }

        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)

        view.setStep(ImportProgress(index: 0, total: 3, stepID: "dashboard", stepTitle: "Dashboard + days", isOptional: false))
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)

        view.apply(.failed(message: "Import failed.", details: "exit 1"))
        XCTAssertFalse(view.retryButton.isHidden)
        XCTAssertEqual(view.retryButton.title, "Retry Import")
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)
        XCTAssertEqual(view.chooseFolderButton.title, "Choose Another Folder")
        XCTAssertEqual(view.backToWelcomeButton.title, "Back to Welcome")
        XCTAssertEqual(view.chooseFolderButton.accessibilityLabel(), "Choose Another Folder")
        XCTAssertEqual(view.backToWelcomeButton.accessibilityLabel(), "Back to Welcome")
        XCTAssertEqual(view.chooseFolderButton.toolTip, "Choose a different Apple Music export folder")
        XCTAssertEqual(view.backToWelcomeButton.toolTip, "Return to the Welcome screen")
        view.retryButton.performClick(nil)
        view.chooseFolderButton.performClick(nil)
        view.backToWelcomeButton.performClick(nil)
        XCTAssertEqual(events, ["retry", "choose", "welcome"])

        events.removeAll()
        view.apply(.cancelled)
        XCTAssertTrue(view.retryButton.isHidden, "Cancelled imports should not offer Retry Import")
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)
        XCTAssertEqual(view.chooseFolderButton.title, "Choose Another Folder")
        view.chooseFolderButton.performClick(nil)
        view.backToWelcomeButton.performClick(nil)
        XCTAssertEqual(events, ["choose", "welcome"])

        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertFalse(view.openFolderButton.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
    }

    func testImportRecoveryActionsFitAt1140_900_708() throws {
        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660), NSSize(width: 708, height: 660)] {
            let view = configuredImportView()
            view.apply(.failed(message: "The replay step failed.", details: "exit 1"))
            let window = hostWindow(view, size: size)
            defer { window.close() }
            for _ in 0..<3 { view.layoutSubtreeIfNeeded() }
            let content = try XCTUnwrap(view.contentStack.superview)
            let contentRect = view.contentStack.convert(view.contentStack.bounds, to: view)
            XCTAssertGreaterThanOrEqual(contentRect.minX, -0.5, "\(size)")
            XCTAssertLessThanOrEqual(contentRect.maxX, view.bounds.width + 0.5, "\(size)")
            XCTAssertNotNil(content)
            for button in [view.retryButton, view.chooseFolderButton, view.backToWelcomeButton] where !button.isHidden {
                let rect = button.convert(button.bounds, to: view)
                XCTAssertGreaterThan(rect.width, 0, "\(size): \(button.title)")
                XCTAssertGreaterThan(rect.height, 0, "\(size): \(button.title)")
                XCTAssertGreaterThanOrEqual(rect.minX, -0.5, "\(size): \(button.title)")
                XCTAssertLessThanOrEqual(rect.maxX, view.bounds.width + 0.5, "\(size): \(button.title)")
            }
            view.apply(.cancelled)
            view.layoutSubtreeIfNeeded()
            for button in [view.chooseFolderButton, view.backToWelcomeButton] {
                let rect = button.convert(button.bounds, to: view)
                XCTAssertGreaterThan(rect.width, 0, "\(size): cancelled \(button.title)")
                XCTAssertLessThanOrEqual(rect.maxX, view.bounds.width + 0.5, "\(size): cancelled \(button.title)")
            }
        }
    }

    // MARK: Optional P6 - corrupt siblings distinguish unreadable from missing

    func testCorruptSiblingFilesUseUnreadableWordingInsteadOfNotFound() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        for name in ["statistics.json", "discovery.json", "replay.json", "insights.json",
                     "library_insights.json", "eras.json", "songs.json"] {
            try Data("{not valid json".utf8).write(to: dir.appendingPathComponent(name))
        }
        let dashboardPath = dashboard.path

        let statistics = StatisticsView(archive: nil, sourcePath: dashboardPath)
        XCTAssertEqual(statistics.missingStateView?.titleText, "Statistics unavailable")
        XCTAssertTrue(try XCTUnwrap(statistics.missingStateView).messageText.contains("could not be read"))

        let discovery = DiscoveryView(snapshotPath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(discovery.missingStateView).titleText, "Discovery unavailable")
        XCTAssertTrue(try XCTUnwrap(discovery.missingStateView).messageText.contains("could not be read"))

        let insights = InsightsView(archive: nil, insights: [], sourcePath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(insights.missingStateView).titleText, "Replay archive could not be read")
        XCTAssertTrue(try XCTUnwrap(insights.missingStateView).messageText.contains("could not be read"))

        let library = LibraryInsightsView(snapshotPath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(library.missingStateView).titleText, "Library insights unavailable")
        XCTAssertTrue(try XCTUnwrap(library.missingStateView).messageText.contains("could not be read"))

        let eras = ListeningErasView(
            report: ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [],
                                        observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil),
            siblingUnreadable: true
        )
        XCTAssertEqual(eras.emptyTitleLabel.stringValue, "Listening eras unavailable")
        XCTAssertTrue(eras.emptyDetailLabel.stringValue.contains("could not be read"))

        let explorer = SongExplorerView(archive: nil, sourcePath: dashboardPath)
        XCTAssertEqual(explorer.emptyStateTitleLabel.stringValue, "Song history unavailable")
        XCTAssertTrue(explorer.emptyStateMessageLabel.stringValue.contains("could not be read"))

        // Controller replay section picks up the corrupt replay.json wording.
        let store = DashboardStore.load(path: dashboardPath)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.navigation.select(.replay)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let replayMissing = try XCTUnwrap(allSubviews(content).compactMap { $0 as? InsightMissingStateView }.first)
        XCTAssertEqual(replayMissing.titleText, "Replay archive could not be read")
        XCTAssertTrue(replayMissing.messageText.contains("could not be read"))
    }

    // MARK: Sidebar non-animated expand ordering

    func testSidebarNonAnimatedExpandRepeatedlySettlesWithoutOverflow() throws {
        let (controller, window, content, dir) = try makeController(size: NSSize(width: 1140, height: 854))
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let nav = controller.navigation
        let brandTitle = try XCTUnwrap(allSubviews(nav).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "Listening" })
        for _ in 0..<5 {
            nav.setSidebarCollapsed(true, animated: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertTrue(nav.isSidebarCollapsed)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
            XCTAssertTrue(brandTitle.isHidden)

            nav.setSidebarCollapsed(false, animated: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(nav.isSidebarCollapsed)
            XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
            XCTAssertFalse(brandTitle.isHidden)
            XCTAssertGreaterThan(brandTitle.frame.width, 0)
            XCTAssertLessThanOrEqual(brandTitle.frame.maxX, nav.bounds.width + 0.5)
            XCTAssertFalse(nav.hasAmbiguousLayout)
            for subview in nav.subviews where !subview.isHidden {
                XCTAssertGreaterThanOrEqual(subview.frame.minX, -0.5)
                XCTAssertLessThanOrEqual(subview.frame.maxX, nav.bounds.width + 0.5,
                                         "\(type(of: subview)) overflows expanded sidebar")
                XCTAssertGreaterThanOrEqual(subview.frame.width, -0.5)
            }
        }
    }
}

private extension QuietMetricView {
    /// The product value label must never hard-clip; callers either ellipsize
    /// or wrap and always carry the full-value tooltip.
    var totalLineBreakModeForTesting: NSLineBreakMode {
        valueLabel.lineBreakMode
    }
}
