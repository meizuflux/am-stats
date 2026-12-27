import Foundation

// MARK: - Day detail models and database snapshot

/// Per-day title-level rows from `listening.duckdb` (`day_detail` plus
/// `day_play_coverage`). Missing fields stay `nil` and are never coerced to
/// placeholder strings. The Codable decoder remains for isolated fixture tests.
struct DayPlayCoverage: Codable, Sendable, Equatable {
    let available: Bool?
    let through: String?
    let matchedDayRows: Int?
    let unmatchedDayRows: Int?
    let ambiguousKeys: Int?
    let unavailableReason: String?
}

struct DayDetailDocument: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let days: [String: [DayDetailRow]]
    let playCoverage: DayPlayCoverage?

    init(schemaVersion: Int, days: [String: [DayDetailRow]], playCoverage: DayPlayCoverage? = nil) {
        self.schemaVersion = schemaVersion
        self.days = days
        self.playCoverage = playCoverage
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, days, playCoverage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        days = try container.decode([String: [DayDetailRow]].self, forKey: .days)
        playCoverage = try container.decodeIfPresent(DayPlayCoverage.self, forKey: .playCoverage)
    }
}

struct DayDetailRow: Codable, Sendable, Equatable {
    let title: String?
    let album: String?
    let artist: String?
    let genre: String?
    let reason: String?
    let milliseconds: Int64
    /// Optional Daily Tracks exact-counter enrichment. `nil` means no
    /// unambiguous match for that date/song (not zero plays).
    let plays: Int?
    let skips: Int?
    let playSource: String?

    init(
        title: String?,
        album: String?,
        artist: String?,
        genre: String?,
        reason: String?,
        milliseconds: Int64,
        plays: Int? = nil,
        skips: Int? = nil,
        playSource: String? = nil
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.genre = genre
        self.reason = reason
        self.milliseconds = milliseconds
        self.plays = plays
        self.skips = skips
        self.playSource = playSource
    }
}

/// Read-only snapshot of day detail rows, loaded from `listening.duckdb` for
/// runtime callers or constructed in memory by focused tests.
struct DayDetailArchive: Sendable, Equatable {
    static let fileName = "days.json"

    let days: [String: [DayDetailRow]]
    let playCoverage: DayPlayCoverage?

    init(days: [String: [DayDetailRow]], playCoverage: DayPlayCoverage? = nil) {
        self.days = days
        self.playCoverage = playCoverage
    }

    /// Loads all day-detail rows from `listening.duckdb` (direct URL or sibling
    /// of a legacy dashboard fixture). Explicit standalone JSON fixtures without
    /// a database keep their isolated sibling `days.json`; database snapshots
    /// never fall back to JSON when the table is absent or invalid.
    static func load(beside sourcePath: String?) -> DayDetailArchive? {
        if let url = FeatureDatabaseLocation.url(for: sourcePath) {
            return try? DayDetailDatabaseReader.readAll(at: url)
        }
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard sourceURL.lastPathComponent == "dashboard.json" else { return nil }
        let file = sourceURL.deletingLastPathComponent().appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> DayDetailArchive? {
        let decoder = JSONDecoder()
        guard let document = try? decoder.decode(DayDetailDocument.self, from: data),
              document.schemaVersion == 1 else {
            return nil
        }
        for (dateKey, rows) in document.days {
            guard CivilDate.parseISO(dateKey) != nil else { return nil }
            var dayTotal: Int64 = 0
            for row in rows {
                guard row.milliseconds > 0 else { return nil }
                if !isCleanOptionalString(row.title)
                    || !isCleanOptionalString(row.album)
                    || !isCleanOptionalString(row.artist)
                    || !isCleanOptionalString(row.genre)
                    || !isCleanOptionalString(row.reason)
                    || !isCleanOptionalString(row.playSource) {
                    return nil
                }
                if let plays = row.plays, plays < 0 { return nil }
                if let skips = row.skips, skips < 0 { return nil }
                guard let next = SafeMath.adding(dayTotal, row.milliseconds) else { return nil }
                dayTotal = next
            }
        }
        if let coverage = document.playCoverage,
           let through = coverage.through, !through.isEmpty,
           CivilDate.parseISO(through) == nil {
            return nil
        }
        return DayDetailArchive(days: document.days, playCoverage: document.playCoverage)
    }

    private static func isCleanOptionalString(_ value: String?) -> Bool {
        guard let value else { return true }
        return !value.utf8.contains { $0 == 0 || $0 == 10 || $0 == 13 }
    }

    func rows(for isoDay: String) -> [DayDetailRow]? {
        days[isoDay]
    }
}

// MARK: - Reason & normalization helpers

enum DayDetailReasonPresentation {
    static func label(for code: String?) -> String {
        guard let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return "Reason not recorded"
        }
        switch trimmed {
        case "non_catalog_aggregate":
            return "Non-catalog aggregate"
        case "radio_stream":
            return "Radio or live stream"
        case "missing_title_or_album":
            return "Missing title or album"
        case "not_in_library":
            return "Not in library"
        case "ambiguous_artist_conflict":
            return "Ambiguous artist conflict"
        default:
            let words = trimmed.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    static func normalizedCode(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Built day detail view model

struct DayDetailSummary: Sendable, Equatable {
    enum Source: Sendable, Equatable {
        case daysFile
        case legacyFallback
        case loadingDaysFile
    }

    struct SongItem: Sendable, Equatable {
        let title: String?
        let album: String?
        let artist: String?
        let genre: String?
        let reason: String?
        let milliseconds: Int64
        let shareOfTotal: Double
        /// Exact Daily Tracks counters when available; `nil` means no match.
        let plays: Int?
        let skips: Int?

        var isUnassignedArtist: Bool {
            let trimmed = artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty
        }

    }

    struct ArtistItem: Sendable, Equatable {
        let name: String
        let artistIndex: Int?
        let genre: String
        let milliseconds: Int64
        let shareOfTotal: Double
        let isUnassigned: Bool
    }

    struct ReasonItem: Sendable, Equatable {
        let code: String?
        let label: String
        let milliseconds: Int64
        let rowCount: Int
        let shareOfDay: Double
    }

    let isoDay: String
    let displayDate: String
    let source: Source
    let filteredArtistName: String?
    let filteredArtistIsUnassigned: Bool
    let totalMilliseconds: Int64
    let dayTotalMilliseconds: Int64
    let songs: [SongItem]
    let artists: [ArtistItem]
    let attributedArtistCount: Int
    let unassignedTotalMilliseconds: Int64
    let unassignedReasons: [ReasonItem]
    let missingTitleRowCount: Int
    let totalsMatchDashboard: Bool
    let emptyMessage: String?
    let playCountsAvailable: Bool
    let playCoverageThrough: String?

    var hasUnassigned: Bool { unassignedTotalMilliseconds > 0 }
}

enum DayDetailBuilder {
    private static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func build(
        isoDay: String,
        store: DashboardStore,
        archive: DayDetailArchive?,
        isArchiveLoading: Bool = false,
        selectedArtistIndex: Int?
    ) -> DayDetailSummary? {
        let day = archive.map {
            DayDetailDatabaseDay(
                rows: $0.rows(for: isoDay) ?? [],
                coverage: $0.playCoverage
            )
        }
        return build(
            isoDay: isoDay,
            store: store,
            day: day,
            isLoading: isArchiveLoading,
            selectedArtistIndex: selectedArtistIndex
        )
    }

    static func build(
        isoDay: String,
        store: DashboardStore,
        day: DayDetailDatabaseDay?,
        isLoading: Bool = false,
        selectedArtistIndex: Int?
    ) -> DayDetailSummary? {
        guard let civil = CivilDate.parseISO(isoDay) else { return nil }
        let daysAgo = store.endDayNumber - civil.dayNumber

        let selectedName: String?
        let selectedIsUnassigned: Bool
        if let selectedArtistIndex, selectedArtistIndex >= 0, selectedArtistIndex < store.artistNames.count {
            selectedName = store.artistNames[selectedArtistIndex]
            selectedIsUnassigned = store.artistIsUnknown[selectedArtistIndex]
        } else {
            selectedName = nil
            selectedIsUnassigned = false
        }

        // Compute dashboard aggregate totals for this exact day (for validation & fallback).
        var dashboardDayTotalMs: Int64 = 0
        var dashboardArtistTotals: [Int: Int64] = [:]
        var dashboardUnassignedMs: Int64 = 0
        for entry in store.entries where entry.daysAgo == daysAgo {
            guard let nextDay = SafeMath.adding(dashboardDayTotalMs, entry.milliseconds),
                  let nextArtist = SafeMath.adding(dashboardArtistTotals[entry.artistIndex] ?? 0, entry.milliseconds) else {
                return nil
            }
            dashboardDayTotalMs = nextDay
            dashboardArtistTotals[entry.artistIndex] = nextArtist
            if store.artistIsUnknown[entry.artistIndex] {
                guard let nextUnassigned = SafeMath.adding(dashboardUnassignedMs, entry.milliseconds) else { return nil }
                dashboardUnassignedMs = nextUnassigned
            }
        }

        // Use database day-detail rows when available; otherwise fall back cleanly
        // to dashboard aggregates.
        if let day {
            let rawRows = day.rows
            guard let archiveDayTotalMs = SafeMath.sum(rawRows.map(\.milliseconds)) else { return nil }
            let totalsMatch = (archiveDayTotalMs == dashboardDayTotalMs)

            let filteredRows: [DayDetailRow]
            if let selectedName {
                if selectedIsUnassigned {
                    filteredRows = rawRows.filter { normalized($0.artist) == nil }
                } else {
                    filteredRows = rawRows.filter { normalized($0.artist) == selectedName }
                }
            } else {
                filteredRows = rawRows
            }

            guard let filteredTotalMs = SafeMath.sum(filteredRows.map(\.milliseconds)) else { return nil }
            let filteredDenom = Double(max(filteredTotalMs, 1))
            let dayDenom = Double(max(archiveDayTotalMs, 1))

            // Plays-first when Daily Tracks counters matched any filtered row;
            // time-first fallback keeps dates without play coverage honest.
            let playCountsAvailable = filteredRows.contains { $0.plays != nil }
            var missingTitleRows = 0
            let sortedRows = filteredRows.sorted { lhs, rhs in
                if playCountsAvailable {
                    switch (lhs.plays, rhs.plays) {
                    case let (lp?, rp?):
                        if lp != rp { return lp > rp }
                    case (_?, nil):
                        return true
                    case (nil, _?):
                        return false
                    case (nil, nil):
                        break
                    }
                }
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                let lt = normalized(lhs.title)
                let rt = normalized(rhs.title)
                if (lt == nil) != (rt == nil) { return lt != nil }
                if let lt, let rt, lt != rt { return lt < rt }
                let la = normalized(lhs.artist) ?? ""
                let ra = normalized(rhs.artist) ?? ""
                if la != ra { return la < ra }
                let lb = normalized(lhs.album) ?? ""
                let rb = normalized(rhs.album) ?? ""
                if lb != rb { return lb < rb }
                return (normalized(lhs.reason) ?? "") < (normalized(rhs.reason) ?? "")
            }

            let songs: [DayDetailSummary.SongItem] = sortedRows.map { row in
                let cleanTitle = normalized(row.title)
                if cleanTitle == nil { missingTitleRows += 1 }
                return DayDetailSummary.SongItem(
                    title: cleanTitle,
                    album: normalized(row.album),
                    artist: normalized(row.artist),
                    genre: normalized(row.genre),
                    reason: DayDetailReasonPresentation.normalizedCode(row.reason),
                    milliseconds: row.milliseconds,
                    shareOfTotal: filteredTotalMs > 0 ? Double(row.milliseconds) / filteredDenom : 0,
                    plays: row.plays,
                    skips: row.skips
                )
            }

            // Build artist breakdown and unassigned reason breakdown from filteredRows
            // (unassigned reasons reflect the active view: full day when unfiltered, or
            // unassigned bucket when filtered to unassigned).
            var artistMs: [String: Int64] = [:]
            var artistGenreTotals: [String: [String: Int64]] = [:]
            var unassignedMs: Int64 = 0
            var reasonTotals: [String?: (ms: Int64, count: Int)] = [:]

            for row in filteredRows {
                let genre = normalized(row.genre) ?? "Unknown genre"
                if let artist = normalized(row.artist) {
                    artistMs[artist] = SafeMath.saturatingAdd(artistMs[artist] ?? 0, row.milliseconds)
                    var genreTotals = artistGenreTotals[artist] ?? [:]
                    genreTotals[genre] = SafeMath.saturatingAdd(genreTotals[genre] ?? 0, row.milliseconds)
                    artistGenreTotals[artist] = genreTotals
                } else {
                    unassignedMs = SafeMath.saturatingAdd(unassignedMs, row.milliseconds)
                    let code = DayDetailReasonPresentation.normalizedCode(row.reason)
                    var bucket = reasonTotals[code] ?? (ms: 0, count: 0)
                    bucket.ms = SafeMath.saturatingAdd(bucket.ms, row.milliseconds)
                    bucket.count += 1
                    reasonTotals[code] = bucket
                }
            }

            var artistItems: [DayDetailSummary.ArtistItem] = artistMs.map { name, ms in
                let primaryGenre = artistGenreTotals[name]?.max { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value < rhs.value }
                    return lhs.key > rhs.key
                }?.key ?? "Unknown genre"
                let idx = store.artistNames.enumerated().first { !$0.element.isEmpty && !store.artistIsUnknown[$0.offset] && $0.element == name }?.offset
                return DayDetailSummary.ArtistItem(
                    name: name,
                    artistIndex: idx,
                    genre: primaryGenre,
                    milliseconds: ms,
                    shareOfTotal: filteredTotalMs > 0 ? Double(ms) / filteredDenom : 0,
                    isUnassigned: false
                )
            }.sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }

            let attributedArtistCount = artistItems.count
            if unassignedMs > 0 {
                let unknownIdx = store.artistIsUnknown.firstIndex(of: true)
                artistItems.append(DayDetailSummary.ArtistItem(
                    name: UnassignedArtistStat.displayName,
                    artistIndex: unknownIdx,
                    genre: "No artist attribution",
                    milliseconds: unassignedMs,
                    shareOfTotal: filteredTotalMs > 0 ? Double(unassignedMs) / filteredDenom : 0,
                    isUnassigned: true
                ))
            }

            let reasons: [DayDetailSummary.ReasonItem] = reasonTotals.map { code, bucket in
                DayDetailSummary.ReasonItem(
                    code: code,
                    label: DayDetailReasonPresentation.label(for: code),
                    milliseconds: bucket.ms,
                    rowCount: bucket.count,
                    shareOfDay: archiveDayTotalMs > 0 ? Double(bucket.ms) / dayDenom : 0
                )
            }.sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.label < rhs.label
            }

            let emptyMessage: String?
            if filteredRows.isEmpty {
                if let selectedName {
                    emptyMessage = selectedIsUnassigned
                        ? "No unassigned listening recorded on \(civil.monthDayYear)."
                        : "No recorded listening for \(selectedName) on \(civil.monthDayYear)."
                } else {
                    emptyMessage = "No recorded listening on \(civil.monthDayYear)."
                }
            } else {
                emptyMessage = nil
            }

            return DayDetailSummary(
                isoDay: isoDay,
                displayDate: civil.tooltipLabel,
                source: .daysFile,
                filteredArtistName: selectedName,
                filteredArtistIsUnassigned: selectedIsUnassigned,
                totalMilliseconds: filteredTotalMs,
                dayTotalMilliseconds: archiveDayTotalMs,
                songs: songs,
                artists: artistItems,
                attributedArtistCount: attributedArtistCount,
                unassignedTotalMilliseconds: unassignedMs,
                unassignedReasons: reasons,
                missingTitleRowCount: missingTitleRows,
                totalsMatchDashboard: totalsMatch,
                emptyMessage: emptyMessage,
                playCountsAvailable: playCountsAvailable,
                playCoverageThrough: day.coverage?.through
            )
        }

        // Legacy fallback: dashboard.json aggregates only (no song titles or reason codes).
        let filteredEntries: [Int: Int64]
        if let selectedArtistIndex {
            if let ms = dashboardArtistTotals[selectedArtistIndex], ms > 0 {
                filteredEntries = [selectedArtistIndex: ms]
            } else {
                filteredEntries = [:]
            }
        } else {
            filteredEntries = dashboardArtistTotals
        }

        guard let filteredTotalMs = SafeMath.sum(filteredEntries.values) else { return nil }
        let filteredDenom = Double(max(filteredTotalMs, 1))
        var fallbackArtists: [DayDetailSummary.ArtistItem] = []
        var fallbackUnassignedMs: Int64 = 0

        for (aIdx, ms) in filteredEntries where ms > 0 {
            if store.artistIsUnknown[aIdx] {
                fallbackUnassignedMs = SafeMath.saturatingAdd(fallbackUnassignedMs, ms)
            } else {
                let genreIdx = store.artistPrimaryGenreIndex[aIdx]
                let genre = store.genreNames.indices.contains(genreIdx) ? store.genreNames[genreIdx] : "Unknown genre"
                fallbackArtists.append(DayDetailSummary.ArtistItem(
                    name: store.artistNames[aIdx],
                    artistIndex: aIdx,
                    genre: genre,
                    milliseconds: ms,
                    shareOfTotal: filteredTotalMs > 0 ? Double(ms) / filteredDenom : 0,
                    isUnassigned: false
                ))
            }
        }
        fallbackArtists.sort { lhs, rhs in
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
            return lhs.name < rhs.name
        }
        let attributedCount = fallbackArtists.count
        if fallbackUnassignedMs > 0 {
            let unknownIdx = store.artistIsUnknown.firstIndex(of: true)
            fallbackArtists.append(DayDetailSummary.ArtistItem(
                name: UnassignedArtistStat.displayName,
                artistIndex: unknownIdx,
                genre: "No artist attribution",
                milliseconds: fallbackUnassignedMs,
                shareOfTotal: filteredTotalMs > 0 ? Double(fallbackUnassignedMs) / filteredDenom : 0,
                isUnassigned: true
            ))
        }

        let emptyMessage: String?
        if filteredTotalMs == 0 {
            if let selectedName {
                emptyMessage = selectedIsUnassigned
                    ? "No unassigned listening recorded on \(civil.monthDayYear)."
                    : "No recorded listening for \(selectedName) on \(civil.monthDayYear)."
            } else {
                emptyMessage = "No recorded listening on \(civil.monthDayYear)."
            }
        } else {
            emptyMessage = nil
        }

        return DayDetailSummary(
            isoDay: isoDay,
            displayDate: civil.tooltipLabel,
            source: isLoading ? .loadingDaysFile : .legacyFallback,
            filteredArtistName: selectedName,
            filteredArtistIsUnassigned: selectedIsUnassigned,
            totalMilliseconds: filteredTotalMs,
            dayTotalMilliseconds: dashboardDayTotalMs,
            songs: [],
            artists: fallbackArtists,
            attributedArtistCount: attributedCount,
            unassignedTotalMilliseconds: selectedIsUnassigned ? filteredTotalMs : (selectedArtistIndex == nil ? dashboardUnassignedMs : 0),
            unassignedReasons: [],
            missingTitleRowCount: 0,
            totalsMatchDashboard: true,
            emptyMessage: emptyMessage,
            playCountsAvailable: false,
            playCoverageThrough: nil
        )
    }
}
