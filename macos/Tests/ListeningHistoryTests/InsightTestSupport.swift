import AppKit
import XCTest
@testable import ListeningHistory

enum InsightTestSupport {
    static let through = "2024-03-15"

    @MainActor
    static func waitUntil(
        timeoutNanoseconds: UInt64 = 5_000_000_000,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !condition() {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: min(10_000_000, deadline - now))
        }
        return condition()
    }

    @MainActor
    static func isSectionReady(_ section: HistorySection, in controller: DashboardWindowController) -> Bool {
        guard controller.currentSection == section else { return false }
        switch section {
        case .eras: return controller.erasView != nil
        case .insights:
            guard let view = controller.insightsView else { return false }
            return view.missingStateView == nil && !controller.insightsNeedsRetry
        case .replay: return controller.replayView != nil
        case .statistics: return controller.statisticsView != nil
        case .songs: return controller.songsView?.explorer.archive != nil
        case .discovery: return controller.discoveryView != nil
        case .overview, .years, .library, .artists, .albums: return true
        }
    }

    static var dashboardFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
    }

    static func periods() -> [ReplayPeriod] {
        func rank(_ name: String, _ ms: Int64, _ plays: Int?) -> ReplayRank {
            ReplayRank(name: name, milliseconds: ms, plays: plays)
        }
        func day(_ date: String, _ ms: Int64, _ plays: Int) -> ReplayDay {
            ReplayDay(date: date, milliseconds: ms, plays: plays)
        }
        func period(
            _ key: String, _ first: String, _ last: String, partial: Bool,
            milliseconds: Int64, plays: Int, activeDays: Int,
            artistCount: Int, songCount: Int,
            daily: [ReplayDay]
        ) -> ReplayPeriod {
            ReplayPeriod(
                key: key, firstDay: first, lastDay: last, partial: partial,
                milliseconds: milliseconds, plays: plays, skips: 1, activeDays: activeDays,
                artistCount: artistCount, songCount: songCount, streakDays: 2,
                streakStart: first, streakEnd: last,
                artists: [rank("Artist 01", milliseconds / 2, 10), rank("Artist 02", milliseconds / 3, 7)],
                songs: [rank("Song 01", milliseconds / 2, 5)],
                albums: [rank("Album 01", milliseconds / 2, nil)],
                genres: [rank("Genre 01", milliseconds / 2, 5), rank("Genre 02", milliseconds / 3, 4)],
                daily: daily, genreMilliseconds: milliseconds / 2
            )
        }
        return [
            period("2023", "2023-12-16", "2023-12-31", partial: true,
                   milliseconds: 4_000_000, plays: 40, activeDays: 5, artistCount: 4, songCount: 10,
                   daily: [day("2023-12-16", 999_000, 4), day("2023-12-17", 3_001_000, 36)]),
            period("2023-12", "2023-12-01", "2023-12-31", partial: true,
                   milliseconds: 4_000_000, plays: 40, activeDays: 5, artistCount: 4, songCount: 10,
                   daily: [day("2023-12-16", 999_000, 4), day("2023-12-17", 3_001_000, 36)]),
            period("2024-01", "2024-01-01", "2024-01-31", partial: false,
                   milliseconds: 1_200_000, plays: 12, activeDays: 3, artistCount: 2, songCount: 5,
                   daily: [day("2024-01-02", 600_000, 6), day("2024-01-03", 600_000, 6)]),
            period("2024-02", "2024-02-01", "2024-02-29", partial: false,
                   milliseconds: 3_400_000, plays: 34, activeDays: 8, artistCount: 5, songCount: 12,
                   daily: [day("2024-02-14", 600_000, 6), day("2024-02-15", 60_000, 1),
                           day("2024-02-28", 2_740_000, 27)]),
            period("2024-03", "2024-03-01", "2024-03-15", partial: true,
                   milliseconds: 5_750_000, plays: 57, activeDays: 6, artistCount: 6, songCount: 14,
                   daily: [day("2024-03-01", 500_000, 5), day("2024-03-08", 200_000, 2),
                           day("2024-03-15", 3_080_000, 30)])
        ]
    }

    static func insights(through: String = through) -> [ListeningInsight] {
        [
            ListeningInsight(id: "c", kind: "daily_rhythm", period: "2024-03",
                             title: "Morning listening leads",
                             detail: "Recorded time clusters early in the day in March.",
                             evidence: "62% of recorded time fell between 7 and 10am across 9 active days.",
                             score: 0.89, comparison: "+8.2 points vs February"),
            ListeningInsight(id: "a", kind: "artist-momentum", period: "2024-03",
                             title: "Artist 01 keeps rising",
                             detail: "The top artist widened their share of listening this month.",
                             evidence: "Share of recorded time rose from 18% to 29%.",
                             score: 0.92, comparison: nil),
            ListeningInsight(id: "b", kind: "genre_shift", period: "2024-02",
                             title: "Genre 02 takes the lead",
                             detail: "A different genre topped the month.",
                             evidence: "Genre 02 held 41% of February time, up from third place.",
                             score: 0.71, comparison: "Up from third place in January"),
            ListeningInsight(id: "d", kind: "streak", period: "2024-01",
                             title: "A steady January",
                             detail: "Listening stayed consistent across the month.",
                             evidence: "Three active days each landed between 10 and 20 minutes.",
                             score: 0.55, comparison: nil),
            ListeningInsight(id: "e", kind: "year_overview", period: "2023",
                             title: "A compact December",
                             detail: "Only two dates carried 2023 listening.",
                             evidence: "Two observed dates account for all 2023 recorded time.",
                             score: 0.40, comparison: nil),
            // Invalid period key is ignored by ReplayArchive.insights(beside:).
            ListeningInsight(id: "bad", kind: "ignored", period: "1999-01",
                             title: "Should never appear",
                             detail: "Invalid period.", evidence: "None.", score: 9.9, comparison: nil)
        ]
    }

    static func archive() -> ReplayArchive {
        ReplayArchive(schemaVersion: 1, through: through, periods: periods())
    }

    static func writeArchive(to dir: URL, through: String = through, insights: [ListeningInsight]? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(archive()).write(to: dir.appendingPathComponent("replay.json"))
        let insightArchive = InsightArchive(schemaVersion: 1, through: through, insights: insights ?? Self.insights())
        try encoder.encode(insightArchive).write(to: dir.appendingPathComponent("insights.json"))
    }

    static func makeDirectory(replay: Bool = true, insights shouldWriteInsights: Bool = true,
                              insightsThrough: String? = nil, includeInsights: Bool = true) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("insight-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dashboardFixtureURL, to: dir.appendingPathComponent("dashboard.json"))
        if replay {
            let encoder = JSONEncoder()
            try encoder.encode(archive()).write(to: dir.appendingPathComponent("replay.json"))
            if shouldWriteInsights {
                let list = includeInsights ? Self.insights() : []
                try encoder.encode(InsightArchive(schemaVersion: 1, through: insightsThrough ?? through, insights: list))
                    .write(to: dir.appendingPathComponent("insights.json"))
            }
        }
        return dir
    }

    @MainActor
    static func host(_ view: NSView, size: NSSize) -> (NSWindow, NSView) {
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
        return (window, view)
    }

    @MainActor
    static func allViews(_ root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for child in root.subviews { result.append(contentsOf: allViews(child)) }
        return result
    }

    @MainActor
    static func borderlessHost(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.frame = NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        return window
    }
}

/// Shared synthetic chart bucket used across chart test suites.
/// Pass `tooltipLabel` to override the default `"Synthetic <key>"` tooltip.
func bucket(_ key: String, _ milliseconds: Int64, tooltipLabel: String? = nil) -> ChartBucket {
    ChartBucket(
        key: key,
        isoStart: key,
        isoEnd: key,
        shortLabel: key,
        weekdayLabel: key,
        tooltipLabel: tooltipLabel ?? "Synthetic \(key)",
        milliseconds: milliseconds,
        minutes: Int(milliseconds / 60_000),
        topArtist: "Synthetic",
        topArtistMilliseconds: milliseconds,
        topArtistMinutes: Int(milliseconds / 60_000),
        artistCount: milliseconds > 0 ? 1 : 0,
        hasUnknownArtist: false
    )
}

@MainActor
func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false,
        keyCode: keyCode
    )!
}

@MainActor
func keyEvent(keyCode: UInt16, windowNumber: Int = 0) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
    )!
}

@MainActor
func keyEvent(_ characters: String, keyCode: UInt16, window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
    )!
}
