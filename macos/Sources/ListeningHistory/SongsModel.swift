import Foundation

// MARK: - Sibling song history handoff

/// Monthly per-song history at `analysis/local/songs.json` beside
/// `dashboard.json`. Unlike the trimmed top-100 statistics ranks, this file
/// carries every song so the explorer can search beyond the top 100.
struct SongsArchive: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let through: String
    let songs: [SongRecord]

    static let fileName = "songs.json"

    /// Resolves the sibling `songs.json` file URL for a `dashboard.json` path.
    static func siblingURL(beside path: String?) -> URL? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(fileName)
    }

    /// Loads and validates sibling song history only when the handoff path is
    /// the expected `dashboard.json`. Returns nil for missing or invalid data.
    static func load(beside path: String?) -> Self? {
        guard let file = siblingURL(beside: path),
              let data = try? Data(contentsOf: file) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> Self? {
        guard let raw = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return normalized(raw)
    }

    /// Validates the v1 contract: unique non-empty song ids and titles, an ISO
    /// through date, valid `YYYY-MM` months on or before `through`, and
    /// non-negative monthly counts. Months are ordered chronologically.
    static func normalized(_ archive: Self, checkCancellation: Bool = false) -> Self? {
        guard archive.schemaVersion == 1,
              CivilDate.parseISO(archive.through) != nil else { return nil }
        let throughMonth = String(archive.through.prefix(7))
        var ids = Set<String>()
        ids.reserveCapacity(archive.songs.count)
        var songs: [SongRecord] = []
        songs.reserveCapacity(archive.songs.count)
        for (idx, song) in archive.songs.enumerated() {
            if checkCancellation && idx & 255 == 0 && Task.isCancelled { return nil }
            guard !song.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(song.id).inserted,
                  !song.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var months = Set<String>()
            var played: Int64 = 0
            var observed: Int64 = 0
            var entries: [SongMonth] = []
            entries.reserveCapacity(song.months.count)
            for entry in song.months {
                guard validMonth(entry.month),
                      entry.month <= throughMonth,
                      months.insert(entry.month).inserted,
                      entry.plays >= 0, entry.skips >= 0, entry.milliseconds >= 0 else { return nil }
                played += Int64(entry.plays)
                observed += entry.milliseconds
                entries.append(entry)
            }
            // Keep within Int bounds for deterministic presentation totals.
            guard played <= Int64(Int.max), observed <= Int64(Int.max) else { return nil }
            entries.sort { $0.month < $1.month }
            songs.append(SongRecord(id: song.id, title: song.title, artist: song.artist, months: entries))
        }
        return Self(schemaVersion: 1, through: archive.through, songs: songs)
    }

    static func validMonth(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), year >= 1,
              (1...12).contains(month), parts[0].allSatisfy(\.isNumber), parts[1].allSatisfy(\.isNumber) else {
            return false
        }
        return true
    }

    /// Loads, validates, indexes, and pre-sorts `songs.json` off the main thread.
    /// Reuses cached results when the file path, modification date, and size match.
    static func loadPrepared(beside path: String?) async -> SongExplorerLoadResult {
        guard let file = siblingURL(beside: path) else { return .missing }
        return await SongExplorerLoadCache.shared.load(fileURL: file)
    }
}

/// Pre-decoded, normalized, folded, and pre-sorted song explorer bundle ready
/// for instant O(1) presentation on the main actor.
struct SongExplorerPreparedData: Sendable {
    let archive: SongsArchive
    let index: SongExplorerIndex
    let preSorted: [SongSort: [SongRecord]]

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
            sorted[option] = SongsPresentation.sort(normalized.songs, by: option)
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

/// In-memory cache keyed by file path, modification timestamp, and byte size
/// so revisiting Statistics reuses the prepared song explorer instantaneously.
actor SongExplorerLoadCache {
    static let shared = SongExplorerLoadCache()

    struct CacheKey: Equatable, Sendable {
        let path: String
        let modifiedAt: Date?
        let fileSize: UInt64?
    }

    private var cachedKey: CacheKey?
    private var cachedData: SongExplorerPreparedData?

    func clear() {
        cachedKey = nil
        cachedData = nil
    }

    func load(fileURL: URL) async -> SongExplorerLoadResult {
        if Task.isCancelled { return .cancelled }
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return .missing
        }
        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
        let key = CacheKey(
            path: fileURL.path,
            modifiedAt: attrs?[.modificationDate] as? Date,
            fileSize: attrs?[.size] as? UInt64
        )
        if key == cachedKey, let cachedData {
            return .loaded(cachedData)
        }

        // Perform heavy file read, JSON decode, validation, folding, and sorting off-actor.
        let result = await Task.detached(priority: .userInitiated) { () -> SongExplorerLoadResult in
            if Task.isCancelled { return .cancelled }
            guard let data = try? Data(contentsOf: fileURL) else { return .missing }
            if Task.isCancelled { return .cancelled }
            guard let raw = try? JSONDecoder().decode(SongsArchive.self, from: data) else { return .invalid }
            if Task.isCancelled { return .cancelled }
            guard let prepared = SongExplorerPreparedData.build(from: raw, checkCancellation: true) else {
                return Task.isCancelled ? .cancelled : .invalid
            }
            return .loaded(prepared)
        }.value

        if case let .loaded(prepared) = result {
            cachedKey = key
            cachedData = prepared
        }
        return result
    }
}

struct SongRecord: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let artist: String?
    let months: [SongMonth]

    var totalPlays: Int {
        months.reduce(0) { $0 + $1.plays }
    }

    var totalSkips: Int {
        months.reduce(0) { $0 + $1.skips }
    }

    var totalMilliseconds: Int64 {
        months.reduce(0) { $0 + $1.milliseconds }
    }

    var displayArtist: String? {
        guard let artist else { return nil }
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Latest month first, matching the detail table's descending timeline.
    var monthsNewestFirst: [SongMonth] {
        months.sorted { $0.month > $1.month }
    }
}

struct SongMonth: Codable, Sendable, Equatable {
    let month: String
    let plays: Int
    let skips: Int
    let milliseconds: Int64
}

// MARK: - Search, sort and presentation

enum SongSort: Int, CaseIterable, Sendable {
    case plays = 0
    case time = 1
    case skips = 2
    case title = 3

    var title: String {
        switch self {
        case .plays: return "Plays"
        case .time: return "Time"
        case .skips: return "Skips"
        case .title: return "Title"
        }
    }
}

/// Pre-folded search index so typing filters every song without re-folding
/// titles or artist names on each keystroke.
struct SongExplorerIndex: Sendable {
    let songs: [SongRecord]
    private let folded: [FoldedSong]

    private struct FoldedSong: Sendable {
        let title: String
        let artist: String?
    }

    init(_ songs: [SongRecord]) {
        self.songs = songs
        self.folded = songs.map { song in
            FoldedSong(
                title: SongsPresentation.fold(song.title),
                artist: song.displayArtist.map(SongsPresentation.fold)
            )
        }
    }

    private init(songs: [SongRecord], folded: [FoldedSong]) {
        self.songs = songs
        self.folded = folded
    }

    static func build(_ songs: [SongRecord], checkCancellation: Bool = false) -> SongExplorerIndex? {
        var folded: [FoldedSong] = []
        folded.reserveCapacity(songs.count)
        for (idx, song) in songs.enumerated() {
            if checkCancellation && idx & 255 == 0 && Task.isCancelled { return nil }
            folded.append(FoldedSong(
                title: SongsPresentation.fold(song.title),
                artist: song.displayArtist.map(SongsPresentation.fold)
            ))
        }
        return SongExplorerIndex(songs: songs, folded: folded)
    }

    func results(query: String, sort: SongSort) -> [SongRecord] {
        let tokens = SongsPresentation.tokens(for: query)
        var matches: [SongRecord] = []
        matches.reserveCapacity(songs.count)
        if tokens.isEmpty {
            matches = songs
        } else {
            for (index, song) in songs.enumerated() {
                let title = folded[index].title
                let artist = folded[index].artist ?? ""
                if tokens.allSatisfy({ title.contains($0) || artist.contains($0) }) {
                    matches.append(song)
                }
            }
        }
        return SongsPresentation.sort(matches, by: sort)
    }
}

enum SongsPresentation {
    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func tokens(for query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return fold(trimmed).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func sort(_ songs: [SongRecord], by sort: SongSort) -> [SongRecord] {
        switch sort {
        case .plays:
            return songs.sorted { lhs, rhs in
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                return titleOrder(lhs, rhs)
            }
        case .time:
            return songs.sorted { lhs, rhs in
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                return titleOrder(lhs, rhs)
            }
        case .skips:
            return songs.sorted { lhs, rhs in
                if lhs.totalSkips != rhs.totalSkips { return lhs.totalSkips > rhs.totalSkips }
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                return titleOrder(lhs, rhs)
            }
        case .title:
            return songs.sorted(by: titleOrder)
        }
    }

    private static func titleOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        let left = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if left != .orderedSame { return left == .orderedAscending }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        let leftArtist = (lhs.displayArtist ?? "").localizedCaseInsensitiveCompare(rhs.displayArtist ?? "")
        if leftArtist != .orderedSame { return leftArtist == .orderedAscending }
        return lhs.id < rhs.id
    }

    static func monthTitle(_ month: String) -> String {
        StatisticsPresentation.periodTitle(for: month)
    }

    static func sourceSummary(sourcePath: String?, through: String, songCount: Int) -> String {
        let throughText = CivilDate.parseISO(through)?.monthDayYear ?? through
        let label = "\(songCount) \(songCount == 1 ? "song" : "songs")"
        if let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" {
            return "Source · \(SongsArchive.fileName) beside dashboard.json · through \(throughText) · \(label)"
        }
        return "Source · \(SongsArchive.fileName) · through \(throughText) · \(label)"
    }
}
