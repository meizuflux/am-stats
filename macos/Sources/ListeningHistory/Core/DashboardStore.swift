import Foundation

// MARK: - Loader (absolute path, schemaVersion 1, no bundled data)

enum ListeningDataLoader {
    enum LoadError: LocalizedError, Equatable {
        case pathMissing
        case pathNotAbsolute(String)
        case fileMissing(String)
        case unreadable(path: String, reason: String)
        case invalidJSON(path: String, reason: String)
        case unsupportedSchema(path: String, found: Int)
        case invalidEndDate(path: String, raw: String)
        case invalidRow(path: String, index: Int, reason: String)

        var errorDescription: String? {
            switch self {
            case .pathMissing:
                return """
                No dashboard snapshot path was supplied.

                This app bundles no listening data. Pass the absolute path of the shared handoff snapshot:
                  run.command /absolute/path/to/analysis/local/dashboard.json
                """
            case .pathNotAbsolute(let path):
                return """
                The snapshot path must be absolute: "\(path)"

                Example:
                  run.command /absolute/path/to/analysis/local/dashboard.json
                """
            case .fileMissing(let path):
                return """
                Missing dashboard snapshot at:
                \(path)

                This app bundles no listening data. Generate the shared handoff at analysis/local/dashboard.json from your local Apple Music export (schemaVersion 1: endDate plus rows of date, artist, genre, milliseconds), or launch with another snapshot:
                  macos/run.command /absolute/path/to/dashboard.json
                """
            case .unreadable(let path, let reason):
                return """
                Could not read the dashboard snapshot at:
                \(path)

                \(reason)
                """
            case .invalidJSON(let path, let reason):
                return """
                The dashboard snapshot at:
                \(path)
                is not valid schemaVersion 1 JSON.

                \(reason)

                Expected a UTF-8 JSON object with integer schemaVersion = 1, endDate (ISO YYYY-MM-DD), and rows containing date, nullable artist, nullable genre, and positive integer milliseconds.
                """
            case .unsupportedSchema(let path, let found):
                return """
                Unsupported dashboard snapshot schemaVersion \(found) at:
                \(path)

                This app supports schemaVersion 1 only. Regenerate the shared handoff at analysis/local/dashboard.json with schemaVersion 1.
                """
            case .invalidEndDate(let path, let raw):
                return """
                The dashboard snapshot at:
                \(path)
                has an invalid endDate: "\(raw)".

                Expected endDate to be an ISO civil date in YYYY-MM-DD form representing the latest included local day.
                """
            case .invalidRow(let path, let index, let reason):
                return """
                The dashboard snapshot at:
                \(path)
                has an invalid row \(index + 1): \(reason)

                Each row needs a valid ISO YYYY-MM-DD date, nullable string artist and genre, and a positive integer milliseconds value.
                """
            }
        }
    }

    private enum DecodeIssue: Error {
        case unsupportedSchema(Int)
        case invalidEndDate(String)
    }

    /// Single-pass decode: validates header fields before decoding rows so error
    /// precedence matches the historical two-pass loader.
    private struct DocumentEnvelope: Decodable {
        let schemaVersion: Int
        let endDate: String
        let rows: [DashboardRow]

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, endDate, rows
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            let endDate = try container.decode(String.self, forKey: .endDate)
            guard schemaVersion == 1 else {
                throw DecodeIssue.unsupportedSchema(schemaVersion)
            }
            guard CivilDate.parseISO(endDate) != nil else {
                throw DecodeIssue.invalidEndDate(endDate)
            }
            self.schemaVersion = schemaVersion
            self.endDate = endDate
            self.rows = try container.decode([DashboardRow].self, forKey: .rows)
        }
    }

    struct LoadedSnapshot: Sendable {
        let document: DashboardDocument
        let endDate: CivilDate
        let url: URL
    }

    private static func containsControlCharacter(_ value: String) -> Bool {
        for byte in value.utf8 {
            if byte == 0 || (byte >= 10 && byte <= 13) { return true }
        }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if v == 0x85 || v == 0x2028 || v == 0x2029 { return true }
        }
        return false
    }

    static func validateAbsolutePath(_ path: String) throws -> URL {
        let trimmed = path
        guard !trimmed.isEmpty else { throw LoadError.pathMissing }
        guard (trimmed as NSString).isAbsolutePath else {
            throw LoadError.pathNotAbsolute(trimmed)
        }
        return URL(fileURLWithPath: trimmed)
    }

    static func load(atPath path: String) throws -> LoadedSnapshot {
        let url = try validateAbsolutePath(path)
        let displayPath = url.path

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: displayPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw LoadError.fileMissing(displayPath)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LoadError.unreadable(path: displayPath, reason: error.localizedDescription)
        }

        let envelope: DocumentEnvelope
        do {
            envelope = try JSONDecoder().decode(DocumentEnvelope.self, from: data)
        } catch let issue as DecodeIssue {
            switch issue {
            case .unsupportedSchema(let found):
                throw LoadError.unsupportedSchema(path: displayPath, found: found)
            case .invalidEndDate(let raw):
                throw LoadError.invalidEndDate(path: displayPath, raw: raw)
            }
        } catch {
            throw LoadError.invalidJSON(path: displayPath, reason: error.localizedDescription)
        }
        let endDate = CivilDate.parseISO(envelope.endDate)!
        guard CivilDate.isSupported(endDate) else {
            throw LoadError.invalidEndDate(path: displayPath, raw: envelope.endDate)
        }
        let document = DashboardDocument(
            schemaVersion: envelope.schemaVersion,
            endDate: envelope.endDate,
            rows: envelope.rows
        )

        let endDay = endDate.dayNumber
        var totalMilliseconds: Int64 = 0
        for (index, row) in document.rows.enumerated() {
            guard let rowDate = CivilDate.parseISO(row.date) else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "date is not a valid ISO YYYY-MM-DD civil date")
            }
            guard CivilDate.isSupported(rowDate) else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "date year is outside the supported 1900-2100 range")
            }
            guard rowDate.dayNumber <= endDay else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "date is after endDate; endDate must be the latest included local day")
            }
            guard endDay - rowDate.dayNumber <= CivilDate.maximumSupportedSpanDays else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "date span from endDate exceeds the supported 50-year limit")
            }
            guard row.milliseconds > 0 else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "milliseconds must be a positive integer")
            }
            if let artist = row.artist, containsControlCharacter(artist) {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "artist contains control characters")
            }
            if let genre = row.genre, containsControlCharacter(genre) {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "genre contains control characters")
            }
            guard let nextTotal = SafeMath.adding(totalMilliseconds, row.milliseconds) else {
                throw LoadError.invalidRow(path: displayPath, index: index, reason: "aggregate milliseconds exceed the supported Int64 total")
            }
            totalMilliseconds = nextTotal
        }

        return LoadedSnapshot(document: document, endDate: endDate, url: url)
    }
}

// MARK: - Snapshot value types

struct DashboardSnapshot: Sendable {
    let endDateISO: String
    let endDayNumber: Int
    let windowStartDayNumber: Int
    let dayCount: Int
    let dateSpanLabel: String
    let range: TimeRange
    /// Selected custom window length in days when `range == .custom`.
    let customDayCount: Int?
    let selectedArtist: String?
    let selectedArtistIndex: Int?
    let selectedArtistIsUnknown: Bool
    let windowTotalMilliseconds: Int64
    let windowTotalMinutes: Int
    let totalMilliseconds: Int64
    let totalMinutes: Int
    let windowUniqueArtistsCount: Int
    let uniqueArtistsCount: Int
    let windowGenreCount: Int
    let selectedArtistShareOfWindow: Double
    let selectedArtistRank: Int?
    let selectedArtistGenre: String?
    let dailyAverageMilliseconds: Double
    let dailyAverageMinutes: Double
    let activeDaysCount: Int
    let peakDay: DailyPoint?
    let dailySeries: [DailyPoint]
    let maxDailyMilliseconds: Int64
    let maxDailyMinutes: Int
    let yAxisUpperBound: Double
    let chartBuckets: [ChartBucket]
    let chartGranularity: ChartGranularity
    let chartAverageMinutes: Double
    let rankedArtists: [ArtistStat]
    let unassignedArtist: UnassignedArtistStat?
    let visibleArtists: [ArtistStat]
    let totalRankedArtistCount: Int
    let maxVisibleArtists: Int
    let pinnedSelectedArtist: Bool
    let maxArtistMilliseconds: Int64
    let maxArtistMinutes: Int
    let genreBreakdown: [GenreStat]
    let totalGenreCount: Int
    let otherGenreMemberCount: Int
    let topGenreName: String
}

// MARK: - Store

final class DashboardStore: @unchecked Sendable {
    static let maxVisibleArtists = 10
    static let maxGenreSegments = 8

    let entries: [IndexedEntry]
    let artistNames: [String]
    let artistIsUnknown: [Bool]
    let genreNames: [String]
    let genreIsUnknown: [Bool]
    let artistPrimaryGenreIndex: [Int]
    let endDate: CivilDate
    let endDayNumber: Int
    let allTimeStartDayNumber: Int
    let allTimeDayCount: Int
    let sourcePath: String?
    let loadError: String?

    private let artistIndexByName: [String: Int]
    private let dayMetadataCache: [CivilDate]
    private let rangeTotals: [TimeRange: Int64]
    private struct SnapshotKey: Hashable {
        let range: TimeRange
        let customDayCount: Int?
        let endDayNumber: Int
        let allTimeStartDayNumber: Int
        let allTimeDayCount: Int
        let selectedArtistIndex: Int?
    }
    private var snapshotCache: [SnapshotKey: DashboardSnapshot] = [:]

    private(set) var period: ListeningPeriod?
    private(set) var selectedRange: TimeRange = .days30
    private(set) var customDayCount: Int?
    private(set) var selectedArtistIndex: Int?
    private(set) var snapshot: DashboardSnapshot

    init(
        rawRows: [DashboardRow],
        endDate: CivilDate,
        sourcePath: String? = nil,
        loadError: String? = nil,
        archiveStartDate: CivilDate? = nil
    ) {
        self.sourcePath = sourcePath
        self.loadError = loadError
        self.endDate = endDate
        self.endDayNumber = endDate.dayNumber

        var artistMap: [String: Int] = [:]
        var artists: [String] = []
        var artistUnknown: [Bool] = []
        var artistGenreTotals: [[Int: Int64]] = []
        var unknownArtistIndex: Int?

        var genreMap: [String: Int] = [:]
        var genres: [String] = []
        var genreUnknown: [Bool] = []
        var unknownGenreIndex: Int?

        var artistIndexByRaw: [String: Int] = [:]
        var genreIndexByRaw: [String: Int] = [:]
        var parsedDayByString: [String: Int] = [:]

        func normalizedAttribution(_ raw: String) -> String? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        func genreIndex(for raw: String?) -> Int {
            if let raw, let cached = genreIndexByRaw[raw] { return cached }
            let name = raw.flatMap(normalizedAttribution)
            let result: Int
            if let name {
                if let existing = genreMap[name] {
                    result = existing
                } else {
                    let idx = genres.count
                    genreMap[name] = idx
                    genres.append(name)
                    genreUnknown.append(false)
                    result = idx
                }
            } else {
                if let existing = unknownGenreIndex {
                    result = existing
                } else {
                    let idx = genres.count
                    genres.append("Unknown genre")
                    genreUnknown.append(true)
                    unknownGenreIndex = idx
                    result = idx
                }
            }
            if let raw { genreIndexByRaw[raw] = result }
            return result
        }

        func artistIndex(for raw: String?) -> Int {
            if let raw, let cached = artistIndexByRaw[raw] { return cached }
            let name = raw.flatMap(normalizedAttribution)
            let result: Int
            if let name {
                if let existing = artistMap[name] {
                    result = existing
                } else {
                    let idx = artists.count
                    artistMap[name] = idx
                    artists.append(name)
                    artistUnknown.append(false)
                    artistGenreTotals.append([:])
                    result = idx
                }
            } else {
                if let existing = unknownArtistIndex {
                    result = existing
                } else {
                    let idx = artists.count
                    artists.append(UnassignedArtistStat.displayName)
                    artistUnknown.append(true)
                    artistGenreTotals.append([:])
                    unknownArtistIndex = idx
                    result = idx
                }
            }
            if let raw { artistIndexByRaw[raw] = result }
            return result
        }

        let endDay = endDate.dayNumber
        var indexed: [IndexedEntry] = []
        indexed.reserveCapacity(rawRows.count)
        var allTimeTotal: Int64 = 0
        var total7: Int64 = 0
        var total30: Int64 = 0
        var total90: Int64 = 0

        for row in rawRows {
            let parsedDay: Int
            if let cached = parsedDayByString[row.date] {
                parsedDay = cached
            } else {
                guard let parsed = CivilDate.parseISO(row.date) else { continue }
                parsedDay = parsed.dayNumber
                parsedDayByString[row.date] = parsedDay
            }
            let daysAgo = endDay - parsedDay
            guard daysAgo >= 0, daysAgo <= CivilDate.maximumSupportedSpanDays else { continue }
            let gIdx = genreIndex(for: row.genre)
            let aIdx = artistIndex(for: row.artist)
            let ms = row.milliseconds
            artistGenreTotals[aIdx][gIdx] = SafeMath.saturatingAdd(artistGenreTotals[aIdx][gIdx] ?? 0, ms)
            allTimeTotal = SafeMath.saturatingAdd(allTimeTotal, ms)
            if daysAgo < 7 { total7 = SafeMath.saturatingAdd(total7, ms) }
            if daysAgo < 30 { total30 = SafeMath.saturatingAdd(total30, ms) }
            if daysAgo < 90 { total90 = SafeMath.saturatingAdd(total90, ms) }
            indexed.append(IndexedEntry(
                daysAgo: daysAgo,
                artistIndex: aIdx,
                genreIndex: gIdx,
                milliseconds: ms
            ))
        }

        // Sort oldest -> newest so days are contiguous for active-day tracking.
        var alreadySorted = true
        if indexed.count > 1 {
            for i in 1..<indexed.count where indexed[i - 1].daysAgo < indexed[i].daysAgo {
                alreadySorted = false
                break
            }
        }
        if !alreadySorted {
            indexed.sort { $0.daysAgo > $1.daysAgo }
        }

        // Primary genre per artist = largest total milliseconds; ties by genre display name.
        let primaryGenres: [Int] = artistGenreTotals.enumerated().map { (aIdx, totals) in
            guard !totals.isEmpty else { return 0 }
            let best = totals.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                let ln = genres[lhs.key]
                let rn = genres[rhs.key]
                return ln > rn
            }
            _ = aIdx
            return best?.key ?? 0
        }

        let maxDaysAgo = indexed.reduce(0) { partial, entry in
            entry.daysAgo >= 0 ? max(partial, entry.daysAgo) : partial
        }
        let derivedAllTimeStart = endDay - maxDaysAgo
        let earliestSupportedStart = endDay - CivilDate.maximumSupportedSpanDays
        let archiveStart = archiveStartDate.map { min(derivedAllTimeStart, $0.dayNumber) }
        let allTimeStart = max(archiveStart ?? derivedAllTimeStart, earliestSupportedStart)
        let allTimeCount = max(1, endDay - allTimeStart + 1)
        let cacheCount = max(allTimeCount, 90)
        let metadataCache = (0..<cacheCount).map {
            CivilDate.fromDayNumber(endDay - $0)
        }

        self.entries = indexed
        self.artistNames = artists
        self.artistIsUnknown = artistUnknown
        self.genreNames = genres
        self.genreIsUnknown = genreUnknown
        self.artistPrimaryGenreIndex = primaryGenres
        self.artistIndexByName = artistMap
        self.allTimeStartDayNumber = allTimeStart
        self.allTimeDayCount = allTimeCount
        self.dayMetadataCache = metadataCache
        self.rangeTotals = [
            .days7: total7,
            .days30: total30,
            .days90: total90,
            .allTime: allTimeTotal
        ]

        let initialSnapshot = Self.buildSnapshot(
            entries: indexed,
            artistNames: artists,
            artistIsUnknown: artistUnknown,
            genreNames: genres,
            genreIsUnknown: genreUnknown,
            artistPrimaryGenreIndex: primaryGenres,
            artistIndexByName: artistMap,
            endDate: endDate,
            endDayNumber: endDay,
            allTimeStartDayNumber: allTimeStart,
            allTimeDayCount: allTimeCount,
            dayMetadataCache: metadataCache,
            range: .days30,
            customDayCount: nil,
            selectedArtistIndex: nil
        )
        self.snapshot = initialSnapshot
        self.snapshotCache = [
            SnapshotKey(
                range: .days30,
                customDayCount: nil,
                endDayNumber: endDay,
                allTimeStartDayNumber: allTimeStart,
                allTimeDayCount: allTimeCount,
                selectedArtistIndex: nil
            ): initialSnapshot
        ]
    }

    static func failed(loadError: String, sourcePath: String?) -> DashboardStore {
        let placeholder = CivilDate(year: 1970, month: 1, day: 1)
        return DashboardStore(rawRows: [], endDate: placeholder, sourcePath: sourcePath, loadError: loadError)
    }

    /// Loads the shared handoff snapshot from an absolute path. A direct
    /// `listening.duckdb` path is read through the cached read-only handle
    /// with its archive coverage boundaries; standalone JSON fixtures keep the
    /// existing literal loader. Errors are captured in `loadError` so the
    /// window can present missing-data instructions.
    static func load(path: String) -> DashboardStore {
        let isDatabasePath = URL(fileURLWithPath: path).pathExtension.lowercased() == "duckdb"
        if isDatabasePath {
            do {
                let url = try ListeningDataLoader.validateAbsolutePath(path)
                let snapshot = try ListeningDatabase.dashboardSnapshot(at: url)
                let endDate = try databaseEndDate(
                    coverage: snapshot.coverage, rows: snapshot.rows)
                let archiveStart = try databaseArchiveStart(
                    coverage: snapshot.coverage, endDate: endDate)
                return DashboardStore(
                    rawRows: snapshot.rows,
                    endDate: endDate,
                    sourcePath: url.path,
                    loadError: nil,
                    archiveStartDate: archiveStart
                )
            } catch let error as ListeningDatabaseError {
                let detail = error.errorDescription ?? "The listening database could not be read."
                let message = "Could not open listening database at:\n\(path)\n\n\(detail)"
                return failed(loadError: message, sourcePath: path.isEmpty ? nil : path)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return failed(loadError: message, sourcePath: path.isEmpty ? nil : path)
            }
        }
        do {
            let loaded = try ListeningDataLoader.load(atPath: path)
            return DashboardStore(
                rawRows: loaded.document.rows,
                endDate: loaded.endDate,
                sourcePath: loaded.url.path,
                loadError: nil
            )
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return failed(loadError: message, sourcePath: path.isEmpty ? nil : path)
        }
    }

    private static func validCoverageDate(_ raw: String?) -> CivilDate? {
        guard let raw, !raw.isEmpty, let date = CivilDate.parseISO(raw),
              CivilDate.isSupported(date) else { return nil }
        return date
    }

    private static func databaseEndDate(
        coverage: ListeningDatabaseCoverage,
        rows: [DashboardRow]
    ) throws -> CivilDate {
        if let raw = coverage.activityEndDate, !raw.isEmpty {
            guard let date = validCoverageDate(raw) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            return date
        }
        let rowDates = rows.compactMap { row -> CivilDate? in
            guard let date = CivilDate.parseISO(row.date), CivilDate.isSupported(date) else {
                return nil
            }
            return date
        }
        if let latest = rowDates.max(by: { $0.dayNumber < $1.dayNumber }) { return latest }
        if let dailyEnd = validCoverageDate(coverage.dailyTracksThroughDate) {
            return dailyEnd
        }
        let components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        if let year = components.year, let month = components.month, let day = components.day {
            let today = CivilDate(year: year, month: month, day: day)
            if CivilDate.isSupported(today) { return today }
        }
        return CivilDate(year: 1970, month: 1, day: 1)
    }

    private static func databaseArchiveStart(
        coverage: ListeningDatabaseCoverage,
        endDate: CivilDate
    ) throws -> CivilDate? {
        guard let raw = coverage.activityStartDate, !raw.isEmpty else { return nil }
        guard let start = validCoverageDate(raw),
              start.dayNumber <= endDate.dayNumber,
              endDate.dayNumber - start.dayNumber <= CivilDate.maximumSupportedSpanDays else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return start
    }

    var isDefaultState: Bool {
        selectedRange == .days30 && selectedArtistIndex == nil && customDayCount == nil
    }

    /// Maximum custom window supported by the available history.
    var maxCustomRangeDays: Int { max(1, allTimeDayCount) }

    static func clampCustomDays(_ days: Int, maxDays: Int) -> Int {
        min(max(1, days), max(1, maxDays))
    }

    @discardableResult
    func setRange(_ range: TimeRange) -> Bool {
        if range == .custom {
            return setCustomRange(days: customDayCount ?? 30)
        }
        guard range != selectedRange || period != nil || customDayCount != nil else { return false }
        period = nil
        selectedRange = range
        customDayCount = nil

        // Clear the selected artist if they have zero recorded time in the new window.
        if let artist = selectedArtistIndex {
            let count = windowDayCount(for: range)
            let present = entries.contains {
                $0.daysAgo >= 0 && $0.daysAgo < count && $0.artistIndex == artist
            }
            if !present {
                selectedArtistIndex = nil
            }
        }
        recompute()
        return true
    }

    /// Selects a custom last-N-days window anchored at the snapshot end date.
    /// Values are clamped to 1...maxCustomRangeDays.
    @discardableResult
    func setCustomRange(days: Int) -> Bool {
        let clamped = Self.clampCustomDays(days, maxDays: maxCustomRangeDays)
        guard selectedRange != .custom || customDayCount != clamped || period != nil else { return false }
        period = nil
        selectedRange = .custom
        customDayCount = clamped

        if let artist = selectedArtistIndex {
            let present = entries.contains {
                $0.daysAgo >= 0 && $0.daysAgo < clamped && $0.artistIndex == artist
            }
            if !present {
                selectedArtistIndex = nil
            }
        }
        recompute()
        return true
    }

    @discardableResult
    func toggleArtist(index: Int) -> Bool {
        guard index >= 0, index < artistNames.count else { return false }
        selectedArtistIndex = (selectedArtistIndex == index) ? nil : index
        recompute()
        return true
    }

    @discardableResult
    func toggleArtist(named name: String) -> Bool {
        guard let idx = artistIndexByName[name] else { return false }
        return toggleArtist(index: idx)
    }

    @discardableResult
    func clearArtistFilter() -> Bool {
        guard selectedArtistIndex != nil else { return false }
        selectedArtistIndex = nil
        recompute()
        return true
    }

    @discardableResult
    func reset() -> Bool {
        guard !isDefaultState else { return false }
        period = nil
        selectedRange = .days30
        customDayCount = nil
        selectedArtistIndex = nil
        recompute()
        return true
    }

    func windowDayCount(for range: TimeRange) -> Int {
        if range.isCustom {
            return Self.clampCustomDays(customDayCount ?? 30, maxDays: maxCustomRangeDays)
        }
        return range.isAllTime ? allTimeDayCount : range.dayCount
    }

    func computeTotalMilliseconds(for range: TimeRange) -> Int64 {
        if let cached = rangeTotals[range] { return cached }
        let count = windowDayCount(for: range)
        var total: Int64 = 0
        for entry in entries where entry.daysAgo >= 0 && entry.daysAgo < count {
            total = SafeMath.saturatingAdd(total, entry.milliseconds)
        }
        return total
    }

    /// Entries for one calendar day. `entries` is sorted oldest -> newest
    /// (daysAgo descending), so each day is a contiguous slice.
    func entries(forDaysAgo target: Int) -> ArraySlice<IndexedEntry> {
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].daysAgo > target { lo = mid + 1 } else { hi = mid }
        }
        let start = lo
        lo = start
        hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].daysAgo >= target { lo = mid + 1 } else { hi = mid }
        }
        return entries[start..<lo]
    }

    /// Entries whose calendar day falls inside `days` (absolute day numbers).
    /// Entries are sorted by daysAgo descending, so this is a contiguous slice.
    func entries(inDays days: ClosedRange<Int>) -> ArraySlice<IndexedEntry> {
        let minDaysAgo = endDayNumber - days.upperBound
        let maxDaysAgo = endDayNumber - days.lowerBound
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].daysAgo > maxDaysAgo { lo = mid + 1 } else { hi = mid }
        }
        let start = lo
        lo = start
        hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].daysAgo >= minDaysAgo { lo = mid + 1 } else { hi = mid }
        }
        return entries[start..<lo]
    }

    func computeTotalMinutes(for range: TimeRange) -> Int {
        FormatSupport.roundedMinutes(milliseconds: computeTotalMilliseconds(for: range))
    }

    /// Per-day totals keyed by civil dayNumber inside `range`, optionally filtered to one artist.
    func dailyTotals(in range: ClosedRange<Int>, artistIndex: Int?) -> [Int: Int64] {
        var totals: [Int: Int64] = [:]
        for entry in entries where entry.daysAgo >= 0 {
            if let artistIndex, entry.artistIndex != artistIndex { continue }
            let dayNum = endDayNumber - entry.daysAgo
            guard range.contains(dayNum) else { continue }
            totals[dayNum] = SafeMath.saturatingAdd(totals[dayNum] ?? 0, entry.milliseconds)
        }
        return totals
    }

    func selectPeriod(_ value: ListeningPeriod) {
        guard value.days.lowerBound >= allTimeStartDayNumber, value.days.upperBound <= endDayNumber else { return }
        if value == period && selectedRange == .allTime { return }
        period = value
        selectedRange = .allTime
        customDayCount = nil
        // Keep artist context when drilling into an empty month so stepping back
        // to the parent year still shows the same filtered calendar.
        if value.kind != .month, let artist = selectedArtistIndex, !entries.contains(where: {
            $0.artistIndex == artist && value.days.contains(endDayNumber - $0.daysAgo)
        }) {
            selectedArtistIndex = nil
        }
        recompute()
    }

    private func recompute() {
        let end = period?.days.upperBound ?? endDayNumber
        let startDay = period?.days.lowerBound ?? allTimeStartDayNumber
        let allCount = period?.days.count ?? allTimeDayCount
        let activeCustomDays: Int? = selectedRange.isCustom
            ? Self.clampCustomDays(customDayCount ?? 30, maxDays: max(1, allTimeDayCount))
            : nil
        let key = SnapshotKey(
            range: selectedRange,
            customDayCount: activeCustomDays,
            endDayNumber: end,
            allTimeStartDayNumber: startDay,
            allTimeDayCount: allCount,
            selectedArtistIndex: selectedArtistIndex
        )
        if let cached = snapshotCache[key] {
            snapshot = cached
            return
        }
        let built = Self.buildSnapshot(
            entries: entries,
            artistNames: artistNames,
            artistIsUnknown: artistIsUnknown,
            genreNames: genreNames,
            genreIsUnknown: genreIsUnknown,
            artistPrimaryGenreIndex: artistPrimaryGenreIndex,
            artistIndexByName: artistIndexByName,
            endDate: CivilDate.fromDayNumber(end),
            endDayNumber: end,
            allTimeStartDayNumber: startDay,
            allTimeDayCount: allCount,
            dayMetadataCache: dayMetadataCache,
            range: selectedRange,
            customDayCount: activeCustomDays,
            selectedArtistIndex: selectedArtistIndex,
            endOffset: endDayNumber - end
        )
        if snapshotCache.count >= 48 { snapshotCache.removeAll(keepingCapacity: true) }
        snapshotCache[key] = built
        snapshot = built
    }

    private static func buildSnapshot(
        entries: [IndexedEntry],
        artistNames: [String],
        artistIsUnknown: [Bool],
        genreNames: [String],
        genreIsUnknown: [Bool],
        artistPrimaryGenreIndex: [Int],
        artistIndexByName: [String: Int],
        endDate: CivilDate,
        endDayNumber: Int,
        allTimeStartDayNumber: Int,
        allTimeDayCount: Int,
        dayMetadataCache: [CivilDate],
        range: TimeRange,
        customDayCount: Int? = nil,
        selectedArtistIndex: Int?,
        endOffset: Int = 0
    ) -> DashboardSnapshot {
        let dayCount: Int
        let startDayNumber: Int
        let resolvedCustomDays: Int?
        if range.isCustom {
            let requested = max(1, customDayCount ?? 30)
            // Custom windows are anchored at the dashboard end date and never
            // extend past the earliest available history day.
            let available = max(1, allTimeDayCount - endOffset)
            let clamped = min(requested, available)
            dayCount = clamped
            resolvedCustomDays = clamped
            startDayNumber = endDayNumber - (clamped - 1)
        } else {
            dayCount = range.isAllTime ? allTimeDayCount : range.dayCount
            resolvedCustomDays = nil
            startDayNumber = range.startDayNumber(endDayNumber: endDayNumber, earliestDayNumber: allTimeStartDayNumber)
        }
        let artistCount = artistNames.count
        let genreCount = genreNames.count
        let activeSelectedIndex = selectedArtistIndex.flatMap { $0 >= 0 && $0 < artistCount ? $0 : nil }

        var windowArtistMilliseconds = [Int64](repeating: 0, count: artistCount)
        var windowArtistActiveDays = [Int](repeating: 0, count: artistCount)
        var windowGenreMilliseconds = [Int64](repeating: 0, count: genreCount)
        var windowTotalMilliseconds: Int64 = 0

        var filteredTotalMilliseconds: Int64 = 0
        var filteredGenreMilliseconds = [Int64](repeating: 0, count: genreCount)
        var dailyMilliseconds = [Int64](repeating: 0, count: dayCount)
        var dailyPerArtist = [[Int: Int64]](repeating: [:], count: dayCount)
        var lastActiveSlot = [Int](repeating: -1, count: artistCount)

        // Entries are sorted oldest -> newest (daysAgo descending), so the
        // active window is a contiguous slice; skip out-of-window rows entirely.
        let maxRawDaysAgo = endOffset + dayCount - 1
        var windowStart = 0
        var windowEnd = entries.count
        do {
            var lo = 0
            var hi = entries.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if entries[mid].daysAgo > maxRawDaysAgo { lo = mid + 1 } else { hi = mid }
            }
            windowStart = lo
            lo = windowStart
            hi = entries.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if entries[mid].daysAgo >= endOffset { lo = mid + 1 } else { hi = mid }
            }
            windowEnd = lo
        }
        for entry in entries[windowStart..<windowEnd] {
            let daysAgo = entry.daysAgo - endOffset
            let daySlot = (dayCount - 1) - daysAgo // 0 = oldest, dayCount-1 = endDate

            let ms = entry.milliseconds
            let aIdx = entry.artistIndex
            let gIdx = entry.genreIndex

            windowTotalMilliseconds = SafeMath.saturatingAdd(windowTotalMilliseconds, ms)
            windowArtistMilliseconds[aIdx] = SafeMath.saturatingAdd(windowArtistMilliseconds[aIdx], ms)
            windowGenreMilliseconds[gIdx] = SafeMath.saturatingAdd(windowGenreMilliseconds[gIdx], ms)
            if lastActiveSlot[aIdx] != daySlot {
                lastActiveSlot[aIdx] = daySlot
                windowArtistActiveDays[aIdx] += 1
            }

            if activeSelectedIndex == nil || activeSelectedIndex == aIdx {
                filteredTotalMilliseconds = SafeMath.saturatingAdd(filteredTotalMilliseconds, ms)
                filteredGenreMilliseconds[gIdx] = SafeMath.saturatingAdd(filteredGenreMilliseconds[gIdx], ms)
                dailyMilliseconds[daySlot] = SafeMath.saturatingAdd(dailyMilliseconds[daySlot], ms)
                dailyPerArtist[daySlot][aIdx] = SafeMath.saturatingAdd(dailyPerArtist[daySlot][aIdx] ?? 0, ms)
            }
        }

        var series: [DailyPoint] = []
        series.reserveCapacity(dayCount)
        var peak: DailyPoint?
        var activeDays = 0
        var maxDailyMilliseconds: Int64 = 0

        for slot in 0..<dayCount {
            let daysAgo = (dayCount - 1) - slot
            let civil = dayMetadataCache[daysAgo + endOffset]
            let totalMs = dailyMilliseconds[slot]
            if totalMs > 0 { activeDays += 1 }
            if totalMs > maxDailyMilliseconds { maxDailyMilliseconds = totalMs }

            var topIdx = -1
            var topMs: Int64 = 0
            var attributedCount = 0
            var hasUnknown = false
            for (aIdx, ms) in dailyPerArtist[slot] where ms > 0 {
                if artistIsUnknown[aIdx] {
                    hasUnknown = true
                    continue
                }
                attributedCount += 1
                if ms > topMs || (ms == topMs && topIdx >= 0 && artistNames[aIdx] < artistNames[topIdx]) {
                    topMs = ms
                    topIdx = aIdx
                }
            }

            let point = DailyPoint(
                isoDay: civil.isoString,
                shortLabel: civil.shortMonthDay,
                weekdayLabel: civil.axisWeekdayLabel,
                tooltipLabel: civil.tooltipLabel,
                milliseconds: totalMs,
                minutes: FormatSupport.roundedMinutes(milliseconds: totalMs),
                topArtist: topIdx >= 0 ? artistNames[topIdx] : nil,
                topArtistMilliseconds: topMs,
                topArtistMinutes: FormatSupport.roundedMinutes(milliseconds: topMs),
                artistCount: attributedCount,
                hasUnknownArtist: hasUnknown
            )
            series.append(point)

            if let currentPeak = peak {
                if point.milliseconds > currentPeak.milliseconds ||
                    (point.milliseconds == currentPeak.milliseconds && point.isoDay > currentPeak.isoDay) {
                    peak = point
                }
            } else {
                peak = point
            }
        }

        // Ranked artists: known artists only. The unassigned bucket is reported
        // separately and is never ranked as a person or counted as a unique artist.
        let windowDenom = Double(max(windowTotalMilliseconds, 1))
        var artistOrder: [Int] = []
        artistOrder.reserveCapacity(artistCount)
        for idx in 0..<artistCount where windowArtistMilliseconds[idx] > 0 && !artistIsUnknown[idx] {
            artistOrder.append(idx)
        }
        artistOrder.sort { lhs, rhs in
            let lv = windowArtistMilliseconds[lhs]
            let rv = windowArtistMilliseconds[rhs]
            if lv != rv { return lv > rv }
            return artistNames[lhs] < artistNames[rhs]
        }

        var ranked: [ArtistStat] = []
        ranked.reserveCapacity(artistOrder.count)
        var selectedRank: Int?
        let selectedGenre: String? = activeSelectedIndex.map { genreNames[artistPrimaryGenreIndex[$0]] }
        let selectedIsUnknown = activeSelectedIndex.map { artistIsUnknown[$0] } ?? false
        for (pos, idx) in artistOrder.enumerated() {
            let rank = pos + 1
            let genreName = genreNames[artistPrimaryGenreIndex[idx]]
            if activeSelectedIndex == idx {
                selectedRank = rank
            }
            let ms = windowArtistMilliseconds[idx]
            ranked.append(ArtistStat(
                rank: rank,
                index: idx,
                name: artistNames[idx],
                genre: genreName,
                milliseconds: ms,
                minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                share: Double(ms) / windowDenom,
                activeDays: windowArtistActiveDays[idx],
                isUnknown: artistIsUnknown[idx]
            ))
        }

        let unassignedArtist: UnassignedArtistStat? = {
            guard let unknownIndex = artistIsUnknown.firstIndex(of: true),
                  windowArtistMilliseconds[unknownIndex] > 0 else { return nil }
            let ms = windowArtistMilliseconds[unknownIndex]
            return UnassignedArtistStat(
                index: unknownIndex,
                milliseconds: ms,
                minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                share: Double(ms) / (windowTotalMilliseconds > 0 ? Double(windowTotalMilliseconds) : 1),
                activeDays: windowArtistActiveDays[unknownIndex]
            )
        }()

        let windowUniqueArtists = ranked.reduce(0) { $0 + ($1.isUnknown ? 0 : 1) }
        let windowGenreCount = (0..<genreCount).reduce(0) { partial, idx in
            partial + ((!genreIsUnknown[idx] && windowGenreMilliseconds[idx] > 0) ? 1 : 0)
        }
        let uniqueArtistsCount: Int = {
            if let activeSelectedIndex {
                if artistIsUnknown[activeSelectedIndex] { return 0 }
                return filteredTotalMilliseconds > 0 ? 1 : 0
            }
            return windowUniqueArtists
        }()

        // Genre breakdown (reflects current artist filter), before visibility grouping.
        let filteredDenom = Double(max(filteredTotalMilliseconds, 1))
        var genreOrder: [Int] = []
        genreOrder.reserveCapacity(genreCount)
        for idx in 0..<genreCount where filteredGenreMilliseconds[idx] > 0 {
            genreOrder.append(idx)
        }
        genreOrder.sort { lhs, rhs in
            let lv = filteredGenreMilliseconds[lhs]
            let rv = filteredGenreMilliseconds[rhs]
            if lv != rv { return lv > rv }
            return genreNames[lhs] < genreNames[rhs]
        }
        let fullGenres: [GenreStat] = genreOrder.map { idx in
            let ms = filteredGenreMilliseconds[idx]
            let winMs = windowGenreMilliseconds[idx]
            let unknown = genreIsUnknown[idx]
            return GenreStat(
                index: idx,
                key: unknown ? "genre:unknown" : "genre:\(idx)",
                name: unknown ? "Unknown genre" : genreNames[idx],
                milliseconds: ms,
                minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                share: Double(ms) / filteredDenom,
                windowMilliseconds: winMs,
                windowMinutes: FormatSupport.roundedMinutes(milliseconds: winMs),
                shareOfWindowGenre: winMs > 0 ? Double(ms) / Double(winMs) : 0,
                isOther: false,
                isUnknown: unknown,
                memberCount: 1
            )
        }

        // Limit visible genre segments for large collections: keep Unknown genre explicit
        // when present, and fold the long tail into a single honest "Other" bucket.
        let visibleGenres: [GenreStat]
        var otherMemberCount = 0
        if fullGenres.count <= maxGenreSegments {
            visibleGenres = fullGenres
        } else {
            let unknownGenres = fullGenres.filter(\.isUnknown)
            let knownGenres = fullGenres.filter { !$0.isUnknown }
            let knownLimit = unknownGenres.isEmpty ? maxGenreSegments - 1 : maxGenreSegments - 2
            let pickedKnown = Array(knownGenres.prefix(knownLimit))
            let picked = (pickedKnown + unknownGenres).sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }
            let pickedKeys = Set(picked.map(\.key))
            let rest = fullGenres.filter { !pickedKeys.contains($0.key) }
            let restMs = SafeMath.sum(rest.map(\.milliseconds)) ?? Int64.max
            let restWindowMs = SafeMath.sum(rest.map(\.windowMilliseconds)) ?? Int64.max
            otherMemberCount = rest.count
            if rest.isEmpty {
                visibleGenres = picked
            } else {
                let other = GenreStat(
                    index: -1,
                    key: "genre:other",
                    name: "Other",
                    milliseconds: restMs,
                    minutes: FormatSupport.roundedMinutes(milliseconds: restMs),
                    share: Double(restMs) / filteredDenom,
                    windowMilliseconds: restWindowMs,
                    windowMinutes: FormatSupport.roundedMinutes(milliseconds: restWindowMs),
                    shareOfWindowGenre: restWindowMs > 0 ? Double(restMs) / Double(restWindowMs) : 0,
                    isOther: true,
                    isUnknown: false,
                    memberCount: rest.count
                )
                visibleGenres = picked + [other]
            }
        }

        // Limit visible ranked artists, pinning the active selection if it falls past the cap.
        let visibleArtists: [ArtistStat]
        var pinnedSelected = false
        if ranked.count <= maxVisibleArtists {
            visibleArtists = ranked
        } else {
            var candidate = Array(ranked.prefix(maxVisibleArtists))
            if let activeSelectedIndex,
               let selected = ranked.first(where: { $0.index == activeSelectedIndex }),
               !candidate.contains(where: { $0.index == activeSelectedIndex }) {
                candidate.append(selected)
                pinnedSelected = true
            }
            visibleArtists = candidate
        }

        let dailyAverageMilliseconds = dayCount > 0
            ? Double(filteredTotalMilliseconds) / Double(dayCount)
            : 0
        let dailyAverageMinutes = dailyAverageMilliseconds / 60_000.0
        let maxDailyMinutes = FormatSupport.roundedMinutes(milliseconds: maxDailyMilliseconds)
        let maxArtistMilliseconds = ranked.first?.milliseconds ?? 0

        // Adaptive chart buckets: daily up to 120 days, calendar months up to
        // about three years, calendar years beyond that. Daily peaks above stay
        // computed from real daily data regardless of chart granularity.
        let chartGranularity: ChartGranularity
        if range.isCustom {
            if dayCount <= 120 {
                chartGranularity = .day
            } else if dayCount <= 3 * 366 {
                chartGranularity = .month
            } else {
                chartGranularity = .year
            }
        } else if !range.isAllTime || dayCount <= 120 {
            chartGranularity = .day
        } else if dayCount <= 3 * 366 {
            chartGranularity = .month
        } else {
            chartGranularity = .year
        }

        let chartBuckets: [ChartBucket]
        if chartGranularity == .day {
            chartBuckets = series.map { point in
                ChartBucket(
                    key: point.isoDay,
                    isoStart: point.isoDay,
                    isoEnd: point.isoDay,
                    shortLabel: point.shortLabel,
                    weekdayLabel: point.weekdayLabel,
                    tooltipLabel: point.tooltipLabel,
                    milliseconds: point.milliseconds,
                    minutes: point.minutes,
                    topArtist: point.topArtist,
                    topArtistMilliseconds: point.topArtistMilliseconds,
                    topArtistMinutes: point.topArtistMinutes,
                    artistCount: point.artistCount,
                    hasUnknownArtist: point.hasUnknownArtist
                )
            }
        } else {
            struct BucketAccumulator {
                let key: String
                let startCivil: CivilDate
                var endCivil: CivilDate
                var milliseconds: Int64 = 0
                var perArtist: [Int: Int64] = [:]
            }
            var accumulators: [BucketAccumulator] = []
            accumulators.reserveCapacity(chartGranularity == .month ? dayCount / 28 + 2 : dayCount / 365 + 2)
            for slot in 0..<dayCount {
                let daysAgo = (dayCount - 1) - slot
                let civil = dayMetadataCache[daysAgo + endOffset]
                let key = chartGranularity == .month
                    ? String(format: "%04d-%02d", civil.year, civil.month)
                    : String(format: "%04d", civil.year)
                if var last = accumulators.last, last.key == key {
                    last.endCivil = civil
                    last.milliseconds = SafeMath.saturatingAdd(last.milliseconds, dailyMilliseconds[slot])
                    for (aIdx, ms) in dailyPerArtist[slot] {
                        last.perArtist[aIdx] = SafeMath.saturatingAdd(last.perArtist[aIdx] ?? 0, ms)
                    }
                    accumulators[accumulators.count - 1] = last
                } else {
                    var acc = BucketAccumulator(key: key, startCivil: civil, endCivil: civil)
                    acc.milliseconds = dailyMilliseconds[slot]
                    acc.perArtist = dailyPerArtist[slot]
                    accumulators.append(acc)
                }
            }
            let spansMultipleYears = accumulators.first?.startCivil.year != accumulators.last?.endCivil.year
            chartBuckets = accumulators.map { acc in
                var topIdx = -1
                var topMs: Int64 = 0
                var attributedCount = 0
                var hasUnknown = false
                for (aIdx, ms) in acc.perArtist where ms > 0 {
                    if artistIsUnknown[aIdx] {
                        hasUnknown = true
                    } else {
                        attributedCount += 1
                    }
                    if ms > topMs || (ms == topMs && topIdx >= 0 && artistNames[aIdx] < artistNames[topIdx]) {
                        topMs = ms
                        topIdx = aIdx
                    }
                }
                let shortLabel: String
                switch chartGranularity {
                case .day:
                    shortLabel = ""
                case .month:
                    let monthName = CivilDate.monthNames[acc.startCivil.month - 1]
                    shortLabel = spansMultipleYears
                        ? "\(monthName) ’\(String(format: "%02d", acc.startCivil.year % 100))"
                        : monthName
                case .year:
                    shortLabel = acc.key
                }
                return ChartBucket(
                    key: acc.key,
                    isoStart: acc.startCivil.isoString,
                    isoEnd: acc.endCivil.isoString,
                    shortLabel: shortLabel,
                    weekdayLabel: shortLabel,
                    tooltipLabel: TimeRange.rangeLabel(start: acc.startCivil, end: acc.endCivil),
                    milliseconds: acc.milliseconds,
                    minutes: FormatSupport.roundedMinutes(milliseconds: acc.milliseconds),
                    topArtist: topIdx >= 0 ? artistNames[topIdx] : nil,
                    topArtistMilliseconds: topMs,
                    topArtistMinutes: FormatSupport.roundedMinutes(milliseconds: topMs),
                    artistCount: attributedCount,
                    hasUnknownArtist: hasUnknown
                )
            }
        }

        let chartAverageMinutes: Double
        if chartGranularity == .day {
            chartAverageMinutes = dailyAverageMinutes
        } else {
            chartAverageMinutes = chartBuckets.isEmpty
                ? 0
                : (Double(filteredTotalMilliseconds) / 60_000.0) / Double(chartBuckets.count)
        }
        let maxChartMilliseconds = chartBuckets.map(\.milliseconds).max() ?? 0
        let maxChartMinutes = FormatSupport.roundedMinutes(milliseconds: maxChartMilliseconds)
        let yAxisUpperBound = niceYAxisUpperBound(max(Double(maxChartMinutes), chartAverageMinutes))

        return DashboardSnapshot(
            endDateISO: endDate.isoString,
            endDayNumber: endDayNumber,
            windowStartDayNumber: startDayNumber,
            dayCount: dayCount,
            dateSpanLabel: range.isCustom
                ? TimeRange.rangeLabel(
                    start: CivilDate.fromDayNumber(startDayNumber),
                    end: CivilDate.fromDayNumber(endDayNumber)
                )
                : range.displaySpan(endDayNumber: endDayNumber, earliestDayNumber: allTimeStartDayNumber),
            range: range,
            customDayCount: resolvedCustomDays,
            selectedArtist: activeSelectedIndex.map { artistNames[$0] },
            selectedArtistIndex: activeSelectedIndex,
            selectedArtistIsUnknown: selectedIsUnknown,
            windowTotalMilliseconds: windowTotalMilliseconds,
            windowTotalMinutes: FormatSupport.roundedMinutes(milliseconds: windowTotalMilliseconds),
            totalMilliseconds: filteredTotalMilliseconds,
            totalMinutes: FormatSupport.roundedMinutes(milliseconds: filteredTotalMilliseconds),
            windowUniqueArtistsCount: windowUniqueArtists,
            uniqueArtistsCount: uniqueArtistsCount,
            windowGenreCount: windowGenreCount,
            selectedArtistShareOfWindow: windowTotalMilliseconds > 0
                ? Double(filteredTotalMilliseconds) / Double(windowTotalMilliseconds)
                : 0,
            selectedArtistRank: selectedRank,
            selectedArtistGenre: selectedGenre,
            dailyAverageMilliseconds: dailyAverageMilliseconds,
            dailyAverageMinutes: dailyAverageMinutes,
            activeDaysCount: activeDays,
            peakDay: peak,
            dailySeries: series,
            maxDailyMilliseconds: maxDailyMilliseconds,
            maxDailyMinutes: maxDailyMinutes,
            yAxisUpperBound: yAxisUpperBound,
            chartBuckets: chartBuckets,
            chartGranularity: chartGranularity,
            chartAverageMinutes: chartAverageMinutes,
            rankedArtists: ranked,
            unassignedArtist: unassignedArtist,
            visibleArtists: visibleArtists,
            totalRankedArtistCount: ranked.count,
            maxVisibleArtists: maxVisibleArtists,
            pinnedSelectedArtist: pinnedSelected,
            maxArtistMilliseconds: maxArtistMilliseconds,
            maxArtistMinutes: FormatSupport.roundedMinutes(milliseconds: maxArtistMilliseconds),
            genreBreakdown: visibleGenres,
            totalGenreCount: fullGenres.count,
            otherGenreMemberCount: otherMemberCount,
            topGenreName: visibleGenres.first?.name ?? "—"
        )
    }

    static func niceYAxisUpperBound(_ maxValue: Double) -> Double {
        let safe = max(maxValue, 10.0)
        let padded = safe * 1.15
        let step: Double
        if padded <= 30 {
            step = 10
        } else if padded <= 80 {
            step = 20
        } else if padded <= 160 {
            step = 40
        } else if padded <= 240 {
            step = 50
        } else {
            step = 50
        }
        return (padded / step).rounded(.up) * step
    }
}
