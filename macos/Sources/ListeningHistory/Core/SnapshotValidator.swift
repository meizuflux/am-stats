import DuckDB
import Foundation

enum SnapshotValidator {
    static let requiredV2Tables: [String] = [
        "metadata",
        "sources",
        "source_rows",
        "observations",
        "artists",
        "albums",
        "recordings",
        "tracks",
        "track_artists",
        "album_artists",
        "track_identifiers",
        "library_tracks",
        "library_albums",
        "library_artists",
        "import_tracks",
        "playlists",
        "playlist_items",
        "favorites",
        "library_transactions",
        "transaction_items",
        "activity_events",
        "daily_track_counts",
        "field_evidence",
        "duplicate_candidates",
        "coverage_evidence",
        "coverage"
    ]

    static let requiredV2Views: [String] = [
        "v_activity",
        "v_counts",
        "v_song_facts",
        "v_local_song_facts",
        "v_song_totals",
        "v_release_totals",
        "v_library_track_activity",
        "v_library_membership",
        "v_observed",
        "v_measure_sources",
        "v_unallocated_local_measures",
        "v_unallocated_local_days",
        "v_day_measures",
        "v_unallocated",
        "v_month_coverage",
        "v_song_months",
        "v_song_activity_months",
        "v_recording_artists",
        "v_fact_artists",
        "v_artist_credit_multiplicity",
        "v_unattributed",
        "v_coverage_bounds",
        "v_songs_through",
        "v_home_daily_activity",
        "v_home_daily_counts",
        "v_home_daily_allocated",
        "v_home_hourly",
        "v_home_artist_hourly",
        "v_home_top_playlists",
        "v_home_unattributed_summary",
        "v_day_detail_events",
        "v_day_play_coverage",
        "v_songs_catalog",
        "v_artwork_catalog_ids",
        "v_library_summary",
        "v_song_artist_facts",
        "v_fact_genres"
    ]

    static let forbiddenV1Objects: [String] = [
        "activity_duration",
        "daily_song_plays",
        "home_summary",
        "home_daily",
        "home_hourly",
        "home_top_songs",
        "home_top_artists",
        "day_detail",
        "day_play_coverage",
        "songs_metadata",
        "songs_catalog",
        "songs_monthly"
    ]

    private static func validateDatabase(
        _ url: URL,
        expectedSnapshotID: String? = nil
    ) throws -> (connection: Connection, tables: Set<String>) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ListeningDatabaseError.missingDatabase
        }
        let database = try ListeningDatabase.readOnlyDatabase(at: url)
        let connection = try database.connect()
        let version = try connection.query(
            "SELECT value FROM metadata WHERE key = 'schema_version'"
        )
        guard version.rowCount == 1,
              let rawVersion = version[0].cast(to: String.self)[0],
              rawVersion == String(ListeningDatabase.schemaVersion) else {
            let found = version.rowCount == 1
                ? Int(version[0].cast(to: String.self)[0] ?? "") ?? -1
                : -1
            throw ListeningDatabaseError.unsupportedSchema(found)
        }
        if let expectedSnapshotID {
            let snapshotRows = try connection.query(
                "SELECT value FROM metadata WHERE key = 'snapshot_id'"
            )
            guard snapshotRows.rowCount == 1,
                  let foundID = snapshotRows[0].cast(to: String.self)[0],
                  foundID == expectedSnapshotID else {
                throw ListeningDatabaseError.invalidDatabase
            }
        }
        let objectRows = try connection.query("""
            SELECT table_name, table_type FROM information_schema.tables
            WHERE table_schema = 'main'
            """)
        var tables = Set<String>()
        var views = Set<String>()
        let names = objectRows[0].cast(to: String.self)
        let types = objectRows[1].cast(to: String.self)
        for index in 0..<objectRows.rowCount {
            let i = DBInt(index)
            guard let name = names[i], let kind = types[i] else { continue }
            if kind == "BASE TABLE" {
                tables.insert(name)
            } else if kind == "VIEW" {
                views.insert(name)
            }
        }
        let allObjects = tables.union(views)
        guard requiredV2Tables.allSatisfy(tables.contains),
              requiredV2Views.allSatisfy(views.contains),
              forbiddenV1Objects.allSatisfy({ !allObjects.contains($0) }) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return (connection, tables)
    }

    static func validateStaged(
        database: URL,
        in directory: URL,
        completedStages: Set<String> = [],
        expectedSnapshotID: String? = nil
    ) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: database.path) else {
            throw ImportFailure.validationFailed("Missing staged listening database.")
        }
        do {
            let (connection, tables) = try validateDatabase(
                database,
                expectedSnapshotID: expectedSnapshotID
            )
            func count(_ table: String) throws -> Int64 {
                let rows = try connection.query("SELECT CAST(COUNT(*) AS BIGINT) FROM \(table)")
                guard let value = rows[0].cast(to: Int64.self)[0] else {
                    throw ImportFailure.validationFailed("Invalid staged database row count.")
                }
                return value
            }
            if completedStages.contains("library_insights") {
                for table in [
                    "library_summary",
                    "library_playlist_summary",
                    "library_listening_summary",
                    "library_limitations",
                    "library_stream_months"
                ] {
                    guard tables.contains(table) else {
                        throw ImportFailure.validationFailed("Invalid staged Library tables.")
                    }
                }
                let rows = try connection.query("SELECT CAST(tracks AS BIGINT) FROM library_summary")
                let expectedTracksRows = try connection.query(
                    "SELECT CAST(COUNT(*) AS BIGINT) FROM library_tracks"
                )
                let playbackRows = try connection.query(
                    "SELECT value FROM metadata WHERE key = 'library_playback_available'"
                )
                guard try count("library_summary") == 1,
                      rows.rowCount == 1,
                      let summaryTracks = rows[0].cast(to: Int64.self)[0],
                      expectedTracksRows.rowCount == 1,
                      let expectedTracks = expectedTracksRows[0].cast(to: Int64.self)[0],
                      summaryTracks == expectedTracks,
                      playbackRows.rowCount == 1,
                      let playbackFlag = playbackRows[0].cast(to: String.self)[0],
                      playbackFlag == "0" || playbackFlag == "1" else {
                    throw ImportFailure.validationFailed("Invalid staged Library tables.")
                }
            }
        } catch let failure as ImportFailure {
            throw failure
        } catch {
            throw ImportFailure.validationFailed("Invalid staged listening database.")
        }
    }

    static func validate(_ url: URL, expectedSnapshotID: String? = nil) throws {
        if let message = errorMessage(for: url, expectedSnapshotID: expectedSnapshotID) {
            throw ImportFailure.validationFailed(message)
        }
    }

    static func isValid(_ url: URL, expectedSnapshotID: String? = nil) -> Bool {
        (try? validateDatabase(url, expectedSnapshotID: expectedSnapshotID)) != nil
    }

    static func errorMessage(for url: URL, expectedSnapshotID: String? = nil) -> String? {
        do {
            _ = try validateDatabase(url, expectedSnapshotID: expectedSnapshotID)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
