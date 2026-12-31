import Foundation
import XCTest
@testable import ListeningHistory

final class LibraryDatabaseReaderTests: XCTestCase {
    func testProductionWriterMatchesTypedReaderWithoutSiblingJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let analysis = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("analysis")
        let process = Process()
        process.currentDirectoryURL = analysis
        process.executableURL = analysis.appendingPathComponent(".venv/bin/python")
        process.arguments = ["-c", """
            import duckdb, json, sys, uuid
            from pathlib import Path
            from amstats.reports.library_insights import build_insights, write_library_staged
            from amstats.storage import duckdb_library, facts
            from tests.test_duckdb_library import make_report
            from tests.test_library_insights import build_fixture
            root = Path(sys.argv[1])
            fixture = make_report()
            minimal = make_report()
            del minimal["extended"], minimal["playlists"]["topByPlayTime"]
            for i, payload in enumerate([fixture, minimal]):
                folder = root / str(i)
                folder.mkdir()
                database = folder / "listening.duckdb"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                    con.execute("INSERT INTO metadata VALUES ('schema_version', '2')")
                    duckdb_library.write_library(con, payload)
                    con.execute(
                        "INSERT OR REPLACE INTO metadata (key, value) VALUES ('library_playback_available', ?)",
                        ["1" if (payload.get("playlists") or {}).get("topByPlayTime") is not None else "0"],
                    )
                    con.execute(
                        "CREATE OR REPLACE TABLE library_stream_months "
                        "(position INTEGER PRIMARY KEY, month VARCHAR NOT NULL)"
                    )
                    months = (((payload.get("extended") or {}).get("growth") or {})
                              .get("genreStreamgraph") or {}).get("months") or []
                    if months:
                        con.executemany(
                            "INSERT INTO library_stream_months VALUES (?, ?)",
                            [(index, str(point["month"])) for index, point in enumerate(months)],
                        )
                (folder / "expected.json").write_text(json.dumps(payload))
            v2_source = build_fixture(root / "v2-source")
            for i, source in ((2, v2_source), (3, None)):
                folder = root / str(i)
                folder.mkdir()
                database = folder / "listening.duckdb"
                with duckdb.connect(str(database)) as con:
                    if source is not None:
                        facts.build(con, source, str(uuid.uuid4()), resolve=True, utc_end=True)
                    else:
                        con.execute(Path(facts.__file__).with_name("schema.sql").read_text())
                    payload = build_insights(con)
                    write_library_staged(con)
                (folder / "expected.json").write_text(json.dumps(payload))
            """, dir.path]
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        for i in 0...3 {
            let folder = dir.appendingPathComponent(String(i))
            let data = try Data(contentsOf: folder.appendingPathComponent("expected.json"))
            let expected = try XCTUnwrap(LibraryInsightsTestSupport.decode(data))
            let actual = try XCTUnwrap(LibraryDatabaseReader.read(folder.appendingPathComponent("listening.duckdb")))
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(LibraryInsights.loadResult(beside: folder.appendingPathComponent("listening.duckdb").path), .loaded(expected))
            if i == 0 {
                XCTAssertEqual(actual.playlists.topByPlayTime?.first?.artworkKey, "art-play")
                XCTAssertEqual(actual.playlists.topByPlayTime?.last?.listenedMs, 0)
            }
            if i == 1 { XCTAssertNil(actual.playlists.topByPlayTime) }
        }
    }
}
