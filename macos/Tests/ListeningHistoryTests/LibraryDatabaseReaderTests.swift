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
            import duckdb, json, sys
            from pathlib import Path
            from amstats.reports.library_insights import _stage_library, build_insights
            from tests.test_duckdb_library import make_report
            from tests.test_library_insights import build_fixture
            root = Path(sys.argv[1])
            fixture = make_report()
            minimal = make_report()
            del minimal["extended"], minimal["playlists"]["topByPlayTime"]
            for i, payload in enumerate([fixture, minimal, build_insights(build_fixture(root)), build_insights(root / "empty")]):
                folder = root / str(i)
                folder.mkdir()
                database = folder / "listening.duckdb"
                with duckdb.connect(str(database)) as con:
                    con.execute("CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR)")
                    con.execute("INSERT INTO metadata VALUES ('schema_version', '1')")
                _stage_library(database, payload)
                (folder / "expected.json").write_text(json.dumps(payload))
            """, dir.path]
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        for i in 0...3 {
            let folder = dir.appendingPathComponent(String(i))
            let data = try Data(contentsOf: folder.appendingPathComponent("expected.json"))
            let expected = try XCTUnwrap(LibraryInsights.decode(data))
            let actual = try XCTUnwrap(LibraryDatabaseReader.read(folder.appendingPathComponent("listening.duckdb")))
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(LibraryInsights.load(beside: folder.appendingPathComponent("dashboard.json").path), expected)
            XCTAssertEqual(LibraryInsights.load(beside: folder.appendingPathComponent("listening.duckdb").path), expected)
            if i == 0 {
                XCTAssertEqual(actual.playlists.topByPlayTime?.first?.artworkKey, "art-play")
                XCTAssertEqual(actual.playlists.topByPlayTime?.last?.listenedMs, 0)
            }
            if i == 1 { XCTAssertNil(actual.playlists.topByPlayTime) }
        }
    }
}
