import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class HomeInteractionTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize, frame: NSRect? = nil) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = frame ?? NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    private func separation(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(max(b.minX - a.maxX, a.minX - b.maxX), max(b.minY - a.maxY, a.minY - b.maxY))
    }

    private func event(_ type: NSEvent.EventType, _ point: NSPoint, _ view: NSView, _ window: NSWindow) throws -> NSEvent {
        let constructible: NSEvent.EventType = type == .mouseEntered || type == .mouseExited ? .mouseMoved : type
        return try XCTUnwrap(NSEvent.mouseEvent(with: constructible, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testSidebarSelectionHoverFollowDurationsAndAccessibilityModes() throws {
        let button = SidebarItemButton(section: .overview)
        let window = host(button, size: NSSize(width: 200, height: 100), frame: NSRect(x: 9, y: 9, width: 150, height: 32))
        defer { window.close() }
        XCTAssertTrue(window.isVisible)
        button.isSelectedItem = true
        let label = try XCTUnwrap(button.subviews.compactMap { $0 as? NSTextField }.first)
        let icon = try XCTUnwrap(button.subviews.compactMap { $0 as? NSImageView }.first)
        XCTAssertEqual(button.selectionOpacityForTesting, 1)
        XCTAssertEqual(NSColor(cgColor: button.selectionColorForTesting!).map { $0.alphaComponent } ?? 0, 0.14, accuracy: 0.02)
        XCTAssertEqual(label.textColor, HomeInteractionMetrics.warmWhite)
        XCTAssertEqual(icon.contentTintColor, Theme.raspberry)
        button.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 130, y: 16), button, window))
        XCTAssertEqual(button.hoverOpacityForTesting, 0)
        XCTAssertTrue(button.isSelectedItem)
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -10, y: 16), button, window))
        button.isSelectedItem = false
        button.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 130, y: 16), button, window))
        XCTAssertEqual(button.hoverOpacityForTesting, 1)
        XCTAssertGreaterThan(button.hoverPeakFraction, 0.8)
        XCTAssertEqual(button.hoverPeakOpacityForTesting, 0.05, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(button.hoverAnimationForTesting as? CABasicAnimation).duration, 0.12, accuracy: 0.001)
        button.mouseMoved(with: try event(.mouseMoved, NSPoint(x: 15, y: 16), button, window))
        XCTAssertLessThan(button.hoverPeakFraction, 0.2)
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -10, y: 16), button, window))
        XCTAssertEqual(button.hoverOpacityForTesting, 0)
        XCTAssertEqual(try XCTUnwrap(button.hoverAnimationForTesting as? CABasicAnimation).duration, 0.16, accuracy: 0.001)
        let iconFrame = icon.frame
        button.isCollapsed = true
        button.layoutSubtreeIfNeeded()
        XCTAssertEqual(icon.frame, iconFrame)
        button.environmentOverride = HomeInteractionEnvironment(reduceMotion: true, reduceTransparency: false, increaseContrast: false)
        button.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 130, y: 16), button, window))
        XCTAssertEqual(button.hoverPeakFraction, 0.5)
        XCTAssertNil(button.hoverAnimationForTesting)
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -10, y: 16), button, window))
        button.environmentOverride = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: true, increaseContrast: false)
        button.isSelectedItem = true
        XCTAssertEqual(NSColor(cgColor: button.selectionColorForTesting!)?.alphaComponent ?? 0, 1)
        button.isSelectedItem = false
        button.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 130, y: 16), button, window))
        XCTAssertEqual(button.hoverPeakOpacityForTesting, 1)
    }

    func testRankingHoverScaleSheenAndClearPaths() throws {
        let row = HomeRankButton(artworkStyle: .rounded(radius: 6))
        let window = host(row, size: NSSize(width: 260, height: 50))
        defer { window.close() }
        let item = HomeRankItem(rank: 1, title: "Synthetic", subtitle: "Fixture", value: "3 plays", route: .artist(name: "Fixture"), song: nil, shareRatio: 0.5)
        row.configure(rank: 1, item: item, artworkStyle: .rounded(radius: 6), covers: nil)
        row.layoutSubtreeIfNeeded()
        let cover = try XCTUnwrap(row.subviews.compactMap { $0 as? AlbumArtView }.first)
        let p = NSPoint(x: cover.frame.midX, y: cover.frame.midY)
        let coverFrame = cover.frame, rowFrame = row.frame
        row.mouseEntered(with: try event(.mouseEntered, p, row, window))
        XCTAssertTrue(row.isHoveredForTesting)
        XCTAssertEqual(row.coverScaleForTesting, 1.012, accuracy: 0.001)
        XCTAssertEqual(row.highlightOpacityForTesting, 1)
        XCTAssertEqual(row.sheenOpacityForTesting, 1)
        let rowColor = try XCTUnwrap(row.highlightColorForTesting)
        XCTAssertEqual(NSColor(cgColor: rowColor)?.alphaComponent ?? 0, 0.03, accuracy: 0.004)
        XCTAssertEqual(row.frame, rowFrame)
        XCTAssertEqual(cover.frame, coverFrame)
        XCTAssertTrue(row.hitTest(p) === row)
        row.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), row, window))
        XCTAssertFalse(row.isHoveredForTesting)
        XCTAssertEqual(row.coverScaleForTesting, 1)
        XCTAssertEqual(row.sheenOpacityForTesting, 0)
        XCTAssertEqual(row.highlightOpacityForTesting, 0)
        row.mouseEntered(with: try event(.mouseEntered, p, row, window))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(row.isHoveredForTesting)
        XCTAssertEqual(row.coverScaleForTesting, 1)
        XCTAssertEqual(row.sheenOpacityForTesting, 0)
        row.mouseEntered(with: try event(.mouseEntered, p, row, window))
        row.configure(rank: 2, item: item, artworkStyle: .rounded(radius: 6), covers: nil)
        XCTAssertFalse(row.isHoveredForTesting)
        XCTAssertEqual(row.coverScaleForTesting, 1)
        XCTAssertEqual(row.sheenOpacityForTesting, 0)
        row.environmentOverride = HomeInteractionEnvironment(reduceMotion: true, reduceTransparency: false, increaseContrast: false)
        row.mouseEntered(with: try event(.mouseEntered, p, row, window))
        XCTAssertEqual(row.coverScaleForTesting, 1)
        XCTAssertEqual(row.sheenOpacityForTesting, 1)
        XCTAssertEqual(row.highlightOpacityForTesting, 1)
    }

    func testActivitySnapGlassTooltipPlayTrustAndClickThrough() throws {
        let view = HomeActivityChartView(frame: NSRect(x: 0, y: 0, width: 520, height: 215))
        let window = host(view, size: NSSize(width: 520, height: 215))
        defer { window.close() }
        let b = [
            HomeActivityBucket(key: "a", isoStart: "2025-01-01", isoEnd: "2025-01-01", startDayNumber: 1, endDayNumber: 1, shortLabel: "Jan 1", tooltipLabel: "Jan 1, 2025", milliseconds: 600_000, plays: 3, topArtist: nil, isGap: false),
            HomeActivityBucket(key: "b", isoStart: "2025-01-02", isoEnd: "2025-01-02", startDayNumber: 2, endDayNumber: 2, shortLabel: "Jan 2", tooltipLabel: "Jan 2, 2025", milliseconds: 1_800_000, plays: nil, topArtist: nil, isGap: false),
            HomeActivityBucket(key: "c", isoStart: "2025-01-03", isoEnd: "2025-01-03", startDayNumber: 3, endDayNumber: 3, shortLabel: "Jan 3", tooltipLabel: "Jan 3, 2025", milliseconds: 0, plays: 0, topArtist: nil, isGap: true)
        ]
        let series = HomeActivitySeries(granularity: .day, buckets: b, spanLabel: "Jan 1 – Jan 3", trimmedNote: nil, canTrimLeading: false, maxMilliseconds: 1_800_000, yAxisMaxMinutes: 40, yAxisStepMinutes: 20, usesHoursAxis: false, firstDateLabel: "Jan 1", lastDateLabel: "Jan 3", hasGaps: true, hasAnyListening: true)
        view.update(series: series, selectedArtist: nil)
        view.layoutSubtreeIfNeeded()
        let p0 = try XCTUnwrap(view.bucketPointForTesting(0)), p1 = try XCTUnwrap(view.bucketPointForTesting(1))
        view.mouseMoved(with: try event(.mouseMoved, NSPoint(x: p0.x + (p1.x - p0.x) * 0.2, y: p0.y), view, window))
        XCTAssertEqual(view.hoveredIndexForTesting, 0)
        let tooltip = view.tooltipViewForTesting
        XCTAssertFalse(tooltip.isHidden)
        XCTAssertEqual(tooltip.primaryText, "Jan 1, 2025 · 10m")
        XCTAssertTrue(tooltip.secondaryText.contains("3 plays"))
        let plot = view.plotRectForTesting()
        XCTAssertTrue(plot.contains(tooltip.frame))
        XCTAssertGreaterThanOrEqual(separation(tooltip.frame, CGRect(x: p0.x - 6, y: p0.y - 6, width: 12, height: 12)), 8)
        let stableFrame = tooltip.frame
        view.mouseMoved(with: try event(.mouseMoved, NSPoint(x: p0.x + 2, y: p0.y + 1), view, window))
        XCTAssertEqual(tooltip.frame, stableFrame)
        view.environmentOverride = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: true, increaseContrast: false)
        view.refreshAppearance()
        XCTAssertEqual(tooltip.surfaceKind, .solidFallback)
        XCTAssertEqual(tooltip.primaryText, "Jan 1, 2025 · 10m")
        view.environmentOverride = nil
        XCTAssertTrue(view.hitTest(NSPoint(x: tooltip.frame.midX, y: tooltip.frame.midY)) === view)
        XCTAssertNil(tooltip.hitTest(NSPoint(x: tooltip.bounds.midX, y: tooltip.bounds.midY)))
        view.mouseMoved(with: try event(.mouseMoved, p1, view, window))
        XCTAssertEqual(view.hoveredIndexForTesting, 1)
        XCTAssertFalse(tooltip.secondaryText.contains("play"))
        XCTAssertTrue(view.acceptsFirstResponder)
        XCTAssertTrue(view.becomeFirstResponder())
        _ = view.resignFirstResponder()
        var selected: String?
        view.onSelectBucket = { selected = $0.key }
        view.mouseDown(with: try event(.leftMouseDown, p1, view, window))
        XCTAssertEqual(selected, "b")
        let small = HomeTooltipPlacement.frame(anchor: CGPoint(x: 4, y: 6), size: CGSize(width: 100, height: 30), bounds: CGRect(x: 0, y: 0, width: 300, height: 120))
        XCTAssertGreaterThanOrEqual(small.minX, 2)
        XCTAssertGreaterThanOrEqual(small.minY, 2)
        let bottom = HomeTooltipPlacement.frame(anchor: CGPoint(x: 298, y: 118), size: CGSize(width: 100, height: 30), bounds: CGRect(x: 0, y: 0, width: 300, height: 120))
        XCTAssertLessThanOrEqual(bottom.maxX, 298)
        XCTAssertLessThanOrEqual(bottom.maxY, 118)
        XCTAssertLessThan(bottom.minY, 88)
    }

    func testBucketPlaysOnlySumWhenEveryDayIsCovered() {
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let count = snapshot.dayCount
        let covered = (0..<count).map { _ in ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: 2) }
        let full = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: covered)
        XCTAssertEqual(full.granularity, .day)
        XCTAssertEqual(full.buckets.count, count)
        XCTAssertTrue(full.buckets.allSatisfy { $0.plays == 2 })
        var partial = covered
        partial[count / 2] = ListeningDayActivity(date: "2025-01-01", milliseconds: 60_000, plays: nil)
        let missingDay = snapshot.windowStartDayNumber + count / 2
        let gapped = HomeActivitySeriesBuilder.build(snapshot: snapshot, period: nil, trimLeadingSparse: false, dailyActivity: partial)
        XCTAssertTrue(gapped.buckets.contains { $0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber && $0.plays == nil })
        XCTAssertTrue(gapped.buckets.contains { !($0.startDayNumber <= missingDay && missingDay <= $0.endDayNumber) && $0.plays == 2 })
    }

    func testHeatmapMissingVsZeroGlassTooltipAndLabels() throws {
        let snapshot = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path).snapshot
        let view = HomeHeatmapView(frame: NSRect(x: 0, y: 0, width: 420, height: 215))
        let window = host(view, size: NSSize(width: 420, height: 215))
        defer { window.close() }
        var grid = Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7)
        grid[0][0] = nil; grid[0][1] = 0; grid[2][14] = 3_600_000
        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-03-15", dailyTracksAvailable: false, dailyTracksStartDate: nil, dailyTracksThroughDate: nil),
            activityCoverage: .full, dailyTracksCoverage: .none, durationMilliseconds: 3_600_000, plays: nil,
            distinctArtists: nil, distinctSongs: nil, topSongs: [], topArtists: [], dailyActivity: [],
            heatmap: ListeningHeatmap(values: grid, coverage: .full))
        let request = HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: "2024-03-15", priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
        view.update(snapshot: snapshot, period: nil, archive: nil, database: HomeDatabaseState(request: request, current: summary, prior: nil))
        view.layoutSubtreeIfNeeded()
        let tooltip = view.tooltipViewForTesting
        view.mouseMoved(with: try event(.mouseMoved, try XCTUnwrap(view.cellCenterForTesting(day: 0, hour: 0)), view, window))
        XCTAssertEqual(view.hoveredCellForTesting?.day, 0)
        XCTAssertEqual(view.hoveredCellForTesting?.hour, 0)
        XCTAssertEqual(tooltip.primaryText, "Monday · 12–1 AM")
        XCTAssertEqual(tooltip.secondaryText, "No coverage")
        XCTAssertTrue((view.accessibilityValue() as? String)?.contains("No coverage") == true)
        let firstCell = try XCTUnwrap(view.cellRectForTesting(day: 0, hour: 0))
        XCTAssertGreaterThanOrEqual(separation(tooltip.frame, firstCell), HomeInteractionMetrics.tooltipCellClearance)
        XCTAssertFalse(tooltip.frame.intersects(firstCell))
        XCTAssertTrue(view.hitTest(NSPoint(x: tooltip.frame.midX, y: tooltip.frame.midY)) === view)
        view.mouseMoved(with: try event(.mouseMoved, try XCTUnwrap(view.cellCenterForTesting(day: 0, hour: 1)), view, window))
        XCTAssertEqual(tooltip.secondaryText, "No listening")
        XCTAssertTrue((view.accessibilityValue() as? String)?.contains("No listening") == true)
        view.mouseMoved(with: try event(.mouseMoved, try XCTUnwrap(view.cellCenterForTesting(day: 2, hour: 14)), view, window))
        XCTAssertEqual(tooltip.primaryText, "Wednesday · 2–3 PM")
        XCTAssertEqual(tooltip.secondaryText, "1h")
        XCTAssertTrue((view.accessibilityValue() as? String)?.contains("Wednesday") == true)
        view.mouseMoved(with: try event(.mouseMoved, try XCTUnwrap(view.cellCenterForTesting(day: 2, hour: 11)), view, window))
        XCTAssertEqual(tooltip.primaryText, "Wednesday · 11 AM–12 PM")
        view.mouseMoved(with: try event(.mouseMoved, try XCTUnwrap(view.cellCenterForTesting(day: 2, hour: 23)), view, window))
        XCTAssertEqual(tooltip.primaryText, "Wednesday · 11 PM–12 AM")
        for (day, hour) in [(0, 0), (0, 23), (6, 0), (6, 23)] {
            let cell = try XCTUnwrap(view.cellRectForTesting(day: day, hour: hour))
            view.mouseMoved(with: try event(.mouseMoved, NSPoint(x: cell.midX, y: cell.midY), view, window))
            XCTAssertTrue(view.gridRectForTesting().insetBy(dx: -0.5, dy: -0.5).contains(tooltip.frame), "corner \(day),\(hour)")
            XCTAssertGreaterThanOrEqual(separation(tooltip.frame, cell), HomeInteractionMetrics.tooltipCellClearance, "clearance \(day),\(hour)")
            XCTAssertFalse(tooltip.frame.intersects(cell), "obscures \(day),\(hour)")
        }
        view.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), view, window))
        XCTAssertNil(view.hoveredCellForTesting)
        XCTAssertTrue(tooltip.isHidden)
    }

    func testTooltipMeasuresFullLabelsAndWrapsAtCompactWidth() {
        let tooltip = HomeGlassTooltipView()
        let env = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: false, increaseContrast: false)
        let full = "Wednesday · 11 PM–12 AM"
        let wide = tooltip.update(primary: full, secondary: "1h", maxWidth: 400, environment: env)
        XCTAssertEqual(tooltip.renderedPrimaryLines, [full])
        let measured = HomeGlassTooltipView.textWidth(full, font: HomeGlassTooltipView.primaryFont)
        XCTAssertEqual(wide.width, ceil(measured + HomeGlassTooltipView.padH * 2 + 2), accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(tooltip.primaryFrameForTesting.width, measured)
        let compact = tooltip.update(primary: full, secondary: "1h", maxWidth: 110, environment: env)
        XCTAssertEqual(tooltip.renderedPrimaryLines.joined(separator: " · "), full)
        XCTAssertEqual(tooltip.renderedPrimaryLines.count, 2)
        XCTAssertLessThanOrEqual(compact.width, 110)
        XCTAssertGreaterThan(compact.height, wide.height)
        XCTAssertGreaterThanOrEqual(tooltip.primaryFrameForTesting.height,
            2 * HomeGlassTooltipView.textHeight("Wednesday", font: HomeGlassTooltipView.primaryFont))
    }

    func testArtworkGlintClipsRoundAndSquareShapes() throws {
        let env = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: false, increaseContrast: false)
        for style in [AlbumArtView.CornerStyle.circular, .square, .rounded(radius: 6)] {
            let glint = HomeArtworkSheenView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
            glint.configure(cornerStyle: style)
            glint.layoutSubtreeIfNeeded()
            let shape = try XCTUnwrap(glint.layer as? CAShapeLayer)
            let path = try XCTUnwrap(shape.path)
            XCTAssertEqual(shape.fillColor, NSColor.clear.cgColor)
            XCTAssertEqual(shape.lineWidth, 1)
            XCTAssertEqual(NSColor(cgColor: try XCTUnwrap(shape.strokeColor))?.alphaComponent ?? 0, 0.03, accuracy: 0.004)
            if style == .square { XCTAssertTrue(path.contains(CGPoint(x: 1, y: 1))) }
            else { XCTAssertFalse(path.contains(CGPoint(x: 1, y: 1))) }
            glint.setVisible(true, environment: env)
            XCTAssertEqual(glint.layer?.opacity, 1)
        }
    }

    func testGenreAndPlaylistRowsUseQuietHoverAndMinimalArtwork() throws {
        let genre = GenreStat(index: 0, key: "genre:jazz", name: "Jazz", milliseconds: 600_000, minutes: 10, share: 1, windowMilliseconds: 600_000, windowMinutes: 10, shareOfWindowGenre: 1, isOther: false, isUnknown: false, memberCount: 1)
        let other = GenreStat(index: 1, key: "genre:other", name: "Other", milliseconds: 600_000, minutes: 10, share: 1, windowMilliseconds: 600_000, windowMinutes: 10, shareOfWindowGenre: 1, isOther: true, isUnknown: false, memberCount: 3)
        let genreRow = GenreRowView()
        let genreWindow = host(genreRow, size: NSSize(width: 320, height: 29))
        defer { genreWindow.close() }
        genreRow.configure(genre: genre)
        genreRow.layoutSubtreeIfNeeded()
        let restingDot = try XCTUnwrap(genreRow.dotColorForTesting)
        genreRow.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 160, y: 14), genreRow, genreWindow))
        XCTAssertTrue(genreRow.isRowHoverActiveForTesting)
        XCTAssertEqual(NSColor(cgColor: genreRow.layer?.backgroundColor ?? NSColor.clear.cgColor)?.alphaComponent ?? 0, 0.03, accuracy: 0.004)
        XCTAssertNotEqual(genreRow.dotColorForTesting, restingDot)
        XCTAssertEqual(NSColor(cgColor: try XCTUnwrap(genreRow.fillColorForTesting))?.alphaComponent ?? 0, 1.0, accuracy: 0.01)
        genreRow.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), genreRow, genreWindow))
        XCTAssertFalse(genreRow.isRowHoverActiveForTesting)
        genreRow.configure(genre: other)
        genreRow.mouseEntered(with: try event(.mouseEntered, NSPoint(x: 160, y: 14), genreRow, genreWindow))
        XCTAssertFalse(genreRow.isRowHoverActiveForTesting)
        XCTAssertEqual(NSColor(cgColor: genreRow.layer?.backgroundColor ?? NSColor.clear.cgColor)?.alphaComponent ?? 0, 0, accuracy: 0.001)

        let playlistRow = HomePlaylistRowButton(frame: .zero)
        let playlistWindow = host(playlistRow, size: NSSize(width: 320, height: 42))
        defer { playlistWindow.close() }
        let item = HomePlaylist(title: "Synthetic", listenedMs: 600_000)
        playlistRow.configure(rank: 1, item: item, shareRatio: 1, covers: nil)
        playlistRow.layoutSubtreeIfNeeded()
        let point = NSPoint(x: 160, y: 21)
        playlistRow.mouseEntered(with: try event(.mouseEntered, point, playlistRow, playlistWindow))
        XCTAssertEqual(NSColor(cgColor: playlistRow.rowHoverColorForTesting ?? NSColor.clear.cgColor)?.alphaComponent ?? 0, 0.03, accuracy: 0.004)
        XCTAssertEqual(playlistRow.coverScaleForTesting, 1.012, accuracy: 0.001)
        XCTAssertEqual(playlistRow.glintOpacityForTesting, 1)
        playlistRow.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), playlistRow, playlistWindow))
        XCTAssertEqual(playlistRow.coverScaleForTesting, 1)
        XCTAssertEqual(playlistRow.glintOpacityForTesting, 0)
        XCTAssertEqual(NSColor(cgColor: playlistRow.rowHoverColorForTesting ?? NSColor.white.cgColor)?.alphaComponent ?? 1, 0, accuracy: 0.001)
    }

    func testHomeMetricHoverUsesPaddedNativeGlassAndKeyboardFocus() throws {
        let button = HomeMetricButton(title: "Unique artists", style: .secondary)
        let window = host(button, size: NSSize(width: 340, height: 110), frame: NSRect(x: 30, y: 16, width: 260, height: 78))
        defer { window.close() }
        XCTAssertTrue(window.isVisible)
        button.environmentOverride = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: false, increaseContrast: false)
        button.configure(title: "Unique artists", value: "1,234", footnote: "Across 12 active days", interactive: true, help: "Synthetic metric")
        button.layoutSubtreeIfNeeded()
        let content = button.contentFrameForTesting
        let chevron = button.chevronFrameForTesting
        XCTAssertEqual(button.backingOpacityForTesting, 0)
        XCTAssertTrue(button.isChevronHiddenForTesting)
        XCTAssertTrue(button.isBackingHiddenForTesting)
        let restBackground = button.layer?.backgroundColor
        XCTAssertTrue(restBackground == nil || (NSColor(cgColor: restBackground!)?.alphaComponent ?? 0) == 0)

        let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
        button.mouseEntered(with: try event(.mouseEntered, center, button, window))
        XCTAssertEqual(button.backingOpacityForTesting, 1)
        XCTAssertFalse(button.isChevronHiddenForTesting)
        XCTAssertFalse(button.isBackingHiddenForTesting)
        XCTAssertNotNil(button.backingAnimationForTesting)
        let backing = button.backingFrameForTesting
        XCTAssertGreaterThanOrEqual(content.minX - backing.minX, 14)
        XCTAssertGreaterThanOrEqual(backing.maxX - chevron.maxX, 14)
        XCTAssertGreaterThanOrEqual(content.minY - backing.minY, 9)
        XCTAssertGreaterThanOrEqual(backing.maxY - content.maxY, 9)
        XCTAssertGreaterThanOrEqual(chevron.minX - content.maxX, 7.5)
        XCTAssertEqual(button.contentFrameForTesting, content)
        XCTAssertEqual(button.chevronFrameForTesting, chevron)
        if let bg = button.layer?.backgroundColor { XCTAssertEqual(NSColor(cgColor: bg)?.alphaComponent ?? 0, 0, accuracy: 0.001) }
        XCTAssertNotNil(button.hitTest(center))
        XCTAssertNil(button.hitTest(NSPoint(x: -6, y: button.bounds.midY)))
        XCTAssertNil(button.hitTest(NSPoint(x: button.bounds.maxX + 6, y: button.bounds.midY)))

        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), button, window))
        XCTAssertEqual(button.backingOpacityForTesting, 0)
        XCTAssertTrue(button.isChevronHiddenForTesting)
        XCTAssertTrue(button.isBackingHiddenForTesting)
        XCTAssertTrue(window.makeFirstResponder(button))
        XCTAssertTrue(button.isKeyboardFocusedForTesting)
        XCTAssertEqual(button.backingOpacityForTesting, 1)
        XCTAssertFalse(button.isChevronHiddenForTesting)
        XCTAssertFalse(button.isBackingHiddenForTesting)
        button.mouseEntered(with: try event(.mouseEntered, center, button, window))
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), button, window))
        XCTAssertEqual(button.backingOpacityForTesting, 1)
        _ = window.makeFirstResponder(nil)
        XCTAssertFalse(button.isKeyboardFocusedForTesting)
        XCTAssertEqual(button.backingOpacityForTesting, 0)
        XCTAssertTrue(button.isBackingHiddenForTesting)

        button.environmentOverride = HomeInteractionEnvironment(reduceMotion: false, reduceTransparency: true, increaseContrast: false)
        button.mouseEntered(with: try event(.mouseEntered, center, button, window))
        XCTAssertEqual(button.backingSurfaceKindForTesting, .solidFallback)
        XCTAssertEqual(button.backingOpacityForTesting, 1)
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), button, window))
        button.environmentOverride = HomeInteractionEnvironment(reduceMotion: true, reduceTransparency: false, increaseContrast: false)
        button.mouseEntered(with: try event(.mouseEntered, center, button, window))
        XCTAssertNil(button.backingAnimationForTesting)
        XCTAssertEqual(button.backingOpacityForTesting, 1)
        button.mouseExited(with: try event(.mouseExited, NSPoint(x: -5, y: -5), button, window))

        button.environmentOverride = nil
        button.configure(title: "Unique artists", value: "1,234", footnote: "Across 12 active days", interactive: false, help: "Synthetic metric")
        XCTAssertFalse(button.acceptsFirstResponder)
        button.mouseEntered(with: try event(.mouseEntered, center, button, window))
        XCTAssertEqual(button.backingOpacityForTesting, 0)
        XCTAssertTrue(button.isChevronHiddenForTesting)
    }

    func testOverviewHomeIsIsolatedWithoutOutboundNavigationOrLinks() async throws {
        _ = NSApplication.shared
        let suiteName = "HomeIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let controller = DashboardWindowController(store: store, sessionStore: SessionStateStore(defaults: defaults))
        defer { controller.window?.close() }
        controller.setRange(.allTime)

        // Populate rankings with >5 songs so "See all" would appear if enabled.
        let songs = (1...6).map { i in
            SongRecord(id: "s\(i)", title: "Song \(i)", artist: "Artist \(i)", months: [
                SongMonth(month: "2024-03", plays: i * 2, skips: 0, milliseconds: 60_000)
            ])
        }
        controller.homeRankings.load(SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: songs))
        for _ in 0..<100 {
            let rows = InsightTestSupport.allViews(controller.homeRankings).compactMap { $0 as? HomeRankButton }
            if rows.count >= 5 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // Populate playlists so "Library" link would appear if enabled and a row exists.
        let summary = ListeningSummary(
            query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-03-15"),
            coverage: ListeningDatabaseCoverage(activityStartDate: "2024-01-01", activityEndDate: "2024-03-15", dailyTracksAvailable: false, dailyTracksStartDate: nil, dailyTracksThroughDate: nil),
            activityCoverage: .full, dailyTracksCoverage: .none, durationMilliseconds: 600_000, plays: nil,
            distinctArtists: 1, distinctSongs: 1, topSongs: [], topArtists: [], dailyActivity: [],
            heatmap: ListeningHeatmap(values: Array(repeating: Array<Int64?>(repeating: 0, count: 24), count: 7), coverage: .full)
        )
        let req = HomeDatabaseRequest(sourcePath: "synthetic", startDate: "2024-01-01", endDate: "2024-03-15", priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil, artist: nil)
        let dbState = HomeDatabaseState(request: req, current: summary, prior: nil, playlists: [HomePlaylist(title: "Mix One", listenedMs: 300_000)])
        controller.homePlaylistsView.apply(dbState, loading: false, covers: nil)
        let libraryInsights = LibraryInsights(
            schemaVersion: 1,
            throughDate: "2024-03-15",
            summary: .init(tracks: 1, albums: 1, artists: 1, playlists: 2, importedTracks: 0, favoritePlaylists: 0, favorites: 0, tracksInPlaylists: 1, tracksInNoPlaylist: 0, playlistOnlyTracks: 0, playlistItemReferences: 1, playlistsWithItems: 1),
            additions: .init(tracksByYear: [], tracksByMonth: [], albumsByYear: [], albumsByMonth: [], artistsByYear: [], playlistsByYear: [], playlistsByMonth: [], earliestTrackAdded: nil, latestTrackAdded: nil, earliestAlbumAdded: nil, latestAlbumAdded: nil),
            playlists: .init(total: 2, withItems: 1, totalItems: 1, averageItems: 1, byType: [], largest: [], recentlyAdded: [], topByPlayTime: nil),
            favorites: .init(total: 0, byType: [], byYear: [], byMonth: []),
            activity: .init(byYear: [], byMonth: [], firstDate: nil, lastDate: nil, transactionTypes: [], addedTracks: 0, removedTracks: 0, addedPlaylists: 0, removedPlaylists: 0),
            listening: .init(inLibraryMs: 0, notInLibraryMs: 0, inLibraryShare: 0, topArtists: [], libraryTracksPlayed: 0, libraryTracksUnplayed: 0),
            limitations: [],
            extended: nil
        )
        controller.homePlaylistsView.update(insights: libraryInsights, covers: nil, resolved: true)

        // 1. Metric cards are unwired and non-interactive while preserving labels.
        XCTAssertNil(controller.homeMetricsRow.onOpenPlays)
        XCTAssertNil(controller.homeMetricsRow.onOpenArtists)
        XCTAssertNil(controller.homeMetricsRow.onOpenSongs)
        let metrics = controller.homeMetricsRow.metricsForTesting
        XCTAssertEqual(metrics.count, 4)
        for metric in metrics {
            XCTAssertFalse(metric.acceptsFirstResponder)
            XCTAssertEqual(metric.accessibilityRole(), .staticText)
            XCTAssertFalse((metric.accessibilityLabel() ?? "").isEmpty)
            XCTAssertTrue(metric.isChevronHiddenForTesting)
            XCTAssertTrue(metric.isBackingHiddenForTesting)
        }

        // 2. Activity chart has no Calendar button or outbound handlers and inspection-only help.
        let chart = controller.homeChartsPair.activityChart
        XCTAssertNil(chart.onSelectBucket)
        XCTAssertNil(chart.onOpenCalendar)
        XCTAssertFalse((chart.accessibilityHelp() ?? "").localizedCaseInsensitiveContains("Calendar"))
        let chartButtons = InsightTestSupport.allViews(chart).compactMap { $0 as? NSButton }
        XCTAssertFalse(chartButtons.contains { !$0.isHidden && ($0.title == "Calendar" || $0.accessibilityLabel() == "Open Calendar") })

        // 3. Rankings have no "See all" links and rows are non-navigating.
        XCTAssertNil(controller.homeRankings.onOpen)
        let rankingButtons = InsightTestSupport.allViews(controller.homeRankings).compactMap { $0 as? NSButton }
        XCTAssertFalse(rankingButtons.contains { !$0.isHidden && $0.title == "See all" })
        let rankRows = rankingButtons.compactMap { $0 as? HomeRankButton }
        XCTAssertGreaterThanOrEqual(rankRows.count, 5)
        for row in rankRows {
            XCTAssertFalse(row.isInteractive)
            XCTAssertFalse(row.acceptsFirstResponder)
            XCTAssertEqual(row.accessibilityRole(), .staticText)
        }

        // 4. Playlists section has no "Library" link and rows are non-navigating.
        XCTAssertNil(controller.homePlaylistsView.onSeeAll)
        let playlistButtons = InsightTestSupport.allViews(controller.homePlaylistsView).compactMap { $0 as? NSButton }
        XCTAssertFalse(playlistButtons.contains { !$0.isHidden && $0.title == "Library" })
        let playlistRows = playlistButtons.compactMap { $0 as? HomePlaylistRowButton }
        XCTAssertEqual(playlistRows.count, 1)
        for row in playlistRows {
            XCTAssertFalse(row.isInteractive)
            XCTAssertFalse(row.acceptsFirstResponder)
            XCTAssertEqual(row.accessibilityRole(), .staticText)
            row.performClick(nil)
        }
        XCTAssertEqual(controller.currentSection, .overview)

        // 5. Genre rows on Home do not navigate away.
        for genreRow in controller.genreRowViews {
            XCTAssertNil(genreRow.onSelectGenre)
        }

        // 6. Sidebar navigation still works for every destination.
        for section in [HistorySection.years, .songs, .artists, .albums, .library, .overview] {
            controller.navigation.select(section)
            XCTAssertEqual(controller.currentSection, section)
        }
    }
}
