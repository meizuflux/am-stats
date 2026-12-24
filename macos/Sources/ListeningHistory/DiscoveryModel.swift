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
    let neighbors: [DiscoveryNeighbor]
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
            let originalNeighbors: [DiscoveryNeighbor]
        }

        var seenIDs = Set<String>()
        var prepared: [PreparedTrack] = []
        var titlesByID: [String: String] = [:]

        for track in archive.tracks {
            let trimmedID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, !title.isEmpty, seenIDs.insert(track.id).inserted else {
                return nil
            }
            let artist = track.artist.flatMap { value -> String? in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            prepared.append(PreparedTrack(
                id: track.id,
                title: title,
                artist: artist,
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
                guard neighbor.id != track.id,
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
                if lhsTitle.localizedCaseInsensitiveCompare(rhsTitle) != .orderedSame {
                    return lhsTitle.localizedCaseInsensitiveCompare(rhsTitle) == .orderedAscending
                }
                return lhs.id < rhs.id
            }
            tracks.append(DiscoveryTrack(
                id: track.id,
                title: track.title,
                artist: track.artist,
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

enum DiscoveryPresentation {
    static let missingCommand = "just discovery"
    static let maxSeedResults = 12
    static let similarityExplanation = "Ranked by cosine similarity between listening-history embeddings. Similarity reflects shared listening patterns in this history, not audio or musical resemblance."

    static func artistText(_ artist: String?) -> String {
        artist ?? "Unknown artist"
    }

    static func scoreText(_ score: Double) -> String {
        String(format: "%.2f", score)
    }

    static func trackLabel(title: String, artist: String?) -> String {
        "\(title) · \(artistText(artist))"
    }

    static func matches(_ track: DiscoveryTrack, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fields = [track.title, track.artist ?? ""]
        return fields.contains { field in
            field.range(
                of: trimmed,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            ) != nil
        }
    }

    static func searchResults(_ tracks: [DiscoveryTrack], query: String) -> [DiscoveryTrack] {
        tracks.filter { matches($0, query: query) }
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
