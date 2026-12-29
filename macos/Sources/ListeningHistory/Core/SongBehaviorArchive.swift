import Foundation


struct SongBehaviorArchive: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let through: String
    let hoursBasis: String?
    let playActivity: SongBehaviorCoverage?
    let thresholds: SongBehaviorThresholds?
    let songs: [SongBehavior]
    let outliers: SongBehaviorOutliers?

    static let fileName = "song_behavior.json"
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.through == rhs.through
            && lhs.hoursBasis == rhs.hoursBasis
            && lhs.songs == rhs.songs && lhs.outliers == rhs.outliers
    }

    static func siblingURL(beside path: String?) -> URL? {
        ListeningDatabaseLocation.siblingURL(named: fileName, beside: path)
    }

    static func load(beside path: String?) -> SongBehaviorLoadResult {
        guard let file = siblingURL(beside: path) else { return .missing }
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let data = try? Data(contentsOf: file) else { return .invalid }
        guard let archive = decode(data) else { return .invalid }
        return .loaded(archive)
    }

    static func decode(_ data: Data) -> SongBehaviorArchive? {
        guard let archive = try? JSONDecoder().decode(SongBehaviorArchive.self, from: data) else { return nil }
        return archive.validated()
    }

    /// Validates schema v2, UTC-end hours basis, ISO through date, unique
    /// canonical v2 song keys (`recording:<id>` / `track:<id>`), valid months
    /// on or before `through`, and non-negative nullable counters/outlier samples.
    func validated() -> SongBehaviorArchive? {
        guard schemaVersion == 2,
              hoursBasis == nil || hoursBasis == "utc_end",
              let throughDay = CivilDate.parseISO(through),
              CivilDate.isSupported(throughDay) else { return nil }
        let throughMonth = String(through.prefix(7))
        var ids = Set<String>()
        for song in songs {
            guard !song.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(song.id).inserted else { return nil }
            if let recID = song.recordingID, song.id != "recording:\(recID)" { return nil }
            if let trackID = song.standaloneTrackID {
                guard song.recordingID == nil, song.id == "track:\(trackID)" else { return nil }
            }
            for month in song.months ?? [] {
                guard SongsArchive.validMonth(month.month), month.month <= throughMonth,
                      (month.plays ?? 0) >= 0, (month.skips ?? 0) >= 0,
                      (month.milliseconds ?? 0) >= 0,
                      (month.repeatPlays ?? 0) >= 0, (month.naturalEndDays ?? 0) >= 0 else { return nil }
            }
            if let summary = song.summary {
                guard (summary.totalPlays ?? 0) >= 0, (summary.totalSkips ?? 0) >= 0,
                      (summary.repeatPlays ?? 0) >= 0, (summary.activeDays ?? 0) >= 0,
                      (summary.milliseconds ?? 0) >= 0 else { return nil }
                if let rate = summary.skipRate, !(0...1).contains(rate) { return nil }
                if let rate = summary.repeatRate, !(0...1).contains(rate) { return nil }
                if let rate = summary.naturalEndDayRate, !(0...1).contains(rate) { return nil }
                if let activity = summary.playActivity {
                    guard activity.segments >= 0, activity.naturalEndSegments >= 0,
                          activity.skippedForwardSegments >= 0, activity.skippedBackwardSegments >= 0,
                          activity.repeatPlaySegments >= 0,
                          activity.naturalEndSegments <= activity.segments else { return nil }
                }
            }
        }
        return self
    }

    static func songKey(recordingID: Int64?, standaloneTrackID: Int64?) -> String? {
        if let recordingID { return "recording:\(recordingID)" }
        if let standaloneTrackID { return "track:\(standaloneTrackID)" }
        return nil
    }

    func song(id: String?) -> SongBehavior? {
        guard let id else { return nil }
        return songs.first { $0.id == id }
    }

    func song(recordingID: Int64?, standaloneTrackID: Int64?) -> SongBehavior? {
        song(id: Self.songKey(recordingID: recordingID, standaloneTrackID: standaloneTrackID))
    }

    func outliers(_ category: SongBehaviorOutlierCategory) -> [SongBehaviorOutlier] {
        guard let outliers else { return [] }
        switch category {
        case .mostSkipped: return outliers.mostSkipped
        case .mostReplayed: return outliers.mostReplayed
        case .heldToEnd: return outliers.heldToEnd
        case .skipBacks: return outliers.skipBacks
        case .recentShifts: return outliers.recentShifts
        }
    }

    var playActivityAvailable: Bool { playActivity?.available == true }
}

enum SongBehaviorLoadResult: Sendable {
    case missing
    case invalid
    case loaded(SongBehaviorArchive)
}

struct SongBehaviorCoverage: Codable, Sendable, Equatable {
    let available: Bool?
    let rowsScanned: Int?
    let playEndAudioRows: Int?
    let matchedRows: Int?
    let unmatchedRows: Int?
    let unavailableReason: String?
}

struct SongBehaviorThresholds: Codable, Sendable, Equatable {
    let minOutlierAttempts: Int?
    let minOutlierSkips: Int?
    let minReplayPlays: Int?
    let minReplayRepeatPlays: Int?
    let minCompletionSegments: Int?
    let minSkipBackSegments: Int?
    let minSkipBackCount: Int?
    let minRecentAttemptsPerWindow: Int?
    let recentWindowDays: Int?
    let minSkipRateShift: Double?
    let maxOutliersPerCategory: Int?
}

struct SongBehavior: Codable, Sendable, Equatable {
    let id: String
    let recordingID: Int64?
    let standaloneTrackID: Int64?
    let summary: SongBehaviorSummary?
    let months: [SongBehaviorMonth]?
    let hours: [String: Int]?
    let monthsTruncated: Bool?

    private enum CodingKeys: String, CodingKey {
        case id
        case recordingID = "recording_id"
        case standaloneTrackID = "standalone_track_id"
        case summary, months, hours, monthsTruncated
    }

    init(
        id: String,
        recordingID: Int64? = nil,
        standaloneTrackID: Int64? = nil,
        summary: SongBehaviorSummary?,
        months: [SongBehaviorMonth]?,
        hours: [String: Int]?,
        monthsTruncated: Bool?
    ) {
        self.id = id
        self.recordingID = recordingID
        self.standaloneTrackID = standaloneTrackID
        self.summary = summary
        self.months = months
        self.hours = hours
        self.monthsTruncated = monthsTruncated
    }

    var hasAnyData: Bool {
        guard let summary else { return !(months ?? []).isEmpty }
        return (summary.totalPlays ?? 0) > 0
            || (summary.totalSkips ?? 0) > 0
            || (summary.milliseconds ?? 0) > 0
            || !(months ?? []).isEmpty
    }
}

struct SongBehaviorSummary: Codable, Sendable, Equatable {
    let totalPlays: Int?
    let totalSkips: Int?
    let attempts: Int?
    let skipRate: Double?
    let repeatPlays: Int?
    let repeatDays: Int?
    let repeatRate: Double?
    let naturalEndDays: Int?
    let completionEvidenceDays: Int?
    let naturalEndDayRate: Double?
    let milliseconds: Int64?
    let avgPlayDurationMs: Double?
    let activeDays: Int?
    let firstDay: String?
    let lastDay: String?
    let confidence: String?
    let playActivity: SongBehaviorPlayActivity?

    var resolvedAttempts: Int {
        if let attempts { return attempts }
        guard let totalPlays, let totalSkips else { return 0 }
        return totalPlays + totalSkips
    }
    var evidenceGrade: String {
        switch confidence?.lowercased() {
        case "high": return "High confidence"
        case "medium": return "Medium confidence"
        case "low": return "Low sample"
        case "none": return "No plays"
        default: return "Sample: \(activeDays ?? 0) active days"
        }
    }
}

struct SongBehaviorPlayActivity: Codable, Sendable, Equatable {
    let segments: Int
    let naturalEndSegments: Int
    let completionRate: Double?
    let skippedForwardSegments: Int
    let skippedBackwardSegments: Int
    let repeatPlaySegments: Int
    let averageListenShare: Double?
}

struct SongBehaviorMonth: Codable, Sendable, Equatable {
    let month: String
    let plays: Int?
    let skips: Int?
    let milliseconds: Int64?
    let repeatPlays: Int?
    let naturalEndDays: Int?
}

struct SongBehaviorOutliers: Codable, Sendable, Equatable {
    let mostSkipped: [SongBehaviorOutlier]
    let mostReplayed: [SongBehaviorOutlier]
    let heldToEnd: [SongBehaviorOutlier]
    let skipBacks: [SongBehaviorOutlier]
    let recentShifts: [SongBehaviorOutlier]

    private enum CodingKeys: String, CodingKey {
        case mostSkipped, mostReplayed, heldToEnd, skipBacks, recentShifts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mostSkipped = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .mostSkipped) ?? []
        mostReplayed = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .mostReplayed) ?? []
        heldToEnd = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .heldToEnd) ?? []
        skipBacks = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .skipBacks) ?? []
        recentShifts = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .recentShifts) ?? []
    }
}

struct SongBehaviorOutlier: Codable, Sendable, Equatable {
    let id: String
    let value: Double?
    let skipRate: Double?
    let skips: Int?
    let plays: Int?
    let attempts: Int?
    let repeatPlays: Int?
    let repeatRate: Double?
    let completionRate: Double?
    let naturalEndSegments: Int?
    let segments: Int?
    let skippedBackwardSegments: Int?
    let direction: String?
    let recentSkipRate: Double?
    let priorSkipRate: Double?
    let recentAttempts: Int?
    let priorAttempts: Int?
    let recentWindowDays: Int?
}

enum SongBehaviorOutlierCategory: String, CaseIterable, Sendable {
    case mostSkipped
    case mostReplayed
    case heldToEnd
    case skipBacks
    case recentShifts
}
