import AppKit
import Foundation

// MARK: - Models

struct ArtworkPrefetchPlaylist: Equatable, Sendable {
    let title: String
    let representativeCatalogID: String?
    let listenedMs: Int64

    init(title: String, representativeCatalogID: String? = nil, listenedMs: Int64 = 0) {
        self.title = title
        self.representativeCatalogID = representativeCatalogID
        self.listenedMs = listenedMs
    }
}

struct ArtworkPrefetchPlan: Equatable, Sendable {
    let landingYear: Int?
    let tier1CatalogIDs: [String]
    let tier1PlaylistTitles: [String]
    let tier2CatalogIDs: [String]

    static let empty = ArtworkPrefetchPlan(
        landingYear: nil,
        tier1CatalogIDs: [],
        tier1PlaylistTitles: [],
        tier2CatalogIDs: []
    )
}

// MARK: - Pure planner

enum ArtworkPrefetchPlanner {
    static let tier1SongLimit = 5
    static let tier1ArtistLimit = 5
    static let tier1PlaylistLimit = 5
    static let tier2Limit = 60
    private static let tier2ArtistLimit = 25

    private struct YearSongCandidate {
        let song: SongRecord
        let plays: Int
        let milliseconds: Int64
    }

    private struct YearArtistGroup {
        let key: String
        let plays: Int
        let milliseconds: Int64
        let songs: [YearSongCandidate]
    }

    private struct ArtistGroup {
        let key: String
        let plays: Int
        let milliseconds: Int64
        let songs: [SongRecord]
    }

    static func landingYear(
        songs: [SongRecord],
        statistics: StatisticsArchive?,
        explicitYear: Int? = nil
    ) -> Int? {
        if let explicitYear, explicitYear > 0 {
            return explicitYear
        }
        var years = Set<Int>()
        if let statistics {
            for period in statistics.periods {
                if let year = pureYear(fromPeriodKey: period.key) {
                    years.insert(year)
                }
            }
        }
        for song in songs {
            for month in song.months where month.plays > 0 {
                if let year = year(fromMonthKey: month.month) {
                    years.insert(year)
                }
            }
        }
        return years.max()
    }

    static func plan(
        songs: [SongRecord],
        statistics: StatisticsArchive? = nil,
        playlists: [ArtworkPrefetchPlaylist] = [],
        landingYear: Int? = nil
    ) -> ArtworkPrefetchPlan {
        let resolvedYear = Self.landingYear(songs: songs, statistics: statistics, explicitYear: landingYear)
        let allTimeSongs = songs.sorted(by: allTimeSongOrder)
        var tier1: [String] = []
        var tier1Seen = Set<String>()

        func appendTier1(_ raw: String?) {
            guard let id = AppleArtworkFetcher.validatedCatalogID(raw),
                  tier1Seen.insert(id).inserted else { return }
            tier1.append(id)
        }

        let yearCandidates: [YearSongCandidate]
        if let year = resolvedYear {
            yearCandidates = songs.compactMap { song in
                let activity = yearActivity(for: song, year: year)
                guard activity.plays > 0 || activity.milliseconds > 0 else { return nil }
                return YearSongCandidate(song: song, plays: activity.plays, milliseconds: activity.milliseconds)
            }
        } else {
            yearCandidates = []
        }

        let rankedYearCandidates = yearCandidates.sorted(by: yearSongOrder)
        // 1. Landing-year top songs.
        for candidate in rankedYearCandidates.prefix(tier1SongLimit) {
            appendTier1(candidate.song.id)
        }

        let yearArtistGroups = makeYearArtistGroups(from: yearCandidates)
        // 2. Landing-year top artists' top year songs.
        for group in yearArtistGroups.prefix(tier1ArtistLimit) {
            if let top = group.songs.sorted(by: yearSongOrderWithoutArtist).first {
                appendTier1(top.song.id)
            }
        }

        // 3. All-time top songs.
        for song in allTimeSongs.prefix(tier1SongLimit) {
            appendTier1(song.id)
        }

        let allTimeArtistGroups = makeArtistGroups(from: songs, playSortKey: { $0.totalPlays }, timeSortKey: { $0.totalMilliseconds })
        // 4. All-time top artists' top all-time songs.
        for group in allTimeArtistGroups.prefix(tier1ArtistLimit) {
            if let top = group.songs.sorted(by: allTimeSongOrder).first {
                appendTier1(top.id)
            }
        }

        let rankedPlaylists = playlists
            .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted(by: playlistOrder)
        let topPlaylists = Array(rankedPlaylists.prefix(tier1PlaylistLimit))
        let tier1PlaylistTitles = topPlaylists.map(\.title)
        // 5. Playlist representative songs.
        for playlist in topPlaylists {
            appendTier1(playlist.representativeCatalogID)
        }

        // Tier 2: all-time top songs, then top artists' songs and optional playlist
        // representatives, deduped against tier 1 until the 60-item cap.
        var tier2: [String] = []
        var tier2Seen = Set<String>()
        func appendTier2(_ raw: String?) {
            guard tier2.count < tier2Limit,
                  let id = AppleArtworkFetcher.validatedCatalogID(raw),
                  !tier1Seen.contains(id),
                  tier2Seen.insert(id).inserted else { return }
            tier2.append(id)
        }

        for song in allTimeSongs {
            guard tier2.count < tier2Limit else { break }
            appendTier2(song.id)
        }
        for group in allTimeArtistGroups.prefix(tier2ArtistLimit) {
            guard tier2.count < tier2Limit else { break }
            if let top = group.songs.sorted(by: allTimeSongOrder).first {
                appendTier2(top.id)
            }
        }
        for playlist in rankedPlaylists {
            guard tier2.count < tier2Limit else { break }
            appendTier2(playlist.representativeCatalogID)
        }

        return ArtworkPrefetchPlan(
            landingYear: resolvedYear,
            tier1CatalogIDs: tier1,
            tier1PlaylistTitles: tier1PlaylistTitles,
            tier2CatalogIDs: tier2
        )
    }

    // MARK: Plan helpers

    private static func pureYear(fromPeriodKey key: String) -> Int? {
        let bytes = Array(key.utf8)
        guard bytes.count == 4, bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let year = Int(key), year > 0 else { return nil }
        return year
    }

    private static func year(fromMonthKey key: String) -> Int? {
        let bytes = Array(key.utf8)
        guard bytes.count == 7, bytes[4] == 0x2D,
              bytes[0...3].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              bytes[5...6].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        let yearString = String(bytes: bytes[0...3], encoding: .utf8) ?? ""
        let monthString = String(bytes: bytes[5...6], encoding: .utf8) ?? ""
        guard let year = Int(yearString), year > 0,
              let month = Int(monthString), (1...12).contains(month) else { return nil }
        return year
    }

    private static func yearActivity(for song: SongRecord, year: Int) -> (plays: Int, milliseconds: Int64) {
        let prefix = "\(year)-"
        var plays = 0
        var milliseconds: Int64 = 0
        for month in song.months where month.month.hasPrefix(prefix) {
            plays = SafeMath.saturatingAdd(plays, month.plays)
            milliseconds = SafeMath.saturatingAdd(milliseconds, month.milliseconds)
        }
        return (plays, milliseconds)
    }

    private static func normalizedArtist(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.lowercased().precomposedStringWithCanonicalMapping
        let collapsed = folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func allTimeSongOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
        if lhs.totalMilliseconds != rhs.totalMilliseconds {
            return lhs.totalMilliseconds > rhs.totalMilliseconds
        }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        let leftArtist = lhs.displayArtist ?? ""
        let rightArtist = rhs.displayArtist ?? ""
        if leftArtist != rightArtist { return leftArtist < rightArtist }
        return lhs.id < rhs.id
    }

    private static func yearSongOrder(_ lhs: YearSongCandidate, _ rhs: YearSongCandidate) -> Bool {
        if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
        if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
        if lhs.song.title != rhs.song.title { return lhs.song.title < rhs.song.title }
        let leftArtist = lhs.song.displayArtist ?? ""
        let rightArtist = rhs.song.displayArtist ?? ""
        if leftArtist != rightArtist { return leftArtist < rightArtist }
        return lhs.song.id < rhs.song.id
    }

    private static func yearSongOrderWithoutArtist(_ lhs: YearSongCandidate, _ rhs: YearSongCandidate) -> Bool {
        if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
        if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
        if lhs.song.title != rhs.song.title { return lhs.song.title < rhs.song.title }
        return lhs.song.id < rhs.song.id
    }

    private static func playlistOrder(_ lhs: ArtworkPrefetchPlaylist, _ rhs: ArtworkPrefetchPlaylist) -> Bool {
        if lhs.listenedMs != rhs.listenedMs { return lhs.listenedMs > rhs.listenedMs }
        return lhs.title < rhs.title
    }

    private static func artistGroupOrder(key: String, plays: Int, milliseconds: Int64, otherKey: String, otherPlays: Int, otherMilliseconds: Int64) -> Bool {
        if plays != otherPlays { return plays > otherPlays }
        if milliseconds != otherMilliseconds { return milliseconds > otherMilliseconds }
        return key < otherKey
    }

    private static func makeYearArtistGroups(from candidates: [YearSongCandidate]) -> [YearArtistGroup] {
        var grouped: [String: (plays: Int, milliseconds: Int64, songs: [YearSongCandidate])] = [:]
        for candidate in candidates {
            guard let key = normalizedArtist(candidate.song.displayArtist) else { continue }
            var entry = grouped[key] ?? (0, 0, [])
            entry.plays = SafeMath.saturatingAdd(entry.plays, candidate.plays)
            entry.milliseconds = SafeMath.saturatingAdd(entry.milliseconds, candidate.milliseconds)
            entry.songs.append(candidate)
            grouped[key] = entry
        }
        return grouped.map { key, value in
            YearArtistGroup(key: key, plays: value.plays, milliseconds: value.milliseconds, songs: value.songs)
        }.sorted { lhs, rhs in
            artistGroupOrder(
                key: lhs.key, plays: lhs.plays, milliseconds: lhs.milliseconds,
                otherKey: rhs.key, otherPlays: rhs.plays, otherMilliseconds: rhs.milliseconds
            )
        }
    }

    private static func makeArtistGroups(
        from songs: [SongRecord],
        playSortKey: (SongRecord) -> Int,
        timeSortKey: (SongRecord) -> Int64
    ) -> [ArtistGroup] {
        var grouped: [String: (plays: Int, milliseconds: Int64, songs: [SongRecord])] = [:]
        for song in songs {
            guard let key = normalizedArtist(song.displayArtist) else { continue }
            var entry = grouped[key] ?? (0, 0, [])
            entry.plays = SafeMath.saturatingAdd(entry.plays, playSortKey(song))
            entry.milliseconds = SafeMath.saturatingAdd(entry.milliseconds, timeSortKey(song))
            entry.songs.append(song)
            grouped[key] = entry
        }
        return grouped.map { key, value in
            ArtistGroup(key: key, plays: value.plays, milliseconds: value.milliseconds, songs: value.songs)
        }.sorted { lhs, rhs in
            artistGroupOrder(
                key: lhs.key, plays: lhs.plays, milliseconds: lhs.milliseconds,
                otherKey: rhs.key, otherPlays: rhs.plays, otherMilliseconds: rhs.milliseconds
            )
        }
    }
}

// MARK: - Summary & coordinator

struct ArtworkPrefetchSummary: Equatable, Sendable {
    let plan: ArtworkPrefetchPlan
    let warmedCatalogIDs: [String]
    let warmedPlaylistTitles: [String]

    var requestedCatalogCount: Int {
        plan.tier1CatalogIDs.count + plan.tier2CatalogIDs.count
    }

    static let empty = ArtworkPrefetchSummary(plan: .empty, warmedCatalogIDs: [], warmedPlaylistTitles: [])
}

@MainActor
final class ArtworkPrefetchCoordinator {
    static let shared = ArtworkPrefetchCoordinator()
    static let tier1Priority = 0
    static let tier2Priority = 10_000
    /// Testable hook; defaults to live fetch policy (false under XCTest/imports/headless).
    var isFetchingAllowed: @MainActor () -> Bool = { ArtworkFetchPolicy.isLiveFetchingAllowed() }

    func plan(beside sourcePath: String, landingYear: Int? = nil) async -> ArtworkPrefetchPlan {
        let loaded = await Task.detached(priority: .utility) { () -> (statistics: StatisticsArchive?, songs: [SongRecord], insights: LibraryInsights?) in
            async let statsTask = StatisticsArchive.loadPrepared(beside: sourcePath)
            async let songsTask = SongsArchive.loadPrepared(beside: sourcePath)
            let insights = LibraryInsights.load(beside: sourcePath)
            let statistics = await statsTask
            let songsResult = await songsTask
            let songs: [SongRecord]
            if case .loaded(let prepared) = songsResult {
                songs = prepared.archive.songs
            } else {
                songs = []
            }
            return (statistics, songs, insights)
        }.value
        guard !Task.isCancelled else { return .empty }

        let highlightPlaylists = loaded.insights?.playlists.topByPlayTime
            ?? loaded.insights?.playlists.largest
            ?? []
        let mappedPlaylists = highlightPlaylists.compactMap { highlight -> ArtworkPrefetchPlaylist? in
            let title = highlight.title
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ArtworkPrefetchPlaylist(
                title: title,
                representativeCatalogID: highlight.representativeSongID,
                listenedMs: Int64(highlight.listenedMs ?? 0)
            )
        }.sorted { lhs, rhs in
            if lhs.listenedMs != rhs.listenedMs { return lhs.listenedMs > rhs.listenedMs }
            return lhs.title < rhs.title
        }
        let playlists = Array(mappedPlaylists.prefix(5))
        return ArtworkPrefetchPlanner.plan(
            songs: loaded.songs,
            statistics: loaded.statistics,
            playlists: playlists,
            landingYear: landingYear
        )
    }

    @discardableResult
    func prefetchTopCovers(
        beside sourcePath: String?,
        covers: CoverLibrary? = nil,
        landingYear: Int? = nil,
        includeTier2: Bool = true
    ) async -> ArtworkPrefetchSummary {
        guard isFetchingAllowed() else { return .empty }
        guard let sourcePath, !sourcePath.isEmpty else { return .empty }
        let library: CoverLibrary
        if let covers {
            library = covers
        } else if let created = CoverLibrary(sourcePath: sourcePath) {
            library = created
        } else {
            return .empty
        }
        guard library.canFetchRemotely, isFetchingAllowed() else { return .empty }

        let plan = await plan(beside: sourcePath, landingYear: landingYear)
        guard !Task.isCancelled else { return .empty }

        var warmedPlaylistTitles: [String] = []
        for title in plan.tier1PlaylistTitles {
            guard !Task.isCancelled else { break }
            if await library.playlistImage(title: title) != nil {
                warmedPlaylistTitles.append(title)
            }
        }

        var warmedCatalogIDs: [String] = []
        var warmedSeen = Set<String>()
        func appendWarmed(_ id: String) {
            guard warmedSeen.insert(id).inserted else { return }
            warmedCatalogIDs.append(id)
        }

        if !plan.tier1CatalogIDs.isEmpty,
           isFetchingAllowed(),
           library.canFetchRemotely,
           !Task.isCancelled {
            let tier1Images = await library.fetchRemoteImages(
                catalogIDs: plan.tier1CatalogIDs,
                priority: Self.tier1Priority
            )
            for id in plan.tier1CatalogIDs where tier1Images[id] != nil {
                appendWarmed(id)
            }
        }
        if includeTier2,
           !plan.tier2CatalogIDs.isEmpty,
           isFetchingAllowed(),
           library.canFetchRemotely,
           !Task.isCancelled {
            let tier2Images = await library.fetchRemoteImages(
                catalogIDs: plan.tier2CatalogIDs,
                priority: Self.tier2Priority
            )
            for id in plan.tier2CatalogIDs where tier2Images[id] != nil {
                appendWarmed(id)
            }
        }

        return ArtworkPrefetchSummary(
            plan: plan,
            warmedCatalogIDs: warmedCatalogIDs,
            warmedPlaylistTitles: warmedPlaylistTitles
        )
    }

    func scheduleTier1(beside sourcePath: String?, covers: CoverLibrary? = nil, landingYear: Int? = nil) {
        guard isFetchingAllowed() else { return }
        Task { [weak self] in
            _ = await self?.prefetchTopCovers(
                beside: sourcePath,
                covers: covers,
                landingYear: landingYear,
                includeTier2: false
            )
        }
    }

    func scheduleTier2(beside sourcePath: String?, covers: CoverLibrary? = nil, landingYear: Int? = nil) {
        guard isFetchingAllowed() else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self?.isFetchingAllowed() == true else { return }
            _ = await self?.prefetchTier2Covers(
                beside: sourcePath,
                covers: covers,
                landingYear: landingYear
            )
        }
    }

    @discardableResult
    func prefetchTier2Covers(
        beside sourcePath: String?,
        covers: CoverLibrary? = nil,
        landingYear: Int? = nil
    ) async -> ArtworkPrefetchSummary {
        guard isFetchingAllowed() else { return .empty }
        guard let sourcePath, !sourcePath.isEmpty else { return .empty }
        let library: CoverLibrary
        if let covers {
            library = covers
        } else if let created = CoverLibrary(sourcePath: sourcePath) {
            library = created
        } else {
            return .empty
        }
        guard library.canFetchRemotely, isFetchingAllowed() else { return .empty }

        let plan = await plan(beside: sourcePath, landingYear: landingYear)
        guard !Task.isCancelled else { return .empty }

        var warmedCatalogIDs: [String] = []
        var warmedSeen = Set<String>()
        if !plan.tier2CatalogIDs.isEmpty,
           isFetchingAllowed(),
           library.canFetchRemotely,
           !Task.isCancelled {
            let tier2Images = await library.fetchRemoteImages(
                catalogIDs: plan.tier2CatalogIDs,
                priority: Self.tier2Priority
            )
            for id in plan.tier2CatalogIDs where tier2Images[id] != nil {
                if warmedSeen.insert(id).inserted {
                    warmedCatalogIDs.append(id)
                }
            }
        }
        return ArtworkPrefetchSummary(
            plan: plan,
            warmedCatalogIDs: warmedCatalogIDs,
            warmedPlaylistTitles: []
        )
    }
}
