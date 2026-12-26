import DuckDB
import XCTest
@testable import ListeningHistory

final class ReplayArchiveTests: XCTestCase {
    private func writeDatabase(_ url: URL) throws {
        let db = try Database(store: .file(at: url))
        let con = try db.connect()
        try con.execute("""
            CREATE TABLE replay_metadata AS SELECT 1 AS schema_version, DATE '2024-02-02' AS through;
            CREATE TABLE replay_periods AS SELECT '2024' AS period_key, DATE '2024-02-01' AS first_day,
                DATE '2024-02-02' AS last_day, true AS partial, 30::BIGINT AS milliseconds,
                3::BIGINT AS plays, 0::BIGINT AS skips, 2 AS active_days, 2 AS artist_count,
                0 AS song_count, 2 AS streak_days, DATE '2024-02-01' AS streak_start,
                DATE '2024-02-02' AS streak_end, 0::BIGINT AS genre_milliseconds;
            CREATE TABLE replay_daily(period_key VARCHAR, position INTEGER, date DATE, milliseconds BIGINT, plays BIGINT);
            INSERT INTO replay_daily VALUES ('2024',2,'2024-02-02',20,2), ('2024',1,'2024-02-01',10,1);
            CREATE TABLE replay_artist_rankings(period_key VARCHAR, position INTEGER, item_id VARCHAR,
                name VARCHAR, milliseconds BIGINT, plays BIGINT);
            CREATE TABLE replay_song_rankings AS SELECT * FROM replay_artist_rankings;
            CREATE TABLE replay_genre_rankings AS SELECT * FROM replay_artist_rankings;
            CREATE TABLE replay_album_rankings AS SELECT *, NULL::BIGINT AS album_context_milliseconds,
                NULL::BIGINT AS unknown_context_milliseconds FROM replay_artist_rankings;
            INSERT INTO replay_artist_rankings VALUES ('2024',2,'id','B',10,1), ('2024',1,NULL,'A',20,2);
            INSERT INTO replay_album_rankings VALUES ('2024',1,NULL,'C',10,NULL,8,2);
            """)
    }

    func testOrderedReplayAndPublicationParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = dir.appendingPathComponent("listening.duckdb")
        let report = dir.appendingPathComponent("replay.json")
        try writeDatabase(database)
        let json = """
        {"schemaVersion":1,"through":"2024-02-02","periods":[{
          "key":"2024","firstDay":"2024-02-01","lastDay":"2024-02-02","partial":true,
          "milliseconds":30,"plays":3,"skips":0,"activeDays":2,"artistCount":2,"songCount":0,
          "streakDays":2,"streakStart":"2024-02-01","streakEnd":"2024-02-02","genreMilliseconds":0,
          "daily":[{"date":"2024-02-01","milliseconds":10,"plays":1},
                   {"date":"2024-02-02","milliseconds":20,"plays":2}],
          "artists":[{"name":"A","milliseconds":20,"plays":2},{"id":"id","name":"B","milliseconds":10,"plays":1}],
          "songs":[],"genres":[],"albums":[{"name":"C","milliseconds":10,"plays":null,
             "albumContextMilliseconds":8,"unknownContextMilliseconds":2}]}]}
        """
        try Data(json.utf8).write(to: report)
        try ReplayArchive.validateStaged(database: database)
        let result = try ReplayArchive.read(database: database)
        XCTAssertEqual(result.periods.first?.artists.map(\.id), [nil, "id"])
        XCTAssertEqual(result.periods.first?.daily.map(\.milliseconds), [10, 20])
        try Data(json.replacingOccurrences(of: "true", with: "false").utf8).write(to: report)
        XCTAssertThrowsError(try ReplayArchive.validateStaged(database: database))
    }
}
