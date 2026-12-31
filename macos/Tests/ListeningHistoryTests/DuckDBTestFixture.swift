import DuckDB
import Foundation
@testable import ListeningHistory

struct V2ActivityRow: Sendable {
    let date: String
    let hour: Int
    let artist: String?
    let title: String?
    let album: String?
    let genre: String?
    let milliseconds: Int64
    let playlistRef: String?
    let playlistTitle: String?
    let endReason: String?
    let itemType: String?
    let matchReason: String
    let recordingID: Int64?
    let trackID: Int64?
    let extraArtists: [String]
    let forceUnlinked: Bool
    let forceDirectRecording: Bool
    let trackRecordingReason: String?

    init(
        date: String,
        hour: Int = 0,
        artist: String? = nil,
        title: String? = nil,
        album: String? = nil,
        genre: String? = nil,
        milliseconds: Int64,
        playlistRef: String? = nil,
        playlistTitle: String? = nil,
        endReason: String? = nil,
        itemType: String? = nil,
        matchReason: String = "release_match",
        recordingID: Int64? = nil,
        trackID: Int64? = nil,
        extraArtists: [String] = [],
        forceUnlinked: Bool = false,
        forceDirectRecording: Bool = false,
        trackRecordingReason: String? = nil
    ) {
        self.date = date
        self.hour = hour
        self.artist = artist
        self.title = title
        self.album = album
        self.genre = genre
        self.milliseconds = milliseconds
        self.playlistRef = playlistRef
        self.playlistTitle = playlistTitle
        self.endReason = endReason
        self.itemType = itemType
        self.matchReason = matchReason
        self.recordingID = recordingID
        self.trackID = trackID
        self.extraArtists = extraArtists
        self.forceUnlinked = forceUnlinked
        self.forceDirectRecording = forceDirectRecording
        self.trackRecordingReason = trackRecordingReason
    }
}

struct V2DailyCountRow: Sendable {
    let sourceDay: String
    let localDay: String?
    let artist: String?
    let title: String?
    let album: String?
    let genre: String?
    let plays: Int64?
    let skips: Int64?
    let reportedMs: Int64?
    let dayStatus: String
    let dayReason: String
    let matchReason: String
    let recordingID: Int64?
    let trackID: Int64?

    init(
        sourceDay: String,
        localDay: String? = nil,
        artist: String? = nil,
        title: String? = nil,
        album: String? = nil,
        genre: String? = nil,
        plays: Int64? = nil,
        skips: Int64? = nil,
        reportedMs: Int64? = nil,
        dayStatus: String? = nil,
        dayReason: String? = nil,
        matchReason: String = "typed_id_and_credit",
        recordingID: Int64? = nil,
        trackID: Int64? = nil
    ) {
        self.sourceDay = sourceDay
        let resolvedLocal = localDay
        self.localDay = resolvedLocal
        self.artist = artist
        self.title = title
        self.album = album
        self.genre = genre
        self.plays = plays
        self.skips = skips
        self.reportedMs = reportedMs
        if let dayStatus {
            self.dayStatus = dayStatus
        } else {
            self.dayStatus = resolvedLocal != nil ? "unique" : "unmatched"
        }
        if let dayReason {
            self.dayReason = dayReason
        } else {
            self.dayReason = resolvedLocal != nil ? "all_utc_end_hours" : "no_matching_end"
        }
        self.matchReason = matchReason
        self.recordingID = recordingID
        self.trackID = trackID
    }
}

enum DuckDBTestFixture {
    static func sqlString(_ value: String?) -> String {
        guard let value else { return "NULL" }
        let escaped = value.replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }

    static func sqlInt(_ value: Int64?) -> String {
        value.map(String.init) ?? "NULL"
    }

    static func sqlInt(_ value: Int?) -> String {
        value.map(String.init) ?? "NULL"
    }

    static func sqlBool(_ value: Bool?) -> String {
        guard let value else { return "NULL" }
        return value ? "TRUE" : "FALSE"
    }

    private static func parseTypedID(_ raw: String, prefix: String) -> Int64? {
        guard raw.hasPrefix(prefix) else { return nil }
        return Int64(raw.dropFirst(prefix.count))
    }

    /// Writes a full schema-v2 DuckDB snapshot with all 23 required base tables
    /// and all 37 required views. Supports synthetic dashboard rows, optional
    /// song catalog/monthly rows, explicit activity events, and daily counts.
    static func writeV2Database(
        to url: URL,
        snapshotID: String = UUID().uuidString,
        activityRows: [V2ActivityRow] = [],
        countRows: [V2DailyCountRow] = [],
        songs: (through: String?, records: [SongRecord])? = nil,
        activityAvailability: String? = nil,
        dailyAvailability: String? = nil,
        includeViews: Bool = true,
        includeSongActivityEvents: Bool = true
    ) throws {
        try copyEmptyTemplate(to: url, includeViews: includeViews)
        let db = try Database(store: .file(at: url))
        let con = try db.connect()

        // Buffer all INSERTs so DuckDB parses and executes the fixture in one call.
        var statements: [String] = ["BEGIN TRANSACTION"]
        func emit(_ sql: String) { statements.append(sql) }
        emit("""
            INSERT INTO metadata VALUES ('schema_version', '2');
            INSERT INTO metadata VALUES ('snapshot_id', \(sqlString(snapshotID)));
            INSERT INTO metadata VALUES ('resolver_version', '1');
            INSERT INTO metadata VALUES ('normalization_version', '1')
            """)

        var nextRowID: Int64 = 1
        var nextArtistID: Int64 = 1
        var nextAlbumID: Int64 = 1
        var nextRecordingID: Int64 = 1
        var nextTrackID: Int64 = 1
        var nextPlaylistID: Int64 = 1

        var artistIDByKey: [String: Int64] = [:]
        var albumIDByKey: [String: Int64] = [:]
        var recordingIDs = Set<Int64>()
        var trackIDs = Set<Int64>()
        var trackIDBySongKey: [String: Int64] = [:]
        var trackRecordingByTrackID: [Int64: Int64] = [:]
        var playlistIDByRef: [String: Int64] = [:]

        func allocRow(sourceID: Int64) throws -> Int64 {
            let rid = nextRowID
            nextRowID += 1
            emit("INSERT INTO source_rows VALUES (\(rid), \(sourceID), \(rid), 0, 'included', NULL)")
            return rid
        }

        func insertObservation(
            rowID: Int64,
            title: String?,
            artist: String?,
            album: String?,
            genre: String?,
            isrc: String? = nil,
            durationMs: Int64? = nil
        ) throws {
            let tk = title.map(ListeningDatabase.canonicalArtistKey)
            let ak = artist.map(ListeningDatabase.canonicalArtistKey)
            let alk = album.map(ListeningDatabase.canonicalArtistKey)
            emit("""
                INSERT INTO observations (row_id, title, artist, album, genre, isrc, duration_ms, title_key, artist_key, album_key)
                VALUES (\(rowID), \(sqlString(title)), \(sqlString(artist)), \(sqlString(album)),
                        \(sqlString(genre)), \(sqlString(isrc)), \(sqlInt(durationMs)),
                        \(sqlString(tk)), \(sqlString(ak)), \(sqlString(alk)))
                """)
        }

        func hasActivitySource() -> Bool {
            !activityRows.isEmpty || (includeSongActivityEvents && (songs?.records.contains { $0.months.contains { $0.milliseconds > 0 } } ?? false))
        }
        func hasDailySource() -> Bool {
            !countRows.isEmpty || songs?.through != nil || (songs?.records.contains { $0.months.contains { $0.plays > 0 || $0.skips > 0 } } ?? false)
        }

        let actAvail = activityAvailability ?? (hasActivitySource() ? "available" : "missing")
        let dayAvail = dailyAvailability ?? (hasDailySource() ? "available" : "missing")
        emit("""
            INSERT INTO sources VALUES (1, 'activity', 0, \(sqlString(actAvail)), 'utc_local', NULL, NULL, NULL);
            INSERT INTO sources VALUES (2, 'daily', 0, \(sqlString(dayAvail)), 'source_day', NULL, NULL, NULL);
            INSERT INTO sources VALUES (3, 'library', 0, 'available', 'snapshot', NULL, NULL, NULL);
            """)

        func ensureArtist(_ name: String?) throws -> Int64? {
            guard let name else { return nil }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let key = ListeningDatabase.canonicalArtistKey(trimmed)
            if let existing = artistIDByKey[key] { return existing }
            let rid = try allocRow(sourceID: 3)
            try insertObservation(rowID: rid, title: nil, artist: trimmed, album: nil, genre: nil)
            let aid = nextArtistID
            nextArtistID += 1
            emit("INSERT INTO artists VALUES (\(aid), \(rid), NULL, \(sqlString(trimmed)), \(sqlString(key)))")
            artistIDByKey[key] = aid
            return aid
        }

        func ensureAlbum(_ title: String?) throws -> Int64? {
            guard let title else { return nil }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let key = ListeningDatabase.canonicalArtistKey(trimmed)
            if let existing = albumIDByKey[key] { return existing }
            let rid = try allocRow(sourceID: 3)
            try insertObservation(rowID: rid, title: nil, artist: nil, album: trimmed, genre: nil)
            let alid = nextAlbumID
            nextAlbumID += 1
            emit("""
                INSERT INTO albums (album_id, source_row, title, title_key)
                VALUES (\(alid), \(rid), \(sqlString(trimmed)), \(sqlString(key)))
                """)
            albumIDByKey[key] = alid
            return alid
        }

        func ensureRecording(id explicitID: Int64?, title: String, isrc: String? = nil, durationMs: Int64? = nil) throws -> Int64 {
            let recID: Int64
            if let explicitID {
                recID = explicitID
                if explicitID >= nextRecordingID { nextRecordingID = explicitID + 1 }
            } else {
                recID = nextRecordingID
                nextRecordingID += 1
            }
            if !recordingIDs.contains(recID) {
                let tk = ListeningDatabase.canonicalArtistKey(title)
                emit("""
                    INSERT INTO recordings VALUES (\(recID), \(sqlString(title)), \(sqlString(tk)), \(sqlString(isrc)), \(sqlInt(durationMs)))
                    """)
                recordingIDs.insert(recID)
            }
            return recID
        }

        func ensureTrack(
            explicitTrackID: Int64?,
            recordingID: Int64?,
            title: String,
            artist: String?,
            album: String?,
            genre: String?,
            isrc: String? = nil,
            durationMs: Int64? = nil,
            catalogID: String? = nil,
            extraArtists: [String] = [],
            recordingReason: String? = nil,
            reuseExisting: Bool = true
        ) throws -> Int64 {
            let exactKey = "\(recordingID.map(String.init) ?? "-")|\(ListeningDatabase.canonicalArtistKey(title))|\(ListeningDatabase.canonicalArtistKey(artist))|\(ListeningDatabase.canonicalArtistKey(album))"
            let titleArtistKey = "\(recordingID.map(String.init) ?? "-")|\(ListeningDatabase.canonicalArtistKey(title))|\(ListeningDatabase.canonicalArtistKey(artist))"
            if reuseExisting, explicitTrackID == nil {
                if let existing = trackIDBySongKey[exactKey] {
                    return existing
                }
                if album == nil, let existing = trackIDBySongKey[titleArtistKey] {
                    return existing
                }
                if let existing = trackIDBySongKey[titleArtistKey + "|noalbum"] {
                    return existing
                }
            }
            let tid: Int64
            if let explicitTrackID {
                tid = explicitTrackID
                if explicitTrackID >= nextTrackID { nextTrackID = explicitTrackID + 1 }
            } else {
                tid = nextTrackID
                nextTrackID += 1
            }
            if !trackIDs.contains(tid) {
                let rid = try allocRow(sourceID: 3)
                try insertObservation(rowID: rid, title: title, artist: artist, album: album, genre: genre, isrc: isrc, durationMs: durationMs)
                let alid = try ensureAlbum(album)
                let recStatus = recordingID != nil ? "confirmed" : "unresolved"
                let recReason = recordingReason ?? (recordingID != nil ? "fixture_confirmed" : "standalone")
                let tk = ListeningDatabase.canonicalArtistKey(title)
                emit("""
                    INSERT INTO tracks (track_id, source_row, album_id, recording_id, title, title_key, genre, duration_ms, recording_status, recording_reason)
                    VALUES (\(tid), \(rid), \(sqlInt(alid)), \(sqlInt(recordingID)), \(sqlString(title)),
                            \(sqlString(tk)), \(sqlString(genre)), \(sqlInt(durationMs)),
                            \(sqlString(recStatus)), \(sqlString(recReason)))
                    """)
                let allArtists = ([artist].compactMap { $0 } + extraArtists)
                for (idx, aName) in allArtists.enumerated() {
                    if let aid = try ensureArtist(aName) {
                        emit("""
                            INSERT INTO track_artists VALUES (\(tid), \(idx + 1), \(aid), \(sqlString(aName)), \(idx == 0 ? "'primary'" : "'featured'"))
                            """)
                    }
                }
                if let catalogID, !catalogID.isEmpty {
                    emit("""
                        INSERT INTO track_identifiers VALUES (\(rid), 'apple_music', \(sqlString(catalogID)), \(tid), 'confirmed', 'fixture')
                        """)
                }
                trackIDs.insert(tid)
                if let recordingID { trackRecordingByTrackID[tid] = recordingID }
                if trackIDBySongKey[exactKey] == nil { trackIDBySongKey[exactKey] = tid }
                if trackIDBySongKey[titleArtistKey] == nil { trackIDBySongKey[titleArtistKey] = tid }
                if album == nil, trackIDBySongKey[titleArtistKey + "|noalbum"] == nil {
                    trackIDBySongKey[titleArtistKey + "|noalbum"] = tid
                }
            }
            return tid
        }

        func ensurePlaylist(ref: String?, title: String?) throws -> Int64? {
            guard let ref, !ref.isEmpty else { return nil }
            if let existing = playlistIDByRef[ref] { return existing }
            let rid = try allocRow(sourceID: 3)
            let pid = nextPlaylistID
            nextPlaylistID += 1
            emit("""
                INSERT INTO playlists (playlist_id, row_id, playlist_ref, title, imported)
                VALUES (\(pid), \(rid), \(sqlString(ref)), \(sqlString(title)), TRUE)
                """)
            playlistIDByRef[ref] = pid
            return pid
        }

        if let songs {
            for record in songs.records {
                let explicitRec = parseTypedID(record.id, prefix: "recording:")
                    ?? record.recordingID
                    ?? record.recordingKey.flatMap { parseTypedID($0, prefix: "recording:") }
                let explicitTrack = parseTypedID(record.id, prefix: "track:") ?? record.standaloneTrackID
                let recID: Int64?
                if let explicitRec {
                    recID = try ensureRecording(id: explicitRec, title: record.title, isrc: record.isrc, durationMs: record.durationMS)
                } else {
                    recID = nil
                }
                let tid = try ensureTrack(
                    explicitTrackID: explicitTrack,
                    recordingID: recID,
                    title: record.title,
                    artist: record.artist,
                    album: record.albumTitle,
                    genre: record.genre,
                    isrc: record.isrc,
                    durationMs: record.durationMS,
                    catalogID: record.catalogID,
                    reuseExisting: false
                )
                let aid = try ensureArtist(record.artist)
                for month in record.months {
                    let day = "\(month.month)-01"
                    if month.plays > 0 || month.skips > 0 {
                        let rid = try allocRow(sourceID: 2)
                        try insertObservation(rowID: rid, title: record.title, artist: record.artist, album: record.albumTitle, genre: record.genre)
                        emit("""
                            INSERT INTO daily_track_counts (
                                count_id, source_day, plays, skips, reported_ms,
                                artist_id, track_id, direct_recording_id, match_reason,
                                local_day, day_status, day_reason
                            ) VALUES (
                                \(rid), DATE \(sqlString(day)), \(month.plays), \(month.skips), NULL,
                                \(sqlInt(aid)), \(tid), NULL, 'typed_id_and_credit',
                                DATE \(sqlString(day)), 'unique', 'all_utc_end_hours'
                            )
                            """)
                    }
                    if includeSongActivityEvents, month.milliseconds > 0 {
                        let rid = try allocRow(sourceID: 1)
                        try insertObservation(rowID: rid, title: record.title, artist: record.artist, album: record.albumTitle, genre: record.genre, durationMs: month.milliseconds)
                        emit("""
                            INSERT INTO activity_events (
                                event_id, start_utc, end_utc, offset_s, local_start, local_end, duration_ms,
                                artist_id, resolved_artist, resolved_genre, track_id, direct_recording_id,
                                library_match, match_reason
                            ) VALUES (
                                \(rid), TIMESTAMP '\(day) 00:00:00', NULL, 0,
                                TIMESTAMP '\(day) 00:00:00', NULL, \(month.milliseconds),
                                \(sqlInt(aid)), \(sqlString(record.artist)), \(sqlString(record.genre)),
                                \(tid), NULL, 'unmatched', 'release_match'
                            )
                            """)
                    }
                }
            }
        }

        for row in activityRows {
            let rid = try allocRow(sourceID: 1)
            try insertObservation(rowID: rid, title: row.title, artist: row.artist, album: row.album, genre: row.genre, durationMs: row.milliseconds)
            let aid = try ensureArtist(row.artist)
            var recID = row.recordingID
            if let explicitRec = row.recordingID {
                recID = try ensureRecording(id: explicitRec, title: row.title ?? "Recording \(explicitRec)")
            }
            var tid: Int64?
            if !row.forceUnlinked && !row.forceDirectRecording && (row.trackID != nil || row.title != nil || !row.extraArtists.isEmpty) {
                tid = try ensureTrack(
                    explicitTrackID: row.trackID,
                    recordingID: recID,
                    title: row.title ?? "Untitled",
                    artist: row.artist,
                    album: row.album,
                    genre: row.genre,
                    extraArtists: row.extraArtists,
                    recordingReason: row.trackRecordingReason
                )
            }
            let directRecID: Int64? = (!row.forceUnlinked && (row.forceDirectRecording || tid == nil)) ? recID : nil
            let pid = try ensurePlaylist(ref: row.playlistRef, title: row.playlistTitle)
            let hh = String(format: "%02d", max(0, min(23, row.hour)))
            let localStart = "\(row.date) \(hh):00:00"
            emit("""
                INSERT INTO activity_events (
                    event_id, start_utc, end_utc, offset_s, local_start, local_end, duration_ms,
                    item_type, end_reason, playlist_id, playlist_ref, playlist_title,
                    artist_id, resolved_artist, resolved_genre, track_id, direct_recording_id,
                    library_match, match_reason
                ) VALUES (
                    \(rid), TIMESTAMP \(sqlString(localStart)), NULL, 0,
                    TIMESTAMP \(sqlString(localStart)), NULL, \(row.milliseconds),
                    \(sqlString(row.itemType)), \(sqlString(row.endReason)), \(sqlInt(pid)), \(sqlString(row.playlistRef)), \(sqlString(row.playlistTitle)),
                    \(sqlInt(aid)), \(sqlString(row.artist)), \(sqlString(row.genre)),
                    \(sqlInt(tid)), \(sqlInt(directRecID)),
                    'unmatched', \(sqlString(row.matchReason))
                )
                """)
        }

        for row in countRows {
            let rid = try allocRow(sourceID: 2)
            try insertObservation(rowID: rid, title: row.title, artist: row.artist, album: row.album, genre: row.genre)
            let aid = try ensureArtist(row.artist)
            var recID = row.recordingID
            if let explicitRec = row.recordingID {
                recID = try ensureRecording(id: explicitRec, title: row.title ?? "Recording \(explicitRec)")
            }
            var tid: Int64?
            if row.trackID != nil || row.title != nil {
                tid = try ensureTrack(
                    explicitTrackID: row.trackID,
                    recordingID: recID,
                    title: row.title ?? "Untitled",
                    artist: row.artist,
                    album: row.album,
                    genre: row.genre
                )
            }
            let directRecID: Int64? = tid == nil ? recID : nil
            let localDaySQL = row.localDay.map { "DATE \(sqlString($0))" } ?? "NULL"
            emit("""
                INSERT INTO daily_track_counts (
                    count_id, source_day, plays, skips, reported_ms,
                    artist_id, track_id, direct_recording_id, match_reason,
                    local_day, day_status, day_reason
                ) VALUES (
                    \(rid), DATE \(sqlString(row.sourceDay)), \(sqlInt(row.plays)), \(sqlInt(row.skips)), \(sqlInt(row.reportedMs)),
                    \(sqlInt(aid)), \(sqlInt(tid)), \(sqlInt(directRecID)), \(sqlString(row.matchReason)),
                    \(localDaySQL), \(sqlString(row.dayStatus)), \(sqlString(row.dayReason))
                )
                """)
        }

        if includeViews {
            statements.append(coverageRefreshSQL)
        }
        statements.append("COMMIT")
        try con.execute(statements.joined(separator: ";\n"))
        try con.execute("CHECKPOINT")
        withExtendedLifetime(con) {}
        withExtendedLifetime(db) {}
    }

    static func writeDashboardDatabase(
        to url: URL,
        endDate: String,
        rows: [DashboardRow],
        startDate: String? = nil,
        songs: (through: String, records: [SongRecord])? = nil
    ) throws {
        _ = endDate
        _ = startDate
        let activityRows = rows.map { row in
            V2ActivityRow(
                date: row.date,
                artist: row.artist,
                genre: row.genre,
                milliseconds: row.milliseconds
            )
        }
        let songPayload = songs.map { (through: Optional($0.through), records: $0.records) }
        try writeV2Database(to: url, activityRows: activityRows, songs: songPayload)
    }

    static func writeDatabaseFromSnapshotJSON(_ fixtureURL: URL, to databaseURL: URL) throws {
        let data = try Data(contentsOf: fixtureURL)
        let doc = try JSONDecoder().decode(DashboardDocument.self, from: data)
        try writeDashboardDatabase(to: databaseURL, endDate: doc.endDate, rows: doc.rows)
    }

    static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ListeningHistoryTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
    }

    private static let templateLock = NSLock()
    private static let schemaSQL: String = {
        let url = repoRoot().appendingPathComponent("analysis/amstats/storage/schema.sql")
        return try! String(contentsOf: url, encoding: .utf8)
    }()
    private static let viewsSQL: String = {
        let url = repoRoot().appendingPathComponent("analysis/amstats/storage/views.sql")
        return try! String(contentsOf: url, encoding: .utf8)
    }()
    private static let coverageRefreshSQL: String = {
        let startMarker = "DELETE FROM coverage WHERE evidence_id IS NULL;"
        let endMarker = "ON CONFLICT (day, basis, measure) DO NOTHING;"
        guard let start = viewsSQL.range(of: startMarker)?.lowerBound,
              let end = viewsSQL.range(of: endMarker, range: start..<viewsSQL.endIndex)?.upperBound else {
            preconditionFailure("Could not locate coverage refresh block in views.sql")
        }
        return String(viewsSQL[start..<end])
    }()

    private static let templateDirURL: URL = {
        let fm = FileManager.default
        let root = repoRoot()
        func stamp(_ rel: String) -> String {
            let url = root.appendingPathComponent(rel)
            let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = Int64(((attrs[.modificationDate] as? Foundation.Date)?.timeIntervalSince1970 ?? 0) * 1000)
            return "\(size)-\(mtime)"
        }
        let tag = "\(stamp("analysis/amstats/storage/schema.sql"))_\(stamp("analysis/amstats/storage/views.sql"))"
        return fm.temporaryDirectory.appendingPathComponent("amstats-v2-templates-\(tag)", isDirectory: true)
    }()

    private static func cachedTemplate(name: String, includeViews: Bool) throws -> URL {
        templateLock.lock()
        defer { templateLock.unlock() }
        let dir = templateDirURL
        let target = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) {
            return target
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let staging = dir.appendingPathComponent("\(UUID().uuidString).duckdb")
        do {
            let db = try Database(store: .file(at: staging))
            let con = try db.connect()
            try con.execute(schemaSQL)
            if includeViews {
                try con.execute(viewsSQL)
            }
            try con.execute("CHECKPOINT")
            withExtendedLifetime(con) {}
            withExtendedLifetime(db) {}
        }
        if FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.removeItem(at: staging)
            return target
        }
        do {
            try FileManager.default.moveItem(at: staging, to: target)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if FileManager.default.fileExists(atPath: target.path) {
                return target
            }
            throw error
        }
        return target
    }

    static func copyEmptyTemplate(to url: URL, includeViews: Bool = true) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let templateURL = includeViews ? try emptyTemplateWithViews() : try emptyTemplateNoViews()
        try FileManager.default.copyItem(at: templateURL, to: url)
    }

    static func refreshCoverage(on con: Connection) throws {
        try con.execute(coverageRefreshSQL)
    }

    private static func emptyTemplateNoViews() throws -> URL {
        try cachedTemplate(name: "empty-no-views.duckdb", includeViews: false)
    }

    private static func emptyTemplateWithViews() throws -> URL {
        try cachedTemplate(name: "empty-with-views.duckdb", includeViews: true)
    }

    static func executeV2Schema(on con: Connection) throws {
        try con.execute(schemaSQL)
    }

    static func executeV2Views(on con: Connection) throws {
        try con.execute(viewsSQL)
    }

    static func temporaryDatabaseURL(prefix: String = "listening-test") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(ListeningDatabaseLocation.fileName)
    }

    static func executeSQL(_ sql: String, on url: URL) throws {
        let db = try Database(store: .file(at: url))
        let con = try db.connect()
        try con.execute(sql)
        try con.execute("CHECKPOINT")
        withExtendedLifetime(con) {}
        withExtendedLifetime(db) {}
    }
}
