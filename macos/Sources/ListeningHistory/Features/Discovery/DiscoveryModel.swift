import Foundation

// MARK: - Contract

struct DiscoveryNeighbor: Codable, Equatable, Sendable {
    let id: String
    let score: Double
    var sharedSessions: Int? = nil
}

struct DiscoveryTrack: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let neighbors: [DiscoveryNeighbor]

    init(id: String, title: String, artist: String?, album: String? = nil, neighbors: [DiscoveryNeighbor]) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.neighbors = neighbors
    }
}

struct DiscoveryArchive: Codable, Equatable, Sendable {
    static let fileName = "discovery.json"

    let schemaVersion: Int
    let tracks: [DiscoveryTrack]

    /// Loads the private discovery handoff that sits beside the snapshot.
    static func load(beside snapshotPath: String?) -> DiscoveryArchive? {
        guard let snapshotPath, !snapshotPath.isEmpty,
              URL(fileURLWithPath: snapshotPath).lastPathComponent == "dashboard.json" else {
            return nil
        }
        let url = URL(fileURLWithPath: snapshotPath)
            .deletingLastPathComponent()
            .appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DiscoveryArchive.self, from: data) else {
            return nil
        }
        return normalized(decoded)
    }

    /// Loads and validates the sibling discovery archive off the main actor.
    static func loadPrepared(beside snapshotPath: String?) async -> DiscoveryArchive? {
        guard let snapshotPath, !snapshotPath.isEmpty,
              URL(fileURLWithPath: snapshotPath).lastPathComponent == "dashboard.json" else { return nil }
        let url = URL(fileURLWithPath: snapshotPath)
            .deletingLastPathComponent().appendingPathComponent(fileName)
        guard !Task.isCancelled,
              let data = try? Data(contentsOf: url),
              !Task.isCancelled,
              let decoded = try? JSONDecoder().decode(DiscoveryArchive.self, from: data),
              !Task.isCancelled else { return nil }
        return normalized(decoded)
    }

    /// Validates schema version 1 and returns a deterministic display order.
    /// Neighbor IDs must refer to tracks included in this archive.
    static func normalized(_ archive: DiscoveryArchive) -> DiscoveryArchive? {
        guard archive.schemaVersion == 1, !archive.tracks.isEmpty else { return nil }

        struct PreparedTrack {
            let id: String
            let title: String
            let artist: String?
            let album: String?
            let originalNeighbors: [DiscoveryNeighbor]
        }

        var seenIDs = Set<String>()
        var prepared: [PreparedTrack] = []
        var titlesByID: [String: String] = [:]

        for track in archive.tracks {
            guard HandoffContract.isCleanText(track.id),
                  HandoffContract.isCleanText(track.title),
                  track.artist.map(HandoffContract.isCleanText) ?? true,
                  track.album.map(HandoffContract.isCleanText) ?? true else { return nil }
            let trimmedID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, !title.isEmpty, seenIDs.insert(track.id).inserted else {
                return nil
            }
            let artist = track.artist.flatMap { value -> String? in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let album = track.album.flatMap { value -> String? in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            prepared.append(PreparedTrack(
                id: track.id,
                title: title,
                artist: artist,
                album: album,
                originalNeighbors: track.neighbors
            ))
            titlesByID[track.id] = title
        }

        let includedIDs = seenIDs
        var tracks: [DiscoveryTrack] = []
        tracks.reserveCapacity(prepared.count)

        for track in prepared {
            var seenNeighbors = Set<String>()
            var neighbors: [DiscoveryNeighbor] = []
            neighbors.reserveCapacity(track.originalNeighbors.count)
            for neighbor in track.originalNeighbors {
                guard HandoffContract.isCleanText(neighbor.id),
                      neighbor.id != track.id,
                      includedIDs.contains(neighbor.id),
                      seenNeighbors.insert(neighbor.id).inserted,
                      (neighbor.sharedSessions ?? 0) >= 0,
                      neighbor.score.isFinite,
                      neighbor.score >= -1,
                      neighbor.score <= 1 else {
                    return nil
                }
                neighbors.append(neighbor)
            }
            neighbors.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                let lhsTitle = titlesByID[lhs.id] ?? lhs.id
                let rhsTitle = titlesByID[rhs.id] ?? rhs.id
                let order = lhsTitle.localizedCaseInsensitiveCompare(rhsTitle)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.id < rhs.id
            }
            tracks.append(DiscoveryTrack(
                id: track.id,
                title: track.title,
                artist: track.artist,
                album: track.album,
                neighbors: neighbors
            ))
        }
        return DiscoveryArchive(schemaVersion: 1, tracks: tracks)
    }
}

// MARK: - Presentation

struct DiscoveryResolvedNeighbor: Equatable, Sendable {
    let track: DiscoveryTrack
    let score: Double
    var sharedSessions: Int? = nil

    var reason: (title: String, detail: String) {
        guard let count = sharedSessions else { return ("Similar listening", "patterns") }
        if count == 0 { return ("Indirect match", "No shared sessions") }
        return ("Played together", count == 1 ? "in 1 session" : "in \(count) sessions")
    }

    var explanation: String {
        reason.title + (sharedSessions == 0 ? ". " : " ") + reason.detail
    }

    var scoreHelp: String {
        "Cosine similarity \(DiscoveryPresentation.scoreText(score)). \(DiscoveryPresentation.similarityExplanation)"
    }
}

/// A song from the listening history that was played often but not in the
/// recent months covered by `songs.json`, matched to its discovery track.
struct DiscoveryForgottenFavorite: Equatable, Sendable {
    let track: DiscoveryTrack
    let totalPlays: Int
    let totalMilliseconds: Int64
    let lastPlayedMonth: String
    let monthsSinceLastPlayed: Int
}

enum DiscoveryRevisit {
    static let minimumPlays = 5
    static let minimumInactiveMonths = 6
    static let maximumFavorites = 4

    static func monthIndex(_ month: String) -> Int? {
        let parts = month.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let monthNumber = Int(parts[1]),
              (1...12).contains(monthNumber),
              parts[0].allSatisfy(\.isNumber), parts[1].allSatisfy(\.isNumber) else {
            return nil
        }
        return year * 12 + (monthNumber - 1)
    }

    /// Selects well-played songs whose latest active month is at least
    /// `minimumInactiveMonths` before the archive cutoff and that exist with
    /// neighbors in the discovery graph. Unknown artist credits are never
    /// matched by title alone.
    static func forgottenFavorites(
        from songs: SongsArchive,
        in archive: DiscoveryArchive,
        minimumPlays: Int = minimumPlays,
        minimumInactiveMonths: Int = minimumInactiveMonths,
        limit: Int = maximumFavorites
    ) -> [DiscoveryForgottenFavorite] {
        guard limit > 0, minimumPlays >= 0, minimumInactiveMonths >= 0,
              let throughIndex = monthIndex(String(songs.through.prefix(7))) else { return [] }

        var tracksByID: [String: DiscoveryTrack] = [:]
        var tracksByKey: [String: DiscoveryTrack] = [:]
        for track in archive.tracks {
            tracksByID[track.id] = track
            guard let artist = knownArtist(track.artist) else { continue }
            let key = exactKey(title: track.title, artist: artist)
            guard let existing = tracksByKey[key] else {
                tracksByKey[key] = track
                continue
            }
            if isPreferredTrack(track, over: existing) {
                tracksByKey[key] = track
            }
        }

        // Track the latest active month by discovery track ID and by normalized
        // artist/title key across every SongRecord before minimumPlays filtering,
        // so a recently played duplicate row (even low-play or another ID)
        // disqualifies older entries from looking forgotten.
        var resolvedSongs: [(song: SongRecord, track: DiscoveryTrack, key: String)] = []
        var latestByTrackID: [String: (index: Int, month: String)] = [:]
        var latestByKey: [String: (index: Int, month: String)] = [:]
        for song in songs.songs {
            guard let artist = knownArtist(song.artist) else { continue }
            let key = exactKey(title: song.title, artist: artist)
            let direct = tracksByID[song.id]
            let track = (direct?.neighbors.isEmpty == false ? direct : nil) ?? tracksByKey[key] ?? direct
            guard let track, !track.neighbors.isEmpty else { continue }

            var latestMonth: String?
            var latestIndex: Int?
            for entry in song.months where entry.plays > 0 || entry.milliseconds > 0 {
                guard let index = monthIndex(entry.month) else { continue }
                if let current = latestIndex {
                    if index < current { continue }
                    if index == current, entry.month <= (latestMonth ?? "") { continue }
                }
                latestIndex = index
                latestMonth = entry.month
            }
            guard let latestIndex, let latestMonth else { continue }
            if isNewer((latestIndex, latestMonth), than: latestByTrackID[track.id]) {
                latestByTrackID[track.id] = (latestIndex, latestMonth)
            }
            if isNewer((latestIndex, latestMonth), than: latestByKey[key]) {
                latestByKey[key] = (latestIndex, latestMonth)
            }
            if song.totalPlays >= minimumPlays {
                resolvedSongs.append((song, track, key))
            }
        }

        var candidates: [DiscoveryForgottenFavorite] = []
        for (song, track, key) in resolvedSongs {
            guard var latest = latestByTrackID[track.id] else { continue }
            if let keyLatest = latestByKey[key], isNewer(keyLatest, than: latest) { latest = keyLatest }
            let inactiveMonths = throughIndex - latest.index
            guard inactiveMonths >= minimumInactiveMonths else { continue }
            candidates.append(DiscoveryForgottenFavorite(
                track: track,
                totalPlays: song.totalPlays,
                totalMilliseconds: song.totalMilliseconds,
                lastPlayedMonth: latest.month,
                monthsSinceLastPlayed: inactiveMonths
            ))
        }

        candidates.sort { lhs, rhs in
            if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
            if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
            let order = lhs.track.title.localizedCaseInsensitiveCompare(rhs.track.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.track.id < rhs.track.id
        }
        var result: [DiscoveryForgottenFavorite] = []
        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate.track.id).inserted {
            result.append(candidate)
            if result.count == limit { break }
        }
        return result
    }

    private static func knownArtist(_ artist: String?) -> String? {
        guard let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artist.isEmpty else { return nil }
        return artist
    }

    private static func exactKey(title: String, artist: String) -> String {
        let foldedTitle = DiscoveryPresentation.normalizedKeyComponent(title)
        let foldedArtist = DiscoveryPresentation.normalizedKeyComponent(artist)
        return "artist:\(foldedArtist)|title:\(foldedTitle)"
    }

    private static func isNewer(_ latest: (index: Int, month: String), than existing: (index: Int, month: String)?) -> Bool {
        guard let existing else { return true }
        return latest.index > existing.index || (latest.index == existing.index && latest.month > existing.month)
    }

    private static func isPreferredTrack(_ lhs: DiscoveryTrack, over rhs: DiscoveryTrack) -> Bool {
        if lhs.neighbors.count != rhs.neighbors.count { return lhs.neighbors.count > rhs.neighbors.count }
        let lhsAlbum = lhs.album ?? ""
        let rhsAlbum = rhs.album ?? ""
        if (lhsAlbum.isEmpty != rhsAlbum.isEmpty) { return !lhsAlbum.isEmpty }
        let albumOrder = lhsAlbum.localizedCaseInsensitiveCompare(rhsAlbum)
        if albumOrder != .orderedSame { return albumOrder == .orderedAscending }
        return lhs.id < rhs.id
    }
}

/// Groups recordings that share the exact same normalized known artist and title.
/// Tracks with unknown artist credits are never collapsed into a group.
struct DiscoverySearchGroup: Equatable, Sendable {
    let key: String
    let tracks: [DiscoveryTrack]

    var representative: DiscoveryTrack { tracks[0] }
    var isGrouped: Bool { tracks.count > 1 }
}

/// Pre-folded search and grouping index for a validated discovery archive.
/// Avoids re-folding every title/artist/album on each search keystroke.
struct DiscoverySearchIndex: Sendable {
    private struct Entry: Sendable {
        let track: DiscoveryTrack
        let foldedTitle: String
        let foldedArtist: String
        let foldedAlbum: String
        let groupID: Int
    }

    let archive: DiscoveryArchive
    let tracksByID: [String: DiscoveryTrack]
    private let entries: [Entry]
    private let groupKeys: [Int: String]
    let quickStarters: [DiscoveryTrack]

    init(archive: DiscoveryArchive) {
        self.archive = archive
        var byID: [String: DiscoveryTrack] = [:]
        byID.reserveCapacity(archive.tracks.count)
        for track in archive.tracks { byID[track.id] = track }
        self.tracksByID = byID
        var built: [Entry] = []
        built.reserveCapacity(archive.tracks.count)
        var keyToID: [String: Int] = [:]
        var keysByID: [Int: String] = [:]
        for track in archive.tracks {
            let foldedTitle = DiscoveryPresentation.normalizedKeyComponent(track.title)
            let foldedArtist = track.artist.map(DiscoveryPresentation.normalizedKeyComponent) ?? ""
            let foldedAlbum = track.album.map(DiscoveryPresentation.normalizedKeyComponent) ?? ""
            let key: String
            if let artist = track.artist, !artist.isEmpty {
                key = "artist:\(DiscoveryPresentation.normalizedKeyComponent(artist))|title:\(foldedTitle)"
            } else {
                key = "id:\(track.id)"
            }
            let groupID: Int
            if let existing = keyToID[key] {
                groupID = existing
            } else {
                groupID = keysByID.count
                keyToID[key] = groupID
                keysByID[groupID] = key
            }
            built.append(Entry(
                track: track,
                foldedTitle: foldedTitle,
                foldedArtist: foldedArtist,
                foldedAlbum: foldedAlbum,
                groupID: groupID
            ))
        }
        self.entries = built
        self.groupKeys = keysByID

        // Quick starters: first three groups among tracks that have neighbors.
        var seen = Set<Int>()
        var starters: [DiscoveryTrack] = []
        for entry in built where !entry.track.neighbors.isEmpty {
            if seen.insert(entry.groupID).inserted {
                starters.append(entry.track)
                if starters.count == 3 { break }
            }
        }
        self.quickStarters = starters
    }

    /// Searches while collecting only the bounded prefix of matches/groups the
    /// seed picker displays, still reporting the exact total counts.
    func searchLimited(query: String, limit: Int) -> (matchCount: Int, groupCount: Int, matches: [DiscoveryTrack], groups: [DiscoverySearchGroup]) {
        scan(query: query, limit: limit)
    }

    func search(query: String) -> (matches: [DiscoveryTrack], groups: [DiscoverySearchGroup]) {
        let result = scan(query: query, limit: nil)
        return (result.matches, result.groups)
    }

    private func scan(
        query: String,
        limit: Int?
    ) -> (matchCount: Int, groupCount: Int, matches: [DiscoveryTrack], groups: [DiscoverySearchGroup]) {
        let normalizedQuery = DiscoveryPresentation.normalizedKeyComponent(query)
        guard !normalizedQuery.isEmpty else { return (0, 0, [], []) }
        var scoredEntries: [(entry: Entry, rank: DiscoverySearchRank)] = []
        var groupMembers: [Int: [DiscoveryTrack]] = [:]
        var groupBestRank: [Int: DiscoverySearchRank] = [:]
        var groupFirstIndex: [Int: Int] = [:]
        var groupOrder: [Int] = []
        for entry in entries {
            guard let tier = DiscoveryPresentation.matchTier(
                foldedTitle: entry.foldedTitle,
                foldedArtist: entry.foldedArtist,
                foldedAlbum: entry.foldedAlbum,
                normalizedQuery: normalizedQuery
            ) else { continue }
            let rank = DiscoverySearchRank(
                hasLinks: !entry.track.neighbors.isEmpty,
                matchTier: tier,
                neighborCount: entry.track.neighbors.count,
                titleLength: entry.foldedTitle.count,
                originalIndex: scoredEntries.count
            )
            scoredEntries.append((entry, rank))
            if groupMembers[entry.groupID] == nil {
                groupMembers[entry.groupID] = [entry.track]
                groupBestRank[entry.groupID] = rank
                groupFirstIndex[entry.groupID] = rank.originalIndex
                groupOrder.append(entry.groupID)
            } else {
                groupMembers[entry.groupID]?.append(entry.track)
                if let current = groupBestRank[entry.groupID], rank < current {
                    groupBestRank[entry.groupID] = rank
                }
            }
        }
        scoredEntries.sort { $0.rank < $1.rank }
        let limitedMatches = limit.map { Array(scoredEntries.prefix($0)) } ?? scoredEntries
        let matches = limitedMatches.map(\.entry.track)

        groupOrder.sort { lhs, rhs in
            let lRank = groupBestRank[lhs]!
            let rRank = groupBestRank[rhs]!
            if lRank != rRank { return lRank < rRank }
            return (groupFirstIndex[lhs] ?? 0) < (groupFirstIndex[rhs] ?? 0)
        }
        let limitedGroupIDs = limit.map { Array(groupOrder.prefix($0)) } ?? groupOrder
        let groups: [DiscoverySearchGroup] = limitedGroupIDs.compactMap { id in
            guard var members = groupMembers[id] else { return nil }
            DiscoveryPresentation.sortGroup(&members)
            return DiscoverySearchGroup(key: groupKeys[id] ?? "\(id)", tracks: members)
        }
        return (scoredEntries.count, groupOrder.count, matches, groups)
    }

    func rankedNeighbors(for track: DiscoveryTrack) -> [DiscoveryResolvedNeighbor] {
        track.neighbors.compactMap { neighbor in
            guard neighbor.id != track.id, let resolved = tracksByID[neighbor.id] else { return nil }
            return DiscoveryResolvedNeighbor(track: resolved, score: neighbor.score, sharedSessions: neighbor.sharedSessions)
        }
    }
}

private struct DiscoverySearchRank: Comparable {
    let hasLinks: Bool
    let matchTier: Int
    let neighborCount: Int
    let titleLength: Int
    let originalIndex: Int

    static func < (lhs: DiscoverySearchRank, rhs: DiscoverySearchRank) -> Bool {
        if lhs.hasLinks != rhs.hasLinks { return lhs.hasLinks }
        if lhs.matchTier != rhs.matchTier { return lhs.matchTier < rhs.matchTier }
        if lhs.neighborCount != rhs.neighborCount { return lhs.neighborCount > rhs.neighborCount }
        if lhs.titleLength != rhs.titleLength { return lhs.titleLength < rhs.titleLength }
        return lhs.originalIndex < rhs.originalIndex
    }
}

enum DiscoveryPresentation {
    static let missingCommand = "just discovery"
    static let maxSeedResults = 12
    static let similarityExplanation = "Ranked by cosine similarity between listening-history embeddings. Similarity reflects shared listening patterns in this history, not audio or musical resemblance."

    static func artistText(_ artist: String?) -> String {
        guard let trimmed = artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return "Unknown artist"
        }
        return trimmed
    }

    static func artistAlbumText(artist: String?, album: String?) -> String {
        let base = artistText(artist)
        guard let album, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        return "\(base) · \(album.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    static func scoreText(_ score: Double) -> String {
        String(format: "%.2f", score)
    }

    static func trackLabel(title: String, artist: String?) -> String {
        "\(title) · \(artistText(artist))"
    }

    /// Normalizes a credit or title for exact version grouping:
    /// trims, collapses internal whitespace, and folds case/diacritics/width.
    static func normalizedKeyComponent(_ value: String) -> String {
        let collapsed = value
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return FormatSupport.fold(collapsed)
    }

    /// Grouping key for a track. Tracks with unknown artist credits always get
    /// a unique key so distinct unattributed recordings are never collapsed.
    static func groupKey(for track: DiscoveryTrack) -> String {
        guard let artist = track.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artist.isEmpty else {
            return "id:\(track.id)"
        }
        let normArtist = normalizedKeyComponent(artist)
        let normTitle = normalizedKeyComponent(track.title)
        return "artist:\(normArtist)|title:\(normTitle)"
    }

    static func matches(_ track: DiscoveryTrack, query: String) -> Bool {
        matchTier(for: track, normalizedQuery: normalizedKeyComponent(query)) != nil
    }

    static func matchTier(
        foldedTitle: String,
        foldedArtist: String,
        foldedAlbum: String,
        normalizedQuery: String
    ) -> Int? {
        guard !normalizedQuery.isEmpty else { return nil }
        if foldedTitle == normalizedQuery { return 0 }
        if let prefixRange = foldedTitle.range(of: normalizedQuery, options: .anchored) {
            return hasWordBoundary(in: foldedTitle, after: prefixRange.upperBound) ? 1 : 2
        }
        if containsWholeWord(in: foldedTitle, query: normalizedQuery) { return 3 }
        if foldedTitle.contains(normalizedQuery) { return 4 }
        if foldedArtist.contains(normalizedQuery) || foldedAlbum.contains(normalizedQuery) { return 5 }
        return nil
    }

    private static func matchTier(for track: DiscoveryTrack, normalizedQuery: String) -> Int? {
        let foldedTitle = normalizedKeyComponent(track.title)
        let foldedArtist = track.artist.map(normalizedKeyComponent) ?? ""
        let foldedAlbum = track.album.map(normalizedKeyComponent) ?? ""
        return matchTier(
            foldedTitle: foldedTitle,
            foldedArtist: foldedArtist,
            foldedAlbum: foldedAlbum,
            normalizedQuery: normalizedQuery
        )
    }

    private static func isWordCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }

    private static func hasWordBoundary(in text: String, after end: String.Index) -> Bool {
        guard end < text.endIndex else { return true }
        return !isWordCharacter(text[end])
    }

    private static func containsWholeWord(in text: String, query: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: query, range: searchStart..<text.endIndex) {
            let leftOK = range.lowerBound == text.startIndex || !isWordCharacter(text[text.index(before: range.lowerBound)])
            let rightOK = hasWordBoundary(in: text, after: range.upperBound)
            if leftOK && rightOK { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    static func searchResults(_ tracks: [DiscoveryTrack], query: String) -> [DiscoveryTrack] {
        let normalizedQuery = normalizedKeyComponent(query)
        guard !normalizedQuery.isEmpty else { return [] }
        var ranked: [(track: DiscoveryTrack, rank: DiscoverySearchRank)] = []
        for (index, track) in tracks.enumerated() {
            let foldedTitle = normalizedKeyComponent(track.title)
            let foldedArtist = track.artist.map(normalizedKeyComponent) ?? ""
            let foldedAlbum = track.album.map(normalizedKeyComponent) ?? ""
            guard let tier = matchTier(
                foldedTitle: foldedTitle,
                foldedArtist: foldedArtist,
                foldedAlbum: foldedAlbum,
                normalizedQuery: normalizedQuery
            ) else { continue }
            ranked.append((track, DiscoverySearchRank(
                hasLinks: !track.neighbors.isEmpty,
                matchTier: tier,
                neighborCount: track.neighbors.count,
                titleLength: foldedTitle.count,
                originalIndex: index
            )))
        }
        ranked.sort { $0.rank < $1.rank }
        return ranked.map(\.track)
    }

    /// Returns search matches grouped by exact normalized known artist + title.
    /// Individual recordings are preserved in deterministic disambiguated order.
    static func searchGroups(_ tracks: [DiscoveryTrack], query: String) -> [DiscoverySearchGroup] {
        let matched = searchResults(tracks, query: query)
        return groupTracks(matched)
    }

    static func groupTracks(_ tracks: [DiscoveryTrack]) -> [DiscoverySearchGroup] {
        var order: [String] = []
        var buckets: [String: [DiscoveryTrack]] = [:]
        for track in tracks {
            let key = groupKey(for: track)
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = [track]
            } else {
                buckets[key]?.append(track)
            }
        }
        return order.compactMap { key in
            guard var group = buckets[key] else { return nil }
            sortGroup(&group)
            return DiscoverySearchGroup(key: key, tracks: group)
        }
    }

    static func sortGroup(_ group: inout [DiscoveryTrack]) {
        guard group.count > 1 else { return }
        group.sort { lhs, rhs in
            let lAlbum = lhs.album ?? ""
            let rAlbum = rhs.album ?? ""
            if lAlbum.isEmpty != rAlbum.isEmpty { return !lAlbum.isEmpty }
            let albumOrder = lAlbum.localizedCaseInsensitiveCompare(rAlbum)
            if albumOrder != .orderedSame { return albumOrder == .orderedAscending }
            if lhs.neighbors.count != rhs.neighbors.count { return lhs.neighbors.count > rhs.neighbors.count }
            return lhs.id < rhs.id
        }
    }

    /// Disambiguating label for an individual recording inside an expanded version group.
    static func versionLabel(for track: DiscoveryTrack, index: Int) -> String {
        let neighborCount = track.neighbors.count
        let neighborText = neighborCount == 1 ? "1 link" : "\(neighborCount) links"
        if let album = track.album, !album.isEmpty {
            return "\(album) · \(neighborText)"
        }
        return "Version \(index + 1) · \(neighborText)"
    }

    static func rankedNeighbors(
        for track: DiscoveryTrack,
        in archive: DiscoveryArchive
    ) -> [DiscoveryResolvedNeighbor] {
        let tracksByID = Dictionary(uniqueKeysWithValues: archive.tracks.map { ($0.id, $0) })
        return track.neighbors.compactMap { neighbor in
            guard neighbor.id != track.id, let resolved = tracksByID[neighbor.id] else { return nil }
            return DiscoveryResolvedNeighbor(track: resolved, score: neighbor.score, sharedSessions: neighbor.sharedSessions)
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let order = lhs.track.title.localizedCaseInsensitiveCompare(rhs.track.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.track.id < rhs.track.id
        }
    }

    static func sourceSummary(trackCount: Int, neighborCount: Int) -> String {
        let tracksText = "\(trackCount) \(trackCount == 1 ? "song" : "songs")"
        let neighborsText = "\(neighborCount) ranked \(neighborCount == 1 ? "link" : "links")"
        return FormatSupport.sourceSummary(
            files: DiscoveryArchive.fileName,
            besideDashboard: true,
            details: [tracksText, neighborsText],
            includeSourcePrefix: false
        )
    }

    static let forgottenFavoritesTitle = "Forgotten favorites"
    static let forgottenFavoritesSubtitle = "Songs you played at least five times, with last listening six or more monthly buckets before the songs.json cutoff."

    /// Anchors inactivity to month buckets ending at `songs.through`, never exact
    /// days or current inactivity, and notes when dashboard data runs later.
    static func forgottenFavoritesSubtitle(through: String?, dashboardEndDate: String?) -> String {
        guard let through, !through.isEmpty else { return forgottenFavoritesSubtitle }
        let throughDay = CivilDate.parseISO(through)
        let throughText = throughDay?.monthDayYear ?? through
        let criteria = "Songs with at least five plays, last played six or more monthly buckets before"
        let caveat = "Calendar months can’t tell you the exact days since a play or whether you still listen."
        if let dashboardEndDate,
           let dashboardDay = CivilDate.parseISO(dashboardEndDate),
           let throughDay,
           dashboardDay.dayNumber > throughDay.dayNumber {
            return "\(criteria) \(throughText). \(caveat) The dashboard runs through \(dashboardDay.monthDayYear). Newer activity is not in songs.json."
        }
        return "\(criteria) the songs.json cutoff (\(throughText)). \(caveat)"
    }

    static func monthLabel(_ month: String) -> String {
        FormatSupport.monthLabel(month)
    }

    static func forgottenFavoriteSummary(plays: Int, lastPlayedMonth: String) -> String {
        let playsText = "\(plays) \(plays == 1 ? "play" : "plays")"
        return "\(playsText) · last played \(monthLabel(lastPlayedMonth))"
    }

    static func forgottenFavoriteAccessibilityLabel(_ favorite: DiscoveryForgottenFavorite) -> String {
        let artist = artistText(favorite.track.artist)
        let summary = forgottenFavoriteSummary(plays: favorite.totalPlays, lastPlayedMonth: favorite.lastPlayedMonth)
        return "\(favorite.track.title), \(artist), \(summary). Show similar songs."
    }
}
