import Foundation

// MARK: - Sibling song history handoff

/// Monthly per-song history stored in `listening.duckdb` (or in a standalone
/// legacy `songs.json` fixture beside `dashboard.json` outside managed
/// generations). Unlike trimmed top-100 ranks, this carries every song so the
/// explorer can search beyond the top 100.
struct SongsArchive: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let through: String
    let songs: [SongRecord]
    private let isNormalized: Bool

    init(schemaVersion: Int, through: String, songs: [SongRecord], isNormalized: Bool = false) {
        self.schemaVersion = schemaVersion
        self.through = through
        self.songs = songs
        self.isNormalized = isNormalized
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, through, songs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        through = try container.decode(String.self, forKey: .through)
        songs = try container.decode([SongRecord].self, forKey: .songs)
        isNormalized = false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(through, forKey: .through)
        try container.encode(songs, forKey: .songs)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.through == rhs.through && lhs.songs == rhs.songs
    }

    static let fileName = "songs.json"

    /// Resolves the sibling `songs.json` file URL for a standalone legacy
    /// `dashboard.json` fixture outside managed snapshot generations.
    static func siblingURL(beside path: String?) -> URL? {
        ListeningDatabaseLocation.standaloneReport(named: fileName, beside: path)
    }

    /// Loads song history from `listening.duckdb` (direct URL or sibling of a
    /// legacy dashboard fixture). Explicit standalone dashboard fixtures may
    /// still resolve a sibling `songs.json` when no database is present.
    static func load(beside path: String?) -> Self? {
        if let database = ListeningDatabaseLocation.url(beside: path) {
            do {
                return try SongsDatabaseReader.read(database)
            } catch {
                return nil
            }
        }
        guard let file = siblingURL(beside: path),
              let data = try? Data(contentsOf: file) else { return nil }
        guard let archive = decode(data),
              HandoffContract.throughCompatibleWithDashboard(archive.through, besideDashboardPath: path) else { return nil }
        return archive
    }

    static func isDirectDatabasePath(_ path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        return URL(fileURLWithPath: path).lastPathComponent == ListeningDatabaseLocation.fileName
    }

    /// Whether the async explorer should attempt a load for this source path.
    static func hasSource(beside path: String?) -> Bool {
        if ListeningDatabaseLocation.url(beside: path) != nil { return true }
        guard let file = siblingURL(beside: path) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    static func decode(_ data: Data) -> Self? {
        guard let raw = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return normalized(raw)
    }

    /// Validates the v1 contract: unique non-empty clean song ids and titles,
    /// clean artists, an ISO `through` date, valid `YYYY-MM` months on or
    /// before `through`, non-negative monthly counts, and safe totals. Months
    /// are ordered chronologically.
    static func normalized(_ archive: Self, checkCancellation: Bool = false) -> Self? {
        if archive.isNormalized { return archive }
        guard archive.schemaVersion == 1,
              let throughDay = CivilDate.parseISO(archive.through),
              CivilDate.isSupported(throughDay) else { return nil }
        let throughMonth = String(archive.through.prefix(7))
        var ids = Set<String>()
        ids.reserveCapacity(archive.songs.count)
        var songs: [SongRecord] = []
        songs.reserveCapacity(archive.songs.count)
        for (idx, song) in archive.songs.enumerated() {
            if checkCancellation && idx & 255 == 0 && Task.isCancelled { return nil }
            guard isNonBlankCleanText(song.id),
                  ids.insert(song.id).inserted,
                  isNonBlankCleanText(song.title),
                  song.artist.map({ Self.isCleanText($0) }) ?? true,
                  song.durationMS.map({ $0 >= 0 }) ?? true else { return nil }
            var played: Int64 = 0
            var skipped: Int64 = 0
            var observed: Int64 = 0
            var isSorted = true
            var previousMonth: String?
            // Sorted months are unique when adjacent duplicates are rejected, so
            // only unsorted input needs a per-song Set for duplicate detection.
            var seenMonths: Set<String>?
            let monthList = song.months
            for index in monthList.indices {
                let entry = monthList[index]
                guard validMonth(entry.month),
                      entry.month <= throughMonth,
                      entry.plays >= 0, entry.skips >= 0, entry.milliseconds >= 0 else { return nil }
                if let previousMonth {
                    if entry.month == previousMonth { return nil }
                    if entry.month < previousMonth {
                        isSorted = false
                        if seenMonths == nil {
                            var prior = Set<String>()
                            prior.reserveCapacity(monthList.count)
                            for earlier in monthList[..<index] {
                                prior.insert(earlier.month)
                            }
                            seenMonths = prior
                        }
                    }
                }
                if seenMonths != nil, !seenMonths!.insert(entry.month).inserted {
                    return nil
                }
                previousMonth = entry.month
                let (nextPlayed, playedOverflow) = played.addingReportingOverflow(Int64(entry.plays))
                let (nextSkipped, skippedOverflow) = skipped.addingReportingOverflow(Int64(entry.skips))
                let (nextObserved, observedOverflow) = observed.addingReportingOverflow(entry.milliseconds)
                guard !playedOverflow, !skippedOverflow, !observedOverflow else { return nil }
                played = nextPlayed
                skipped = nextSkipped
                observed = nextObserved
            }
            // Keep within Int bounds for deterministic presentation totals.
            guard played <= Int64(Int.max), skipped <= Int64(Int.max),
                  observed <= Int64(Int.max) else { return nil }
            let totalsMatch = song.totalPlays == Int(played)
                && song.totalSkips == Int(skipped)
                && song.totalMilliseconds == observed
            if isSorted && totalsMatch {
                // Already ascending with validated, identical totals: reuse the
                // value without rebuilding its month array or re-summing.
                songs.append(song)
            } else {
                let entries: [SongMonth]
                if isSorted {
                    entries = song.months
                } else {
                    var sorted = song.months
                    sorted.sort { $0.month < $1.month }
                    entries = sorted
                }
                songs.append(song.replacingMonths(entries))
            }
        }
        return Self(schemaVersion: 1, through: archive.through, songs: songs, isNormalized: true)
    }

    /// Equivalent to `!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    /// && HandoffContract.isCleanText(value)`, without allocating a trimmed copy.
    private static func isNonBlankCleanText(_ value: String) -> Bool {
        var hasContent = false
        var isASCII = true
        for byte in value.utf8 {
            if byte < 0x20 || byte == 0x7F { return false }
            if byte < 0x80 {
                if byte != 0x20 { hasContent = true }
            } else {
                isASCII = false
                hasContent = true
            }
        }
        guard hasContent else { return false }
        if isASCII { return true }
        return value.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// Equivalent to `HandoffContract.isCleanText(value)`.
    private static func isCleanText(_ value: String) -> Bool {
        !value.utf8.contains { $0 < 0x20 || $0 == 0x7F }
    }

    static func validMonth(_ value: String) -> Bool {
        if let valid = value.utf8.withContiguousStorageIfAvailable({ validMonthBytes($0) }) {
            return valid
        }
        return Array(value.utf8).withUnsafeBufferPointer { validMonthBytes($0) }
    }

    private static func validMonthBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count == 7,
              bytes[4] == 45,
              let y0 = asciiDigit(bytes[0]), let y1 = asciiDigit(bytes[1]),
              let y2 = asciiDigit(bytes[2]), let y3 = asciiDigit(bytes[3]),
              let m0 = asciiDigit(bytes[5]), let m1 = asciiDigit(bytes[6]) else {
            return false
        }
        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        return CivilDate.supportedYears.contains(year) && (1...12).contains(month)
    }

    private static func asciiDigit(_ byte: UInt8) -> Int? {
        (48...57).contains(byte) ? Int(byte - 48) : nil
    }
}
