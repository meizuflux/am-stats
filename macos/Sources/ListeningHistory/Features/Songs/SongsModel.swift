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
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.lastPathComponent == "dashboard.json" else { return nil }
        let directory = url.deletingLastPathComponent()
        guard !SnapshotGeneration.isGeneration(directory) else { return nil }
        return directory.appendingPathComponent(fileName)
    }

    /// Loads song history from `listening.duckdb` (direct URL or sibling of a
    /// legacy dashboard fixture). Explicit standalone dashboard fixtures may
    /// still resolve a sibling `songs.json` when no database is present.
    static func load(beside path: String?) -> Self? {
        if let database = FeatureDatabaseLocation.url(for: path) {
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
        return URL(fileURLWithPath: path).lastPathComponent == FeatureDatabaseLocation.fileName
    }

    /// Whether the async explorer should attempt a load for this source path.
    static func hasSource(beside path: String?) -> Bool {
        if FeatureDatabaseLocation.url(for: path) != nil { return true }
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

    /// Loads, validates, indexes, and pre-sorts the song archive off the main thread.
    /// Reuses cached results when the file path, modification date, and size match.
    static func loadPrepared(beside path: String?) async -> SongExplorerLoadResult {
        if let database = FeatureDatabaseLocation.url(for: path) {
            return await SongExplorerLoadCache.shared.loadDatabase(database)
        }
        guard let file = siblingURL(beside: path) else { return .missing }
        return await SongExplorerLoadCache.shared.load(fileURL: file)
    }
}

/// Pre-decoded, normalized, folded, and pre-sorted song explorer bundle ready
/// for instant presentation on the main actor.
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

// MARK: - Shared file-stamped handoff cache

/// File identity stamp used to invalidate sibling handoff caches when a file is
/// replaced, truncated, or removed. Includes the inode so atomic replacement
/// with an identical byte size and modification date still invalidates.
struct HandoffFileStamp: Equatable, Sendable {
    let path: String
    let modifiedAt: Date?
    let fileSize: UInt64?
    let fileNumber: UInt64?

    init?(fileURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else { return nil }
        path = fileURL.path
        modifiedAt = attrs[.modificationDate] as? Date
        fileSize = attrs[.size] as? UInt64
        fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}

/// Outcome of reading, decoding, validating, and preparing a sibling handoff
/// off-actor. Only `.loaded` populates the cache.
enum HandoffLoadOutcome<Value: Sendable>: Sendable {
    case loaded(Value)
    case missing
    case invalid
    case cancelled
}

/// How a cache reacts when the file stamp changes while a load is in flight.
enum HandoffStampChangePolicy: Sendable {
    /// Retry up to `limit` times when the stamp changes, and clear/return
    /// `.missing` if the file disappears before the post-load stamp check.
    case retry(limit: Int)
    /// Return the loaded result without caching it (no retry).
    case discard
}

/// Single-entry, file-stamped async cache shared by the sibling handoff
/// loaders (`songs.json`, `statistics.json`, and the artwork catalog index).
/// Heavy file I/O and preparation run in a detached task; actor isolation
/// serializes cache access and cancellation propagates to the detached work.
actor FileStampedLoadCache<Value: Sendable> {
    private var cachedStamp: HandoffFileStamp?
    private var cachedValue: Value?

    var cachedEntryCount: Int { cachedValue == nil ? 0 : 1 }

    func clear() {
        cachedStamp = nil
        cachedValue = nil
    }

    func load(
        fileURL: URL,
        priority: TaskPriority = .userInitiated,
        stampChangePolicy: HandoffStampChangePolicy = .retry(limit: 2),
        transform: @escaping @Sendable (Data, URL) -> HandoffLoadOutcome<Value>
    ) async -> HandoffLoadOutcome<Value> {
        await loadSource(
            fileURL: fileURL,
            attempt: 0,
            priority: priority,
            stampChangePolicy: stampChangePolicy
        ) { url in
            guard let data = try? Data(contentsOf: url) else { return .missing }
            if Task.isCancelled { return .cancelled }
            return transform(data, url)
        }
    }

    private func loadSource(
        fileURL: URL,
        attempt: Int,
        priority: TaskPriority,
        stampChangePolicy: HandoffStampChangePolicy,
        transform: @escaping @Sendable (URL) -> HandoffLoadOutcome<Value>
    ) async -> HandoffLoadOutcome<Value> {
        if Task.isCancelled { return .cancelled }
        guard let key = HandoffFileStamp(fileURL: fileURL) else {
            clear()
            return .missing
        }
        if key == cachedStamp, let cachedValue {
            return .loaded(cachedValue)
        }
        if cachedStamp != key {
            clear()
        }

        // Perform heavy file read, decode, validation, folding, and sorting off-actor.
        let task = Task.detached(priority: priority) { () -> HandoffLoadOutcome<Value> in
            if Task.isCancelled { return .cancelled }
            let outcome = transform(fileURL)
            if Task.isCancelled { return .cancelled }
            return outcome
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if Task.isCancelled { return .cancelled }

        guard let currentKey = HandoffFileStamp(fileURL: fileURL) else {
            switch stampChangePolicy {
            case .retry:
                clear()
                return .missing
            case .discard:
                return result
            }
        }
        if currentKey != key {
            switch stampChangePolicy {
            case let .retry(limit):
                if attempt < limit {
                    return await loadSource(
                        fileURL: fileURL,
                        attempt: attempt + 1,
                        priority: priority,
                        stampChangePolicy: stampChangePolicy,
                        transform: transform
                    )
                }
                return result
            case .discard:
                return result
            }
        }
        switch result {
        case let .loaded(value):
            cachedStamp = key
            cachedValue = value
        case .missing, .invalid:
            clear()
        case .cancelled:
            break
        }
        return result
    }
}

/// In-memory cache keyed by file path, modification timestamp, byte size and
/// inode so revisiting Statistics reuses the prepared song explorer, while
/// atomic file replacement always invalidates the single retained entry.
enum SongExplorerLoadCache {
    static let shared = FileStampedLoadCache<SongExplorerPreparedData>()
}

extension FileStampedLoadCache where Value == SongExplorerPreparedData {
    func loadDatabase(_ database: URL) async -> SongExplorerLoadResult {
        let result = await loadSource(fileURL: database, attempt: 0, priority: .userInitiated,
                                      stampChangePolicy: .retry(limit: 2)) { url in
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
            guard HandoffContract.throughCompatibleWithDashboard(raw.through, inDirectoryOf: fileURL) else {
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

struct SongRecord: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let artist: String?
    let months: [SongMonth]
    let recordingKey: String?
    let isrc: String?
    let albumTitle: String?
    let genre: String?
    let durationMS: Int64?
    let catalogID: String?
    let identityStatus: String?
    let metadataSource: String?
    let memberIDs: [String]
    let totalPlays: Int
    let totalSkips: Int
    let totalMilliseconds: Int64

    init(
        id: String,
        title: String,
        artist: String?,
        months: [SongMonth],
        recordingKey: String? = nil,
        isrc: String? = nil,
        albumTitle: String? = nil,
        genre: String? = nil,
        durationMS: Int64? = nil,
        catalogID: String? = nil,
        identityStatus: String? = nil,
        metadataSource: String? = nil,
        memberIDs: [String]? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.months = months
        self.recordingKey = recordingKey
        self.isrc = isrc
        self.albumTitle = albumTitle
        self.genre = genre
        self.durationMS = durationMS
        self.catalogID = catalogID
        self.identityStatus = identityStatus
        self.metadataSource = metadataSource
        let requestedMembers = memberIDs ?? [id]
        var uniqueMembers = Set(requestedMembers)
        uniqueMembers.insert(id)
        self.memberIDs = uniqueMembers.sorted()
        var plays = 0
        var skips = 0
        var milliseconds: Int64 = 0
        for month in months {
            plays = SafeMath.saturatingAdd(plays, month.plays)
            skips = SafeMath.saturatingAdd(skips, month.skips)
            milliseconds = SafeMath.saturatingAdd(milliseconds, month.milliseconds)
        }
        totalPlays = plays
        totalSkips = skips
        totalMilliseconds = milliseconds
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, months
        case recordingKey, isrc, albumTitle, genre, durationMS
        case catalogID, identityStatus, metadataSource, memberIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let title = try container.decode(String.self, forKey: .title)
        let artist = try container.decodeIfPresent(String.self, forKey: .artist)
        let months = try container.decode([SongMonth].self, forKey: .months)
        self.init(
            id: id,
            title: title,
            artist: artist,
            months: months,
            recordingKey: try container.decodeIfPresent(String.self, forKey: .recordingKey),
            isrc: try container.decodeIfPresent(String.self, forKey: .isrc),
            albumTitle: try container.decodeIfPresent(String.self, forKey: .albumTitle),
            genre: try container.decodeIfPresent(String.self, forKey: .genre),
            durationMS: try container.decodeIfPresent(Int64.self, forKey: .durationMS),
            catalogID: try container.decodeIfPresent(String.self, forKey: .catalogID),
            identityStatus: try container.decodeIfPresent(String.self, forKey: .identityStatus),
            metadataSource: try container.decodeIfPresent(String.self, forKey: .metadataSource),
            memberIDs: try container.decodeIfPresent([String].self, forKey: .memberIDs)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(artist, forKey: .artist)
        try container.encode(months, forKey: .months)
        try container.encodeIfPresent(recordingKey, forKey: .recordingKey)
        try container.encodeIfPresent(isrc, forKey: .isrc)
        try container.encodeIfPresent(albumTitle, forKey: .albumTitle)
        try container.encodeIfPresent(genre, forKey: .genre)
        try container.encodeIfPresent(durationMS, forKey: .durationMS)
        try container.encodeIfPresent(catalogID, forKey: .catalogID)
        try container.encodeIfPresent(identityStatus, forKey: .identityStatus)
        try container.encodeIfPresent(metadataSource, forKey: .metadataSource)
        try container.encode(memberIDs, forKey: .memberIDs)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.artist == rhs.artist
            && lhs.months == rhs.months
            && lhs.recordingKey == rhs.recordingKey
            && lhs.isrc == rhs.isrc
            && lhs.albumTitle == rhs.albumTitle
            && lhs.genre == rhs.genre
            && lhs.durationMS == rhs.durationMS
            && lhs.catalogID == rhs.catalogID
            && lhs.identityStatus == rhs.identityStatus
            && lhs.metadataSource == rhs.metadataSource
            && lhs.memberIDs == rhs.memberIDs
    }

    var displayArtist: String? {
        guard let artist else { return nil }
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Latest month first, matching the detail table's descending timeline.
    /// Normalized archives are already ascending, so reversing avoids a sort.
    var monthsNewestFirst: [SongMonth] {
        guard months.count > 1 else { return months }
        let first = months[0].month
        let last = months[months.count - 1].month
        if first < last { return Array(months.reversed()) }
        if first > last { return months }
        return months.sorted { $0.month > $1.month }
    }

    func replacingMonths(_ months: [SongMonth]) -> SongRecord {
        SongRecord(
            id: id,
            title: title,
            artist: artist,
            months: months,
            recordingKey: recordingKey,
            isrc: isrc,
            albumTitle: albumTitle,
            genre: genre,
            durationMS: durationMS,
            catalogID: catalogID,
            identityStatus: identityStatus,
            metadataSource: metadataSource,
            memberIDs: memberIDs
        )
    }

    // MARK: - Confirmed recording grouping

    private struct RecordingGroupKey: Hashable {
        let recordingKey: String
        let title: String
        let artist: String
    }

    private struct RecordingGroup {
        var records: [SongRecord]
        var memberIDs: Set<String>
        var countedIDs: Set<String>
        var months: [SongMonth]
    }

    /// Groups only records that carry the same confirmed nonempty recording
    /// key, matching normalized title and artist, and compatible metadata.
    /// Raw records without a safe key remain independent and preserve order.
    static func groupedByRecording(_ songs: [SongRecord]) -> [SongRecord] {
        var groups: [RecordingGroup] = []
        var groupIndicesByKey: [RecordingGroupKey: [Int]] = [:]
        groups.reserveCapacity(songs.count)

        for song in songs {
            guard let key = recordingGroupKey(for: song) else {
                let members = Set(song.memberIDs.isEmpty ? [song.id] : song.memberIDs).union([song.id])
                groups.append(RecordingGroup(
                    records: [song],
                    memberIDs: members,
                    countedIDs: [song.id],
                    months: song.months
                ))
                continue
            }
            let existingIndices = groupIndicesByKey[key] ?? []
            var targetIndex: Int?
            for index in existingIndices where canMerge(song, into: groups[index]) {
                targetIndex = index
                break
            }
            if let targetIndex {
                merge(song, into: &groups[targetIndex])
            } else {
                let index = groups.count
                let members = Set(song.memberIDs.isEmpty ? [song.id] : song.memberIDs).union([song.id])
                groups.append(RecordingGroup(
                    records: [song],
                    memberIDs: members,
                    countedIDs: [song.id],
                    months: song.months
                ))
                groupIndicesByKey[key, default: []].append(index)
            }
        }
        return groups.map(groupedRecord)
    }

    private static func recordingGroupKey(for song: SongRecord) -> RecordingGroupKey? {
        guard let rawKey = song.recordingKey,
              !rawKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard normalizedMetadataText(song.identityStatus) == "confirmed",
              let title = normalizedRecordingText(song.title),
              let artist = normalizedRecordingText(song.artist) else { return nil }
        return RecordingGroupKey(recordingKey: rawKey, title: title, artist: artist)
    }

    private static func normalizedRecordingText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = FormatSupport.fold(trimmed.precomposedStringWithCanonicalMapping)
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func normalizedMetadataText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return FormatSupport.fold(trimmed.precomposedStringWithCanonicalMapping)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func normalizedISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let collapsed = trimmed
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .joined()
            .uppercased()
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func compatibleString(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = normalizedMetadataText(lhs),
              let right = normalizedMetadataText(rhs) else { return true }
        return left == right
    }

    private static func compatibleISRC(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = normalizedISRC(lhs),
              let right = normalizedISRC(rhs) else { return true }
        return left == right
    }

    private static func compatibleDuration(_ lhs: Int64?, _ rhs: Int64?) -> Bool {
        guard let lhs, let rhs else { return true }
        // The importer allows one second of variation in media lengths.
        guard lhs >= 0, rhs >= 0 else { return false }
        return abs(lhs - rhs) <= 1_000
    }

    private static func metadataCompatible(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        // Different catalog IDs and evidence sources can identify one recording.
        compatibleISRC(lhs.isrc, rhs.isrc)
            && compatibleString(lhs.albumTitle, rhs.albumTitle)
            && compatibleDuration(lhs.durationMS, rhs.durationMS)
    }

    private static func canMerge(_ song: SongRecord, into group: RecordingGroup) -> Bool {
        guard group.records.allSatisfy({ metadataCompatible($0, song) }) else { return false }
        if group.countedIDs.contains(song.id) { return true }
        let incomingMembers = Set(song.memberIDs.isEmpty ? [song.id] : song.memberIDs).union([song.id])
        guard group.memberIDs.isDisjoint(with: incomingMembers) else { return false }
        return mergeMonths(existing: group.months, adding: song.months) != nil
    }

    private static func merge(_ song: SongRecord, into group: inout RecordingGroup) {
        group.records.append(song)
        let incomingMembers = Set(song.memberIDs.isEmpty ? [song.id] : song.memberIDs).union([song.id])
        group.memberIDs.formUnion(incomingMembers)
        guard !group.countedIDs.contains(song.id) else { return }
        guard let merged = mergeMonths(existing: group.months, adding: song.months) else { return }
        group.months = merged
        group.countedIDs.insert(song.id)
    }

    private static func mergeMonths(existing: [SongMonth], adding: [SongMonth]) -> [SongMonth]? {
        var byMonth: [String: (plays: Int, skips: Int, milliseconds: Int64)] = [:]
        byMonth.reserveCapacity(existing.count + adding.count)
        func add(_ entry: SongMonth) -> Bool {
            let current = byMonth[entry.month] ?? (0, 0, 0)
            let (plays, playsOverflow) = current.plays.addingReportingOverflow(entry.plays)
            let (skips, skipsOverflow) = current.skips.addingReportingOverflow(entry.skips)
            let (milliseconds, millisecondsOverflow) = current.milliseconds.addingReportingOverflow(entry.milliseconds)
            guard !playsOverflow, !skipsOverflow, !millisecondsOverflow else { return false }
            byMonth[entry.month] = (plays, skips, milliseconds)
            return true
        }
        for entry in existing {
            guard add(entry) else { return nil }
        }
        for entry in adding {
            guard add(entry) else { return nil }
        }
        var totalPlays = 0
        var totalSkips = 0
        var totalMilliseconds: Int64 = 0
        let sortedMonths = byMonth.keys.sorted()
        var result: [SongMonth] = []
        result.reserveCapacity(sortedMonths.count)
        for month in sortedMonths {
            guard let values = byMonth[month] else { continue }
            let (nextPlays, playsOverflow) = totalPlays.addingReportingOverflow(values.plays)
            let (nextSkips, skipsOverflow) = totalSkips.addingReportingOverflow(values.skips)
            let (nextMilliseconds, millisecondsOverflow) =
                totalMilliseconds.addingReportingOverflow(values.milliseconds)
            guard !playsOverflow, !skipsOverflow, !millisecondsOverflow else { return nil }
            totalPlays = nextPlays
            totalSkips = nextSkips
            totalMilliseconds = nextMilliseconds
            result.append(SongMonth(
                month: month,
                plays: values.plays,
                skips: values.skips,
                milliseconds: values.milliseconds
            ))
        }
        return result
    }

    private static func coalesceString(_ values: [String?]) -> String? {
        for value in values {
            if let value, normalizedMetadataText(value) != nil {
                return value
            }
        }
        return values.compactMap { $0 }.first
    }

    private static func coalesceDuration(_ values: [Int64?]) -> Int64? {
        values.compactMap { $0 }.first
    }

    private static func groupedRecord(_ group: RecordingGroup) -> SongRecord {
        if group.records.count == 1, let only = group.records.first {
            return only
        }
        let sortedRecords = group.records.sorted { $0.id < $1.id }
        let memberIDs = group.memberIDs.sorted()
        let representativeID = memberIDs.first ?? sortedRecords[0].id
        let base = sortedRecords.first { $0.id == representativeID } ?? sortedRecords[0]
        let months = group.months.sorted { $0.month < $1.month }
        return SongRecord(
            id: representativeID,
            title: base.title,
            artist: base.artist,
            months: months,
            recordingKey: coalesceString(sortedRecords.map(\.recordingKey)),
            isrc: coalesceString(sortedRecords.map(\.isrc)),
            albumTitle: coalesceString(sortedRecords.map(\.albumTitle)),
            genre: coalesceString(sortedRecords.map(\.genre)),
            durationMS: coalesceDuration(sortedRecords.map(\.durationMS)),
            catalogID: base.catalogID,
            identityStatus: coalesceString(sortedRecords.map(\.identityStatus)),
            metadataSource: coalesceString(sortedRecords.map(\.metadataSource)),
            memberIDs: memberIDs
        )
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

    var title: String {
        switch self {
        case .plays: return "Plays"
        case .time: return "Time"
        case .skips: return "Skips"
        }
    }
}

struct SongExplorerRow: Sendable {
    let song: SongRecord
    let foldedTitle: String
    let foldedArtist: String?

    init(song: SongRecord) {
        self.song = song
        self.foldedTitle = SongsPresentation.fold(song.title)
        self.foldedArtist = song.displayArtist.map(SongsPresentation.fold)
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
            SongsPresentation.titleOrder(rows[lhs].song, rows[rhs].song)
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

    func results(query: String, sort: SongSort) -> [SongRecord] {
        let tokens = SongsPresentation.tokens(for: query)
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

enum SongsPresentation {
    static func fold(_ value: String) -> String {
        FormatSupport.fold(value)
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
        }
    }

    static func titleOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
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
        let usesDatabase = FeatureDatabaseLocation.url(for: sourcePath) != nil
            || SongsArchive.isDirectDatabasePath(sourcePath)
        return FormatSupport.sourceSummary(
            files: usesDatabase ? FeatureDatabaseLocation.fileName : SongsArchive.fileName,
            besideDashboard: !usesDatabase && FormatSupport.isDashboardPath(sourcePath),
            through: throughText,
            details: [label]
        )
    }
}
