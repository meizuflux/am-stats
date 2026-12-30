import Foundation

extension SongsArchive {
    /// Loads, validates, indexes, and pre-sorts the song archive from `listening.duckdb`.
    static func loadPrepared(beside path: String?) async -> SongExplorerLoadResult {
        guard let database = ListeningDatabaseLocation.url(beside: path) else {
            await SongExplorerLoadCache.shared.clear()
            return .missing
        }
        return await SongExplorerLoadCache.shared.loadDatabase(database)
    }
}

struct SongExplorerPreparedData: Sendable {
    let archive: SongsArchive
    let index: SongExplorerIndex
    private let preSorted: [SongSort: [SongRecord]]

    static func build(from rawArchive: SongsArchive, checkCancellation: Bool = false) -> SongExplorerPreparedData? {
        guard let normalized = SongsArchive.normalized(rawArchive, checkCancellation: checkCancellation) else {
            return nil
        }
        if checkCancellation && Task.isCancelled { return nil }
        guard let index = SongExplorerIndex.build(normalized.songs, checkCancellation: checkCancellation) else {
            return nil
        }
        var sorted: [SongSort: [SongRecord]] = [:]
        for option in SongSort.allCases {
            if checkCancellation && Task.isCancelled { return nil }
            sorted[option] = index.results(query: "", sort: option)
        }
        return SongExplorerPreparedData(archive: normalized, index: index, preSorted: sorted)
    }

    func results(query: String, sort: SongSort) -> [SongRecord] {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let cached = preSorted[sort] {
            return cached
        }
        return index.results(query: query, sort: sort)
    }
}

enum SongExplorerLoadResult: Sendable {
    case loaded(SongExplorerPreparedData)
    case missing
    case invalid
    case cancelled
}

/// In-memory cache keyed by file path, modification timestamp, byte size and
/// inode so revisiting Statistics reuses the prepared song explorer, while
/// atomic file replacement always invalidates the single retained entry.
enum SongExplorerLoadCache {
    static let shared = FileStampedLoadCache<SongExplorerPreparedData>()
}

extension FileStampedLoadCache where Value == SongExplorerPreparedData {
    func loadDatabase(_ database: URL) async -> SongExplorerLoadResult {
        let result = await loadSource(fileURL: database) { url in
            do {
                guard let archive = try SongsDatabaseReader.read(url) else { return .missing }
                guard let data = SongExplorerPreparedData.build(from: archive, checkCancellation: true)
                else { return Task.isCancelled ? .cancelled : .invalid }
                return .loaded(data)
            } catch { return Task.isCancelled ? .cancelled : .invalid }
        }
        return songResult(result)
    }

    func load(fileURL: URL) async -> SongExplorerLoadResult {
        let outcome = await load(
            fileURL: fileURL,
            priority: .userInitiated,
            stampChangePolicy: .retry(limit: 2)
        ) { data, fileURL -> HandoffLoadOutcome<SongExplorerPreparedData> in
            guard let raw = try? JSONDecoder().decode(SongsArchive.self, from: data) else { return .invalid }
            guard raw.through.map({ HandoffContract.throughCompatibleWithDashboard($0, inDirectoryOf: fileURL) }) ?? true else {
                return .invalid
            }
            guard let prepared = SongExplorerPreparedData.build(from: raw, checkCancellation: true) else {
                return Task.isCancelled ? .cancelled : .invalid
            }
            return .loaded(prepared)
        }
        return songResult(outcome)
    }

    private func songResult(_ outcome: HandoffLoadOutcome<SongExplorerPreparedData>) -> SongExplorerLoadResult {
        switch outcome {
        case let .loaded(prepared):
            return .loaded(prepared)
        case .missing:
            return .missing
        case .invalid:
            return .invalid
        case .cancelled:
            return .cancelled
        }
    }
}


struct SongExplorerRow: Sendable {
    let song: SongRecord
    let foldedTitle: String
    let foldedArtist: String?

    init(song: SongRecord) {
        self.song = song
        self.foldedTitle = FormatSupport.fold(song.title)
        self.foldedArtist = song.displayArtist.map(FormatSupport.fold)
    }

    func matches(_ tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let artist = foldedArtist ?? ""
        return tokens.allSatisfy { foldedTitle.contains($0) || artist.contains($0) }
    }
}

/// Pre-folded search index with precomputed totals and pre-sorted row orders so
/// filtering and sorting never re-folds names or reduces monthly rows per
/// keystroke, period switch, or sort change.
struct SongExplorerIndex: Sendable {
    let songs: [SongRecord]
    private let rows: [SongExplorerRow]
    private let sortedRowIndices: [SongSort: [Int]]

    init(_ songs: [SongRecord]) {
        self = Self.make(songs, checkCancellation: false)!
    }

    private init(songs: [SongRecord], rows: [SongExplorerRow], sortedRowIndices: [SongSort: [Int]]) {
        self.songs = songs
        self.rows = rows
        self.sortedRowIndices = sortedRowIndices
    }

    static func build(_ songs: [SongRecord], checkCancellation: Bool = false) -> SongExplorerIndex? {
        make(songs, checkCancellation: checkCancellation)
    }

    private static func make(_ songs: [SongRecord], checkCancellation: Bool) -> SongExplorerIndex? {
        let groupedSongs = SongRecord.groupedByRecording(songs)
        var rows: [SongExplorerRow] = []
        rows.reserveCapacity(groupedSongs.count)
        for (idx, song) in groupedSongs.enumerated() {
            if checkCancellation && idx & 255 == 0 && Task.isCancelled { return nil }
            rows.append(SongExplorerRow(song: song))
        }
        // Resolve the expensive localized title order once, then reuse its rank
        // as the deterministic tie-breaker for the other three sorts.
        if checkCancellation && Task.isCancelled { return nil }
        let titleOrder = rows.indices.sorted { lhs, rhs in
            SongRecord.titleOrder(rows[lhs].song, rows[rhs].song)
        }
        var titleRank = [Int](repeating: 0, count: rows.count)
        for (rank, index) in titleOrder.enumerated() {
            titleRank[index] = rank
        }
        var sorted: [SongSort: [Int]] = [:]
        for option in SongSort.allCases {
            if checkCancellation && Task.isCancelled { return nil }
            sorted[option] = rows.indices.sorted { lhs, rhs in
                let left = rows[lhs].song
                let right = rows[rhs].song
                switch option {
                case .plays:
                    if left.hasUnknownPlayCounts != right.hasUnknownPlayCounts {
                        return !left.hasUnknownPlayCounts
                    }
                    if left.totalPlays != right.totalPlays { return left.totalPlays > right.totalPlays }
                    if left.totalMilliseconds != right.totalMilliseconds {
                        return left.totalMilliseconds > right.totalMilliseconds
                    }
                case .time:
                    if left.totalMilliseconds != right.totalMilliseconds {
                        return left.totalMilliseconds > right.totalMilliseconds
                    }
                    if left.totalPlays != right.totalPlays { return left.totalPlays > right.totalPlays }
                case .skips:
                    if left.hasUnknownPlayCounts != right.hasUnknownPlayCounts {
                        return !left.hasUnknownPlayCounts
                    }
                    if left.totalSkips != right.totalSkips { return left.totalSkips > right.totalSkips }
                    if left.totalPlays != right.totalPlays { return left.totalPlays > right.totalPlays }
                    if left.totalMilliseconds != right.totalMilliseconds {
                        return left.totalMilliseconds > right.totalMilliseconds
                    }
                }
                return titleRank[lhs] < titleRank[rhs]
            }
        }
        return SongExplorerIndex(songs: groupedSongs, rows: rows, sortedRowIndices: sorted)
    }

    func song(matchingID id: String) -> SongRecord? {
        songs.first { $0.id == id || $0.memberIDs.contains(id) }
    }

    static func tokens(for query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return FormatSupport.fold(trimmed).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func results(query: String, sort: SongSort) -> [SongRecord] {
        let tokens = Self.tokens(for: query)
        let order = sortedRowIndices[sort] ?? Array(rows.indices)
        var matches: [SongRecord] = []
        matches.reserveCapacity(order.count)
        if tokens.isEmpty {
            for index in order {
                matches.append(rows[index].song)
            }
        } else {
            for index in order where rows[index].matches(tokens) {
                matches.append(rows[index].song)
            }
        }
        return matches
    }
}
