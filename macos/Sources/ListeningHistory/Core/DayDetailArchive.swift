import Foundation


/// Per-day title-level rows from `listening.duckdb` (`v_day_detail_events` plus
/// `v_day_play_coverage`). Missing fields stay `nil` and are never coerced to
/// placeholder strings.
struct DayPlayCoverage: Sendable, Equatable {
    let available: Bool?
    let through: String?
    let matchedDayRows: Int?
    let unmatchedDayRows: Int?
    let ambiguousKeys: Int?
    let unavailableReason: String?
}

struct DayDetailRow: Sendable, Equatable {
    let title: String?
    let album: String?
    let artist: String?
    let genre: String?
    let reason: String?
    let milliseconds: Int64
    let plays: Int?
    let skips: Int?
    let playSource: String?
    let recordingID: Int64?
    let trackID: Int64?
    let artistIDs: [Int64]?
    let artistNames: [String]?

    init(
        title: String?,
        album: String?,
        artist: String?,
        genre: String?,
        reason: String?,
        milliseconds: Int64,
        plays: Int? = nil,
        skips: Int? = nil,
        playSource: String? = nil,
        recordingID: Int64? = nil,
        trackID: Int64? = nil,
        artistIDs: [Int64]? = nil,
        artistNames: [String]? = nil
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
        self.recordingID = recordingID
        self.trackID = trackID
        self.artistIDs = artistIDs
        self.artistNames = artistNames
    }
}

/// Read-only snapshot of day detail rows, loaded from `listening.duckdb` for
/// runtime callers or constructed in memory by focused tests.
struct DayDetailArchive: Sendable, Equatable {
    let days: [String: [DayDetailRow]]
    let playCoverage: DayPlayCoverage?

    init(days: [String: [DayDetailRow]], playCoverage: DayPlayCoverage? = nil) {
        self.days = days
        self.playCoverage = playCoverage
    }

    /// Loads all day-detail rows from `listening.duckdb`.
    static func load(beside sourcePath: String?) -> DayDetailArchive? {
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else { return nil }
        return try? DayDetailDatabaseReader.readAll(at: url)
    }

    func rows(for isoDay: String) -> [DayDetailRow]? {
        days[isoDay]
    }
}
