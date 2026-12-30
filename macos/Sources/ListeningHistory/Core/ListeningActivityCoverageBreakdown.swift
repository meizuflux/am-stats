import DuckDB
import Foundation

struct HomeListeningCoverageScope: Equatable, Sendable {
    let title: String
    let spanLabel: String
    let query: ListeningQuery
    let isAllTime: Bool

    var artistFilterLabel: String? {
        if query.artistIsUnknown {
            return UnassignedArtistStat.displayName
        }
        guard let artist = query.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artist.isEmpty else {
            return nil
        }
        return artist
    }

    var displayLabel: String {
        var parts: [String] = [isAllTime ? "All Time" : title]
        let trimmedSpan = spanLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSpan.isEmpty {
            parts.append(trimmedSpan)
        } else {
            parts.append("\(query.startDate) – \(query.endDate)")
        }
        if let artistFilterLabel {
            parts.append(artistFilterLabel)
        }
        return parts.joined(separator: " · ")
    }
}

struct ListeningActivityCoverageBreakdown: Equatable, Sendable {
    struct Bucket: Equatable, Sendable {
        let milliseconds: Int64?
        let eventCount: Int64?

        static let unavailable = Bucket(milliseconds: nil, eventCount: nil)
        static let zero = Bucket(milliseconds: 0, eventCount: 0)
    }

    let query: ListeningQuery
    let activityCoverage: ListeningMetricCoverage
    let totalMilliseconds: Int64?
    let totalEventCount: Int64?
    /// Confirmed song matches (excluding standalone activity-only and inferred local entries).
    let linked: Bucket
    /// Standalone activity-only tracks (`tracks.recording_reason = 'activity_only'`).
    let unconfirmedRelease: Bucket
    /// Library-linked anonymous aggregate listening (`match_reason = 'local_duration_inferred'`).
    let inferredLocal: Bucket
    /// Unlinked non-catalog aggregate listening (`AGGREGATE_NON_CATALOG_PLAY_TIME`).
    let unlinkedNonCatalog: Bucket
    /// Unlinked stream/radio playback (`STREAM`).
    let unlinkedStream: Bucket
    /// All other unlinked rows, including metadata pings, named rows with
    /// unconfirmed release/metadata, and untitled entries.
    let unlinkedOther: Bucket
    /// Subset of `unlinkedOther` carrying a non-empty song title (excluding
    /// metadata pings), representing named songs with unconfirmed release rather
    /// than untitled aggregate listening.
    let unlinkedOtherNamedMissingMetadata: Bucket
    /// Complement of `unlinkedOtherNamedMissingMetadata` within `unlinkedOther`,
    /// covering metadata pings and untitled/blank unlinked entries.
    let unlinkedOtherUntitledOrPing: Bucket

    var unlinkedMilliseconds: Int64? {
        guard let nonCatalog = unlinkedNonCatalog.milliseconds,
              let stream = unlinkedStream.milliseconds,
              let other = unlinkedOther.milliseconds else { return nil }
        return SafeMath.saturatingAdd(SafeMath.saturatingAdd(nonCatalog, stream), other)
    }

    var unlinkedEventCount: Int64? {
        guard let nonCatalog = unlinkedNonCatalog.eventCount,
              let stream = unlinkedStream.eventCount,
              let other = unlinkedOther.eventCount else { return nil }
        return SafeMath.saturatingAdd(SafeMath.saturatingAdd(nonCatalog, stream), other)
    }

    func share(of bucket: Bucket) -> Double? {
        guard let ms = bucket.milliseconds,
              let total = totalMilliseconds,
              total > 0 else { return nil }
        return Double(ms) / Double(total)
    }

    static func unavailable(
        query: ListeningQuery,
        activityCoverage: ListeningMetricCoverage
    ) -> ListeningActivityCoverageBreakdown {
        ListeningActivityCoverageBreakdown(
            query: query,
            activityCoverage: activityCoverage,
            totalMilliseconds: nil,
            totalEventCount: nil,
            linked: .unavailable,
            unconfirmedRelease: .unavailable,
            inferredLocal: .unavailable,
            unlinkedNonCatalog: .unavailable,
            unlinkedStream: .unavailable,
            unlinkedOther: .unavailable,
            unlinkedOtherNamedMissingMetadata: .unavailable,
            unlinkedOtherUntitledOrPing: .unavailable
        )
    }

    static func formattedDuration(_ milliseconds: Int64?) -> String {
        guard let milliseconds else { return "—" }
        if milliseconds == 0 { return "0m" }
        return HomeMetricsBuilder.formatGroupedDuration(milliseconds: milliseconds)
    }

    static func formattedMilliseconds(_ milliseconds: Int64?) -> String {
        guard let milliseconds else { return "—" }
        return "\(FormatSupport.groupedInteger(Int(clamping: milliseconds))) ms"
    }

    static func formattedEventCount(_ eventCount: Int64?) -> String {
        guard let eventCount else { return "—" }
        let grouped = FormatSupport.groupedInteger(Int(clamping: eventCount))
        return eventCount == 1 ? "\(grouped) entry" : "\(grouped) entries"
    }

    func formattedShare(_ bucket: Bucket) -> String {
        guard let value = share(of: bucket) else { return "—" }
        if value > 0 && value < 0.005 { return "<1%" }
        return FormatSupport.formatWholePercent(value)
    }

    static let inferredLocalRowSubtitle = "Matched when an exact full media length maps to one song, even across duplicate entries, with no invented play counts"

    var explanationText: String {
        guard let total = totalMilliseconds else {
            return "Listening history coverage is unavailable for this period."
        }
        guard total > 0 else {
            return "No listening history matches this selection within covered dates."
        }
        let unlinkedMs = unlinkedMilliseconds ?? 0
        let unconfirmedMs = unconfirmedRelease.milliseconds ?? 0
        let inferredMs = inferredLocal.milliseconds ?? 0
        let unlinkedNamedMs = unlinkedOtherNamedMissingMetadata.milliseconds ?? 0
        let nonConfirmedMs = SafeMath.saturatingAdd(SafeMath.saturatingAdd(unlinkedMs, unconfirmedMs), inferredMs)

        if nonConfirmedMs == 0 {
            return "All recorded listening time in this selection is matched to confirmed songs."
        }

        var sentences: [String] = []
        if unlinkedMs > 0 {
            sentences.append("Total listening exceeds matched song time because \(Self.formattedDuration(unlinkedMs)) (\(Self.formattedMilliseconds(unlinkedMs))) is not matched to a song.")
        } else {
            sentences.append("Total listening includes \(Self.formattedDuration(nonConfirmedMs)) (\(Self.formattedMilliseconds(nonConfirmedMs))) outside confirmed song matches.")
        }
        if unconfirmedMs > 0 || unlinkedNamedMs > 0 {
            sentences.append("Named songs with unconfirmed release are kept separate from untitled aggregate listening and are not treated as confirmed.")
        }
        if inferredMs > 0 {
            sentences.append("Inferred local music (\(Self.formattedDuration(inferredMs)), \(Self.formattedMilliseconds(inferredMs))) is matched when an exact full media length maps to one song, even across duplicate entries, with no invented play counts.")
        }
        return sentences.joined(separator: " ")
    }

    var namedMissingMetadataNote: String? {
        guard let namedMs = unlinkedOtherNamedMissingMetadata.milliseconds,
              namedMs > 0 else { return nil }
        let entries = Self.formattedEventCount(unlinkedOtherNamedMissingMetadata.eventCount)
        return "Includes \(Self.formattedDuration(namedMs)) (\(Self.formattedMilliseconds(namedMs)) · \(entries)) of named songs with unconfirmed release or missing metadata, distinct from untitled listening."
    }
}

extension ListeningDatabase.Session {
    func activityCoverageBreakdown(query: ListeningQuery) throws -> ListeningActivityCoverageBreakdown {
        try ListeningDatabase.validateRange(query)
        let activityCoverage = coverage.activityCoverage(for: query)
        guard activityCoverage != .none else {
            return .unavailable(query: query, activityCoverage: .none)
        }

        let observedResult = try ListeningDatabase.statement(connection, """
            SELECT CAST(COUNT(*) AS BIGINT)
            FROM v_home_daily_activity
            WHERE day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND activity_ms IS NOT NULL
            """, [query.startDate, query.endDate])
        let observedDays = observedResult.rowCount > 0 ? (observedResult[0].cast(to: Int64.self)[0] ?? 0) : 0
        guard observedDays > 0 else {
            return .unavailable(query: query, activityCoverage: activityCoverage)
        }

        let artistScope = try ListeningDatabase.resolveArtistScope(connection: connection, for: query)
        let artistSQL = ListeningDatabase.artistJoinClause(
            for: artistScope,
            rowIDColumn: "a.event_id",
            obsJoinAlias: artistScope == .unknown ? "o" : nil
        )
        // Join tracks directly by a.track_id so this works on both the existing
        // published v2 snapshot and updated snapshots without requiring new view flags.
        let result = try ListeningDatabase.statement(connection, """
            SELECT
                CASE
                    WHEN a.match_reason = 'local_duration_inferred'
                     AND (a.track_id IS NOT NULL OR a.direct_recording_id IS NOT NULL)
                        THEN 'inferred_local'
                    WHEN a.track_id IS NOT NULL
                     AND t.recording_id IS NULL
                     AND t.recording_reason = 'activity_only'
                        THEN 'unconfirmed_release'
                    WHEN a.track_id IS NOT NULL OR a.direct_recording_id IS NOT NULL
                        THEN 'linked'
                    WHEN a.item_type = 'AGGREGATE_NON_CATALOG_PLAY_TIME'
                        THEN 'unlinked_non_catalog'
                    WHEN a.item_type = 'STREAM'
                        THEN 'unlinked_stream'
                    ELSE 'unlinked_other'
                END AS bucket,
                CASE
                    WHEN a.track_id IS NULL
                     AND a.direct_recording_id IS NULL
                     AND COALESCE(a.item_type, '') NOT IN ('AGGREGATE_NON_CATALOG_PLAY_TIME', 'STREAM', 'TIMED_METADATA_PING')
                     AND COALESCE(trim(o.title), '') <> ''
                        THEN true
                    ELSE false
                END AS is_named_missing_metadata,
                CAST(SUM(a.duration_ms) AS BIGINT) AS total_ms,
                CAST(COUNT(*) AS BIGINT) AS event_count
            FROM v_activity a
            LEFT JOIN tracks t ON t.track_id = a.track_id
            LEFT JOIN observations o ON o.row_id = a.event_id
            WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              \(artistSQL)
            GROUP BY 1, 2
            """, [query.startDate, query.endDate])

        var linkedMs: Int64 = 0
        var linkedEvents: Int64 = 0
        var unconfirmedMs: Int64 = 0
        var unconfirmedEvents: Int64 = 0
        var inferredMs: Int64 = 0
        var inferredEvents: Int64 = 0
        var nonCatalogMs: Int64 = 0
        var nonCatalogEvents: Int64 = 0
        var streamMs: Int64 = 0
        var streamEvents: Int64 = 0
        var otherNamedMs: Int64 = 0
        var otherNamedEvents: Int64 = 0
        var otherUntitledMs: Int64 = 0
        var otherUntitledEvents: Int64 = 0

        let buckets = result[0].cast(to: String.self)
        let namedFlags = result[1].cast(to: Bool.self)
        let msCol = result[2].cast(to: Int64.self)
        let countCol = result[3].cast(to: Int64.self)

        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let bucket = buckets[i],
                  let ms = msCol[i],
                  let count = countCol[i] else { continue }
            switch bucket {
            case "linked":
                linkedMs = SafeMath.saturatingAdd(linkedMs, ms)
                linkedEvents = SafeMath.saturatingAdd(linkedEvents, count)
            case "unconfirmed_release":
                unconfirmedMs = SafeMath.saturatingAdd(unconfirmedMs, ms)
                unconfirmedEvents = SafeMath.saturatingAdd(unconfirmedEvents, count)
            case "inferred_local":
                inferredMs = SafeMath.saturatingAdd(inferredMs, ms)
                inferredEvents = SafeMath.saturatingAdd(inferredEvents, count)
            case "unlinked_non_catalog":
                nonCatalogMs = SafeMath.saturatingAdd(nonCatalogMs, ms)
                nonCatalogEvents = SafeMath.saturatingAdd(nonCatalogEvents, count)
            case "unlinked_stream":
                streamMs = SafeMath.saturatingAdd(streamMs, ms)
                streamEvents = SafeMath.saturatingAdd(streamEvents, count)
            default:
                if namedFlags[i] == true {
                    otherNamedMs = SafeMath.saturatingAdd(otherNamedMs, ms)
                    otherNamedEvents = SafeMath.saturatingAdd(otherNamedEvents, count)
                } else {
                    otherUntitledMs = SafeMath.saturatingAdd(otherUntitledMs, ms)
                    otherUntitledEvents = SafeMath.saturatingAdd(otherUntitledEvents, count)
                }
            }
        }

        let otherMs = SafeMath.saturatingAdd(otherNamedMs, otherUntitledMs)
        let otherEvents = SafeMath.saturatingAdd(otherNamedEvents, otherUntitledEvents)
        let unlinkedTotalMs = SafeMath.saturatingAdd(SafeMath.saturatingAdd(nonCatalogMs, streamMs), otherMs)
        let unlinkedTotalEvents = SafeMath.saturatingAdd(SafeMath.saturatingAdd(nonCatalogEvents, streamEvents), otherEvents)
        let nonConfirmedLinkedMs = SafeMath.saturatingAdd(unconfirmedMs, inferredMs)
        let nonConfirmedLinkedEvents = SafeMath.saturatingAdd(unconfirmedEvents, inferredEvents)
        let totalMs = SafeMath.saturatingAdd(SafeMath.saturatingAdd(linkedMs, nonConfirmedLinkedMs), unlinkedTotalMs)
        let totalEvents = SafeMath.saturatingAdd(SafeMath.saturatingAdd(linkedEvents, nonConfirmedLinkedEvents), unlinkedTotalEvents)

        return ListeningActivityCoverageBreakdown(
            query: query,
            activityCoverage: activityCoverage,
            totalMilliseconds: totalMs,
            totalEventCount: totalEvents,
            linked: .init(milliseconds: linkedMs, eventCount: linkedEvents),
            unconfirmedRelease: .init(milliseconds: unconfirmedMs, eventCount: unconfirmedEvents),
            inferredLocal: .init(milliseconds: inferredMs, eventCount: inferredEvents),
            unlinkedNonCatalog: .init(milliseconds: nonCatalogMs, eventCount: nonCatalogEvents),
            unlinkedStream: .init(milliseconds: streamMs, eventCount: streamEvents),
            unlinkedOther: .init(milliseconds: otherMs, eventCount: otherEvents),
            unlinkedOtherNamedMissingMetadata: .init(milliseconds: otherNamedMs, eventCount: otherNamedEvents),
            unlinkedOtherUntitledOrPing: .init(milliseconds: otherUntitledMs, eventCount: otherUntitledEvents)
        )
    }
}
