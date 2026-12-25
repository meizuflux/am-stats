import AppKit
import XCTest
@testable import ListeningHistory

final class SongBehaviorModelTests: XCTestCase {
    private func behaviorJSON(includeActivity: Bool = true, includeOutliers: Bool = true) -> Data {
        let activity = includeActivity
            ? #"{"segments":40,"naturalEndSegments":34,"completionRate":0.85,"skippedForwardSegments":3,"skippedBackwardSegments":3,"repeatPlaySegments":8,"averageListenShare":0.91}"#
            : "null"
        let outliers = includeOutliers
            ? #"{"mostSkipped":[{"id":"s1","value":0.4,"skipRate":0.4,"skips":8,"plays":12,"attempts":20}],"mostReplayed":[{"id":"s2","value":15,"repeatPlays":15,"repeatRate":0.5,"plays":30,"attempts":30}],"heldToEnd":[{"id":"s2","value":0.9,"completionRate":0.9,"naturalEndSegments":36,"segments":40,"attempts":30}],"skipBacks":[{"id":"s1","value":3,"skippedBackwardSegments":3,"segments":40,"attempts":20}],"recentShifts":[]}"#
            : #"{"mostSkipped":[],"mostReplayed":[],"heldToEnd":[],"skipBacks":[],"recentShifts":[]}"#
        return Data("""
        {"schemaVersion":1,"through":"2024-06-30",
         "playActivity":{"available":\(includeActivity),"matchedRows":80,"unmatchedRows":4},
         "thresholds":{"minOutlierAttempts":10,"minOutlierSkips":3,"minReplayPlays":10,"minReplayRepeatPlays":2,"minCompletionSegments":10,"minSkipBackSegments":5,"minSkipBackCount":2,"minRecentAttemptsPerWindow":5,"recentWindowDays":30,"minSkipRateShift":0.25,"maxOutliersPerCategory":8},
         "outliers":\(outliers),
         "songs":[
          {"id":"s1","summary":{"totalPlays":12,"totalSkips":8,"attempts":20,"skipRate":0.4,"repeatPlays":2,"repeatDays":1,"repeatRate":0.166667,"naturalEndDays":4,"completionEvidenceDays":6,"naturalEndDayRate":0.666667,"milliseconds":2400000,"avgPlayDurationMs":200000,"activeDays":7,"firstDay":"2023-01-05","lastDay":"2024-06-01","confidence":"medium","playActivity":\(activity)},
           "months":[{"month":"2023-01","plays":5,"skips":2,"milliseconds":900000,"repeatPlays":1,"naturalEndDays":2},{"month":"2024-03","plays":7,"skips":6,"milliseconds":1500000,"repeatPlays":1,"naturalEndDays":2}]},
          {"id":"s2","summary":{"totalPlays":30,"totalSkips":0,"attempts":30,"skipRate":0.0,"repeatPlays":15,"repeatDays":9,"repeatRate":0.5,"naturalEndDays":10,"completionEvidenceDays":10,"naturalEndDayRate":1.0,"milliseconds":6000000,"avgPlayDurationMs":200000,"activeDays":12,"firstDay":"2022-04-01","lastDay":"2024-06-02","confidence":"high","playActivity":\(activity)},
           "months":[{"month":"2022-04","plays":10,"skips":0,"milliseconds":2000000,"repeatPlays":5,"naturalEndDays":3},{"month":"2024-06","plays":20,"skips":0,"milliseconds":4000000,"repeatPlays":10,"naturalEndDays":7}]}
         ]}
        """.utf8)
    }

    func testDecodesValidatesAndDistinguishesLoadStates() throws {
        let archive = try XCTUnwrap(SongBehaviorArchive.decode(behaviorJSON()))
        XCTAssertEqual(archive.songs.count, 2)
        XCTAssertEqual(archive.song(id: "s1")?.summary?.totalPlays, 12)
        XCTAssertTrue(archive.playActivityAvailable)
        XCTAssertEqual(archive.outliers(.mostSkipped).first?.id, "s1")
        XCTAssertEqual(archive.outliers(.heldToEnd).first?.id, "s2")
        XCTAssertEqual(archive.outliers(.skipBacks).first?.id, "s1")

        // Invalid schema / malformed data stays distinct from missing.
        XCTAssertNil(SongBehaviorArchive.decode(Data("not json".utf8)))
        XCTAssertNil(SongBehaviorArchive.decode(Data(#"{"schemaVersion":2,"through":"2024-06-30","songs":[]}"#.utf8)))
        XCTAssertNil(SongBehaviorArchive.decode(Data(#"{"schemaVersion":1,"through":"2024-06-30","songs":[{"id":"x","months":[{"month":"2024-07","plays":1,"skips":0,"milliseconds":1}]}]}"#.utf8)))
        XCTAssertNotNil(SongBehaviorArchive.decode(Data(#"{"schemaVersion":1,"through":"2024-06-30","songs":[]}"#.utf8)))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("behavior-load-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        if case .missing = SongBehaviorArchive.load(beside: dashboard) {} else { XCTFail("Expected missing") }
        try Data("bad".utf8).write(to: dir.appendingPathComponent("song_behavior.json"))
        if case .invalid = SongBehaviorArchive.load(beside: dashboard) {} else { XCTFail("Expected invalid") }
        try behaviorJSON().write(to: dir.appendingPathComponent("song_behavior.json"))
        if case .loaded(let loaded) = SongBehaviorArchive.load(beside: dashboard) {
            XCTAssertEqual(loaded.songs.count, 2)
        } else {
            XCTFail("Expected loaded")
        }
        if case .missing = SongBehaviorArchive.load(beside: nil) {} else { XCTFail("Expected nil path missing") }
    }

    func testHeatmapCellsMissingMonthsAndAccessibilitySummary() throws {
        let archive = try XCTUnwrap(SongBehaviorArchive.decode(behaviorJSON()))
        let song = try XCTUnwrap(archive.song(id: "s1"))
        let heatmap = try XCTUnwrap(SongBehaviorHeatmap(song: song, through: archive.through))
        XCTAssertEqual(heatmap.years, [2023, 2024])
        XCTAssertEqual(heatmap.cells.count, 24)
        XCTAssertTrue(try XCTUnwrap(heatmap.cell(year: 2023, monthIndex: 0)).hasData)
        let missing = try XCTUnwrap(heatmap.cell(year: 2023, monthIndex: 5))
        XCTAssertFalse(missing.hasData)
        XCTAssertEqual(missing.plays, 0)
        XCTAssertEqual(heatmap.maxValue[.plays], 7)
        XCTAssertEqual(heatmap.maxValue[.skips], 6)
        XCTAssertEqual(heatmap.maxValue[.replays], 1)
        let summary = heatmap.accessibilitySummary(mode: .skips)
        XCTAssertTrue(summary.contains("skips"))
        XCTAssertTrue(summary.contains("2024-03"))

        // Years longer than the cap show the most recent window honestly.
        let longSong = SongBehavior(
            id: "long",
            summary: nil,
            months: (0..<120).map { index in
                let year = 2010 + index / 12
                let month = index % 12 + 1
                return SongBehaviorMonth(month: String(format: "%04d-%02d", year, month), plays: 1, skips: 0, milliseconds: 1000, repeatPlays: 0, naturalEndDays: 0)
            },
            hours: nil,
            monthsTruncated: nil
        )
        let capped = try XCTUnwrap(SongBehaviorHeatmap(song: longSong, through: "2019-12-31", maxYears: 6))
        XCTAssertEqual(capped.years, [2014, 2015, 2016, 2017, 2018, 2019])
        XCTAssertTrue(capped.truncatedYears)
    }

    func testOutlierCategoryLabelsAndThresholds() {
        let entry = SongBehaviorOutlier(
            id: "s1", value: 0.4, skipRate: 0.4, skips: 8, plays: 12, attempts: 20,
            repeatPlays: nil, repeatRate: nil, completionRate: nil,
            naturalEndSegments: nil, segments: nil, skippedBackwardSegments: nil,
            direction: nil, recentSkipRate: nil, priorSkipRate: nil,
            recentAttempts: nil, priorAttempts: nil, recentWindowDays: nil
        )
        XCTAssertEqual(SongBehaviorOutlierCategory.mostSkipped.metricText(for: entry), "40% skipped")
        XCTAssertTrue(SongBehaviorOutlierCategory.mostSkipped.detailText(for: entry).contains("8 skips / 20"))
        XCTAssertTrue(SongBehaviorOutlierCategory.mostSkipped.thresholdCaption(nil).contains("10"))
    }
}

final class SongBehaviorViewTests: XCTestCase {
    private func behaviorArchive() -> SongBehaviorArchive {
        let data = Data("""
        {"schemaVersion":1,"through":"2024-06-30",
         "playActivity":{"available":true},
         "thresholds":{"minOutlierAttempts":10,"minOutlierSkips":3,"minReplayPlays":10,"minReplayRepeatPlays":2,"minCompletionSegments":10,"minSkipBackSegments":5,"minSkipBackCount":2,"minRecentAttemptsPerWindow":5,"recentWindowDays":30,"minSkipRateShift":0.25,"maxOutliersPerCategory":8},
         "outliers":{"mostSkipped":[{"id":"song-099","value":0.4,"skipRate":0.4,"skips":8,"plays":12,"attempts":20}],"mostReplayed":[{"id":"song-002","value":15,"repeatPlays":15,"repeatRate":0.5,"plays":30,"attempts":30}],"heldToEnd":[{"id":"song-003","value":0.9,"completionRate":0.9,"naturalEndSegments":36,"segments":40,"attempts":30}],"skipBacks":[{"id":"song-001","value":3,"skippedBackwardSegments":3,"segments":40,"attempts":20}],"recentShifts":[]},
         "songs":[
          {"id":"song-099","summary":{"totalPlays":12,"totalSkips":8,"attempts":20,"skipRate":0.4,"repeatPlays":2,"repeatDays":1,"repeatRate":0.166667,"naturalEndDays":4,"completionEvidenceDays":6,"naturalEndDayRate":0.666667,"milliseconds":2400000,"avgPlayDurationMs":200000,"activeDays":7,"firstDay":"2022-01-05","lastDay":"2024-06-01","confidence":"medium","playActivity":{"segments":40,"naturalEndSegments":34,"completionRate":0.85,"skippedForwardSegments":3,"skippedBackwardSegments":3,"repeatPlaySegments":8,"averageListenShare":0.91}},
           "months":[{"month":"2022-01","plays":5,"skips":2,"milliseconds":900000,"repeatPlays":1,"naturalEndDays":2},{"month":"2023-01","plays":4,"skips":3,"milliseconds":700000,"repeatPlays":1,"naturalEndDays":1},{"month":"2024-03","plays":3,"skips":3,"milliseconds":800000,"repeatPlays":0,"naturalEndDays":1}]},
          {"id":"song-002","summary":{"totalPlays":30,"totalSkips":0,"attempts":30,"skipRate":0.0,"repeatPlays":15,"repeatDays":9,"repeatRate":0.5,"naturalEndDays":10,"completionEvidenceDays":10,"naturalEndDayRate":1.0,"milliseconds":6000000,"avgPlayDurationMs":200000,"activeDays":12,"firstDay":"2022-04-01","lastDay":"2024-06-02","confidence":"high","playActivity":{"segments":40,"naturalEndSegments":36,"completionRate":0.9,"skippedForwardSegments":2,"skippedBackwardSegments":0,"repeatPlaySegments":12,"averageListenShare":0.95}},
           "months":[{"month":"2022-04","plays":10,"skips":0,"milliseconds":2000000,"repeatPlays":5,"naturalEndDays":3},{"month":"2023-06","plays":8,"skips":0,"milliseconds":1600000,"repeatPlays":3,"naturalEndDays":3},{"month":"2024-06","plays":12,"skips":0,"milliseconds":2400000,"repeatPlays":7,"naturalEndDays":4}]},
          {"id":"song-003","summary":{"totalPlays":20,"totalSkips":1,"attempts":21,"skipRate":0.047619,"repeatPlays":4,"repeatDays":2,"repeatRate":0.2,"naturalEndDays":8,"completionEvidenceDays":8,"naturalEndDayRate":1.0,"milliseconds":3500000,"avgPlayDurationMs":175000,"activeDays":9,"firstDay":"2023-02-01","lastDay":"2024-05-02","confidence":"medium","playActivity":{"segments":40,"naturalEndSegments":36,"completionRate":0.9,"skippedForwardSegments":1,"skippedBackwardSegments":0,"repeatPlaySegments":4,"averageListenShare":0.92}},
           "months":[{"month":"2023-02","plays":8,"skips":1,"milliseconds":1400000,"repeatPlays":2,"naturalEndDays":3},{"month":"2024-05","plays":12,"skips":0,"milliseconds":2100000,"repeatPlays":2,"naturalEndDays":5}]}
         ]}
        """.utf8)
        return SongBehaviorArchive.decode(data)!
    }

    private func songsArchive() -> SongsArchive {
        var songs: [SongRecord] = []
        for i in 0..<120 {
            let id = String(format: "song-%03d", i)
            let months: [SongMonth]
            if id == "song-099" {
                months = [SongMonth(month: "2022-01", plays: 5, skips: 2, milliseconds: 900_000),
                          SongMonth(month: "2023-01", plays: 4, skips: 3, milliseconds: 700_000),
                          SongMonth(month: "2024-03", plays: 3, skips: 3, milliseconds: 800_000)]
            } else if id == "song-002" {
                months = [SongMonth(month: "2022-04", plays: 10, skips: 0, milliseconds: 2_000_000),
                          SongMonth(month: "2023-06", plays: 8, skips: 0, milliseconds: 1_600_000),
                          SongMonth(month: "2024-06", plays: 12, skips: 0, milliseconds: 2_400_000)]
            } else {
                months = [SongMonth(month: "2024-01", plays: 130 - i, skips: i % 3, milliseconds: Int64((130 - i) * 60_000))]
            }
            songs.append(SongRecord(id: id, title: "Synthetic Track \(String(format: "%03d", i))", artist: "Synthetic Artist", months: months))
        }
        return SongsArchive(schemaVersion: 1, through: "2024-06-30", songs: songs)
    }

    private func tempDir(withBehavior behavior: SongBehaviorArchive? = nil, rawBehavior: String? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("behavior-view-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(songsArchive()).write(to: dir.appendingPathComponent("songs.json"))
        if let rawBehavior {
            try Data(rawBehavior.utf8).write(to: dir.appendingPathComponent("song_behavior.json"))
        } else if let behavior {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(behavior).write(to: dir.appendingPathComponent("song_behavior.json"))
        }
        return dir
    }

    @MainActor
    func testHeatmapUpdateClearsHoverCaption() throws {
        let archive = behaviorArchive()
        let song = try XCTUnwrap(archive.song(id: "song-099"))
        let heatmap = try XCTUnwrap(SongBehaviorHeatmap(song: song, through: archive.through))
        let view = SongBehaviorHeatmapView(frame: NSRect(x: 0, y: 0, width: 520, height: 90))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 520, height: 90))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        view.update(heatmap: heatmap, mode: .plays)

        var hoverEvents: [SongBehaviorHeatmapCell?] = []
        view.onHover = { hoverEvents.append($0) }
        let point = view.convert(NSPoint(x: 50, y: 38), to: nil)
        let move = try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ))
        view.mouseMoved(with: move)
        XCTAssertEqual(hoverEvents.count, 1)
        XCTAssertNotNil(hoverEvents[0])

        view.update(heatmap: heatmap, mode: .skips)
        XCTAssertEqual(hoverEvents.count, 2)
        XCTAssertNil(hoverEvents[1])
    }

    @MainActor
    func testExpandedSixYearPatternsLeaveMonthlyRowsVisible() throws {
        let raw = try JSONEncoder().encode(behaviorArchive())
        let extended = String(decoding: raw, as: UTF8.self).replacingOccurrences(of: "2022-01", with: "2019-01")
        let archive = try XCTUnwrap(SongBehaviorArchive.decode(Data(extended.utf8)))
        let dir = try tempDir(withBehavior: archive)
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = EmbeddedSongExplorerHost(archive: songsArchive(), sourcePath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        view.explorer.selectSong(id: "song-099")
        let detail = view.explorer.detailView
        XCTAssertEqual(detail.behaviorHeatmap?.years.count, 6)
        for width: CGFloat in [708, 1080] {
            window.setContentSize(NSSize(width: width, height: 660))
            view.layoutSubtreeIfNeeded()
            let initialHeight = detail.frame.height
            detail.behaviorDisclosure.performClick(nil)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(detail.monthsScroll.frame.height, 90)
            XCTAssertGreaterThan(detail.frame.height, initialHeight)
            detail.behaviorDisclosure.performClick(nil)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(detail.frame.height, initialHeight, accuracy: 1)
        }
    }

    @MainActor
    func testDetailBehaviorHeatmapSummaryOutliersAndSelection() throws {
        let dir = try tempDir(withBehavior: behaviorArchive())
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let view = SongExplorerView(archive: songsArchive(), sourcePath: dashboard)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 760))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertNotNil(view.behaviorArchive)
        view.selectSong(id: "song-099")
        XCTAssertEqual(view.detailView.song?.id, "song-099")
        XCTAssertFalse(view.detailView.behaviorSummaryLabel.stringValue.contains("12 plays"))
        XCTAssertTrue(view.detailView.behaviorSection.isHidden)
        XCTAssertFalse(view.detailView.behaviorDisclosure.isHidden)
        view.detailView.behaviorDisclosure.performClick(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.detailView.behaviorSection.isHidden)
        XCTAssertTrue(view.detailView.behaviorSummaryLabel.stringValue.contains("40% skip rate"))
        XCTAssertTrue(view.detailView.behaviorSummaryLabel.stringValue.contains("85% to end"))
        XCTAssertNotNil(view.detailView.behaviorHeatmap)
        XCTAssertEqual(view.detailView.behaviorHeatmap?.years, [2022, 2023, 2024])
        XCTAssertFalse(view.detailView.behaviorModeControl.isHidden)
        XCTAssertEqual(view.outliersMenu.itemArray.dropFirst().count, 4)
        XCTAssertFalse(view.outliersMenu.isHidden)

        // Mode switch updates the heatmap and accessibility label.
        view.detailView.behaviorModeControl.setMode(.skips, notify: true)
        XCTAssertEqual(view.detailView.behaviorMode, .skips)
        XCTAssertTrue(view.detailView.behaviorHeatmapView.accessibilityLabel()?.contains("skips") == true)
        view.detailView.behaviorModeControl.setMode(.replays, notify: true)
        XCTAssertTrue(view.detailView.behaviorHeatmapView.accessibilityLabel()?.contains("replay") == true)

        // Clicking the top replayed outlier selects that song in the detail pane.
        let menu = try XCTUnwrap(view.outliersMenu.menu)
        let replayIndex = try XCTUnwrap(menu.items.firstIndex { ($0.representedObject as? String) == "song-002" })
        menu.performActionForItem(at: replayIndex)
        XCTAssertEqual(view.selectedSongID, "song-002")
        XCTAssertEqual(view.detailView.song?.id, "song-002")
        XCTAssertFalse(view.detailView.behaviorSummaryLabel.stringValue.contains("30 plays"))
        XCTAssertTrue(view.detailView.behaviorSummaryLabel.stringValue.contains("90% to end"))

        // Search that hides the outlier is cleared when selecting it by id.
        view.setSearchQuery("Synthetic Track 001")
        XCTAssertEqual(view.displayedSongs.count, 1)
        view.selectSong(id: "song-099")
        XCTAssertEqual(view.query, "")
        XCTAssertEqual(view.selectedSongID, "song-099")
        XCTAssertEqual(view.detailView.song?.id, "song-099")
        XCTAssertFalse(view.hasAmbiguousLayout)
        XCTAssertFalse(view.detailView.hasAmbiguousLayout)
        XCTAssertGreaterThan(view.outliersMenu.frame.height, 0)
        XCTAssertFalse(view.outliersMenu.isHiddenOrHasHiddenAncestor)
        let months = view.detailView.monthsTable.frame
        XCTAssertLessThanOrEqual(months.maxX, view.detailView.monthsScroll.contentSize.width + 0.5)
    }

    @MainActor
    func testMissingCorruptAndUncoveredBehaviorStates() throws {
        // Missing sibling: honest "not generated" state, no crash.
        let missingDir = try tempDir()
        defer { try? FileManager.default.removeItem(at: missingDir) }
        let missing = SongExplorerView(archive: songsArchive(), sourcePath: missingDir.appendingPathComponent("dashboard.json").path)
        let (w1, _) = InsightTestSupport.host(missing, size: NSSize(width: 1080, height: 760))
        defer { w1.close() }
        missing.layoutSubtreeIfNeeded()
        XCTAssertNil(missing.behaviorArchive)
        if case .missing = missing.behaviorLoadState {} else { XCTFail("Expected missing") }
        XCTAssertTrue(missing.detailView.behaviorSummaryLabel.stringValue.contains("just song-behavior"))
        XCTAssertTrue(missing.detailView.behaviorDisclosure.isHidden)
        XCTAssertTrue(missing.outliersMenu.isHidden)

        // Corrupt sibling: distinct invalid state.
        let corruptDir = try tempDir(rawBehavior: "{not json")
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corrupt = SongExplorerView(archive: songsArchive(), sourcePath: corruptDir.appendingPathComponent("dashboard.json").path)
        let (w2, _) = InsightTestSupport.host(corrupt, size: NSSize(width: 1080, height: 760))
        defer { w2.close() }
        corrupt.layoutSubtreeIfNeeded()
        XCTAssertNil(corrupt.behaviorArchive)
        if case .invalid = corrupt.behaviorLoadState {} else { XCTFail("Expected invalid") }
        XCTAssertTrue(corrupt.detailView.behaviorSummaryLabel.stringValue.contains("could not be read"))
        XCTAssertTrue(corrupt.outliersMenu.isHidden)

        // Loaded sibling without an entry for the selected song: honest uncovered state.
        let archive = behaviorArchive()
        let uncovered = try XCTUnwrap(SongBehaviorArchive.decode(Data(#"{"schemaVersion":1,"through":"2024-06-30","playActivity":{"available":false},"outliers":{"mostSkipped":[],"mostReplayed":[],"heldToEnd":[],"skipBacks":[],"recentShifts":[]},"songs":[]}"#.utf8)))
        _ = archive
        let uncoveredDir = try tempDir(withBehavior: uncovered)
        defer { try? FileManager.default.removeItem(at: uncoveredDir) }
        let view = SongExplorerView(archive: songsArchive(), sourcePath: uncoveredDir.appendingPathComponent("dashboard.json").path)
        let (w3, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 760))
        defer { w3.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertNotNil(view.behaviorArchive)
        XCTAssertTrue(view.detailView.behaviorSummaryLabel.stringValue.contains("Not covered"))
        XCTAssertNil(view.detailView.behaviorHeatmap)
        XCTAssertTrue(view.outliersMenu.isHidden)
    }

    @MainActor
    func testDayDetailPlaysFirstSortingAndFallback() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("day-plays-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = """
        {"schemaVersion":1,"endDate":"2024-10-30","rows":[
          {"date":"2024-10-28","artist":"Artist Alpha","genre":"Rock","milliseconds":900000},
          {"date":"2024-10-27","artist":"Artist Alpha","genre":"Rock","milliseconds":400000}
        ]}
        """
        let days = """
        {"schemaVersion":1,"playCoverage":{"available":true,"through":"2024-10-28","matchedDayRows":2,"unmatchedDayRows":1},
         "days":{
          "2024-10-28":[
            {"title":"Long One","album":"A","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":600000,"plays":2,"skips":1,"playSource":"daily_tracks_exact"},
            {"title":"Short Many","album":"A","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":200000,"plays":8,"skips":0,"playSource":"daily_tracks_exact"},
            {"title":"Unmatched","album":"A","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":100000}
          ],
          "2024-10-27":[
            {"title":"Time First","album":"A","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":400000}
          ]
         }}
        """
        let dashURL = dir.appendingPathComponent("dashboard.json")
        try dashboard.write(to: dashURL, atomically: true, encoding: .utf8)
        try days.write(to: dir.appendingPathComponent("days.json"), atomically: true, encoding: .utf8)
        let store = DashboardStore.load(path: dashURL.path)
        let archive = try XCTUnwrap(DayDetailArchive.load(beside: dashURL.path))
        let withPlays = try XCTUnwrap(DayDetailBuilder.build(isoDay: "2024-10-28", store: store, archive: archive, selectedArtistIndex: nil))
        XCTAssertTrue(withPlays.playCountsAvailable)
        XCTAssertEqual(withPlays.playCoverageThrough, "2024-10-28")
        XCTAssertEqual(withPlays.songs.map(\.title), ["Short Many", "Long One", "Unmatched"])
        XCTAssertEqual(withPlays.songs.map(\.plays), [8, 2, nil])
        XCTAssertEqual(withPlays.songs[0].milliseconds, 200_000)

        // Date without Daily Tracks counters falls back honestly to time order.
        let fallback = try XCTUnwrap(DayDetailBuilder.build(isoDay: "2024-10-27", store: store, archive: archive, selectedArtistIndex: nil))
        XCTAssertFalse(fallback.playCountsAvailable)
        XCTAssertEqual(fallback.songs.map(\.title), ["Time First"])

        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 700))
        defer { window.close() }
        view.configure(summary: withPlays, canStepPrevious: true, canStepNext: false, resetExpansion: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.displayedSongRows.map(\.title), ["Short Many", "Long One", "Unmatched"])
        XCTAssertEqual(view.displayedSongRows.map(\.plays), [8, 2, nil])
        XCTAssertFalse(view.hasAmbiguousLayout)
    }

    #if AM_STATS_PREVIEWS
    @MainActor
    func testOptionalSyntheticPreviewCapture() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["SONG_BEHAVIOR_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set SONG_BEHAVIOR_PREVIEW_DIR to capture synthetic song behavior previews.")
        }
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ]

        func render(_ view: NSView, size: NSSize, name: String) throws {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = [.width, .height]
            view.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
            window.contentView = view
            window.setContentSize(size)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: outURL.appendingPathComponent(name), options: .atomic)
            window.orderOut(nil)
        }

        let dir = try tempDir(withBehavior: behaviorArchive())
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        for size in sizes {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            let explorer = SongExplorerView(archive: songsArchive(), sourcePath: dashboard)
            explorer.selectSong(id: "song-099")
            try render(explorer, size: size, name: "song-explorer-behavior-\(tag).png")
        }

        // Empty / missing / corrupt behavior states.
        let missingDir = try tempDir()
        defer { try? FileManager.default.removeItem(at: missingDir) }
        let missing = SongExplorerView(archive: songsArchive(), sourcePath: missingDir.appendingPathComponent("dashboard.json").path)
        try render(missing, size: sizes[0], name: "song-explorer-behavior-missing-1140x854.png")

        let corruptDir = try tempDir(rawBehavior: "{broken")
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corrupt = SongExplorerView(archive: songsArchive(), sourcePath: corruptDir.appendingPathComponent("dashboard.json").path)
        try render(corrupt, size: sizes[1], name: "song-explorer-behavior-corrupt-900x660.png")

        let uncoveredArchive = try XCTUnwrap(SongBehaviorArchive.decode(Data(#"{"schemaVersion":1,"through":"2024-06-30","playActivity":{"available":false,"unavailableReason":"missing_file"},"outliers":{"mostSkipped":[],"mostReplayed":[],"heldToEnd":[],"skipBacks":[],"recentShifts":[]},"songs":[]}"#.utf8)))
        let uncoveredDir = try tempDir(withBehavior: uncoveredArchive)
        defer { try? FileManager.default.removeItem(at: uncoveredDir) }
        let uncovered = SongExplorerView(archive: songsArchive(), sourcePath: uncoveredDir.appendingPathComponent("dashboard.json").path)
        try render(uncovered, size: sizes[0], name: "song-explorer-behavior-uncovered-1140x854.png")

        // Day detail with plays coverage and without coverage (time fallback).
        let dayDir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dayDir) }
        let dashboardJSON = """
        {"schemaVersion":1,"endDate":"2024-10-30","rows":[
          {"date":"2024-10-28","artist":"Artist Alpha","genre":"Rock","milliseconds":740000},
          {"date":"2024-10-28","artist":"Artist Beta","genre":"Jazz","milliseconds":640000},
          {"date":"2024-10-27","artist":"Artist Alpha","genre":"Rock","milliseconds":420000}
        ]}
        """
        let daysJSON = """
        {"schemaVersion":1,"playCoverage":{"available":true,"through":"2024-10-28","matchedDayRows":4,"unmatchedDayRows":1},
         "days":{"2024-10-28":[
          {"title":"Synthetic Track 001","album":"Album One","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":360000,"plays":4,"skips":1,"playSource":"daily_tracks_exact"},
          {"title":"Synthetic Track 002","album":"Album One","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":200000,"plays":6,"skips":0,"playSource":"daily_tracks_exact"},
          {"title":"Synthetic Track 003","album":"Album One","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":180000,"plays":1,"skips":2,"playSource":"daily_tracks_exact"},
          {"title":"Synthetic Track 004","album":"Album Two","artist":"Artist Beta","genre":"Jazz","reason":null,"milliseconds":300000,"plays":2,"skips":0,"playSource":"daily_tracks_exact"},
          {"title":"Synthetic Track 005","album":"Album Two","artist":"Artist Beta","genre":"Jazz","reason":null,"milliseconds":120000,"plays":3,"skips":1,"playSource":"daily_tracks_exact"},
          {"title":"Unmatched Synthetic","album":"Album Two","artist":"Artist Beta","genre":"Jazz","reason":null,"milliseconds":160000,"plays":1,"skips":0,"playSource":"daily_tracks_exact"},
          {"title":"No Counter Match","album":"Album Two","artist":"Artist Beta","genre":"Jazz","reason":null,"milliseconds":60000}
         ],"2024-10-27":[
          {"title":"Uncovered Track One","album":"Album One","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":260000},
          {"title":"Uncovered Track Two","album":"Album One","artist":"Artist Alpha","genre":"Rock","reason":null,"milliseconds":160000}
         ]}}
        """
        let dayDashURL = dayDir.appendingPathComponent("dashboard.json")
        try dashboardJSON.write(to: dayDashURL, atomically: true, encoding: .utf8)
        try daysJSON.write(to: dayDir.appendingPathComponent("days.json"), atomically: true, encoding: .utf8)
        let store = DashboardStore.load(path: dayDashURL.path)
        let archive = try XCTUnwrap(DayDetailArchive.load(beside: dayDashURL.path))
        let summary = try XCTUnwrap(DayDetailBuilder.build(isoDay: "2024-10-28", store: store, archive: archive, selectedArtistIndex: nil))
        for size in sizes {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            let dayView = DayDetailView(frame: NSRect(origin: .zero, size: size))
            dayView.configure(summary: summary, canStepPrevious: true, canStepNext: false, resetExpansion: true)
            let host = NSView(frame: NSRect(origin: .zero, size: size))
            host.wantsLayer = true
            host.layer?.backgroundColor = Theme.canvas.cgColor
            dayView.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(dayView)
            NSLayoutConstraint.activate([
                dayView.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 20),
                dayView.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -20),
                dayView.topAnchor.constraint(equalTo: host.topAnchor, constant: 20)
            ])
            try render(host, size: size, name: "day-detail-songs-\(tag).png")
        }
        let fallback = try XCTUnwrap(DayDetailBuilder.build(isoDay: "2024-10-27", store: store, archive: archive, selectedArtistIndex: nil))
        let fallbackView = DayDetailView(frame: NSRect(origin: .zero, size: sizes[0]))
        fallbackView.configure(summary: fallback, canStepPrevious: false, canStepNext: true, resetExpansion: true)
        let fallbackHost = NSView(frame: NSRect(origin: .zero, size: sizes[0]))
        fallbackHost.wantsLayer = true
        fallbackHost.layer?.backgroundColor = Theme.canvas.cgColor
        fallbackView.translatesAutoresizingMaskIntoConstraints = false
        fallbackHost.addSubview(fallbackView)
        NSLayoutConstraint.activate([
            fallbackView.leadingAnchor.constraint(equalTo: fallbackHost.leadingAnchor, constant: 20),
            fallbackView.trailingAnchor.constraint(equalTo: fallbackHost.trailingAnchor, constant: -20),
            fallbackView.topAnchor.constraint(equalTo: fallbackHost.topAnchor, constant: 20)
        ])
        try render(fallbackHost, size: sizes[0], name: "day-detail-songs-uncovered-1140x854.png")
    }
    #endif
}
