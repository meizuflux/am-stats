import AppKit
import XCTest
@testable import ListeningHistory

// MARK: - Synthetic archive (no real listening data)

private enum SyntheticReplay {
    static let artistNames = [
        "The Cartographers of the Quiet Highway",
        "Nova & the Paper Lanterns",
        "Juniper Vale",
        "Milo Static",
        "The Afterglow Society",
        "Kestrel Avenue",
        "Sable Monsoon",
        "Lumen Field Recording",
        "Ivy and the Long Way Home",
        "Orchid Frequency"
    ]
    static let songNames = [
        "A Very Long Song Title That Keeps Going and Going (Midnight Extended Mix)",
        "Paper Moons Over the Transit Line",
        "Every Streetlight Knows Your Name",
        "Slow Bloom",
        "Atlas of Small Hours",
        "Runaway Cassette",
        "Glasshouse Radio",
        "Northbound",
        "Velvet Static",
        "After the Last Train",
        "Open Windows, Late Summer"
    ]
    static let albumNames = [
        "Maps for the Long Drive Home",
        "Signal / Garden",
        "Twelve Rooms in Winter",
        "Paper Lanterns",
        "Static Bloom"
    ]
    static let genreNames = [
        "Indie Rock", "Dream Pop", "Electronic", "Ambient", "Alternative Country", "Synthwave"
    ]

    static func civil(_ iso: String) -> CivilDate {
        guard let date = CivilDate.parseISO(iso) else { fatalError("bad synthetic date") }
        return date
    }

    static func dayMilliseconds(_ date: CivilDate, salt: Int) -> Int64 {
        let value = sin(Double(date.dayNumber) * 0.37 + Double(salt) * 1.7) * 0.5 + 0.5
        let secondary = cos(Double(date.dayNumber) * 0.11 + Double(salt) * 0.6) * 0.5 + 0.5
        let base: Int64 = 2_400_000
        return base + Int64(value * 32_000_000) + Int64(secondary * 9_000_000)
    }

    static func days(year: Int, month: Int, from: Int = 1, to: Int? = nil) -> [ReplayDay] {
        let first = CivilDate(year: year, month: month, day: 1)
        let next = month == 12 ? CivilDate(year: year + 1, month: 1, day: 1)
                               : CivilDate(year: year, month: month + 1, day: 1)
        let count = next.dayNumber - first.dayNumber
        let last = to ?? count
        return (from...last).map { day in
            let date = CivilDate(year: year, month: month, day: day)
            let ms = dayMilliseconds(date, salt: year * 31 + month * 7 + day)
            return ReplayDay(date: date.isoString, milliseconds: ms, plays: Int(max(1, ms / 190_000)))
        }
    }

    static func ranked(names: [String], total: Int64, weights: [Double], withPlays: Bool) -> [ReplayRank] {
        let weightSum = weights.reduce(0, +)
        let ranks = zip(names, weights).map { name, weight -> ReplayRank in
            let ms = Int64((Double(total) * weight / weightSum).rounded())
            return ReplayRank(name: name, milliseconds: ms, plays: withPlays ? Int(max(1, ms / 205_000)) : nil)
        }
        return ranks.sorted {
            if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func period(key: String, daily: [ReplayDay], partial: Bool, salt: Int) -> ReplayPeriod {
        let total = daily.reduce(Int64(0)) { $0 + $1.milliseconds }
        let plays = daily.reduce(0) { $0 + $1.plays }
        let firstDay = daily.first?.date ?? "\(key)-01-01"
        let lastDay = daily.last?.date ?? firstDay
        let count = max(1, daily.count)
        let artistSlice = (0..<8).map { artistNames[($0 + salt) % artistNames.count] }
        let songSlice = (0..<9).map { songNames[($0 + salt) % songNames.count] }
        let albumSlice = (0..<4).map { albumNames[($0 + salt) % albumNames.count] }
        let genreSlice = (0..<6).map { genreNames[($0 + salt) % genreNames.count] }
        let artists = ranked(names: artistSlice, total: total,
                             weights: (0..<8).map { Double(8 - $0) * (1 + Double(($0 + salt) % 3) * 0.12) }, withPlays: true)
        let songs = ranked(names: songSlice, total: total,
                           weights: (0..<9).map { Double(9 - $0) * (1 + Double(($0 + salt) % 2) * 0.1) }, withPlays: true)
        let albums = ranked(names: albumSlice, total: total,
                            weights: (0..<4).map { Double(4 - $0) * 1.15 }, withPlays: false)
        let tagged = Int64(Double(total) * 0.88)
        let genres = ranked(names: genreSlice, total: tagged,
                            weights: (0..<6).map { Double(6 - $0) * (1 + Double(($0 + salt) % 3) * 0.08) }, withPlays: false)
        let genreMilliseconds = genres.reduce(Int64(0)) { $0 + $1.milliseconds }
        let start = daily.first?.date
        let end = daily.last?.date
        return ReplayPeriod(
            key: key,
            firstDay: firstDay,
            lastDay: lastDay,
            partial: partial,
            milliseconds: total,
            plays: plays,
            skips: max(0, plays / 11),
            activeDays: count,
            artistCount: artistSlice.count,
            songCount: songSlice.count,
            streakDays: count,
            streakStart: start,
            streakEnd: end,
            artists: artists,
            songs: songs,
            albums: albums,
            genres: genres,
            daily: daily,
            genreMilliseconds: genreMilliseconds
        )
    }

    static func archive() -> ReplayArchive {
        let year2023Days = days(year: 2023, month: 5, from: 1, to: 31) + days(year: 2023, month: 6, from: 1, to: 30)
            + days(year: 2023, month: 9, from: 1, to: 30) + days(year: 2023, month: 10, from: 1, to: 31)
        var periods: [ReplayPeriod] = [period(key: "2023", daily: year2023Days, partial: false, salt: 3)]
        var wholeYear: [ReplayDay] = []
        for month in 1...12 {
            let dayCount = month == 2 ? 29 : ([4, 6, 9, 11].contains(month) ? 30 : 31)
            let all = days(year: 2024, month: month, from: 1, to: dayCount)
            let isPartial = month == 11
            let periodDays = isPartial ? Array(all.prefix(15)) : all
            wholeYear.append(contentsOf: all)
            periods.append(period(key: String(format: "2024-%02d", month), daily: periodDays, partial: isPartial, salt: month))
        }
        wholeYear.sort { $0.date < $1.date }
        periods.insert(period(key: "2024", daily: wholeYear, partial: false, salt: 0), at: 1)
        return ReplayArchive(schemaVersion: 1, through: "2024-12-31", periods: periods)
    }

    static func insights() -> [ListeningInsight] {
        [
            ListeningInsight(id: "ignored-period", kind: "noise", period: "1999-01", title: "Not part of this archive.", detail: "Ignored.", evidence: "none", score: 99, comparison: nil),
            ListeningInsight(id: "ins-2024-c", kind: "album", period: "2024", title: "One album carried the commute.", detail: "Maps for the Long Drive Home kept returning on weekday mornings.", evidence: "62 mornings in the year.", score: 4.2, comparison: nil),
            ListeningInsight(id: "ins-2024-a", kind: "artist", period: "2024", title: "The Cartographers owned your spring.", detail: "Almost a third of April went to one artist, with no other act coming close.", evidence: "18 days; 31.4% of April listening.", score: 9.1, comparison: "+12% vs March"),
            ListeningInsight(id: "ins-2024-b", kind: "rhythm", period: "2024", title: "Late nights turned into long sessions.", detail: "Evening listening stretched well past midnight on weekends.", evidence: "Weekend sessions averaged 42% longer.", score: 6.4, comparison: nil),
            ListeningInsight(id: "ins-2024-03", kind: "month", period: "2024-03", title: "March arrived in waves.", detail: "Three separate streaks made March the steadiest month of the quarter.", evidence: "31 active days.", score: 7.4, comparison: nil),
            ListeningInsight(id: "ins-2023", kind: "year", period: "2023", title: "2023 was a short story.", detail: "Only a handful of months carried the year.", evidence: "122 active days.", score: 6.0, comparison: nil)
        ]
    }

    static func period(_ archive: ReplayArchive, _ key: String) -> ReplayPeriod {
        archive.periods.first { $0.key == key }!
    }
}

// MARK: - Model tests

final class ReplayStoryTests: XCTestCase {
    func testPeriodIndexOffersEveryYearAndMonth() {
        let archive = SyntheticReplay.archive()
        let index = ReplayPeriodIndex(periods: archive.periods)
        XCTAssertEqual(index.years.map(\.year), [2023, 2024])
        XCTAssertEqual(index.years[0].yearKey, "2023")
        XCTAssertEqual(index.years[0].months, [])
        XCTAssertEqual(index.years[1].months.map(\.key), (1...12).map { String(format: "2024-%02d", $0) })
        XCTAssertEqual(index.years[1].months.map(\.shortName).first, "Jan")
        XCTAssertEqual(index.years[1].months.map(\.shortName).last, "Dec")
        XCTAssertEqual(index.defaultKey, "2024")
        XCTAssertEqual(index.resolveInitial(nil), "2024")
        XCTAssertEqual(index.resolveInitial("2024-03"), "2024-03")
        XCTAssertEqual(index.resolveInitial("not-a-period"), "2024")
        XCTAssertEqual(index.resolvedKey(forYear: 2023), "2023")
        XCTAssertEqual(index.resolvedKey(forYear: 2024), "2024")

        // Months-only archive: selecting the year lands on its latest month.
        let monthsOnly = archive.periods.filter { $0.key.hasPrefix("2024-") }
        let monthIndex = ReplayPeriodIndex(periods: monthsOnly.reversed())
        XCTAssertNil(monthIndex.years[0].yearKey)
        XCTAssertEqual(monthIndex.defaultKey, "2024-12")
        XCTAssertEqual(monthIndex.resolvedKey(forYear: 2024), "2024-12")
        XCTAssertEqual(monthIndex.resolveInitial("2024-03"), "2024-03")
        XCTAssertEqual(monthIndex.resolveInitial("1999"), "2024-12")
    }

    func testYearStoryUsesRealArchiveValues() {
        let archive = SyntheticReplay.archive()
        let period = SyntheticReplay.period(archive, "2024")
        let allInsights = SyntheticReplay.insights()
        let story = ReplayStoryBuilder.build(period: period, insights: allInsights)

        XCTAssertEqual(story.label, "2024")
        XCTAssertEqual(story.period.key, "2024")
        XCTAssertEqual(story.statusText, "Complete year")
        XCTAssertEqual(story.chapters.map(\.kind),
                       [.overview, .rhythm, .artists, .tracks, .albums, .genres, .calendar, .insights, .recap])

        // Overview reflects totals and the 2x2 fact grid.
        guard case .overview(let overview) = story.chapters[0].body else { return XCTFail("overview missing") }
        XCTAssertEqual(overview.metric.value, .duration(milliseconds: period.milliseconds))
        XCTAssertEqual(overview.plays, period.plays)
        XCTAssertEqual(overview.activeDays, period.activeDays)
        XCTAssertEqual(overview.dailyValues.count, period.daily.count)
        XCTAssertEqual(overview.facts.count, 4)
        XCTAssertEqual(story.chapters[0].title, "Listening in 2024")

        // Rhythm: 12 real month buckets, peak flagged once, facts derived from the daily rows.
        guard case .rhythm(let rhythm) = story.chapters[1].body else { return XCTFail("rhythm missing") }
        XCTAssertEqual(rhythm.buckets.count, 12)
        XCTAssertEqual(rhythm.buckets.map(\.label), ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"])
        XCTAssertEqual(rhythm.buckets.filter(\.isPeak).count, 1)
        XCTAssertEqual(rhythm.buckets.map(\.milliseconds).reduce(0, +), period.daily.reduce(Int64(0)) { $0 + $1.milliseconds })
        let expectedPeak = period.daily.map { day -> (CivilDate, Int64) in (SyntheticReplay.civil(day.date), day.milliseconds) }
            .max { $0.1 < $1.1 }!
        XCTAssertEqual(rhythm.metric?.value, .duration(milliseconds: expectedPeak.1))
        XCTAssertTrue(rhythm.metric?.caption.contains(ReplayStoryFormat.shortDate(expectedPeak.0.isoString)) ?? false)
        XCTAssertTrue(rhythm.facts.contains { $0.label == "Busiest weekday" && $0.value != "—" })

        // Artists and tracks: sorted by time, spotlight is the true leader, plays preserved.
        guard case .artists(let artists) = story.chapters[2].body else { return XCTFail("artists missing") }
        XCTAssertEqual(artists.items.count, 8)
        XCTAssertEqual(artists.items.map(\.rank), Array(1...8))
        XCTAssertEqual(artists.items.map(\.milliseconds), artists.items.map(\.milliseconds).sorted(by: >))
        XCTAssertEqual(artists.spotlightName, period.artists[0].name)
        XCTAssertEqual(artists.items.first?.name, period.artists[0].name)
        XCTAssertEqual(artists.items.first?.plays, period.artists[0].plays)
        XCTAssertEqual(artists.metric?.value, .duration(milliseconds: period.artists[0].milliseconds))
        guard case .tracks(let tracks) = story.chapters[3].body else { return XCTFail("tracks missing") }
        XCTAssertEqual(tracks.spotlightName, period.songs[0].name)
        XCTAssertEqual(story.chapters[3].title, "Most-played tracks")

        // Albums keep detailed minutes only; no plays are invented.
        guard case .albums(let albums) = story.chapters[4].body else { return XCTFail("albums missing") }
        XCTAssertEqual(albums.items.count, 4)
        XCTAssertTrue(albums.items.allSatisfy { $0.plays == nil })
        XCTAssertTrue(period.albums.allSatisfy { $0.plays == nil })
        XCTAssertEqual(albums.spotlightName, period.albums[0].name)
        XCTAssertTrue(albums.facts.contains { $0.label == "Source" && $0.value == "Play Activity" })
        XCTAssertTrue(albums.showsPlays == false)

        // Genres: shares are relative to tagged time, coverage relative to all listening.
        guard case .genres(let genres) = story.chapters[5].body else { return XCTFail("genres missing") }
        XCTAssertEqual(genres.genres.count, 6)
        XCTAssertEqual(genres.taggedMilliseconds, period.genreMilliseconds)
        XCTAssertEqual(genres.coverage, Double(period.genreMilliseconds) / Double(period.milliseconds), accuracy: 0.0001)
        XCTAssertEqual(genres.genres.reduce(0.0) { $0 + $1.shareOfTagged }, 1.0, accuracy: 0.0001)
        XCTAssertEqual(genres.spotlightName, period.genres[0].name)

        // Calendar uses only daily rows inside the period and real streak dates.
        guard case .calendar(let calendar) = story.chapters[6].body else { return XCTFail("calendar missing") }
        XCTAssertEqual(calendar.metric.value, .count(period.streakDays))
        XCTAssertEqual(calendar.calendar?.days.count, period.daily.count)
        XCTAssertEqual(calendar.calendar?.firstDay, period.firstDay)
        XCTAssertEqual(calendar.calendar?.lastDay, period.lastDay)
        XCTAssertEqual(calendar.calendar?.streakStart, period.streakStart)
        XCTAssertEqual(calendar.metric.caption.contains(ReplayStoryFormat.shortRange(firstISO: "2024-01-01", lastISO: "2024-12-31")), true, calendar.metric.caption)

        // Insights are period-matched and ranked by descending score.
        guard case .insights(let insightBody) = story.chapters[7].body else { return XCTFail("insights missing") }
        XCTAssertEqual(insightBody.totalCount, 3)
        XCTAssertEqual(insightBody.top.id, "ins-2024-a")
        XCTAssertEqual(insightBody.others.map(\.id), ["ins-2024-b", "ins-2024-c"])
        XCTAssertFalse(([insightBody.top] + insightBody.others).contains { $0.period != "2024" })
        XCTAssertEqual(story.chapters[7].title, "The Cartographers owned your spring.")
        XCTAssertEqual(story.chapters[7].lede, insightBody.top.detail)

        // Recap derives every tile from the archive, including a 6-tile grid.
        guard case .recap(let summary, let tiles) = story.chapters[8].body else { return XCTFail("recap missing") }
        XCTAssertTrue(summary.contains(ReplayStoryFormat.duration(milliseconds: period.milliseconds)))
        XCTAssertEqual(tiles.count, 6)
        XCTAssertEqual(tiles.first?.label, "Listening time")
        XCTAssertEqual(tiles.first?.value, ReplayStoryFormat.duration(milliseconds: period.milliseconds))
        XCTAssertTrue(tiles.contains { $0.label == "Top artist" && $0.value == period.artists[0].name })
        XCTAssertTrue(tiles.contains { $0.label == "Longest streak" && $0.value == "366 days" })
    }

    func testMonthStoryUsesWeeklyBucketsAndMonthCopy() {
        let archive = SyntheticReplay.archive()
        let period = SyntheticReplay.period(archive, "2024-03")
        let story = ReplayStoryBuilder.build(period: period, insights: SyntheticReplay.insights())
        XCTAssertEqual(story.label, "March 2024")
        XCTAssertEqual(story.statusText, "Complete month")
        XCTAssertEqual(story.chapters.first?.title, "Listening in March 2024")
        XCTAssertEqual(story.chapters.last?.title, "March 2024 in summary")
        guard case .rhythm(let rhythm) = story.chapters[1].body else { return XCTFail("rhythm missing") }
        XCTAssertFalse(rhythm.isYear)
        XCTAssertEqual(rhythm.buckets.map(\.label), ["1–7", "8–14", "15–21", "22–28", "29–31"])
        XCTAssertEqual(rhythm.buckets.map(\.milliseconds).reduce(0, +), period.milliseconds)
        XCTAssertEqual(story.chapters[1].lede, "Listening time for each week of March 2024.")
        guard case .insights(let insightBody) = story.chapters[7].body else { return XCTFail("insights missing") }
        XCTAssertEqual(insightBody.top.id, "ins-2024-03")
        XCTAssertTrue(insightBody.others.isEmpty)
        XCTAssertEqual(insightBody.totalCount, 1)

        let partial = ReplayStoryBuilder.build(period: SyntheticReplay.period(archive, "2024-11"), insights: [])
        XCTAssertEqual(partial.statusText, "Partial month")
        XCTAssertFalse(partial.statusText.contains("through"))
        XCTAssertTrue(partial.chapters.allSatisfy { $0.kind != .insights })
        XCTAssertEqual(partial.chapters.count, 8)
    }

    func testEmptyPeriodNeverFabricatesDetail() {
        let empty = ReplayPeriod(
            key: "2022", firstDay: "2022-01-01", lastDay: "2022-12-31", partial: false,
            milliseconds: 0, plays: 0, skips: 0, activeDays: 0, artistCount: 0, songCount: 0,
            streakDays: 0, streakStart: nil, streakEnd: nil, artists: [], songs: [], albums: [], genres: [],
            daily: [], genreMilliseconds: 0
        )
        let story = ReplayStoryBuilder.build(period: empty, insights: SyntheticReplay.insights())
        XCTAssertEqual(story.chapters.map(\.kind), [.overview, .rhythm, .artists, .tracks, .albums, .genres, .calendar, .recap])
        guard case .artists(let artists) = story.chapters[2].body else { return XCTFail("artists missing") }
        XCTAssertTrue(artists.items.isEmpty)
        XCTAssertNil(artists.metric)
        XCTAssertEqual(artists.spotlightName, "Nothing listed")
        guard case .albums(let albums) = story.chapters[4].body else { return XCTFail("albums missing") }
        XCTAssertTrue(albums.items.isEmpty)
        XCTAssertNil(albums.metric)
        do {
            guard case .genres(let genres) = story.chapters[5].body else { return XCTFail("genres missing") }
            XCTAssertNil(genres.metric)
            XCTAssertEqual(genres.genres.count, 0)
            XCTAssertFalse(genres.emptyMessage.isEmpty)
            guard case .calendar(let calendar) = story.chapters[6].body else { return XCTFail("calendar missing") }
            XCTAssertNil(calendar.calendar)
            XCTAssertEqual(calendar.metric.value, .count(0))
            XCTAssertFalse(calendar.emptyMessage.isEmpty)
            guard case .recap(_, let tiles) = story.chapters[7].body else { return XCTFail("recap missing") }
            XCTAssertEqual(tiles.map(\.label), ["Listening time", "Longest streak"])
            XCTAssertEqual(tiles.last?.value, "—")
            XCTAssertEqual(tiles.first?.detail, "0 plays")
        }
    }

    func testMetricTextCountsAndFormats() {
        let duration = ReplayMetric(value: .duration(milliseconds: 3_600_000), caption: "listening time")
        XCTAssertEqual(ReplayMetricFormat.text(for: duration, progress: 0), "0m")
        XCTAssertEqual(ReplayMetricFormat.text(for: duration, progress: 0.5), "30m")
        XCTAssertEqual(ReplayMetricFormat.text(for: duration, progress: 1), "1h")
        XCTAssertEqual(ReplayMetricFormat.finalText(for: duration), "1h")
        let count = ReplayMetric(value: .count(1250), caption: "plays")
        XCTAssertEqual(ReplayMetricFormat.text(for: count, progress: 0), "0")
        XCTAssertEqual(ReplayMetricFormat.text(for: count, progress: 0.5), "625")
        XCTAssertEqual(ReplayMetricFormat.text(for: count, progress: 1), "1,250")
        let subMinute = ReplayMetric(value: .duration(milliseconds: 20_000), caption: "peak")
        XCTAssertEqual(ReplayMetricFormat.finalText(for: subMinute), "<1m")
        XCTAssertEqual(ReplayStoryFormat.percent(0.004), "<1%")
        XCTAssertEqual(ReplayStoryFormat.percent(0.256, precise: true), "25.6%")
    }
}

// MARK: - Interaction, layout and visual tests

@MainActor
final class ReplayViewInteractionTests: XCTestCase {
    private func makeReplay(initialPeriod: String? = nil, size: NSSize = NSSize(width: 900, height: 660)) -> (ReplayView, NSWindow) {
        _ = NSApplication.shared
        let archive = SyntheticReplay.archive()
        let view = ReplayView(archive: archive, insights: SyntheticReplay.insights(), initialPeriod: initialPeriod)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = view
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        view.finishAnimations()
        return (view, window)
    }

    private func keyEvent(_ keyCode: UInt16, characters: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    func testAnnualArtistTimelineAndChapterPlayback() throws {
        let (view, window) = makeReplay(initialPeriod: "2024", size: NSSize(width: 708, height: 660))
        defer { window.orderOut(nil) }
        view.reduceMotionOverride = true
        view.keyDown(with: keyEvent(49, characters: " "))
        XCTAssertTrue(view.isPlaying)
        view.footer.playButton.performClick(nil)
        XCTAssertFalse(view.isPlaying)
        view.togglePlayback()
        view.jumpToChapter(view.chapterCount - 1)
        XCTAssertFalse(view.isPlaying)
        view.finishAnimations()
        view.layoutSubtreeIfNeeded()
        let timeline = try XCTUnwrap(view.chapterView?.timelineView)
        timeline.selectMonth(2)
        XCTAssertEqual(timeline.selectedMonth, 2)
        timeline.keyDown(with: keyEvent(124, characters: ""))
        XCTAssertEqual(timeline.selectedMonth, 3)
        let buttons = timeline.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        var opened: [MusicRoute] = []
        view.onOpenDetail = { opened.append($0) }
        let artist = try XCTUnwrap(buttons.first)
        artist.performClick(nil)
        XCTAssertEqual(opened.first, .artist(name: artist.title))
        XCTAssertEqual(timeline.accessibilityValue() as? String, "April")
        view.selectPeriod("2024-03", animated: false)
        view.jumpToChapter(view.chapterCount - 1)
        XCTAssertNil(view.chapterView?.timelineView)
        for (index, kind) in [(2, MusicDetailKind.artist), (3, .song), (4, .album)] {
            view.jumpToChapter(index)
            let rank = try XCTUnwrap(view.chapterView?.rankPanel)
            try XCTUnwrap(rank.rowButtons.first).performClick(nil)
            XCTAssertEqual(opened.last?.kind, kind)
        }
    }

    func testInitialPeriodAndYearChipSelection() {
        let (view, window) = makeReplay(initialPeriod: "2024-03")
        _ = window
        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertEqual(view.selectedYear, 2024)
        XCTAssertEqual(view.story?.label, "March 2024")
        XCTAssertEqual(view.header.displayedTitle, "March 2024")
        XCTAssertTrue(view.header.displayedMeta.contains("Complete month"))
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertEqual(view.chapterCount, 9)

        let marchChip = view.header.chip(for: "2024-03")
        XCTAssertNotNil(marchChip)
        XCTAssertTrue(marchChip?.selected ?? false)
        XCTAssertEqual(view.header.chip(for: "2024")?.activeYear, true)

        // Selecting a year chip opens the year story.
        let yearChip = view.header.chip(for: "2024")
        yearChip?.performClick(nil)
        XCTAssertEqual(view.selectedPeriodKey, "2024")
        XCTAssertEqual(view.story?.label, "2024")
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertTrue(view.header.chip(for: "2024")?.selected ?? false)

        // Selecting a month chip within the same year switches periods.
        view.header.chip(for: "2024-07")?.performClick(nil)
        XCTAssertEqual(view.selectedPeriodKey, "2024-07")
        XCTAssertEqual(view.story?.label, "July 2024")
        XCTAssertEqual(view.selectedYear, 2024)

        // Invalid initial period falls back to the latest year.
        let (fallback, _) = makeReplay(initialPeriod: "bogus")
        XCTAssertEqual(fallback.selectedPeriodKey, "2024")
        XCTAssertEqual(fallback.story?.label, "2024")

        // A month for a year without a year period resolves to that month's year.
        let (monthOnly, _) = makeReplay(initialPeriod: "2024-11")
        XCTAssertEqual(monthOnly.selectedPeriodKey, "2024-11")
        XCTAssertTrue(monthOnly.story?.statusText.contains("Partial month") ?? false)
    }

    func testKeyboardButtonsProgressRestartAndCancellation() {
        let (view, window) = makeReplay()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        XCTAssertTrue(view.acceptsFirstResponder)
        XCTAssertEqual(view.chapterIndex, 0)
        view.footer.update(current: 0, total: view.chapterCount, chapterName: "Overview", canPrevious: false, canNext: true)
        XCTAssertFalse(view.footer.backButton.isEnabled)
        XCTAssertTrue(view.footer.nextButton.isEnabled)

        // Right arrow advances, left arrow returns.
        view.keyDown(with: keyEvent(124, characters: ""))
        XCTAssertEqual(view.chapterIndex, 1)
        view.keyDown(with: keyEvent(124, characters: ""))
        XCTAssertEqual(view.chapterIndex, 2)
        view.keyDown(with: keyEvent(123, characters: ""))
        XCTAssertEqual(view.chapterIndex, 1)
        view.finishAnimations()
        XCTAssertEqual(view.currentChapter?.kind, .rhythm)

        // Next button advances; rapid taps cancel earlier transitions and land on the latest chapter.
        view.footer.nextButton.performClick(nil)
        XCTAssertEqual(view.chapterIndex, 2)
        view.footer.nextButton.performClick(nil)
        XCTAssertEqual(view.chapterIndex, 3)
        view.jumpToChapter(8)
        XCTAssertEqual(view.chapterIndex, 8)
        view.finishAnimations()
        XCTAssertEqual(view.currentChapter?.kind, .recap)
        XCTAssertFalse(view.footer.nextButton.isEnabled)
        XCTAssertTrue(view.footer.backButton.isEnabled)
        let chapterViews = view.subviews.compactMap { $0 as? ReplayChapterView }
        XCTAssertEqual(chapterViews.count, 1)
        XCTAssertEqual(chapterViews.first?.alphaValue, 1)
        XCTAssertEqual(chapterViews.first?.revealProgress, 1)

        // Next on the last chapter is a no-op.
        view.nextChapter()
        XCTAssertEqual(view.chapterIndex, 8)

        // Restart returns to the first chapter and replays it.
        view.footer.restartButton.performClick(nil)
        XCTAssertEqual(view.chapterIndex, 0)
        view.finishAnimations()
        XCTAssertEqual(view.currentChapter?.kind, .overview)
        XCTAssertTrue(view.footer.backButton.isEnabled == false)
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)

        // Jumping back while on the first chapter simply replays the reveal.
        view.jumpToChapter(0)
        XCTAssertEqual(view.chapterIndex, 0)
        view.finishAnimations()
        XCTAssertEqual(view.chapterView?.revealProgress, 1)

        // Progress view selects a chapter on click via its callback.
        view.footer.progress.onSelect?(4)
        XCTAssertEqual(view.chapterIndex, 4)
        view.finishAnimations()
        XCTAssertEqual(view.currentChapter?.kind, .albums)
        XCTAssertEqual(view.footer.progress.current, 4)
        XCTAssertEqual(view.footer.progress.count, 9)

        // Focus returns to the deck after a control action so arrow keys stay active.
        XCTAssertTrue(window.firstResponder === view)

        // Switching period while mid-transition cancels cleanly and resets to chapter zero.
        view.jumpToChapter(7)
        view.selectPeriod("2024-03")
        view.finishAnimations()
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertEqual(view.story?.label, "March 2024")
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        window.orderOut(nil)
    }

    func testReduceMotionAndRevealLifecycle() {
        let (view, _) = makeReplay()
        view.reduceMotionOverride = true
        view.nextChapter()
        XCTAssertEqual(view.chapterIndex, 1)
        // Reduce Motion: transitions and number reveals are immediate, and no stale views remain.
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.chapterView?.alphaValue, 1)
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        view.restart()
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)

        // With motion allowed, the artwork reveal starts at zero while the hero metric stays accurate immediately (never "0m").
        view.reduceMotionOverride = false
        view.nextChapter()
        XCTAssertEqual(view.chapterIndex, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 0)
        let metric = try? XCTUnwrap(view.chapterView?.subviews.compactMap { $0 as? ReplayMetricView }.first)
        if let metric {
            XCTAssertEqual(metric.valueText, ReplayMetricFormat.finalText(for: metric.metric))
            XCTAssertNotEqual(metric.valueText, "0m")
        }
        view.finishAnimations()
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.chapterView?.alphaValue, 1)
        if let metric {
            XCTAssertEqual(metric.valueText, ReplayMetricFormat.finalText(for: metric.metric))
        }

        // A finished reveal stops its timer; calling finish again is harmless.
        view.jumpToChapter(3)
        view.finishAnimations()
        view.finishAnimations()
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.currentChapter?.kind, .tracks)
    }

    func testEntryRendersNonZeroDurationImmediatelyWithAndWithoutReduceMotion() throws {
        _ = NSApplication.shared
        let archive = SyntheticReplay.archive()
        let period = SyntheticReplay.period(archive, "2024-03")
        let expected = ReplayStoryFormat.duration(milliseconds: period.milliseconds)
        XCTAssertNotEqual(expected, "0m")

        for reduceMotion in [false, true] {
            let view = ReplayView(archive: archive, insights: SyntheticReplay.insights(), initialPeriod: "2024-03")
            view.reduceMotionOverride = reduceMotion
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 1140, height: 854)),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.contentView = view
            view.frame = NSRect(origin: .zero, size: NSSize(width: 1140, height: 854))
            view.layoutSubtreeIfNeeded()
            // Intentionally do NOT call finishAnimations() to verify initial entry frame.
            let chapter = try XCTUnwrap(view.chapterView)
            XCTAssertEqual(chapter.revealProgress, 1, "initial entry should paint at full reveal (reduceMotion=\(reduceMotion))")
            let metric = try XCTUnwrap(chapter.subviews.compactMap { $0 as? ReplayMetricView }.first)
            XCTAssertEqual(metric.valueText, expected)
            XCTAssertNotEqual(metric.valueText, "0m")
            XCTAssertEqual(metric.accessibilityValue() as? String, expected)
            window.orderOut(nil)
        }
    }

    func testHeaderFooterAndChapterTextExposeAXValues() throws {
        let (view, window) = makeReplay(initialPeriod: "2024-03", size: NSSize(width: 900, height: 660))
        defer { window.orderOut(nil) }

        let headerValues = view.header.subviews.compactMap { ($0 as? ReplayTextView)?.accessibilityValue() as? String }
        XCTAssertTrue(headerValues.contains("March 2024"), "header missing title AXValue: \(headerValues)")
        XCTAssertTrue(headerValues.contains { $0.contains("Complete month") }, "header missing meta AXValue: \(headerValues)")

        let footerValues = view.footer.subviews.compactMap { ($0 as? ReplayTextView)?.accessibilityValue() as? String }
        XCTAssertTrue(footerValues.contains { $0.contains("Chapter 01 of") }, "footer missing caption AXValue: \(footerValues)")

        let chapter = try XCTUnwrap(view.chapterView)
        let chapterValues = chapter.subviews.compactMap { ($0 as? ReplayTextView)?.accessibilityValue() as? String }
        XCTAssertTrue(chapterValues.contains("Listening in March 2024"))
        let factValues = chapter.subviews.compactMap { ($0 as? ReplayFactView)?.accessibilityValue() as? String }
        XCTAssertFalse(factValues.isEmpty)

        // Check Insights chapter exposes evidence AXValue too.
        view.jumpToChapter(7)
        view.finishAnimations()
        let insightsChapter = try XCTUnwrap(view.chapterView)
        let evidence = try XCTUnwrap(insightsChapter.subviews.compactMap { $0 as? ReplayEvidenceView }.first)
        XCTAssertEqual(evidence.accessibilityValue() as? String, evidence.evidence)
    }

    func testLongNamesStayWrappedAndAccessible() throws {
        let (view, _) = makeReplay()
        view.jumpToChapter(2)
        view.finishAnimations()
        let chapter = try XCTUnwrap(view.chapterView)
        let name = SyntheticReplay.artistNames[0]
        let spotlight = try XCTUnwrap(chapter.subviews.compactMap { $0 as? ReplayTextView }.first { $0.text == name })
        XCTAssertLessThanOrEqual(spotlight.frame.maxX, chapter.bounds.width + 1)
        XCTAssertGreaterThan(spotlight.frame.height, 20)
        XCTAssertEqual(spotlight.toolTip, name)
        XCTAssertEqual(spotlight.accessibilityLabel(), name)
        let panel = try XCTUnwrap(chapter.subviews.compactMap { $0 as? ReplayRankPanel }.first)
        XCTAssertTrue(panel.accessibilityLabel()?.contains(name) ?? false)
        XCTAssertTrue(panel.toolTip?.contains(name) ?? false)
        XCTAssertLessThan(panel.frame.width, chapter.bounds.width * 0.62)
        XCTAssertGreaterThan(panel.frame.width, chapter.bounds.width * 0.5)

        // Track chapter shows the very long synthetic song title in full on the spotlight.
        view.jumpToChapter(3)
        view.finishAnimations()
        let trackChapter = try XCTUnwrap(view.chapterView)
        let trackName = SyntheticReplay.songNames[0]
        let trackSpotlight = try XCTUnwrap(trackChapter.subviews.compactMap { $0 as? ReplayTextView }.first { $0.text == trackName })
        XCTAssertLessThanOrEqual(trackSpotlight.frame.maxX, trackChapter.bounds.width + 1)
        XCTAssertLessThanOrEqual(trackSpotlight.frame.maxY, trackChapter.bounds.height + 1)
        XCTAssertEqual(trackSpotlight.toolTip, trackName)
    }

    func testLayoutAtMinimumAndReviewSizes() throws {
        // Expanded sidebar width at 900x660 (708) and 1140x854 (948), plus collapsed (844).
        let sizes = [
            NSSize(width: 708, height: 660),
            NSSize(width: 844, height: 660),
            NSSize(width: 900, height: 590),
            NSSize(width: 900, height: 660),
            NSSize(width: 948, height: 854),
            NSSize(width: 1140, height: 854)
        ]
        for size in sizes {
            let (view, window) = makeReplay(size: size)
            view.reduceMotionOverride = true
            XCTAssertEqual(view.frame.size, size)
            let header = view.header.frame
            let footer = view.footer.frame
            let stage = view.chapterView?.frame
            XCTAssertGreaterThanOrEqual(header.minX, 24)
            XCTAssertLessThanOrEqual(header.maxX, size.width - 24)
            XCTAssertLessThanOrEqual(footer.maxY, size.height)
            let stageRect = try XCTUnwrap(stage)
            XCTAssertGreaterThanOrEqual(stageRect.height, 390, "stage too short at \(size)")
            XCTAssertLessThanOrEqual(stageRect.maxY, footer.minY)
            XCTAssertLessThanOrEqual(stageRect.maxX, size.width)
            XCTAssertEqual(stageRect.width, header.width, accuracy: 0.5)

            // Every chapter fits inside the stage at every size.
            for index in 0..<view.chapterCount {
                view.jumpToChapter(index)
                view.finishAnimations()
                view.layoutSubtreeIfNeeded()
                let chapter = try XCTUnwrap(view.chapterView)
                let stageHeight = chapter.bounds.height
                let stageWidth = chapter.bounds.width
                XCTAssertGreaterThanOrEqual(stageHeight, 390)
                for sub in chapter.subviews where !sub.isHidden {
                    XCTAssertGreaterThanOrEqual(sub.frame.minX, -1, "chapter \(index) sub \(type(of: sub)) minX at \(size)")
                    XCTAssertLessThanOrEqual(sub.frame.maxX, stageWidth + 1.5, "chapter \(index) sub \(type(of: sub)) maxX at \(size)")
                    XCTAssertGreaterThanOrEqual(sub.frame.minY, -1, "chapter \(index) sub \(type(of: sub)) minY at \(size)")
                    XCTAssertLessThanOrEqual(sub.frame.maxY, stageHeight + 1.5, "chapter \(index) sub \(type(of: sub)) maxY \(sub.frame.maxY) > \(stageHeight) at \(size)")
                }
                // Right-hand panel or artwork uses the larger share of the stage.
                if let right = chapter.subviews.compactMap({ $0 as? ReplayPanelView }).first
                    ?? chapter.subviews.compactMap({ $0 as? ReplayArtworkView }).first {
                    XCTAssertGreaterThan(right.frame.width, stageWidth * 0.5)
                    XCTAssertEqual(right.frame.height, stageHeight, accuracy: 1)
                }
                if let timeline = chapter.timelineView {
                    XCTAssertEqual(timeline.frame, chapter.bounds)
                    XCTAssertEqual(timeline.accessibilityLabel(), "Top artists by month")
                    for button in timeline.subviews where !button.isHidden {
                        XCTAssertTrue(timeline.bounds.contains(button.frame))
                    }
                } else {
                    XCTAssertTrue(chapter.subviews.contains { $0 is ReplayTextView })
                }
            }
            window.orderOut(nil)
        }
    }

    func testHeaderChipsFitAtAllSizes() {
        for size in [NSSize(width: 708, height: 660), NSSize(width: 900, height: 590), NSSize(width: 1140, height: 854)] {
            let (view, window) = makeReplay(size: size)
            let chips = view.header.subviews.compactMap { $0 as? ReplayChipButton }
            XCTAssertEqual(chips.filter { $0.periodKey.hasPrefix("2024-") }.count, 12)
            XCTAssertEqual(chips.filter { $0.periodKey.count == 4 }.count, 2)
            for chip in chips {
                XCTAssertGreaterThan(chip.frame.width, 24)
                XCTAssertGreaterThanOrEqual(chip.frame.minX, 0)
                XCTAssertLessThanOrEqual(chip.frame.maxX, view.header.bounds.width + 0.5)
                XCTAssertLessThanOrEqual(chip.frame.maxY, view.header.bounds.height)
            }
            // Selecting the second year updates the month row.
            view.header.chip(for: "2023")?.performClick(nil)
            XCTAssertEqual(view.selectedPeriodKey, "2023")
            let monthChips = view.header.subviews.compactMap { $0 as? ReplayChipButton }.filter { $0.periodKey.contains("-") }
            XCTAssertTrue(monthChips.isEmpty)
            window.orderOut(nil)
        }
    }

    func testResizeReflowsWithoutRebuilding() throws {
        let (view, window) = makeReplay(size: NSSize(width: 900, height: 590))
        view.reduceMotionOverride = true
        view.jumpToChapter(2)
        view.finishAnimations()
        let smallStage = try XCTUnwrap(view.chapterView?.frame)
        let smallPanel = try XCTUnwrap(view.chapterView?.subviews.compactMap { $0 as? ReplayRankPanel }.first?.frame)

        window.setContentSize(NSSize(width: 1140, height: 854))
        view.frame = NSRect(x: 0, y: 0, width: 1140, height: 854)
        view.layoutSubtreeIfNeeded()
        view.finishAnimations()
        let largeStage = try XCTUnwrap(view.chapterView?.frame)
        let largePanel = try XCTUnwrap(view.chapterView?.subviews.compactMap { $0 as? ReplayRankPanel }.first?.frame)
        XCTAssertEqual(largeStage.width, 1052, accuracy: 1)
        XCTAssertGreaterThan(largeStage.height, smallStage.height + 100)
        XCTAssertGreaterThan(largePanel.width, smallPanel.width + 50)
        XCTAssertEqual(largePanel.height, largeStage.height, accuracy: 1)
        XCTAssertEqual(view.chapterIndex, 2)
        XCTAssertEqual(view.currentChapter?.kind, .artists)

        // Shrinking back to the minimum keeps everything inside the stage.
        window.setContentSize(NSSize(width: 900, height: 590))
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 590)
        view.layoutSubtreeIfNeeded()
        view.finishAnimations()
        let stage = try XCTUnwrap(view.chapterView?.frame)
        for sub in try XCTUnwrap(view.chapterView).subviews {
            XCTAssertLessThanOrEqual(sub.frame.maxX, stage.width + 1.5)
            XCTAssertLessThanOrEqual(sub.frame.maxY, stage.height + 1.5)
        }
        window.orderOut(nil)
    }

    func testReplayStaysContainedAndForwardsEscape() throws {
        let (view, window) = makeReplay(size: NSSize(width: 708, height: 660))
        defer { window.orderOut(nil) }
        XCTAssertTrue(view.clipsToBounds)
        XCTAssertEqual(view.layer?.masksToBounds, true)
        XCTAssertEqual(view.frame.size, NSSize(width: 708, height: 660))
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, NSSize(width: 708, height: 660))
        XCTAssertTrue(window.styleMask.contains(.fullScreen) == false)

        // Period shortcuts: Up/Down step periods, Home/End jump chapters, R restarts.
        view.jumpToChapter(4)
        XCTAssertEqual(view.chapterIndex, 4)
        view.keyDown(with: keyEvent(115, characters: "")) // Home
        XCTAssertEqual(view.chapterIndex, 0)
        view.keyDown(with: keyEvent(119, characters: "")) // End
        XCTAssertEqual(view.chapterIndex, view.chapterCount - 1)
        view.keyDown(with: keyEvent(15, characters: "r")) // R
        XCTAssertEqual(view.chapterIndex, 0)
        let beforePeriod = view.selectedPeriodKey
        view.keyDown(with: keyEvent(126, characters: "")) // Up -> older period
        XCTAssertNotEqual(view.selectedPeriodKey, beforePeriod)
        view.keyDown(with: keyEvent(125, characters: "")) // Down -> newer period
        XCTAssertEqual(view.selectedPeriodKey, beforePeriod)

        // Escape must bubble up to the window responder chain rather than being swallowed.
        final class SpyWindow: NSWindow {
            var gotEscape = false
            override func keyDown(with event: NSEvent) {
                if event.keyCode == 53 { gotEscape = true }
            }
        }
        let spy = SpyWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 708, height: 660)),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        spy.contentView = view
        spy.makeFirstResponder(view)
        view.keyDown(with: keyEvent(53, characters: "\u{1b}"))
        XCTAssertTrue(spy.gotEscape)
        spy.orderOut(nil)
    }

    private func bitmap(of view: NSView) -> Data? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    func testPeriodAndChapterChangesRepaintHeaderMetaAndFooterImmediately() throws {
        let (view, window) = makeReplay(initialPeriod: "2024-03")
        defer { window.orderOut(nil) }
        view.reduceMotionOverride = true
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()

        let headerTextViews = view.header.subviews.compactMap { $0 as? ReplayTextView }
        let headerTitle = try XCTUnwrap(headerTextViews.first { $0.text == "March 2024" })
        let headerMeta = try XCTUnwrap(headerTextViews.first { $0.text.contains("Complete month") })
        let footerCaption = try XCTUnwrap(
            view.footer.subviews.compactMap { $0 as? ReplayTextView }.first { $0.text.contains("Chapter 01 of") }
        )
        view.header.displayIfNeeded()
        view.footer.displayIfNeeded()
        XCTAssertFalse(headerTitle.needsDisplay)
        XCTAssertFalse(headerMeta.needsDisplay)
        XCTAssertFalse(footerCaption.needsDisplay)

        let beforeHeader = try XCTUnwrap(bitmap(of: view.header))
        let beforeFooter = try XCTUnwrap(bitmap(of: view.footer))
        let beforeCaption = footerCaption.text

        // Clicking the Oct month chip must immediately dirty and repaint the
        // title/meta views rather than leaving stale pixels until a full redraw.
        let octoberChip = try XCTUnwrap(view.header.chip(for: "2024-10"))
        octoberChip.performClick(nil)
        view.finishAnimations()
        XCTAssertEqual(view.selectedPeriodKey, "2024-10")
        XCTAssertEqual(view.header.displayedTitle, "October 2024")
        XCTAssertTrue(headerTitle.needsDisplay, "Title ReplayTextView must request display after text update")
        XCTAssertTrue(headerMeta.needsDisplay, "Meta ReplayTextView must request display after text update")
        XCTAssertEqual(headerTitle.text, "October 2024")
        XCTAssertTrue(headerMeta.text.contains("Complete month"))
        view.header.displayIfNeeded()
        let afterHeader = try XCTUnwrap(bitmap(of: view.header))
        XCTAssertNotEqual(beforeHeader, afterHeader, "Header must visually repaint after period change")

        XCTAssertTrue(footerCaption.needsDisplay, "Footer caption must request display after period change")
        XCTAssertNotEqual(footerCaption.text, beforeCaption)
        XCTAssertTrue(footerCaption.text.contains("Chapter 01 of"))
        view.footer.displayIfNeeded()
        let afterPeriodFooter = try XCTUnwrap(bitmap(of: view.footer))
        XCTAssertNotEqual(beforeFooter, afterPeriodFooter, "Footer must visually repaint after period change")

        // Advancing a chapter must repaint the footer chapter caption immediately.
        XCTAssertFalse(footerCaption.needsDisplay)
        view.nextChapter()
        view.finishAnimations()
        XCTAssertEqual(view.chapterIndex, 1)
        XCTAssertTrue(footerCaption.needsDisplay, "Footer caption must request display after chapter change")
        XCTAssertTrue(footerCaption.text.contains("Chapter 02 of"))
        XCTAssertNotEqual(footerCaption.text, beforeCaption)
        view.footer.displayIfNeeded()
        let afterFooter = try XCTUnwrap(bitmap(of: view.footer))
        XCTAssertNotEqual(afterPeriodFooter, afterFooter, "Footer must visually repaint after chapter advance")
    }

    func testPageTurnMotionSettlesCleanlyAndHonorsReduceMotion() throws {
        let (view, window) = makeReplay(size: NSSize(width: 900, height: 660))
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        view.reduceMotionOverride = false

        // Forward chapter: directional page turn plus the data draw; two pages are present mid-turn.
        view.nextChapter()
        XCTAssertEqual(view.chapterIndex, 1)
        let incoming = try XCTUnwrap(view.chapterView)
        XCTAssertEqual(incoming.revealProgress, 0)
        XCTAssertNotNil(incoming.layer?.animation(forKey: "replay.page.in"))
        let midTurn = view.subviews.compactMap { $0 as? ReplayChapterView }
        XCTAssertEqual(midTurn.count, 2)
        let outgoing = try XCTUnwrap(midTurn.first { $0 !== incoming })
        XCTAssertNotNil(outgoing.layer?.animation(forKey: "replay.page.out"))
        XCTAssertEqual(view.footer.progress.current, 1)

        // finishAnimations lands on the final frame with no lingering layer animations or stale pages.
        view.finishAnimations()
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.chapterView?.alphaValue, 1)
        XCTAssertTrue(view.chapterView?.layer?.animationKeys()?.isEmpty ?? true)
        let transform = try XCTUnwrap(view.chapterView?.layer?.transform)
        XCTAssertTrue(CATransform3DIsIdentity(transform))

        // Backward chapter reverses the page turn and settles the same way.
        view.previousChapter()
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertNotNil(view.chapterView?.layer?.animation(forKey: "replay.page.in"))
        view.finishAnimations()
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)

        // Progress marker movement settles at the target chapter.
        view.footer.progress.setCurrent(6, animated: true)
        XCTAssertEqual(view.footer.progress.current, 6)
        view.footer.settleProgress()
        view.finishAnimations()
        XCTAssertEqual(view.footer.progress.current, 6)

        // Period switch uses the calm vertical settle and leaves one page.
        view.selectPeriod("2024-03")
        XCTAssertEqual(view.chapterIndex, 0)
        XCTAssertNotNil(view.chapterView?.layer?.animation(forKey: "replay.page.in"))
        XCTAssertEqual(view.footer.progress.current, 0)
        view.finishAnimations()
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.story?.label, "March 2024")
        XCTAssertEqual(view.chapterView?.revealProgress, 1)

        // Reduce Motion: instant transition with final state immediately, no layer animation, no extra pages.
        view.reduceMotionOverride = true
        view.nextChapter()
        XCTAssertEqual(view.chapterIndex, 1)
        XCTAssertNil(view.chapterView?.layer?.animation(forKey: "replay.page.in"))
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.chapterView?.alphaValue, 1)
        XCTAssertEqual(view.footer.progress.current, 1)
        view.selectPeriod("2024-04")
        XCTAssertNil(view.chapterView?.layer?.animation(forKey: "replay.page.in"))
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
        XCTAssertEqual(view.story?.label, "April 2024")
    }

    func testPaletteAndDeckUseFixedDarkAppearance() throws {
        let (view, window) = makeReplay(initialPeriod: "2024", size: NSSize(width: 900, height: 660))
        defer { window.orderOut(nil) }
        view.reduceMotionOverride = true

        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        func resolved(_ color: NSColor, _ appearance: NSAppearance) -> NSColor {
            var output = color
            appearance.performAsCurrentDrawingAppearance {
                output = color.usingColorSpace(.sRGB) ?? color
            }
            return output
        }
        func brightness(_ color: NSColor) -> CGFloat {
            (color.redComponent * 0.299 + color.greenComponent * 0.587 + color.blueComponent * 0.114)
        }
        // Fixed dark palette: identical regardless of the queried appearance.
        let paperAqua = resolved(ReplayPalette.paper, lightAppearance)
        let paperDark = resolved(ReplayPalette.paper, darkAppearance)
        XCTAssertEqual(paperAqua, paperDark)
        XCTAssertLessThan(brightness(paperDark), 0.2)
        let inkAqua = resolved(ReplayPalette.ink, lightAppearance)
        let inkDark = resolved(ReplayPalette.ink, darkAppearance)
        XCTAssertEqual(inkAqua, inkDark)
        XCTAssertGreaterThan(brightness(inkDark), 0.8)
        let rampAqua = ReplayPalette.heatRamp.map { resolved($0, lightAppearance) }
        let rampDark = ReplayPalette.heatRamp.map { resolved($0, darkAppearance) }
        XCTAssertEqual(rampAqua.map(brightness), rampDark.map(brightness))
        XCTAssertEqual(brightness(resolved(ReplayPalette.iris, lightAppearance)),
                       brightness(resolved(ReplayPalette.iris, darkAppearance)), accuracy: 0.001)

        // Rendered deck stays dark even if a window is forced to Aqua.
        func paperPixel(_ appearance: NSAppearance) throws -> NSColor {
            window.appearance = appearance
            view.jumpToChapter(2)
            view.finishAnimations()
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try XCTUnwrap(rep.colorAt(x: 4, y: 4))
        }
        let aquaPixel = try paperPixel(lightAppearance)
        let darkPixel = try paperPixel(darkAppearance)
        XCTAssertLessThan(brightness(aquaPixel), 0.25)
        XCTAssertLessThan(brightness(darkPixel), 0.25)
        XCTAssertEqual(view.chapterIndex, 2)
        XCTAssertEqual(view.subviews.compactMap { $0 as? ReplayChapterView }.count, 1)
        XCTAssertEqual(view.chapterView?.revealProgress, 1)
    }

    // Writes synthetic preview PNGs when REPLAY_WRITE_PREVIEWS=1.
    #if AM_STATS_PREVIEWS
    func testRenderSyntheticPreviewsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["REPLAY_WRITE_PREVIEWS"] == "1" else {
            throw XCTSkip("Set REPLAY_WRITE_PREVIEWS=1 to render layout previews.")
        }
        let envDir = ProcessInfo.processInfo.environment["REPLAY_PREVIEW_DIR"]
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = envDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("analysis/local/replay-previews")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let configs: [(String, String, [Int])] = [
            ("708x660", "2024", Array(0..<9)),
            ("900x660", "2024", Array(0..<9)),
            ("1140x854", "2024", Array(0..<9)),
            ("708x660-month", "2024-11", Array(0..<8)),
            ("900x660-month", "2024-11", Array(0..<8)),
            ("1140x854-month", "2024-11", Array(0..<8))
        ]
        let appearances: [(NSAppearance.Name, String)] = [(.darkAqua, "-dark")]
        for (appearanceName, suffix) in appearances {
            for (baseLabel, periodKey, chapters) in configs {
                let label = baseLabel + suffix
                let size: NSSize
                if baseLabel.hasPrefix("1140") { size = NSSize(width: 1140, height: 854) }
                else if baseLabel.hasPrefix("708") { size = NSSize(width: 708, height: 660) }
                else { size = NSSize(width: 900, height: 660) }
                let (view, window) = makeReplay(initialPeriod: periodKey, size: size)
                view.reduceMotionOverride = true
                window.appearance = NSAppearance(named: appearanceName)
                view.selectPeriod(periodKey, animated: false)
                view.finishAnimations()
                for index in chapters {
                    view.jumpToChapter(index)
                    view.finishAnimations()
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
                    let name = String(format: "%@-%02d-%@.png", label, index + 1, view.currentChapter?.kind.rawValue ?? "chapter")
                    try data.write(to: directory.appendingPathComponent(name))
                }
                window.orderOut(nil)
            }
        }
        print("Synthetic previews written to \(directory.path)")
    }
    #endif

    @MainActor
    func testReplayPanelsShareClampedRevealProgress() {
        let panel = ReplayRecapPanel(tiles: [])
        XCTAssertEqual(panel.revealProgress, 1)
        panel.setRevealProgress(0.4)
        XCTAssertEqual(panel.revealProgress, 0.4, accuracy: 0.0001)
        panel.setRevealProgress(-1)
        XCTAssertEqual(panel.revealProgress, 0)
        panel.setRevealProgress(2)
        XCTAssertEqual(panel.revealProgress, 1)
    }
}
