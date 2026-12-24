import Foundation

// MARK: - Formatting

enum ReplayStoryFormat {
    static let fullMonthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]
    static let fullWeekdayNames = [
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"
    ]

    static func integer(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func duration(milliseconds: Int64) -> String {
        let raw = FormatSupport.formatDuration(milliseconds: max(0, milliseconds))
        guard let hIndex = raw.firstIndex(of: "h"),
              let hours = Int(raw[..<hIndex]), hours >= 1000 else {
            return raw
        }
        return "\(integer(hours))\(raw[hIndex...])"
    }

    static func duration(minutes: Int) -> String {
        FormatSupport.formatDuration(minutes: max(0, minutes))
    }

    static func percent(_ share: Double, precise: Bool = false) -> String {
        guard share.isFinite, share > 0 else { return "0%" }
        let clamped = min(1, share)
        if precise {
            return String(format: "%.1f%%", clamped * 100)
        }
        let whole = Int((clamped * 100).rounded())
        if whole == 0 { return "<1%" }
        return "\(whole)%"
    }

    /// Parse `YYYY` or `YYYY-MM` into validated components.
    static func parseKey(_ key: String) -> (year: Int, month: Int?)? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard let yearPart = parts.first, yearPart.count == 4, yearPart.allSatisfy(\.isNumber),
              let year = Int(yearPart) else { return nil }
        if parts.count == 1 { return (year, nil) }
        guard parts.count == 2, parts[1].count == 2, parts[1].allSatisfy(\.isNumber),
              let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        return (year, month)
    }

    static func periodLabel(for key: String) -> String {
        guard let parsed = parseKey(key) else { return key }
        if let month = parsed.month {
            return "\(fullMonthNames[month - 1]) \(parsed.year)"
        }
        return "\(parsed.year)"
    }

    static func monthShortName(_ month: Int) -> String {
        guard (1...12).contains(month) else { return "" }
        return CivilDate.monthNames[month - 1]
    }

    static func fullMonthName(_ month: Int) -> String {
        guard (1...12).contains(month) else { return "" }
        return fullMonthNames[month - 1]
    }

    static func dayLabel(_ iso: String, includeYear: Bool = true) -> String {
        guard let date = CivilDate.parseISO(iso) else { return iso }
        let weekday = CivilDate.weekdayNames[date.weekdayIndex]
        let base = "\(weekday), \(CivilDate.monthNames[date.month - 1]) \(date.day)"
        return includeYear ? "\(base), \(date.year)" : base
    }

    static func shortDate(_ iso: String) -> String {
        guard let date = CivilDate.parseISO(iso) else { return iso }
        return "\(CivilDate.monthNames[date.month - 1]) \(date.day)"
    }

    static func rangeLabel(firstISO: String, lastISO: String) -> String {
        guard let first = CivilDate.parseISO(firstISO), let last = CivilDate.parseISO(lastISO) else {
            return "\(firstISO) – \(lastISO)"
        }
        if first == last { return "\(first.monthDayYear)" }
        let start = first.year == last.year
            ? "\(CivilDate.monthNames[first.month - 1]) \(first.day)"
            : "\(CivilDate.monthNames[first.month - 1]) \(first.day), \(first.year)"
        let end = "\(CivilDate.monthNames[last.month - 1]) \(last.day), \(last.year)"
        return "\(start) – \(end)"
    }

    static func shortRange(firstISO: String, lastISO: String) -> String {
        guard let first = CivilDate.parseISO(firstISO), let last = CivilDate.parseISO(lastISO) else {
            return "\(firstISO) – \(lastISO)"
        }
        if first == last { return shortDate(firstISO) }
        if first.year == last.year {
            return "\(shortDate(firstISO)) – \(shortDate(lastISO))"
        }
        return "\(shortDate(firstISO)), \(first.year) – \(shortDate(lastISO)), \(last.year)"
    }
}

// MARK: - Period index

struct ReplayMonthOption: Equatable {
    let key: String
    let month: Int
    let shortName: String
    let fullName: String
}

struct ReplayYearOption: Equatable {
    let year: Int
    let yearKey: String?
    let months: [ReplayMonthOption]
}

struct ReplayPeriodIndex: Equatable {
    let years: [ReplayYearOption]
    let periodKeys: [String]
    let defaultKey: String?

    init(periods: [ReplayPeriod]) {
        var yearKeys: [Int: String] = [:]
        var monthKeys: [Int: [Int: String]] = [:]
        var keys: [String] = []
        for period in periods {
            guard let parsed = ReplayStoryFormat.parseKey(period.key) else { continue }
            keys.append(period.key)
            if let month = parsed.month {
                monthKeys[parsed.year, default: [:]][month] = period.key
            } else {
                yearKeys[parsed.year] = period.key
            }
        }
        let yearNumbers = Set(yearKeys.keys).union(monthKeys.keys).sorted()
        years = yearNumbers.map { year in
            let months = (monthKeys[year] ?? [:]).sorted { $0.key < $1.key }.map { month, key in
                ReplayMonthOption(
                    key: key,
                    month: month,
                    shortName: ReplayStoryFormat.monthShortName(month),
                    fullName: ReplayStoryFormat.fullMonthName(month)
                )
            }
            return ReplayYearOption(year: year, yearKey: yearKeys[year], months: months)
        }
        periodKeys = keys.sorted()
        defaultKey = years.last(where: { $0.yearKey != nil })?.yearKey ?? periodKeys.last
    }

    func resolveInitial(_ initialPeriod: String?) -> String? {
        if let initialPeriod, periodKeys.contains(initialPeriod) { return initialPeriod }
        return defaultKey
    }

    func year(for key: String) -> Int? {
        ReplayStoryFormat.parseKey(key)?.year
    }

    func option(forYear year: Int) -> ReplayYearOption? {
        years.first { $0.year == year }
    }

    /// Selecting a year chip opens its year period; when the archive has only
    /// months for that year, the latest month is used instead.
    func resolvedKey(forYear year: Int) -> String? {
        guard let option = option(forYear: year) else { return nil }
        return option.yearKey ?? option.months.last?.key
    }
}

// MARK: - Chapter models

struct ReplayMetric: Equatable {
    enum Value: Equatable {
        case duration(milliseconds: Int64)
        case count(Int)
    }

    let value: Value
    let caption: String
}

enum ReplayMetricFormat {
    static func finalText(for metric: ReplayMetric) -> String {
        switch metric.value {
        case .duration(let milliseconds):
            return ReplayStoryFormat.duration(milliseconds: milliseconds)
        case .count(let count):
            return ReplayStoryFormat.integer(max(0, count))
        }
    }

    /// Eased display value at a reveal progress in 0...1.
    static func text(for metric: ReplayMetric, progress: Double) -> String {
        let clamped = min(1, max(0, progress))
        if clamped >= 1 { return finalText(for: metric) }
        switch metric.value {
        case .duration(let milliseconds):
            let scaled = Int64((Double(max(0, milliseconds)) * clamped).rounded())
            return FormatSupport.formatDuration(milliseconds: scaled)
        case .count(let count):
            return ReplayStoryFormat.integer(Int((Double(max(0, count)) * clamped).rounded()))
        }
    }
}

struct ReplayFact: Equatable {
    let label: String
    let value: String
}

struct ReplayRankItem: Equatable {
    let rank: Int
    let name: String
    let milliseconds: Int64
    let plays: Int?
    let share: Double
    let albumContextMilliseconds: Int64?
    let unknownContextMilliseconds: Int64?

    init(
        rank: Int,
        name: String,
        milliseconds: Int64,
        plays: Int?,
        share: Double,
        albumContextMilliseconds: Int64? = nil,
        unknownContextMilliseconds: Int64? = nil
    ) {
        self.rank = rank
        self.name = name
        self.milliseconds = milliseconds
        self.plays = plays
        self.share = share
        self.albumContextMilliseconds = albumContextMilliseconds
        self.unknownContextMilliseconds = unknownContextMilliseconds
    }

    var durationText: String { ReplayStoryFormat.duration(milliseconds: milliseconds) }
    var playsText: String? {
        guard let plays else { return nil }
        return "\(ReplayStoryFormat.integer(plays)) \(plays == 1 ? "play" : "plays")"
    }
    /// All-context time is the existing `durationText`; album context stays
    /// optional so legacy data reads as unavailable rather than zero.
    var albumContextText: String? {
        albumContextMilliseconds.map { ReplayStoryFormat.duration(milliseconds: $0) }
    }
    var albumContextDisplayText: String {
        if let albumContextText { return "Album \(albumContextText)" }
        return "Album unavailable"
    }
    var albumContextAccessibilityText: String {
        if let albumContextText { return "album context \(albumContextText)" }
        return "album context unavailable"
    }
    var unknownContextDisplayText: String? {
        guard let unknownContextMilliseconds, unknownContextMilliseconds > 0 else { return nil }
        return "Unknown \(ReplayStoryFormat.duration(milliseconds: unknownContextMilliseconds))"
    }
    var unknownContextAccessibilityText: String? {
        guard let unknownContextMilliseconds, unknownContextMilliseconds > 0 else { return nil }
        return "unknown context \(ReplayStoryFormat.duration(milliseconds: unknownContextMilliseconds))"
    }
    var albumContextRowAccessibilityText: String {
        var parts = ["all contexts \(durationText)", albumContextAccessibilityText]
        if let unknown = unknownContextAccessibilityText { parts.append(unknown) }
        return parts.joined(separator: ", ")
    }
}

struct ReplayBucket: Equatable {
    let label: String
    let milliseconds: Int64
    let isPeak: Bool
}

struct ReplayGenreShare: Equatable {
    let name: String
    let milliseconds: Int64
    let shareOfTagged: Double
}

struct ReplayCalendarDay: Equatable {
    let date: String
    let milliseconds: Int64
    let plays: Int
}

struct ReplayCalendarData: Equatable {
    let days: [ReplayCalendarDay]
    let firstDay: String
    let lastDay: String
    let streakStart: String?
    let streakEnd: String?
}

struct ReplayOverview: Equatable {
    let metric: ReplayMetric
    let facts: [ReplayFact]
    let dailyValues: [Int64]
    let plays: Int
    let activeDays: Int
    let artistCount: Int
    let songCount: Int
    let albumCount: Int
    let genreCount: Int
}

struct ReplayRhythm: Equatable {
    let metric: ReplayMetric?
    let facts: [ReplayFact]
    let buckets: [ReplayBucket]
    let isYear: Bool
}

struct ReplayRanking: Equatable {
    let spotlightLabel: String
    let spotlightName: String
    let metric: ReplayMetric?
    let facts: [ReplayFact]
    let items: [ReplayRankItem]
    let showsPlays: Bool
    let emptyMessage: String

    static let albumContextNote = "Album context is recorded Container Type, not proof of user intent or exact Apple Replay equivalence. Album identities are title-based."
}

struct ReplayGenres: Equatable {
    let spotlightLabel: String
    let spotlightName: String
    let metric: ReplayMetric?
    let facts: [ReplayFact]
    let genres: [ReplayGenreShare]
    let taggedMilliseconds: Int64
    let coverage: Double
    let listingCount: Int
    let emptyMessage: String
}

struct ReplayCalendarInfo: Equatable {
    let metric: ReplayMetric
    let facts: [ReplayFact]
    let calendar: ReplayCalendarData?
    let emptyMessage: String
}

struct ReplayRecapTile: Equatable {
    let label: String
    let value: String
    let detail: String
}

struct ReplayInsightsBody: Equatable {
    let top: ListeningInsight
    let others: [ListeningInsight]
    let totalCount: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.totalCount == rhs.totalCount && lhs.top.id == rhs.top.id && lhs.others.map(\.id) == rhs.others.map(\.id)
    }
}

enum ReplayChapterKind: String, Equatable {
    case overview, rhythm, artists, tracks, albums, genres, calendar, insights, recap
}

enum ReplayChapterBody: Equatable {
    case overview(ReplayOverview)
    case rhythm(ReplayRhythm)
    case artists(ReplayRanking)
    case tracks(ReplayRanking)
    case albums(ReplayRanking)
    case genres(ReplayGenres)
    case calendar(ReplayCalendarInfo)
    case insights(ReplayInsightsBody)
    case recap(summary: String, tiles: [ReplayRecapTile])
}

struct ReplayChapter: Equatable {
    let kind: ReplayChapterKind
    let kicker: String
    let title: String
    let lede: String
    let body: ReplayChapterBody
}

struct ReplayStory: Equatable {
    let period: ReplayPeriod
    let label: String
    let spanText: String
    let statusText: String
    let chapters: [ReplayChapter]
}

// MARK: - Story builder

enum ReplayStoryBuilder {
    static let featuredRankCount = 8
    static let genreLegendCount = 6

    static func build(period: ReplayPeriod, insights: [ListeningInsight]) -> ReplayStory {
        let parsed = ReplayStoryFormat.parseKey(period.key)
        let isYear = parsed?.month == nil
        let label = ReplayStoryFormat.periodLabel(for: period.key)
        let span = ReplayStoryFormat.rangeLabel(firstISO: period.firstDay, lastISO: period.lastDay)
        let unit = isYear ? "year" : "month"
        let status = period.partial ? "Partial \(unit)" : "Complete \(unit)"

        let alive = validDays(period.daily)
        let periodInsights = sortedInsights(insights, periodKey: period.key)

        var chapters: [ReplayChapter] = []
        chapters.append(overviewChapter(period: period, isYear: isYear, label: label, days: alive))
        chapters.append(rhythmChapter(period: period, isYear: isYear, label: label, days: alive))
        chapters.append(rankingChapter(period: period, kind: .artists, days: alive))
        chapters.append(rankingChapter(period: period, kind: .tracks, days: alive))
        chapters.append(rankingChapter(period: period, kind: .albums, days: alive))
        chapters.append(genreChapter(period: period))
        chapters.append(calendarChapter(period: period, days: alive))
        if let top = periodInsights.first {
            let others = Array(periodInsights.dropFirst().prefix(2))
            chapters.append(ReplayChapter(
                kind: .insights,
                kicker: "Insight",
                title: top.title,
                lede: top.detail,
                body: .insights(ReplayInsightsBody(top: top, others: others, totalCount: periodInsights.count))
            ))
        }
        chapters.append(recapChapter(period: period, isYear: isYear, label: label, parsed: parsed, days: alive))
        return ReplayStory(period: period, label: label, spanText: span, statusText: status, chapters: chapters)
    }

    // MARK: Helpers

    private static func validDays(_ daily: [ReplayDay]) -> [ReplayDay] {
        daily.filter { CivilDate.parseISO($0.date) != nil }
            .sorted { $0.date == $1.date ? $0.milliseconds < $1.milliseconds : $0.date < $1.date }
    }

    private static func sortedInsights(_ insights: [ListeningInsight], periodKey: String) -> [ListeningInsight] {
        insights.enumerated()
            .filter { $0.element.period == periodKey }
            .sorted { lhs, rhs in
                if lhs.element.score != rhs.element.score { return lhs.element.score > rhs.element.score }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func sortedRanks(_ ranks: [ReplayRank]) -> [ReplayRank] {
        ranks.sorted { lhs, rhs in
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func share(_ milliseconds: Int64, of total: Int64) -> Double {
        guard total > 0, milliseconds > 0 else { return 0 }
        return min(1, Double(milliseconds) / Double(total))
    }

    private static func totalFor(period: ReplayPeriod, days: [ReplayDay]) -> Int64 {
        if period.milliseconds > 0 { return period.milliseconds }
        return days.reduce(0) { $0 + max(0, $1.milliseconds) }
    }

    private struct DayPeak {
        let day: ReplayDay
        let date: CivilDate
    }

    private static func peakDay(_ days: [ReplayDay]) -> DayPeak? {
        var best: DayPeak?
        for day in days {
            guard let date = CivilDate.parseISO(day.date) else { continue }
            if let current = best {
                if day.milliseconds > current.day.milliseconds { best = DayPeak(day: day, date: date) }
            } else {
                best = DayPeak(day: day, date: date)
            }
        }
        return best
    }

    static func mondayFirstWeekday(_ date: CivilDate) -> Int {
        (date.weekdayIndex + 3) % 7
    }

    private static func weekdayLeader(_ days: [ReplayDay]) -> String? {
        var totals = [Int64](repeating: 0, count: 7)
        for day in days {
            guard let date = CivilDate.parseISO(day.date) else { continue }
            totals[mondayFirstWeekday(date)] += max(0, day.milliseconds)
        }
        guard let best = totals.indices.max(by: { lhs, rhs in
            totals[lhs] == totals[rhs] ? lhs > rhs : totals[lhs] < totals[rhs]
        }), totals[best] > 0 else { return nil }
        return ReplayStoryFormat.fullWeekdayNames[best]
    }

    // MARK: Overview

    private static func overviewChapter(period: ReplayPeriod, isYear: Bool, label: String, days: [ReplayDay]) -> ReplayChapter {
        let totalMillis = totalFor(period: period, days: days)
        let plays = max(0, period.plays)
        let metric = ReplayMetric(
            value: .duration(milliseconds: totalMillis),
            caption: "\(ReplayStoryFormat.integer(plays)) \(plays == 1 ? "play" : "plays")"
        )
        let facts = [
            ReplayFact(label: "Active days", value: ReplayStoryFormat.integer(max(0, period.activeDays))),
            ReplayFact(label: "Artists", value: ReplayStoryFormat.integer(max(0, period.artistCount))),
            ReplayFact(label: "Tracks", value: ReplayStoryFormat.integer(max(0, period.songCount))),
            ReplayFact(label: "Genres listed", value: ReplayStoryFormat.integer(period.genres.count))
        ]
        let overview = ReplayOverview(
            metric: metric,
            facts: facts,
            dailyValues: days.map { max(0, $0.milliseconds) },
            plays: plays,
            activeDays: max(0, period.activeDays),
            artistCount: max(0, period.artistCount),
            songCount: max(0, period.songCount),
            albumCount: period.albums.count,
            genreCount: period.genres.count
        )
        let title = "Listening in \(label)"
        let lede = "Total listening time, plays and catalog size for \(label)."
        return ReplayChapter(kind: .overview, kicker: "Overview", title: title, lede: lede, body: .overview(overview))
    }

    // MARK: Rhythm

    private static func rhythmChapter(period: ReplayPeriod, isYear: Bool, label: String, days: [ReplayDay]) -> ReplayChapter {
        let totalMillis = totalFor(period: period, days: days)
        let peak = peakDay(days)
        let metric = peak.map {
            ReplayMetric(
                value: .duration(milliseconds: max(0, $0.day.milliseconds)),
                caption: "Peak day, \(ReplayStoryFormat.dayLabel($0.day.date, includeYear: false))"
            )
        }
        var facts: [ReplayFact] = []
        let activeDays = max(0, period.activeDays)
        if activeDays > 0, totalMillis > 0 {
            facts.append(ReplayFact(label: "Average per active day",
                                    value: ReplayStoryFormat.duration(milliseconds: totalMillis / Int64(activeDays))))
        } else {
            facts.append(ReplayFact(label: "Average per active day", value: "—"))
        }
        facts.append(ReplayFact(label: "Busiest weekday", value: weekdayLeader(days) ?? "—"))
        facts.append(ReplayFact(label: "Plays on peak day", value: peak.map { ReplayStoryFormat.integer(max(0, $0.day.plays)) } ?? "—"))

        var buckets: [ReplayBucket] = []
        if isYear {
            var totals = [Int64](repeating: 0, count: 12)
            for day in days {
                guard let date = CivilDate.parseISO(day.date), (1...12).contains(date.month) else { continue }
                totals[date.month - 1] += max(0, day.milliseconds)
            }
            let peakValue = totals.max() ?? 0
            var peakUsed = false
            for month in 0..<12 {
                let isPeak = !peakUsed && peakValue > 0 && totals[month] == peakValue
                if isPeak { peakUsed = true }
                buckets.append(ReplayBucket(label: CivilDate.monthNames[month], milliseconds: totals[month], isPeak: isPeak))
            }
        } else {
            let first = CivilDate.parseISO(period.firstDay)
            let last = CivilDate.parseISO(period.lastDay)
            let startDay = first?.dayNumber
            let endDay = last?.dayNumber
            if let startDay, let endDay, endDay >= startDay {
                let span = endDay - startDay + 1
                let count = max(1, (span + 6) / 7)
                var totals = [Int64](repeating: 0, count: count)
                for day in days {
                    guard let date = CivilDate.parseISO(day.date) else { continue }
                    let offset = date.dayNumber - startDay
                    guard offset >= 0, offset < span else { continue }
                    totals[offset / 7] += max(0, day.milliseconds)
                }
                let peakValue = totals.max() ?? 0
                var peakUsed = false
                for index in 0..<count {
                    let from = index * 7 + 1
                    let to = min(span, (index + 1) * 7)
                    let isPeak = !peakUsed && peakValue > 0 && totals[index] == peakValue
                    if isPeak { peakUsed = true }
                    buckets.append(ReplayBucket(label: from == to ? "\(from)" : "\(from)–\(to)", milliseconds: totals[index], isPeak: isPeak))
                }
            }
        }
        let rhythm = ReplayRhythm(metric: metric, facts: facts, buckets: buckets, isYear: isYear)
        let title = isYear ? "Month by month" : "Week by week"
        let lede = isYear ? "Listening time for each month of \(label)." : "Listening time for each week of \(label)."
        return ReplayChapter(kind: .rhythm, kicker: "Rhythm", title: title, lede: lede, body: .rhythm(rhythm))
    }

    // MARK: Rankings

    private static func rankingChapter(period: ReplayPeriod, kind: ReplayChapterKind, days: [ReplayDay]) -> ReplayChapter {
        let totalMillis = totalFor(period: period, days: days)
        let raw: [ReplayRank]
        let spotlightLabel: String
        let kicker: String
        let title: String
        let lede: String
        let emptyMessage: String
        let measureLabel: String?
        switch kind {
        case .artists:
            raw = period.artists
            spotlightLabel = "Most-played artist"
            kicker = "Artists"
            title = "Most-played artists"
            lede = period.artistCount > 0
                ? "Ranked by listening time across \(ReplayStoryFormat.integer(period.artistCount)) artists."
                : "Ranked by listening time."
            emptyMessage = "No artist detail for this period."
            measureLabel = nil
        case .tracks:
            raw = period.songs
            spotlightLabel = "Most-played track"
            kicker = "Tracks"
            title = "Most-played tracks"
            lede = period.songCount > 0
                ? "Ranked by listening time across \(ReplayStoryFormat.integer(period.songCount)) tracks."
                : "Ranked by listening time."
            emptyMessage = "No track detail for this period."
            measureLabel = nil
        default:
            raw = period.albums
            spotlightLabel = "Top album"
            kicker = "Albums"
            title = "Most-played albums"
            lede = "All-context Play Activity album time. Albums are matched by title."
            emptyMessage = "No album detail was recorded for this period."
            measureLabel = "All-context Play Activity time"
        }
        let sorted = sortedRanks(raw).filter { $0.milliseconds > 0 || $0.plays != nil || $0.name != "" }
        let showsPlays = kind != .albums
        let items = sorted.prefix(featuredRankCount).enumerated().map { index, item -> ReplayRankItem in
            let clean: (album: Int64?, unknown: Int64?)
            if kind == .albums {
                let sanitized = ReplayRank.sanitizedContexts(
                    milliseconds: item.milliseconds,
                    album: item.albumContextMilliseconds,
                    unknown: item.unknownContextMilliseconds
                )
                clean = (sanitized.album, sanitized.unknown)
            } else {
                clean = (nil, nil)
            }
            return ReplayRankItem(
                rank: index + 1,
                name: item.name,
                milliseconds: max(0, item.milliseconds),
                plays: kind == .albums ? nil : item.plays,
                // Album time comes from Play Activity, so dividing it by the
                // Daily Tracks period total (or by a truncated top list) would
                // be a misleading mixed-source share.
                share: kind == .albums ? 0 : share(item.milliseconds, of: totalMillis),
                albumContextMilliseconds: clean.album,
                unknownContextMilliseconds: clean.unknown
            )
        }
        let usesPlayActivityAlbums = kind == .albums
        var facts: [ReplayFact] = []
        var metric: ReplayMetric?
        var spotlightName = ""
        if let top = items.first {
            spotlightName = top.name
            metric = ReplayMetric(
                value: .duration(milliseconds: top.milliseconds),
                caption: usesPlayActivityAlbums
                    ? "All-context Play Activity album time"
                    : "\(ReplayStoryFormat.percent(top.share, precise: true)) of listening time"
            )
            let topShare = items.reduce(0.0) { $0 + $1.share }
            switch kind {
            case .artists:
                facts.append(ReplayFact(label: "Artists heard", value: ReplayStoryFormat.integer(max(0, period.artistCount))))
            case .tracks:
                facts.append(ReplayFact(label: "Tracks heard", value: ReplayStoryFormat.integer(max(0, period.songCount))))
            default:
                facts.append(ReplayFact(label: "Albums listed", value: ReplayStoryFormat.integer(sorted.count)))
                if let measureLabel {
                    facts.append(ReplayFact(label: "Album measure", value: measureLabel))
                }
                facts.append(ReplayFact(label: "Album identity", value: "Title-based"))
            }
            if !usesPlayActivityAlbums {
                facts.append(ReplayFact(label: "Top \(items.count) share", value: ReplayStoryFormat.percent(topShare)))
                facts.append(ReplayFact(label: "Plays", value: ReplayStoryFormat.integer(max(0, period.plays))))
            }
        } else {
            spotlightName = "Nothing listed"
        }
        let ranking = ReplayRanking(
            spotlightLabel: spotlightLabel,
            spotlightName: spotlightName,
            metric: metric,
            facts: facts,
            items: items,
            showsPlays: showsPlays,
            emptyMessage: emptyMessage
        )
        return ReplayChapter(kind: kind, kicker: kicker, title: title, lede: lede, body: .ranking(ranking, kind: kind))
    }

    // MARK: Genres

    private static func genreChapter(period: ReplayPeriod) -> ReplayChapter {
        let sorted = sortedRanks(period.genres)
        let listedSum = sorted.reduce(Int64(0)) { $0 + max(0, $1.milliseconds) }
        let tagged = period.genreMilliseconds > 0 ? period.genreMilliseconds : listedSum
        let totalMillis = max(0, period.milliseconds)
        let coverage = totalMillis > 0 && tagged > 0 ? min(1, Double(tagged) / Double(totalMillis)) : 0
        guard tagged > 0, !sorted.isEmpty else {
            let empty = ReplayGenres(
                spotlightLabel: "Top genre",
                spotlightName: "No genre detail",
                metric: nil,
                facts: [],
                genres: [],
                taggedMilliseconds: 0,
                coverage: 0,
                listingCount: sorted.count,
                emptyMessage: "Genre tags are not available for this period."
            )
            return ReplayChapter(kind: .genres, kicker: "Genres", title: "Genres you played",
                                 lede: "Genre tags are not available for this period.", body: .genres(empty))
        }
        let genres = sorted.prefix(genreLegendCount).map { item in
            ReplayGenreShare(
                name: item.name,
                milliseconds: max(0, item.milliseconds),
                shareOfTagged: share(item.milliseconds, of: tagged)
            )
        }
        let top = sorted[0]
        let topShare = share(top.milliseconds, of: tagged)
        let metric = ReplayMetric(
            value: .duration(milliseconds: max(0, top.milliseconds)),
            caption: "\(ReplayStoryFormat.percent(topShare, precise: true)) of tagged listening"
        )
        let facts = [
            ReplayFact(label: "Tagged time", value: ReplayStoryFormat.duration(milliseconds: tagged)),
            ReplayFact(label: "Coverage of listening", value: ReplayStoryFormat.percent(coverage)),
            ReplayFact(label: "Genres listed", value: ReplayStoryFormat.integer(sorted.count))
        ]
        let body = ReplayGenres(
            spotlightLabel: "Top genre",
            spotlightName: top.name,
            metric: metric,
            facts: facts,
            genres: genres,
            taggedMilliseconds: tagged,
            coverage: coverage,
            listingCount: sorted.count,
            emptyMessage: ""
        )
        let lede = "Tagged listening time across \(ReplayStoryFormat.integer(sorted.count)) \(sorted.count == 1 ? "genre" : "genres")."
        return ReplayChapter(kind: .genres, kicker: "Genres", title: "Genres you played", lede: lede, body: .genres(body))
    }

    // MARK: Calendar

    private static func calendarChapter(period: ReplayPeriod, days: [ReplayDay]) -> ReplayChapter {
        let first = CivilDate.parseISO(period.firstDay)
        let last = CivilDate.parseISO(period.lastDay)
        let calendarDays = days.compactMap { day -> ReplayCalendarDay? in
            guard let date = CivilDate.parseISO(day.date) else { return nil }
            if let first, let last, date.dayNumber < first.dayNumber || date.dayNumber > last.dayNumber { return nil }
            return ReplayCalendarDay(date: day.date, milliseconds: max(0, day.milliseconds), plays: max(0, day.plays))
        }
        let streakStart = period.streakStart.flatMap { CivilDate.parseISO($0) == nil ? nil : $0 }
        let streakEnd = period.streakEnd.flatMap { CivilDate.parseISO($0) == nil ? nil : $0 }
        let streakDays = max(0, period.streakDays)
        var caption = "Longest active streak"
        if streakDays > 0, let streakStart, let streakEnd {
            caption = "Longest run, \(ReplayStoryFormat.shortRange(firstISO: streakStart, lastISO: streakEnd))"
        } else if streakDays == 0 {
            caption = "No active streak recorded"
        }
        let metric = ReplayMetric(value: .count(streakDays), caption: caption)
        let peak = peakDay(days)
        let activeDays = max(0, period.activeDays)
        let facts = [
            ReplayFact(label: "Active days", value: ReplayStoryFormat.integer(activeDays)),
            ReplayFact(label: "Days with data", value: ReplayStoryFormat.integer(calendarDays.count)),
            ReplayFact(label: "Best day", value: peak.map {
                "\(ReplayStoryFormat.shortDate($0.day.date)), \(ReplayStoryFormat.duration(milliseconds: $0.day.milliseconds))"
            } ?? "—")
        ]
        let data: ReplayCalendarData? = {
            guard !calendarDays.isEmpty, let first, let last, last.dayNumber >= first.dayNumber else { return nil }
            return ReplayCalendarData(
                days: calendarDays,
                firstDay: first.isoString,
                lastDay: last.isoString,
                streakStart: streakDays > 0 ? streakStart : nil,
                streakEnd: streakDays > 0 ? streakEnd : nil
            )
        }()
        let body = ReplayCalendarInfo(
            metric: metric,
            facts: facts,
            calendar: data,
            emptyMessage: "No calendar detail for this period."
        )
        return ReplayChapter(kind: .calendar, kicker: "Calendar", title: "Listening days",
                             lede: calendarDays.isEmpty ? "Daily listening was not recorded for this period." : "Daily listening time for each day of the period.",
                             body: .calendar(body))
    }

    // MARK: Recap

    private static func recapChapter(period: ReplayPeriod, isYear: Bool, label: String, parsed: (year: Int, month: Int?)?, days: [ReplayDay]) -> ReplayChapter {
        let totalMillis = totalFor(period: period, days: days)
        let plays = max(0, period.plays)
        let artists = sortedRanks(period.artists).filter { $0.milliseconds > 0 }
        let songs = sortedRanks(period.songs).filter { $0.milliseconds > 0 }
        let albums = sortedRanks(period.albums).filter { $0.milliseconds > 0 }
        let genres = sortedRanks(period.genres).filter { $0.milliseconds > 0 }
        let listedGenreSum = period.genres.reduce(Int64(0)) { $0 + max(0, $1.milliseconds) }
        let tagged = period.genreMilliseconds > 0 ? period.genreMilliseconds : listedGenreSum
        let streakDays = max(0, period.streakDays)

        var sentences: [String] = []
        sentences.append("\(ReplayStoryFormat.duration(milliseconds: totalMillis)) across \(ReplayStoryFormat.integer(plays)) \(plays == 1 ? "play" : "plays"), on \(ReplayStoryFormat.integer(max(0, period.activeDays))) active \(period.activeDays == 1 ? "day" : "days").")
        if let top = artists.first {
            let extra = artists.count > 1 ? ", ahead of \(artists[1].name)" : ""
            sentences.append("\(top.name) was your most-played artist\(extra).")
        }
        if let top = songs.first {
            sentences.append("\(top.name) led your tracks.")
        }
        if let top = genres.first, tagged > 0 {
            sentences.append("\(top.name) shaped \(ReplayStoryFormat.percent(share(top.milliseconds, of: tagged))) of your tagged listening.")
        }
        if streakDays > 1, let start = period.streakStart, let end = period.streakEnd,
           CivilDate.parseISO(start) != nil, CivilDate.parseISO(end) != nil {
            let range = ReplayStoryFormat.shortRange(firstISO: start, lastISO: end)
                .replacingOccurrences(of: " ", with: "\u{00A0}")
                .replacingOccurrences(of: "\u{00A0}–\u{00A0}", with: " – ")
            sentences.append("Your longest streak ran for \(streakDays) days, \(range).")
        }
        let summary = sentences.joined(separator: " ")

        var tiles: [ReplayRecapTile] = []
        tiles.append(ReplayRecapTile(
            label: "Listening time",
            value: ReplayStoryFormat.duration(milliseconds: totalMillis),
            detail: "\(ReplayStoryFormat.integer(plays)) \(plays == 1 ? "play" : "plays")"
        ))
        if let top = artists.first {
            tiles.append(ReplayRecapTile(label: "Top artist", value: top.name, detail: ReplayStoryFormat.duration(milliseconds: top.milliseconds)))
        }
        if let top = songs.first {
            tiles.append(ReplayRecapTile(label: "Top track", value: top.name, detail: ReplayStoryFormat.duration(milliseconds: top.milliseconds)))
        }
        if let top = albums.first {
            tiles.append(ReplayRecapTile(label: "Top album", value: top.name, detail: ReplayStoryFormat.duration(milliseconds: top.milliseconds)))
        }
        if let top = genres.first, tagged > 0 {
            tiles.append(ReplayRecapTile(label: "Top genre", value: top.name, detail: "\(ReplayStoryFormat.percent(share(top.milliseconds, of: tagged))) of tagged time"))
        }
        let streakDetail: String
        if streakDays > 0, let start = period.streakStart, let end = period.streakEnd,
           CivilDate.parseISO(start) != nil, CivilDate.parseISO(end) != nil {
            streakDetail = ReplayStoryFormat.shortRange(firstISO: start, lastISO: end)
        } else {
            streakDetail = "\(ReplayStoryFormat.integer(max(0, period.activeDays))) active \(period.activeDays == 1 ? "day" : "days")"
        }
        tiles.append(ReplayRecapTile(label: "Longest streak", value: streakDays > 0 ? "\(streakDays) \(streakDays == 1 ? "day" : "days")" : "—", detail: streakDetail))

        let title = "\(label) in summary"
        return ReplayChapter(kind: .recap, kicker: "Recap", title: title, lede: summary, body: .recap(summary: summary, tiles: Array(tiles.prefix(6))))
    }
}

// MARK: - Convenience for chapter bodies

extension ReplayChapterBody {
    var ranking: ReplayRanking? {
        switch self {
        case .artists(let value), .tracks(let value), .albums(let value): return value
        default: return nil
        }
    }
}

// The ranking builder needs to preserve the ranking kind without another wrapper.
private extension ReplayChapterBody {
    static func ranking(_ ranking: ReplayRanking, kind: ReplayChapterKind) -> ReplayChapterBody {
        switch kind {
        case .artists: return .artists(ranking)
        case .tracks: return .tracks(ranking)
        default: return .albums(ranking)
        }
    }
}
