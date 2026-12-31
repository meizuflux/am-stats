import Foundation

struct HomeSongScopeStats: Sendable, Equatable {
    var plays: Int
    var uniqueSongs: Int
}

enum HomeMetricsBuilder {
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
    static func canonicalGenreName(_ name: String) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "hip-hop", "hip hop", "hip-hop/rap", "rap/hip-hop", "rap":
            return "Hip-Hop/Rap"
        default:
            return name
        }
    }

    static func normalizedGenreBreakdown(_ raw: [GenreStat], totalMilliseconds: Int64) -> [GenreStat] {
        let denom = Double(max(totalMilliseconds, 1))
        var merged: [String: GenreStat] = [:]
        var tail: [GenreStat] = []

        for item in raw {
            if item.isOther || item.isUnknown {
                tail.append(item)
                continue
            }
            let name = canonicalGenreName(item.name)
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
        songsArchive: SongsArchive?,
        songScopeIndex: [HomeSongScope: HomeSongScopeStats]? = nil,
        database: HomeDatabaseState? = nil,
        request: HomeDatabaseRequest? = nil
    ) -> HomeMetricsData {
        let listeningValue = formatGroupedDuration(milliseconds: s.totalMilliseconds)
        let dailyAvg = formatGroupedDuration(milliseconds: Int64(exactly: s.dailyAverageMilliseconds.rounded()) ?? Int64.max)
        let listeningFootnote = "\(dailyAvg) / day · \(FormatSupport.groupedInteger(s.activeDaysCount)) active \(s.activeDaysCount == 1 ? "day" : "days")"
        var listeningHelp = "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(FormatSupport.groupedInteger(s.dayCount)) days. Play Activity through \(store.endDate.isoString)."

        var listeningDelta: HomeMetricDelta?
        var artistsDelta: HomeMetricDelta?
        var playsDelta: HomeMetricDelta?
        var songsDelta: HomeMetricDelta?
        // Use the same inclusive comparison bounds for the scoped index fallback.
        let context = database?.request ?? request ?? HomeDatabaseRequest.scoped(
            store: store, snapshot: s, effectivePeriod: effectivePeriod, sourcePath: store.sourcePath ?? "")
        let priorDisplayLabel = context?.priorLabel
        let priorSuffix = context?.priorSuffix ?? ""
        var priorScope: HomeSongScope?
        if database == nil, let context, context.matches(s, sourcePath: store.sourcePath ?? ""),
           let previous = context.priorQuery,
           let first = CivilDate.parseISO(previous.startDate),
           let last = CivilDate.parseISO(previous.endDate), last.dayNumber < s.windowStartDayNumber {
            let rows = store.entries(inDays: first.dayNumber...last.dayNumber)
            var previousTime: Int64 = 0
            var previousArtists = Set<Int>()
            for row in rows where row.milliseconds > 0 {
                if let selected = s.selectedArtistIndex, row.artistIndex != selected { continue }
                previousTime = SafeMath.saturatingAdd(previousTime, row.milliseconds)
                if !store.artistIsUnknown[row.artistIndex] { previousArtists.insert(row.artistIndex) }
            }
            listeningDelta = makeDelta(current: Double(s.totalMilliseconds), prior: Double(previousTime), suffix: priorSuffix)
            artistsDelta = makeDelta(current: Double(s.uniqueArtistsCount), prior: Double(previousArtists.count), suffix: priorSuffix)
            if listeningDelta != nil, let label = priorDisplayLabel {
                listeningHelp += " Prior period: \(label) (\(formatGroupedDuration(milliseconds: previousTime)))."
            }
            // Monthly archives cannot represent partial comparison windows.
            let next = CivilDate.fromDayNumber(s.endDayNumber + 1)
            let afterPrior = CivilDate.fromDayNumber(last.dayNumber + 1)
            if first.day == 1, next.day == 1, afterPrior.day == 1 {
                switch scope {
                case .month where first.year == last.year && first.month == last.month:
                    priorScope = .month(first.year, first.month)
                case .year where first.month == 1 && last.month == 12 && first.year == last.year:
                    priorScope = .year(first.year)
                default: break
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

        let startISO = CivilDate.fromDayNumber(s.windowStartDayNumber).isoString
        let endISO = CivilDate.fromDayNumber(s.endDayNumber).isoString
        if let scope, database == nil, s.selectedArtistIndex == nil, !s.selectedArtistIsUnknown,
           scope != .all || (s.windowStartDayNumber == store.allTimeStartDayNumber && s.endDayNumber == store.endDayNumber) {
            let songsArchive = songsArchive.flatMap { archive -> SongsArchive? in
                guard let through = archive.through else { return nil }
                return through >= startISO && through <= store.endDate.isoString ? archive : nil
            }
            let statsKey: String
            switch scope {
            case .all: statsKey = "all"
            case .year(let y): statsKey = String(y)
            case .month(let y, let m): statsKey = String(format: "%04d-%02d", y, m)
            }
            var resolvedPlaysCount: Int?
            var resolvedPlaysThrough: String?
            var resolvedPlaysDays: Int?
            var resolvedPlaysFromSongsArchive = false
            let priorKey = priorScope?.prefix
            let cachedScopeStats = songScopeIndex?[scope]
            let cachedPriorStats = priorScope.flatMap { songScopeIndex?[$0] }

            if let archive = songsArchive {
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
                resolvedPlaysFromSongsArchive = true
                playsValue = FormatSupport.groupedInteger(totalPlays)
                playsAvailable = true
                let throughNote = archive.through.flatMap { through in
                    through < endISO ? " (through \(CivilDate.parseISO(through)?.monthDayYear ?? through))" : nil
                } ?? ""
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
                    guard let through = resolvedPlaysThrough.flatMap(CivilDate.parseISO) else { return false }
                    return through.dayNumber >= s.endDayNumber
                }()
                if monthlyArchiveComplete, let priorKey {
                    let priorPlays: Int?
                    if let cached = cachedPriorStats, cached.plays > 0 {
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
                let throughNote = archive.through.flatMap { through in
                    through < endISO ? " (through \(CivilDate.parseISO(through)?.monthDayYear ?? through))" : nil
                } ?? ""
                let scopeNote = scope == .all ? "" : " (opens All-Time catalog)"
                songsHelp = "Unique songs played in this period from Daily Tracks\(throughNote). Click to browse Songs\(scopeNote)."
                if let ratio = HomeCoveragePolicy.playsPerSong(
                    plays: resolvedPlaysCount.map(Int64.init), songs: uniqueCount,
                    numerator: resolvedPlaysFromSongsArchive ? .songsArchive : .statsArchive,
                    denominator: .songsArchive
                ) {
                    songsFootnote = formatRate(ratio, unit: "plays / song")
                } else {
                    songsFootnote = "Open songs"
                }

                let songsArchiveComplete: Bool = {
                    guard let through = archive.through.flatMap(CivilDate.parseISO) else { return false }
                    return through.dayNumber >= s.endDayNumber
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

        if let database {
            let current = database.current
            let prior = database.prior
            let policy = database.coveragePolicy
            let priorActivity = policy.activity.prior
            let activeDays = current.dailyActivity.filter { ($0.milliseconds ?? 0) > 0 }.count

            func coverageNote(_ coverage: ListeningMetricCoverage) -> String {
                switch coverage {
                case .full: return ""
                case .partial: return " Partial coverage."
                case .none: return " Outside reported coverage."
                }
            }

            let dbListening: String
            let dbListeningFoot: String
            let dbListeningDelta: HomeMetricDelta?
            var dbListeningHelp: String
            if let ms = current.durationMilliseconds, let average = policy.activity.dailyAverage(ms) {
                dbListening = formatGroupedDuration(milliseconds: ms)
                let avgMs = Int64(exactly: average.rounded()) ?? Int64.max
                // Coverage detail lives in the tooltip; the footnote only calls out
                // export bounds that materially cut the window. Quiet days inside the
                // bounds are not missing coverage.
                let windowDays = current.dailyActivity.count
                let trackedNote: String = {
                    guard windowDays > 0, current.activityCoverage == .partial else { return "" }
                    let coveredDays = current.coverage.activityDayCount(in: current.query)
                    guard coveredDays > 0, Double(coveredDays) < 0.9 * Double(windowDays) else { return "" }
                    return " · \(FormatSupport.groupedInteger(coveredDays)) of \(FormatSupport.groupedInteger(windowDays)) days tracked"
                }()
                dbListeningFoot = "\(formatGroupedDuration(milliseconds: avgMs)) / day · \(FormatSupport.groupedInteger(activeDays)) active \(activeDays == 1 ? "day" : "days")\(trackedNote)"
                dbListeningDelta = database.delta(
                    current: ms,
                    prior: prior?.durationMilliseconds,
                    coverage: policy.activity.current,
                    priorCoverage: priorActivity
                )
                let gapNote = policy.activity.hasUnverifiedGaps ? " Includes unverified internal gaps." : ""
                dbListeningHelp = "\(FormatSupport.formatMinutes(milliseconds: ms)) across \(policy.activity.coveredDays) observed days from the private listening database. Play Activity coverage.\(coverageNote(policy.activity.current))\(gapNote)"
                if let delta = dbListeningDelta, let label = database.priorLabel, let priorMs = prior?.durationMilliseconds {
                    dbListeningHelp += " Compared to \(label) (\(formatGroupedDuration(milliseconds: priorMs))), \(delta.text)."
                }
            } else {
                dbListening = "—"
                dbListeningFoot = "Outside reported coverage"
                dbListeningDelta = nil
                dbListeningHelp = "Play Activity coverage is unavailable for this range."
            }

            let dbPlays: String
            let dbPlaysFoot: String
            let dbPlaysDelta: HomeMetricDelta?
            let dbPlaysAvailable: Bool
            var dbPlaysHelp: String
            if let plays = current.plays, let average = policy.dailyTracks.dailyAverage(plays) {
                dbPlays = FormatSupport.groupedInteger(Int(clamping: plays))
                let sparse = current.playsCoverageIsSparse
                if current.playsCoverPartOfWindow {
                    // Plays end earlier than listening time: say how much of the window they cover.
                    var note = "\(FormatSupport.groupedInteger(current.playsCoveredDayCount)) of \(FormatSupport.groupedInteger(current.windowDayCount)) days"
                    if let through = current.playsThroughISO, through < (current.dailyActivity.last?.date ?? through),
                       let civil = CivilDate.parseISO(through) {
                        note += " · through \(CivilDate.monthNames[civil.month - 1].prefix(3)) \(civil.day)"
                    }
                    dbPlaysFoot = note
                } else {
                    dbPlaysFoot = formatRate(average, unit: "/ day")
                }
                // A delta from a sliver of the window would mislead; suppress it.
                let matchedPlays = sparse ? nil : database.playsDelta()
                dbPlaysDelta = matchedPlays?.delta
                dbPlaysAvailable = true
                let gapNote = policy.dailyTracks.hasUnverifiedGaps ? " Includes unverified internal gaps." : ""
                dbPlaysHelp = "Total Daily Tracks plays for this range.\(coverageNote(policy.dailyTracks.current))\(gapNote)"
                if current.playsCoverPartOfWindow {
                    dbPlaysHelp += " Daily Tracks covers \(current.playsCoveredDayCount) of \(current.windowDayCount) days in this range"
                        + (current.playsThroughISO.map { ", through \($0)" } ?? "") + "."
                    if sparse { dbPlaysHelp += " Coverage is under half the range, so no comparison is shown and top songs are ranked by listening time." }
                }
                if let matchedPlays {
                    dbPlaysHelp += " Compared to \(matchedPlays.priorLabel) (\(FormatSupport.groupedInteger(Int(clamping: matchedPlays.priorValue)))), \(matchedPlays.delta.text)."
                }
            } else {
                dbPlays = "—"
                dbPlaysFoot = "Not covered"
                dbPlaysDelta = nil
                dbPlaysAvailable = false
                dbPlaysHelp = "Daily Tracks coverage is unavailable for this range."
            }

            let dbArtists: String
            let dbArtistsFoot: String
            let dbArtistsDelta: HomeMetricDelta?
            var dbArtistsHelp = "Unique credited artists from Play Activity durations in this range. Click to browse Artists."
            if let artists = current.distinctArtists, policy.activity.current != .none {
                dbArtists = FormatSupport.groupedInteger(artists)
                dbArtistsFoot = artistsFootnote
                dbArtistsDelta = database.delta(
                    current: Int64(artists),
                    prior: prior?.distinctArtists.map(Int64.init),
                    coverage: policy.activity.current,
                    priorCoverage: priorActivity
                )
                dbArtistsHelp += coverageNote(policy.activity.current)
                if let delta = dbArtistsDelta, let label = database.priorLabel, let priorArtists = prior?.distinctArtists {
                    dbArtistsHelp += " Compared to \(label) (\(FormatSupport.groupedInteger(priorArtists))), \(delta.text)."
                }
            } else {
                dbArtists = "—"
                dbArtistsFoot = "Not covered"
                dbArtistsDelta = nil
                dbArtistsHelp = "Play Activity coverage is unavailable for this range."
            }

            let dbSongs: String
            let dbSongsFoot: String
            let dbSongsDelta: HomeMetricDelta?
            let dbSongsAvailable: Bool
            var dbSongsHelp = "Unique song identities from Play Activity durations in this range. Click to browse Songs."
            if let songs = current.distinctSongs, policy.activity.current != .none {
                dbSongs = FormatSupport.groupedInteger(songs)
                // Listening time per song uses one population (Play Activity), so it stays honest.
                if let ms = current.durationMilliseconds, ms > 0, songs > 0 {
                    dbSongsFoot = "\(formatGroupedDuration(milliseconds: ms / Int64(songs))) listened / song"
                } else {
                    dbSongsFoot = ""
                }
                let matchedSongs = database.songsDelta()
                dbSongsDelta = matchedSongs?.delta
                dbSongsAvailable = true
                dbSongsHelp += coverageNote(policy.activity.current)
                if let matchedSongs {
                    dbSongsHelp += " Compared to \(matchedSongs.priorLabel) (\(FormatSupport.groupedInteger(Int(clamping: matchedSongs.priorValue)))), \(matchedSongs.delta.text)."
                }
            } else {
                dbSongs = "—"
                dbSongsFoot = "Not covered"
                dbSongsDelta = nil
                dbSongsAvailable = false
                dbSongsHelp = "Play Activity coverage is unavailable for this range."
            }

            return HomeMetricsData(
                listeningTime: dbListening,
                listeningFootnote: dbListeningFoot,
                listeningDelta: dbListeningDelta,
                listeningHelp: dbListeningHelp,
                totalPlays: dbPlays,
                playsFootnote: dbPlaysFoot,
                playsDelta: dbPlaysDelta,
                playsAvailable: dbPlaysAvailable,
                playsHelp: dbPlaysHelp,
                uniqueArtists: dbArtists,
                artistsFootnote: dbArtistsFoot,
                artistsDelta: dbArtistsDelta,
                artistsHelp: dbArtistsHelp,
                uniqueSongs: dbSongs,
                songsFootnote: dbSongsFoot,
                songsDelta: dbSongsDelta,
                songsAvailable: dbSongsAvailable,
                songsHelp: dbSongsHelp,
                activeArtistFilter: s.selectedArtist
            )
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
