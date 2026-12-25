import Foundation

/// Pure, unit-testable builder for Home KPI row metrics, period-over-period
/// comparisons, and display-level genre alias normalization.
struct HomeSongScopeStats: Sendable, Equatable {
    var plays: Int
    var uniqueSongs: Int
}

enum HomeMetricsBuilder {
    /// Precomputes O(1) plays and unique-song counts for All Time, every year, and every month.
    static func buildSongScopeIndex(from archive: SongsArchive) -> [HomeSongScope: HomeSongScopeStats] {
        var index: [HomeSongScope: HomeSongScopeStats] = [:]
        var allPlays = 0
        var allUnique = 0
        for song in archive.songs {
            if song.totalPlays > 0 { allUnique += 1 }
            allPlays = SafeMath.saturatingAdd(allPlays, song.totalPlays)
            var seenYears = Set<Int>()
            for m in song.months where m.plays > 0 {
                let parts = m.month.split(separator: "-")
                guard parts.count == 2, let y = Int(parts[0]), let mo = Int(parts[1]) else { continue }
                let monthKey = HomeSongScope.month(y, mo)
                var ms = index[monthKey] ?? HomeSongScopeStats(plays: 0, uniqueSongs: 0)
                ms.plays = SafeMath.saturatingAdd(ms.plays, m.plays)
                ms.uniqueSongs += 1
                index[monthKey] = ms

                let yearKey = HomeSongScope.year(y)
                var ys = index[yearKey] ?? HomeSongScopeStats(plays: 0, uniqueSongs: 0)
                ys.plays = SafeMath.saturatingAdd(ys.plays, m.plays)
                if seenYears.insert(y).inserted {
                    ys.uniqueSongs += 1
                }
                index[yearKey] = ys
            }
        }
        index[.all] = HomeSongScopeStats(plays: allPlays, uniqueSongs: allUnique)
        return index
    }
    /// Merges equivalent genre display labels (e.g. "Hip-Hop" and "Hip-Hop/Rap")
    /// without altering the underlying export totals.
    static func normalizedGenreBreakdown(_ raw: [GenreStat], totalMilliseconds: Int64) -> [GenreStat] {
        func canonicalName(_ name: String) -> String {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch key {
            case "hip-hop", "hip hop", "hip-hop/rap", "rap/hip-hop":
                return "Hip-Hop/Rap"
            default:
                return name
            }
        }

        let denom = Double(max(totalMilliseconds, 1))
        var merged: [String: GenreStat] = [:]
        var tail: [GenreStat] = []

        for item in raw {
            if item.isOther || item.isUnknown {
                tail.append(item)
                continue
            }
            let name = canonicalName(item.name)
            let lookupKey = name.lowercased()
            if let existing = merged[lookupKey] {
                let sumMs = SafeMath.saturatingAdd(existing.milliseconds, item.milliseconds)
                let sumWinMs = SafeMath.saturatingAdd(existing.windowMilliseconds, item.windowMilliseconds)
                merged[lookupKey] = GenreStat(
                    index: existing.index,
                    key: existing.key,
                    name: name,
                    milliseconds: sumMs,
                    minutes: FormatSupport.roundedMinutes(milliseconds: sumMs),
                    share: Double(sumMs) / denom,
                    windowMilliseconds: sumWinMs,
                    windowMinutes: FormatSupport.roundedMinutes(milliseconds: sumWinMs),
                    shareOfWindowGenre: sumWinMs > 0 ? Double(sumMs) / Double(sumWinMs) : 0,
                    isOther: false,
                    isUnknown: false,
                    memberCount: existing.memberCount + item.memberCount
                )
            } else {
                merged[lookupKey] = GenreStat(
                    index: item.index,
                    key: item.key,
                    name: name,
                    milliseconds: item.milliseconds,
                    minutes: item.minutes,
                    share: Double(item.milliseconds) / denom,
                    windowMilliseconds: item.windowMilliseconds,
                    windowMinutes: item.windowMinutes,
                    shareOfWindowGenre: item.shareOfWindowGenre,
                    isOther: false,
                    isUnknown: false,
                    memberCount: item.memberCount
                )
            }
        }

        let sortedNamed = merged.values.sorted {
            if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
            return $0.name < $1.name
        }
        return sortedNamed + tail
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    static func formatGroupedDuration(milliseconds: Int64) -> String {
        let mins = FormatSupport.roundedMinutes(milliseconds: milliseconds)
        if milliseconds > 0 && mins == 0 { return "<1m" }
        let hours = mins / 60
        let rem = mins % 60
        if hours == 0 { return "\(rem)m" }
        let groupedHours = FormatSupport.groupedInteger(hours)
        if rem == 0 { return "\(groupedHours)h" }
        return "\(groupedHours)h \(rem)m"
    }

    static func makeDelta(current: Double, prior: Double, suffix: String = "") -> HomeMetricDelta? {
        guard prior > 0 else { return nil }
        let pct = ((current - prior) / prior) * 100.0
        let rounded = Int(pct.rounded())
        let direction: HomeMetricDelta.Direction = rounded > 0 ? .up : (rounded < 0 ? .down : .flat)
        let percentText = rounded > 0 ? "+\(rounded)%" : (rounded < 0 ? "−\(abs(rounded))%" : "0%")
        let text = suffix.isEmpty ? percentText : "\(percentText) \(suffix)"
        return HomeMetricDelta(text: text, direction: direction)
    }

    static func formatRate(_ value: Double, unit: String) -> String {
        if value >= 100 { return "\(FormatSupport.groupedInteger(Int(value.rounded()))) \(unit)" }
        if value >= 10 { return String(format: "%.0f %@", value, unit) }
        return String(format: "%.1f %@", value, unit)
    }

    static func build(
        store: DashboardStore,
        snapshot s: DashboardSnapshot,
        effectivePeriod: ListeningPeriod?,
        scope: HomeSongScope?,
        statsArchive: StatisticsArchive?,
        songsArchive: SongsArchive?,
        songScopeIndex: [HomeSongScope: HomeSongScopeStats]? = nil
    ) -> HomeMetricsData {
        let listeningValue = formatGroupedDuration(milliseconds: s.totalMilliseconds)
        let dailyAvg = formatGroupedDuration(milliseconds: Int64(s.dailyAverageMilliseconds.rounded()))
        let listeningFootnote = "\(dailyAvg) / day · \(FormatSupport.groupedInteger(s.activeDaysCount)) active \(s.activeDaysCount == 1 ? "day" : "days")"
        var listeningHelp = "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(FormatSupport.groupedInteger(s.dayCount)) days. Play Activity through \(store.endDate.isoString)."

        var listeningDelta: HomeMetricDelta?
        var artistsDelta: HomeMetricDelta?
        var playsDelta: HomeMetricDelta?
        var songsDelta: HomeMetricDelta?
        var priorKey: String?
        var priorDisplayLabel: String?
        var priorSuffix: String = ""
        var periodEndDayNumber: Int?
        var periodFullEndDayNumber: Int?

        if s.selectedArtistIndex == nil && !s.selectedArtistIsUnknown {
            if let period = effectivePeriod {
                let endCivil = CivilDate.fromDayNumber(period.days.upperBound)
                periodEndDayNumber = period.days.upperBound
                switch period.kind {
                case .month:
                    let py = period.startMonth == 1 ? period.startYear - 1 : period.startYear
                    let pm = period.startMonth == 1 ? 12 : period.startMonth - 1
                    let curMonthLen = daysInMonth(year: period.startYear, month: period.startMonth)
                    let prevMonthLen = daysInMonth(year: py, month: pm)
                    periodFullEndDayNumber = CivilDate(year: period.startYear, month: period.startMonth, day: curMonthLen).dayNumber
                    let isPartialMonth = endCivil.day < curMonthLen
                    // Compare equal elapsed days when current month is partial (e.g. Oct 1–25 vs Sep 1–25).
                    let compareEndDay = isPartialMonth ? min(endCivil.day, prevMonthLen) : prevMonthLen
                    let prevStart = CivilDate(year: py, month: pm, day: 1).dayNumber
                    let prevEnd = CivilDate(year: py, month: pm, day: compareEndDay).dayNumber
                    let canCompareDaily = prevStart >= store.allTimeStartDayNumber && prevEnd >= prevStart
                    if !isPartialMonth {
                        priorKey = String(format: "%04d-%02d", py, pm)
                    }
                    let shortLabel = CivilDate.monthNames[pm - 1]
                    priorDisplayLabel = isPartialMonth
                        ? "\(shortLabel) 1–\(compareEndDay), \(py)"
                        : "\(shortLabel) \(py)"
                    if canCompareDaily {
                        let prevEntries = store.entries(inDays: prevStart...prevEnd)
                        let prevMs = prevEntries.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
                        let suffix = isPartialMonth ? "vs \(shortLabel) 1–\(compareEndDay)" : "vs \(shortLabel)"
                        priorSuffix = suffix
                        listeningDelta = makeDelta(current: Double(s.totalMilliseconds), prior: Double(prevMs), suffix: suffix)
                        if listeningDelta != nil, let label = priorDisplayLabel {
                            listeningHelp += " Prior period: \(label) (\(formatGroupedDuration(milliseconds: prevMs)))."
                        }
                        var prevArtistSet = Set<Int>()
                        for entry in prevEntries where !store.artistIsUnknown[entry.artistIndex] && entry.milliseconds > 0 {
                            prevArtistSet.insert(entry.artistIndex)
                        }
                        artistsDelta = makeDelta(current: Double(s.uniqueArtistsCount), prior: Double(prevArtistSet.count), suffix: suffix)
                    }

                case .year:
                    let py = period.startYear - 1
                    let prevYearStart = CivilDate(year: py, month: 1, day: 1).dayNumber
                    let prevYearFullEnd = CivilDate(year: py, month: 12, day: 31).dayNumber
                    periodFullEndDayNumber = CivilDate(year: period.startYear, month: 12, day: 31).dayNumber
                    let isPartialYear = endCivil.month < 12 || endCivil.day < 31
                    let clampedDay = min(endCivil.day, daysInMonth(year: py, month: endCivil.month))
                    let prevEnd = isPartialYear
                        ? CivilDate(year: py, month: endCivil.month, day: clampedDay).dayNumber
                        : prevYearFullEnd
                    let canCompareDaily = prevYearStart >= store.allTimeStartDayNumber && prevEnd >= prevYearStart
                    if !isPartialYear {
                        priorKey = String(py)
                    }
                    priorDisplayLabel = isPartialYear ? "\(py) YTD" : String(py)
                    if canCompareDaily {
                        let prevEntries = store.entries(inDays: prevYearStart...prevEnd)
                        let prevMs = prevEntries.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
                        let suffix = isPartialYear ? "vs \(py) YTD" : "vs \(py)"
                        priorSuffix = suffix
                        listeningDelta = makeDelta(current: Double(s.totalMilliseconds), prior: Double(prevMs), suffix: suffix)
                        if listeningDelta != nil, let label = priorDisplayLabel {
                            listeningHelp += " Prior period: \(label) (\(formatGroupedDuration(milliseconds: prevMs)))."
                        }
                        var prevArtistSet = Set<Int>()
                        for entry in prevEntries where !store.artistIsUnknown[entry.artistIndex] && entry.milliseconds > 0 {
                            prevArtistSet.insert(entry.artistIndex)
                        }
                        artistsDelta = makeDelta(current: Double(s.uniqueArtistsCount), prior: Double(prevArtistSet.count), suffix: suffix)
                    }

                case .era:
                    break
                }
            } else if store.period == nil && s.range != .allTime {
                let length = store.windowDayCount(for: s.range)
                priorDisplayLabel = "prior \(length)d"
                if let eqScope = EqualWindow.Scope(range: s.range, customDayCount: s.customDayCount) {
                    let earliestNeeded = store.endDayNumber - (2 * length) + 1
                    var dayTotals: [Int: Int64] = [:]
                    var priorArtistSet = Set<Int>()
                    let priorEnd = store.endDayNumber - length
                    for entry in store.entries where entry.daysAgo >= 0 {
                        let dayNum = store.endDayNumber - entry.daysAgo
                        guard dayNum >= earliestNeeded, dayNum <= store.endDayNumber, entry.milliseconds > 0 else { continue }
                        dayTotals[dayNum] = SafeMath.saturatingAdd(dayTotals[dayNum] ?? 0, entry.milliseconds)
                        if dayNum <= priorEnd && !store.artistIsUnknown[entry.artistIndex] {
                            priorArtistSet.insert(entry.artistIndex)
                        }
                    }
                    let observations = dayTotals.compactMap { dayNum, ms in
                        EqualWindow.Observation(dayNumber: dayNum, milliseconds: ms, isPartial: false)
                    }
                    if let window = EqualWindow(scope: eqScope, endingOn: store.endDayNumber, observations: observations),
                       let comp = window.comparison,
                       !comp.hasZeroDenominator,
                       !comp.currentIsPartial {
                        priorSuffix = "vs prior \(length)d"
                        listeningDelta = makeDelta(
                            current: Double(comp.currentMilliseconds),
                            prior: Double(comp.priorMilliseconds),
                            suffix: "vs prior \(length)d"
                        )
                        artistsDelta = makeDelta(
                            current: Double(s.uniqueArtistsCount),
                            prior: Double(priorArtistSet.count),
                            suffix: "vs prior \(length)d"
                        )
                    }
                }
            }
        }

        let playsValue: String
        let playsFootnote: String
        let playsAvailable: Bool
        var playsHelp: String
        let songsValue: String
        let songsFootnote: String
        let songsAvailable: Bool
        var songsHelp: String

        if let scope {
            let statsKey: String
            switch scope {
            case .all: statsKey = "all"
            case .year(let y): statsKey = String(y)
            case .month(let y, let m): statsKey = String(format: "%04d-%02d", y, m)
            }
            var resolvedPlaysCount: Int?
            var resolvedPlaysThrough: String?
            var resolvedPlaysDays: Int?
            let priorScopeKey: HomeSongScope? = {
                switch scope {
                case .all: return nil
                case .year(let y): return .year(y - 1)
                case .month(let y, let m): return m == 1 ? .year(y - 1) : .month(y, m - 1)
                }
            }()
            let resolvedPriorScope: HomeSongScope? = {
                guard let priorKey else { return nil }
                if priorKey.count == 4, let y = Int(priorKey) { return .year(y) }
                let parts = priorKey.split(separator: "-")
                if parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]) { return .month(y, m) }
                return priorScopeKey
            }()
            let cachedScopeStats = songScopeIndex?[scope]
            let cachedPriorStats = resolvedPriorScope.flatMap { songScopeIndex?[$0] }

            if let statsPeriod = statsArchive?.periods.first(where: { $0.key == statsKey }) {
                resolvedPlaysCount = statsPeriod.plays
                resolvedPlaysThrough = statsArchive?.through
                if let first = CivilDate.parseISO(statsPeriod.firstDay),
                   let last = CivilDate.parseISO(statsPeriod.lastDay),
                   last.dayNumber >= first.dayNumber {
                    resolvedPlaysDays = last.dayNumber - first.dayNumber + 1
                }
                playsValue = FormatSupport.groupedInteger(statsPeriod.plays)
                playsAvailable = true
                let throughNote = (resolvedPlaysThrough.map { $0 < s.endDateISO ? " (through \(CivilDate.parseISO($0)?.monthDayYear ?? $0))" : "" }) ?? ""
                playsHelp = "Total plays from Daily Tracks for \(statsKey == "all" ? "All Time" : statsKey)\(throughNote). Click to open Statistics."
            } else if let archive = songsArchive {
                let totalPlays: Int
                if let cached = cachedScopeStats {
                    totalPlays = cached.plays
                } else {
                    let prefix = scope.prefix
                    totalPlays = archive.songs.reduce(0) { sum, song in
                        let count = prefix.isEmpty ? song.totalPlays : song.months.reduce(0) {
                            $0 + ($1.month.hasPrefix(prefix) ? $1.plays : 0)
                        }
                        return sum + count
                    }
                }
                resolvedPlaysCount = totalPlays
                resolvedPlaysThrough = archive.through
                playsValue = FormatSupport.groupedInteger(totalPlays)
                playsAvailable = true
                let throughNote = archive.through < s.endDateISO
                    ? " (through \(CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through))"
                    : ""
                playsHelp = "Sum of song plays from Daily Tracks\(throughNote). Click to open Songs."
            } else {
                playsValue = "—"
                playsAvailable = false
                playsHelp = "Accurate play counts are unavailable for this snapshot."
            }

            if let count = resolvedPlaysCount {
                if let days = resolvedPlaysDays, days > 0 {
                    playsFootnote = formatRate(Double(count) / Double(days), unit: "/ day")
                } else if let through = resolvedPlaysThrough,
                          let throughCivil = CivilDate.parseISO(through),
                          throughCivil.dayNumber >= s.windowStartDayNumber {
                    let coveredDays = min(throughCivil.dayNumber, s.endDayNumber) - s.windowStartDayNumber + 1
                    playsFootnote = coveredDays > 0
                        ? formatRate(Double(count) / Double(coveredDays), unit: "/ day")
                        : "Open breakdown"
                } else {
                    playsFootnote = "Open breakdown"
                }

                let monthlyArchiveComplete: Bool = {
                    guard let fullEnd = periodFullEndDayNumber,
                          let through = resolvedPlaysThrough.flatMap(CivilDate.parseISO) else { return false }
                    return (periodEndDayNumber ?? 0) >= fullEnd && through.dayNumber >= fullEnd
                }()
                if monthlyArchiveComplete, let priorKey {
                    let priorPlays: Int?
                    if let prevStats = statsArchive?.periods.first(where: { $0.key == priorKey }) {
                        priorPlays = prevStats.plays
                    } else if let cached = cachedPriorStats, cached.plays > 0 {
                        priorPlays = cached.plays
                    } else if let archive = songsArchive, songScopeIndex == nil {
                        let sum = archive.songs.reduce(0) { total, song in
                            total + song.months.reduce(0) { $0 + ($1.month.hasPrefix(priorKey) ? $1.plays : 0) }
                        }
                        priorPlays = sum > 0 ? sum : nil
                    } else {
                        priorPlays = nil
                    }
                    if let priorPlays {
                        playsDelta = makeDelta(current: Double(count), prior: Double(priorPlays), suffix: priorSuffix)
                        if let priorDisplayLabel, playsDelta != nil {
                            playsHelp += " Compared to \(priorDisplayLabel) (\(FormatSupport.groupedInteger(priorPlays)))."
                        }
                    }
                }
            } else {
                playsFootnote = "Not in snapshot"
            }

            if let archive = songsArchive {
                let uniqueCount: Int
                if let cached = cachedScopeStats {
                    uniqueCount = cached.uniqueSongs
                } else {
                    let prefix = scope.prefix
                    uniqueCount = archive.songs.reduce(0) { sum, song in
                        let played = prefix.isEmpty ? song.totalPlays > 0 : song.months.contains {
                            $0.month.hasPrefix(prefix) && $0.plays > 0
                        }
                        return sum + (played ? 1 : 0)
                    }
                }
                songsValue = FormatSupport.groupedInteger(uniqueCount)
                songsAvailable = true
                let throughNote = archive.through < s.endDateISO
                    ? " (through \(CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through))"
                    : ""
                let scopeNote = scope == .all ? "" : " (opens All-Time catalog)"
                songsHelp = "Unique songs played in this period from Daily Tracks\(throughNote). Click to browse Songs\(scopeNote)."
                if uniqueCount > 0, let plays = resolvedPlaysCount {
                    songsFootnote = formatRate(Double(plays) / Double(uniqueCount), unit: "plays / song")
                } else {
                    songsFootnote = "Open songs"
                }

                let songsArchiveComplete: Bool = {
                    guard let fullEnd = periodFullEndDayNumber,
                          let through = CivilDate.parseISO(archive.through) else { return false }
                    return (periodEndDayNumber ?? 0) >= fullEnd && through.dayNumber >= fullEnd
                }()
                if songsArchiveComplete, let priorKey {
                    let priorUnique: Int
                    if let cached = cachedPriorStats {
                        priorUnique = cached.uniqueSongs
                    } else if songScopeIndex == nil {
                        priorUnique = archive.songs.reduce(0) { sum, song in
                            let played = song.months.contains { $0.month.hasPrefix(priorKey) && $0.plays > 0 }
                            return sum + (played ? 1 : 0)
                        }
                    } else {
                        priorUnique = 0
                    }
                    if priorUnique > 0 {
                        songsDelta = makeDelta(current: Double(uniqueCount), prior: Double(priorUnique), suffix: priorSuffix)
                        if let priorDisplayLabel, songsDelta != nil {
                            songsHelp += " Compared to \(priorDisplayLabel) (\(FormatSupport.groupedInteger(priorUnique)))."
                        }
                    }
                }
            } else {
                songsValue = "—"
                songsAvailable = false
                songsFootnote = "Not in snapshot"
                songsHelp = "Unique song counts are unavailable for this snapshot."
            }
        } else {
            let reason = s.selectedArtist != nil ? "Unfiltered only" : "All, year, or month"
            playsValue = "—"
            playsAvailable = false
            playsFootnote = reason
            playsHelp = "Scoped play counts are only available for unfiltered All Time, calendar years, and calendar months."
            songsValue = "—"
            songsAvailable = false
            songsFootnote = reason
            songsHelp = "Scoped unique song counts are only available for unfiltered All Time, calendar years, and calendar months."
        }

        let artistsFootnote: String = {
            if s.selectedArtistIsUnknown { return "Unassigned bucket" }
            if let genre = s.selectedArtistGenre, let rank = s.selectedArtistRank {
                return "\(genre) · #\(rank)"
            }
            return "\(FormatSupport.groupedInteger(s.windowGenreCount)) \(s.windowGenreCount == 1 ? "genre" : "genres")"
        }()
        let artistScopeNote = (effectivePeriod != nil || s.range != .allTime) ? " (opens All-Time catalog)" : ""
        var artistsHelp = "Unique credited artists in this period. Click to browse Artists\(artistScopeNote)."
        if let priorDisplayLabel, artistsDelta != nil {
            artistsHelp += " Compared to \(priorDisplayLabel)."
        }

        return HomeMetricsData(
            listeningTime: listeningValue,
            listeningFootnote: listeningFootnote,
            listeningDelta: listeningDelta,
            listeningHelp: listeningHelp,
            totalPlays: playsValue,
            playsFootnote: playsFootnote,
            playsDelta: playsDelta,
            playsAvailable: playsAvailable,
            playsHelp: playsHelp,
            uniqueArtists: FormatSupport.groupedInteger(s.uniqueArtistsCount),
            artistsFootnote: artistsFootnote,
            artistsDelta: artistsDelta,
            artistsHelp: artistsHelp,
            uniqueSongs: songsValue,
            songsFootnote: songsFootnote,
            songsDelta: songsDelta,
            songsAvailable: songsAvailable,
            songsHelp: songsHelp,
            activeArtistFilter: s.selectedArtist
        )
    }
}
