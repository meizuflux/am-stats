import Foundation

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
    let recordingID: Int64?
    let standaloneTrackID: Int64?
    let releaseCount: Int?
    let playlistPositionCount: Int?
    let playsState: String?
    let skipsState: String?
    let reportedMSState: String?
    let activityMSState: String?
    let nonAdditiveAcrossArtists: Bool
    let hasProbableDuplicates: Bool
    let hasReviewCandidates: Bool
    let recordingReason: String?
    let inferredActivityMilliseconds: Int64
    let hasConflictingArtistEvidence: Bool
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
        memberIDs: [String]? = nil,
        recordingID: Int64? = nil,
        standaloneTrackID: Int64? = nil,
        releaseCount: Int? = nil,
        playlistPositionCount: Int? = nil,
        playsState: String? = nil,
        skipsState: String? = nil,
        reportedMSState: String? = nil,
        activityMSState: String? = nil,
        nonAdditiveAcrossArtists: Bool = false,
        hasProbableDuplicates: Bool = false,
        hasReviewCandidates: Bool = false,
        recordingReason: String? = nil,
        inferredActivityMilliseconds: Int64 = 0,
        hasConflictingArtistEvidence: Bool = false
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
        self.recordingID = recordingID
        self.standaloneTrackID = standaloneTrackID
        self.releaseCount = releaseCount
        self.playlistPositionCount = playlistPositionCount
        self.playsState = playsState
        self.skipsState = skipsState
        self.reportedMSState = reportedMSState
        self.activityMSState = activityMSState
        self.nonAdditiveAcrossArtists = nonAdditiveAcrossArtists
        self.hasProbableDuplicates = hasProbableDuplicates
        self.hasReviewCandidates = hasReviewCandidates
        self.recordingReason = recordingReason
        self.inferredActivityMilliseconds = max(0, inferredActivityMilliseconds)
        self.hasConflictingArtistEvidence = hasConflictingArtistEvidence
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

    var displayAlbumTitle: String? {
        MusicIdentity.display(albumTitle)
    }

    var isActivityOnly: Bool {
        recordingID == nil && recordingReason == "activity_only"
    }

    /// True only for unresolved `activity_only` tracks with no credited artist
    /// and actual conflicting artist evidence (excluding duration outliers).
    var hasUnsureArtist: Bool {
        isActivityOnly && displayArtist == nil && hasConflictingArtistEvidence
    }

    /// Activity-only rows have no confirmed catalog/release identity; prefer
    /// album+artist covers when both are present and never guess by title alone.
    var prefersAlbumArtistArtwork: Bool {
        isActivityOnly && displayAlbumTitle != nil && displayArtist != nil
    }

    var allowsTitleOnlyArtworkFallback: Bool {
        !isActivityOnly || displayArtist != nil
    }

    var hasInferredLocalListening: Bool {
        inferredActivityMilliseconds > 0
    }

    var hasUnknownPlayCounts: Bool {
        (isActivityOnly || hasInferredLocalListening) && totalPlays == 0 && totalSkips == 0
    }

    var listStatusIndicator: String? {
        var tags: [String] = []
        if isActivityOnly {
            tags.append("Missing metadata")
        }
        if hasInferredLocalListening {
            tags.append(hasUnknownPlayCounts ? "Inferred local" : "Includes inferred")
        }
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }

    var inferredLocalExplanation: String? {
        guard hasInferredLocalListening else { return nil }
        let duration = FormatSupport.formatDuration(milliseconds: inferredActivityMilliseconds)
        let ms = "\(FormatSupport.groupedInteger(Int(clamping: inferredActivityMilliseconds))) ms"
        let prefix = hasUnknownPlayCounts ? "Matched" : "Includes \(duration) (\(ms)) matched"
        return "\(prefix) when an exact full media length maps to one song, even across duplicate entries, with no invented play counts."
    }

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
            memberIDs: memberIDs,
            recordingID: recordingID,
            standaloneTrackID: standaloneTrackID,
            releaseCount: releaseCount,
            playlistPositionCount: playlistPositionCount,
            playsState: playsState,
            skipsState: skipsState,
            reportedMSState: reportedMSState,
            activityMSState: activityMSState,
            nonAdditiveAcrossArtists: nonAdditiveAcrossArtists,
            hasProbableDuplicates: hasProbableDuplicates,
            hasReviewCandidates: hasReviewCandidates,
            recordingReason: recordingReason,
            inferredActivityMilliseconds: inferredActivityMilliseconds,
            hasConflictingArtistEvidence: hasConflictingArtistEvidence
        )
    }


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
        guard lhs >= 0, rhs >= 0 else { return false }
        return abs(lhs - rhs) <= 1_000
    }

    private static func metadataCompatible(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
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
        var seenInferredIDs = Set<String>()
        var inferredTotal: Int64 = 0
        for record in sortedRecords where seenInferredIDs.insert(record.id).inserted {
            inferredTotal = SafeMath.saturatingAdd(inferredTotal, record.inferredActivityMilliseconds)
        }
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
            memberIDs: memberIDs,
            recordingReason: coalesceString(sortedRecords.map(\.recordingReason)),
            inferredActivityMilliseconds: inferredTotal,
            hasConflictingArtistEvidence: sortedRecords.contains(where: \.hasConflictingArtistEvidence)
        )
    }
}

struct SongMonth: Codable, Sendable, Equatable {
    let month: String
    let plays: Int
    let skips: Int
    let milliseconds: Int64
}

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

extension SongRecord {
    static func titleOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        let left = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if left != .orderedSame { return left == .orderedAscending }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        let leftArtist = (lhs.displayArtist ?? "").localizedCaseInsensitiveCompare(rhs.displayArtist ?? "")
        if leftArtist != .orderedSame { return leftArtist == .orderedAscending }
        return lhs.id < rhs.id
    }
}
