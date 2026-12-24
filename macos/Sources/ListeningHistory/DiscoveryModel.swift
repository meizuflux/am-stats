import Foundation

// MARK: - Contract

struct DiscoveryNeighbor: Codable, Equatable, Sendable {
    let id: String
    let score: Double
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

    private static func sortGroup(_ group: inout [DiscoveryTrack]) {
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

    /// Searches while collecting only the bounded prefix of matches/groups the
    /// seed picker displays, still reporting the exact total counts.
    func searchLimited(query: String, limit: Int) -> (matchCount: Int, groupCount: Int, matches: [DiscoveryTrack], groups: [DiscoverySearchGroup]) {
        let normalizedQuery = DiscoveryPresentation.normalizedKeyComponent(query)
        guard !normalizedQuery.isEmpty else { return (0, 0, [], []) }
        var matchCount = 0
        var matches: [DiscoveryTrack] = []
        matches.reserveCapacity(limit)
        var seenGroups = Set<Int>()
        var groupOrder: [Int] = []
        groupOrder.reserveCapacity(limit)
        var groupMembers: [Int: [DiscoveryTrack]] = [:]
        for entry in entries {
            guard entry.foldedTitle.contains(normalizedQuery)
                || entry.foldedArtist.contains(normalizedQuery)
                || entry.foldedAlbum.contains(normalizedQuery) else { continue }
            matchCount += 1
            if matches.count < limit { matches.append(entry.track) }
            if seenGroups.insert(entry.groupID).inserted, groupOrder.count < limit {
                groupOrder.append(entry.groupID)
                groupMembers[entry.groupID] = [entry.track]
            } else if groupMembers[entry.groupID] != nil {
                groupMembers[entry.groupID]?.append(entry.track)
            }
        }
        let groups: [DiscoverySearchGroup] = groupOrder.compactMap { id in
            guard var members = groupMembers[id] else { return nil }
            Self.sortGroup(&members)
            return DiscoverySearchGroup(key: groupKeys[id] ?? "\(id)", tracks: members)
        }
        return (matchCount, seenGroups.count, matches, groups)
    }

    func search(query: String) -> (matches: [DiscoveryTrack], groups: [DiscoverySearchGroup]) {
        let normalizedQuery = DiscoveryPresentation.normalizedKeyComponent(query)
        guard !normalizedQuery.isEmpty else { return ([], []) }
        var matches: [DiscoveryTrack] = []
        var groupOrder: [Int] = []
        var groupMembers: [Int: [DiscoveryTrack]] = [:]
        var seenGroups = Set<Int>()
        for entry in entries {
            guard entry.foldedTitle.contains(normalizedQuery)
                || entry.foldedArtist.contains(normalizedQuery)
                || entry.foldedAlbum.contains(normalizedQuery) else { continue }
            matches.append(entry.track)
            if seenGroups.insert(entry.groupID).inserted {
                groupOrder.append(entry.groupID)
                groupMembers[entry.groupID] = [entry.track]
            } else {
                groupMembers[entry.groupID]?.append(entry.track)
            }
        }
        let groups: [DiscoverySearchGroup] = groupOrder.compactMap { id in
            guard var members = groupMembers[id] else { return nil }
            Self.sortGroup(&members)
            return DiscoverySearchGroup(key: groupKeys[id] ?? "\(id)", tracks: members)
        }
        return (matches, groups)
    }

    func rankedNeighbors(for track: DiscoveryTrack) -> [DiscoveryResolvedNeighbor] {
        track.neighbors.compactMap { neighbor in
            guard neighbor.id != track.id, let resolved = tracksByID[neighbor.id] else { return nil }
            return DiscoveryResolvedNeighbor(track: resolved, score: neighbor.score)
        }
    }
}

enum DiscoveryPresentation {
    static let missingCommand = "just discovery"
    static let maxSeedResults = 12
    static let similarityExplanation = "Ranked by cosine similarity between listening-history embeddings. Similarity reflects shared listening patterns in this history, not audio or musical resemblance."

    static func artistText(_ artist: String?) -> String {
        artist ?? "Unknown artist"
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
        return collapsed.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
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
        matches(track, normalizedQuery: normalizedKeyComponent(query))
    }

    private static func matches(_ track: DiscoveryTrack, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return false }
        if normalizedKeyComponent(track.title).contains(normalizedQuery) { return true }
        if let artist = track.artist, normalizedKeyComponent(artist).contains(normalizedQuery) { return true }
        if let album = track.album, normalizedKeyComponent(album).contains(normalizedQuery) { return true }
        return false
    }

    static func searchResults(_ tracks: [DiscoveryTrack], query: String) -> [DiscoveryTrack] {
        let normalizedQuery = normalizedKeyComponent(query)
        guard !normalizedQuery.isEmpty else { return [] }
        return tracks.filter { matches($0, normalizedQuery: normalizedQuery) }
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
            if group.count > 1 {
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
            return DiscoverySearchGroup(key: key, tracks: group)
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
            return DiscoveryResolvedNeighbor(track: resolved, score: neighbor.score)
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
        return "\(DiscoveryArchive.fileName) beside dashboard.json · \(tracksText) · \(neighborsText)"
    }
}
