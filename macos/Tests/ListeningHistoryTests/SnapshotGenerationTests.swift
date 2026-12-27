import DuckDB
import XCTest
@testable import ListeningHistory

private let requiredSnapshotReports = [
    "dashboard", "days", "replay", "insights", "statistics", "songs", "song_behavior", "eras"
]

private func snapshotTestDirectory(_ label: String = "snapshot-generation") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func snapshotFixtureURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/synthetic_snapshot.json")
}

private func writeSnapshotJSON(_ object: [String: Any], to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    try data.write(to: url)
}

private func syntheticTopographyReport() -> [String: Any] {
    let zeros24 = Array(repeating: 0, count: 24)
    return [
        "schemaVersion": 1,
        "throughDate": "2024-03-15",
        "totalRowsRead": 0,
        "validRows": 0,
        "totalMs": 0,
        "timezoneNote": "",
        "byHour": zeros24,
        "byWeekday": Array(repeating: 0, count: 7),
        "byWeekdayHour": Array(repeating: zeros24, count: 7),
        "byMonthHour": Array(repeating: zeros24, count: 12),
        "byYear": [String: Any](),
        "streaks": ["activeDays": 0, "currentStreak": 0, "longestStreak": 0],
        "environment": [[String: Any]](),
        "peaks": [
            "peakHour": 0, "peakWeekday": 0, "peakMonth": 0,
            "peakMonthHour": ["month": 0, "hour": 0, "ms": 0]
        ]
    ]
}

private func writeMinimalCoreGeneration(in directory: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let dashboard = directory.appendingPathComponent("dashboard.json")
    if fm.fileExists(atPath: dashboard.path) { try fm.removeItem(at: dashboard) }
    try fm.copyItem(at: snapshotFixtureURL(), to: dashboard)
    try writeSnapshotJSON(["schemaVersion": 1, "days": [String: Any]()],
                          to: directory.appendingPathComponent("days.json"))
    try writeSnapshotJSON(["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()],
                          to: directory.appendingPathComponent("songs.json"))
    let database = directory.appendingPathComponent("listening.duckdb")
    if fm.fileExists(atPath: database.path) { try fm.removeItem(at: database) }
    let db = try Database(store: .file(at: database))
    let con = try db.connect()
    try con.execute("""
        CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
        INSERT INTO metadata VALUES ('schema_version', '1');
        CREATE TABLE activity_duration (local_date VARCHAR, duration_ms BIGINT);
        CREATE TABLE daily_song_plays (local_date VARCHAR, plays BIGINT);
        CREATE TABLE songs_metadata (id INTEGER, schema_version INTEGER, through DATE);
        INSERT INTO songs_metadata VALUES (1, 1, DATE '2024-03-15');
        CREATE TABLE songs_catalog (id VARCHAR, position INTEGER, title VARCHAR, artist VARCHAR);
        CREATE TABLE songs_monthly (song_id VARCHAR, position INTEGER, month VARCHAR,
            plays BIGINT, skips BIGINT, milliseconds BIGINT);
        """)
    try con.execute("CHECKPOINT")
}

private func setManifestVersion(_ version: Int, in directory: URL) throws {
    let url = directory.appendingPathComponent("manifest.json")
    let data = try Data(contentsOf: url)
    var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    manifest["version"] = version
    try writeSnapshotJSON(manifest, to: url)
}

private func modifyManifest(_ directory: URL, _ body: (inout [String: Any]) -> Void) throws {
    let url = directory.appendingPathComponent("manifest.json")
    var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    body(&manifest)
    try writeSnapshotJSON(manifest, to: url)
}

private func writeSyntheticSnapshotReports(
    in directory: URL,
    topography: [String: Any]? = nil,
    discovery: Bool = true
) throws {
    let dashboard = directory.appendingPathComponent("dashboard.json")
    if FileManager.default.fileExists(atPath: dashboard.path) {
        try FileManager.default.removeItem(at: dashboard)
    }
    try FileManager.default.copyItem(at: snapshotFixtureURL(), to: dashboard)
    let reports: [(String, [String: Any])] = [
        ("days", ["schemaVersion": 1, "days": [String: Any]()]),
        ("replay", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("insights", ["schemaVersion": 1, "through": "2024-03-15", "insights": [Any]()]),
        ("statistics", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("songs", ["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()]),
        ("song_behavior", ["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()]),
        ("eras", ["schema_version": 1, "through": "2024-03-15", "primary": [String: Any]()]),
        ("library_insights", ["schemaVersion": 1, "throughDate": "2024-03-15", "summary": [String: Any]()])
    ]
    for (name, object) in reports {
        try writeSnapshotJSON(object, to: directory.appendingPathComponent("\(name).json"))
    }
    if let topography {
        try writeSnapshotJSON(topography, to: directory.appendingPathComponent("topography.json"))
    }
    if discovery {
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "tracks": [Any]()],
            to: directory.appendingPathComponent("discovery.json")
        )
    }
}

final class SnapshotGenerationTests: XCTestCase {
    func testTopographyIsPublishedAndTamperingInvalidatesDigest() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory, topography: syntheticTopographyReport())
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights", "topography", "discovery"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()

        XCTAssertEqual(try SnapshotGeneration.current(in: root, matching: input).standardizedFileURL.path,
                       dashboard.standardizedFileURL.path)
        XCTAssertEqual(try SnapshotGeneration.checkedDashboard(in: directory, matching: input).standardizedFileURL.path,
                       dashboard.standardizedFileURL.path)
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? Int, 2)
        let reports = try XCTUnwrap(manifest["reports"] as? [String: Any])
        XCTAssertNotNil(reports["topography"])
        XCTAssertEqual(TopographyArchive.load(beside: dashboard.path)?.byHour.count, 24)
        XCTAssertNoThrow(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input))

        let topographyURL = directory.appendingPathComponent("topography.json")
        let original = try Data(contentsOf: topographyURL)
        // Same byte count, different content: the cheap open path validates only
        // manifest structure and exact sizes, so it accepts the file, while explicit
        // integrity verification re-hashes the contents and rejects the mismatch.
        try Data(repeating: 32, count: original.count).write(to: topographyURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertThrowsError(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        try original.write(to: topographyURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNoThrow(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input))
    }

    func testFailedOrInvalidTopographyOutputIsRemoved() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        let invalidRoot = try snapshotTestDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: invalidRoot)
        }

        // A failed optional step may leave partial output; it must not be published or retained.
        let partialGeneration = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: partialGeneration.directory, discovery: false)
        try Data("{\"schemaVersion\":1".utf8).write(
            to: partialGeneration.directory.appendingPathComponent("topography.json")
        )
        let partialDashboard = try partialGeneration.publish(
            successful: Set(requiredSnapshotReports + ["library_insights"]),
            cancelled: { false }
        )
        let partialDirectory = partialDashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: partialDirectory.appendingPathComponent("topography.json").path
        ))
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: partialDirectory, matching: input))

        // A completed step with an invalid schema must also be dropped and removed.
        let invalidGeneration = try SnapshotGeneration(root: invalidRoot, input: input)
        try writeSyntheticSnapshotReports(in: invalidGeneration.directory, discovery: false)
        try writeSnapshotJSON(
            ["schemaVersion": 2, "byHour": [Int](), "byYear": [String: Any]()],
            to: invalidGeneration.directory.appendingPathComponent("topography.json")
        )
        let invalidDashboard = try invalidGeneration.publish(
            successful: Set(requiredSnapshotReports + ["library_insights", "topography"]),
            cancelled: { false }
        )
        let invalidDirectory = invalidDashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: invalidDirectory.appendingPathComponent("topography.json").path
        ))
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: invalidDirectory, matching: input))
    }

    func testLegacyManifestWithoutTopographyEntryStillValidates() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights", "discovery"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("topography.json").path))
        XCTAssertNoThrow(try SnapshotGeneration.current(in: root))
        XCTAssertNoThrow(try SnapshotGeneration.current(in: root, matching: input))
    }

    func testLegacyV1StrayTopographyOpensDashboardWithoutShowingData() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        try writeSnapshotJSON(syntheticTopographyReport(), to: directory.appendingPathComponent("topography.json"))
        try setManifestVersion(1, in: directory)

        XCTAssertNoThrow(try SnapshotGeneration.current(in: root, matching: input))
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
        XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
    }

    func testLegacyV1VerifiesListedTopographyAndTamperingFails() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory, topography: syntheticTopographyReport())
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights", "topography"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        try setManifestVersion(1, in: directory)
        XCTAssertEqual(TopographyArchive.load(beside: dashboard.path)?.byHour.count, 24)

        let topographyURL = directory.appendingPathComponent("topography.json")
        let original = try Data(contentsOf: topographyURL)
        // Same-size tamper passes cheap size/structure validation; explicit
        // integrity verification is what rejects the changed digest.
        try Data(repeating: 32, count: original.count).write(to: topographyURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNotNil(SnapshotGeneration.verifiedTopography(in: directory))
        XCTAssertThrowsError(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input))
        // The tampered bytes are also not valid JSON, so decoding still yields nil.
        XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
        try original.write(to: topographyURL)
        XCTAssertEqual(TopographyArchive.load(beside: dashboard.path)?.byHour.count, 24)
    }

    func testV2RejectsInjectionAndUnknownManifestVersions() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        let injected = directory.appendingPathComponent("topography.json")
        try writeSnapshotJSON(syntheticTopographyReport(), to: injected)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
        try FileManager.default.removeItem(at: injected)

        try setManifestVersion(4, in: directory)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
    }

    func testManifestV3CoreGenerationRequiresCoreReportsAndDatabase() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        func writeCore(directory: URL) throws {
            let dashboard = directory.appendingPathComponent("dashboard.json")
            if FileManager.default.fileExists(atPath: dashboard.path) { try FileManager.default.removeItem(at: dashboard) }
            try FileManager.default.copyItem(at: snapshotFixtureURL(), to: dashboard)
            try writeSnapshotJSON(["schemaVersion": 1, "days": [String: Any]()],
                                  to: directory.appendingPathComponent("days.json"))
            try writeSnapshotJSON(["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()],
                                  to: directory.appendingPathComponent("songs.json"))
            try writeSnapshotJSON(
                ["schemaVersion": 1, "throughDate": "2024-03-15", "summary": ["tracks": 0]],
                to: directory.appendingPathComponent("library_insights.json")
            )
            try Data("synthetic-core-database-bytes".utf8).write(
                to: directory.appendingPathComponent("listening.duckdb")
            )
        }

        let generation = try SnapshotGeneration(root: root, input: input)
        try writeCore(directory: generation.directory)
        let dashboard = try generation.publish(
            successful: ["dashboard", "days", "songs", "library_insights"],
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? Int, 3)
        let reports = try XCTUnwrap(manifest["reports"] as? [String: Any])
        XCTAssertEqual(Set(reports.keys), ["dashboard", "days", "songs", "library_insights"])
        XCTAssertNotNil(manifest["database"])
        XCTAssertEqual(
            try SnapshotGeneration.current(in: root, matching: input).standardizedFileURL.path,
            dashboard.standardizedFileURL.path
        )
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertEqual(
            SnapshotGeneration.verifiedListeningDatabase(in: directory)?.lastPathComponent,
            "listening.duckdb"
        )

        // Optional WIP entries are verified when present; fixed WIP reports are accepted.
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()],
            to: directory.appendingPathComponent("replay.json")
        )
        let withReplay = try SnapshotGeneration(root: root, input: input)
        try writeCore(directory: withReplay.directory)
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()],
            to: withReplay.directory.appendingPathComponent("replay.json")
        )
        let replayDashboard = try withReplay.publish(
            successful: ["dashboard", "days", "songs", "library_insights", "replay"],
            cancelled: { false }
        )
        XCTAssertEqual(try SnapshotGeneration.current(in: root, matching: input).standardizedFileURL.path,
                       replayDashboard.standardizedFileURL.path)
        let replayDirectory = replayDashboard.deletingLastPathComponent()
        let replayURL = replayDirectory.appendingPathComponent("replay.json")
        let originalReplay = try Data(contentsOf: replayURL)
        // Same-size tamper is accepted by the cheap open path and rejected by
        // explicit integrity verification.
        try Data(repeating: 32, count: originalReplay.count).write(to: replayURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: replayDirectory, matching: input))
        XCTAssertThrowsError(try SnapshotGeneration.verifyIntegrity(in: replayDirectory, matching: input))
        try originalReplay.write(to: replayURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: replayDirectory, matching: input))
        XCTAssertNoThrow(try SnapshotGeneration.verifyIntegrity(in: replayDirectory, matching: input))

        // Core reports and the listening database are required for v3.
        let invalidRoot = try snapshotTestDirectory()
        defer { try? FileManager.default.removeItem(at: invalidRoot) }
        let missingDatabase = try SnapshotGeneration(root: invalidRoot, input: input)
        try writeCore(directory: missingDatabase.directory)
        try FileManager.default.removeItem(at: missingDatabase.directory.appendingPathComponent("listening.duckdb"))
        XCTAssertThrowsError(try missingDatabase.publish(
            successful: ["dashboard", "days", "songs", "library_insights"],
            cancelled: { false }
        ))

        let missingSongs = try SnapshotGeneration(root: invalidRoot, input: input)
        try writeCore(directory: missingSongs.directory)
        try FileManager.default.removeItem(at: missingSongs.directory.appendingPathComponent("songs.json"))
        XCTAssertThrowsError(try missingSongs.publish(
            successful: ["dashboard", "days", "songs", "library_insights"],
            cancelled: { false }
        ))

        // A v3 manifest without database is rejected on validation.
        let tampered = try SnapshotGeneration(root: root, input: input)
        try writeCore(directory: tampered.directory)
        let tamperedDashboard = try tampered.publish(
            successful: ["dashboard", "days", "songs", "library_insights"],
            cancelled: { false }
        )
        let tamperedDir = tamperedDashboard.deletingLastPathComponent()
        try modifyManifest(tamperedDir) { manifest in
            manifest.removeValue(forKey: "database")
        }
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: tamperedDir, matching: input))
    }

    func testLegacyV1RejectsUnlistedLibraryInsightsAndDiscovery() throws {
        for name in ["library_insights", "discovery"] {
            let root = try snapshotTestDirectory()
            let input = try snapshotTestDirectory("input")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: input)
            }
            let generation = try SnapshotGeneration(root: root, input: input)
            try writeSyntheticSnapshotReports(in: generation.directory)
            let dashboard = try generation.publish(
                successful: Set(requiredSnapshotReports + ["library_insights", "discovery"]),
                cancelled: { false }
            )
            let directory = dashboard.deletingLastPathComponent()
            try modifyManifest(directory) { manifest in
                var reports = manifest["reports"] as? [String: Any] ?? [:]
                reports.removeValue(forKey: name)
                manifest["reports"] = reports
                manifest["version"] = 1
            }
            XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input)) { error in
                guard case .validationFailed = error as? ImportFailure else {
                    return XCTFail("Expected validationFailed for unlisted \(name), got \(error)")
                }
            }
            XCTAssertThrowsError(try SnapshotGeneration.current(in: root, matching: input))
            XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
            XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
        }
    }

    func testUnknownManifestReportKeysAreRejectedInBothVersions() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights", "discovery"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        for version in [1, 2] {
            try modifyManifest(directory) { manifest in
                var reports = manifest["reports"] as? [String: Any] ?? [:]
                reports["mystery"] = reports["days"]
                manifest["reports"] = reports
                manifest["version"] = version
            }
            XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input)) { error in
                guard case .validationFailed = error as? ImportFailure else {
                    return XCTFail("Expected validationFailed for v\(version) unknown key, got \(error)")
                }
            }
            XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
            XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
        }
    }

    func testStandaloneFlatTopographyLoadsWithoutManifest() throws {
        let root = try snapshotTestDirectory("flat")
        defer { try? FileManager.default.removeItem(at: root) }
        let dashboard = root.appendingPathComponent("dashboard.json")
        try writeSnapshotJSON(["rows": [String: Any]()], to: dashboard)
        try writeSnapshotJSON(syntheticTopographyReport(), to: root.appendingPathComponent("topography.json"))
        XCTAssertEqual(TopographyArchive.load(beside: dashboard.path)?.byHour.count, 24)
    }

    func testImportRemovesPrivateReconciliationOverlay() throws {
        let repo = try snapshotTestDirectory("repo")
        let input = try snapshotTestDirectory("input")
        let dataDir = try snapshotTestDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            baseEnvironment: [:],
            fallbackDirectories: []
        )
        final class Runner: ImportProcessRunning, @unchecked Sendable {
            var isCancelled: Bool { false }
            func cancel() {}
            func run(
                _ command: ImportCommand,
                environment: [String: String],
                onOutput: @escaping @Sendable (String) -> Void
            ) throws -> Int32 {
                if command.id == "import",
                   let index = command.arguments.firstIndex(of: "--output-dir"),
                   index + 1 < command.arguments.count {
                    let directory = URL(fileURLWithPath: command.arguments[index + 1])
                    try writeMinimalCoreGeneration(in: directory)
                    try Data("{\"private\":true}".utf8)
                        .write(to: directory.appendingPathComponent("reconciliation.json"))
                }
                return 0
            }
        }
        let dashboard = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            skipDiscovery: true,
            runner: Runner()
        )
        let directory = dashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("reconciliation.json").path))
        XCTAssertNoThrow(try SnapshotGeneration.current(in: dataDir, matching: input))
    }

    func testCleanupFailurePreventsPublication() throws {
        let repo = try snapshotTestDirectory("repo")
        let input = try snapshotTestDirectory("input")
        let dataDir = try snapshotTestDirectory("data")
        var lockedGeneration: URL?
        defer {
            if let lockedGeneration {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: lockedGeneration.path
                )
            }
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            baseEnvironment: [:],
            fallbackDirectories: [],
            musicLibraryExport: { url in try Data("{}".utf8).write(to: url) }
        )
        final class Runner: ImportProcessRunning, @unchecked Sendable {
            var lockedGeneration: URL?
            var isCancelled: Bool { false }
            func cancel() {}
            func run(
                _ command: ImportCommand,
                environment: [String: String],
                onOutput: @escaping @Sendable (String) -> Void
            ) throws -> Int32 {
                if command.id == "import",
                   let index = command.arguments.firstIndex(of: "--output-dir"),
                   index + 1 < command.arguments.count {
                    let directory = URL(fileURLWithPath: command.arguments[index + 1])
                    try writeMinimalCoreGeneration(in: directory)
                    // Make temporary-output cleanup fail before publish.
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o500],
                        ofItemAtPath: directory.path
                    )
                    lockedGeneration = directory
                }
                return 0
            }
        }
        let runner = Runner()
        XCTAssertThrowsError(try service.runPipeline(
            input: input,
            dataDir: dataDir,
            skipDiscovery: true,
            runner: runner
        )) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        lockedGeneration = runner.lockedGeneration
        XCTAssertNotNil(lockedGeneration)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("current.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try XCTUnwrap(lockedGeneration).appendingPathComponent("manifest.json").path
        ))
    }

    func testListeningDatabaseIsVerifiedWithManifestAndTamperingFails() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory, discovery: false)
        let databaseURL = generation.directory.appendingPathComponent("listening.duckdb")
        try Data("synthetic-private-database-bytes".utf8).write(to: databaseURL)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let asset = try XCTUnwrap(manifest["database"] as? [String: Any])
        XCTAssertEqual(asset["bytes"] as? Int, "synthetic-private-database-bytes".utf8.count)
        XCTAssertEqual(
            SnapshotGeneration.verifiedListeningDatabase(in: directory)?.path,
            databaseURL.path
        )
        XCTAssertEqual(ListeningDatabaseLocation.url(beside: dashboard.path)?.path, databaseURL.path)

        let original = try Data(contentsOf: databaseURL)
        // Same-size database tamper: cheap open-path resolution still lists the
        // URL based on manifest size, while explicit integrity verification rejects it.
        try Data(repeating: 32, count: original.count).write(to: databaseURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertEqual(SnapshotGeneration.verifiedListeningDatabase(in: directory)?.path, databaseURL.path)
        XCTAssertEqual(ListeningDatabaseLocation.url(beside: dashboard.path)?.path, databaseURL.path)
        XCTAssertThrowsError(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        try original.write(to: databaseURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNoThrow(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input))
    }

    func testCheapValidationRejectsMissingOrResizedFilesUnexpectedReportsAndManifestMismatch() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        let otherInput = try snapshotTestDirectory("other-input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: otherInput)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let dashboard = try generation.publish(
            successful: Set(requiredSnapshotReports + ["library_insights"]),
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Changed byte size still fails cheap open validation.
        let daysURL = directory.appendingPathComponent("days.json")
        let originalDays = try Data(contentsOf: daysURL)
        try Data(repeating: 32, count: originalDays.count + 1).write(to: daysURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalDays.write(to: daysURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Missing required report fails cheap open validation.
        try FileManager.default.removeItem(at: daysURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalDays.write(to: daysURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Unexpected unlisted report fails cheap open validation.
        let unexpected = directory.appendingPathComponent("topography.json")
        try writeSnapshotJSON(syntheticTopographyReport(), to: unexpected)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try FileManager.default.removeItem(at: unexpected)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Source mismatch fails cheap open validation.
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: otherInput))
        XCTAssertThrowsError(try SnapshotGeneration.current(in: root, matching: otherInput))

        // Manifest id must match the generation directory name.
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let originalManifest = try Data(contentsOf: manifestURL)
        try modifyManifest(directory) { manifest in manifest["id"] = UUID().uuidString }
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalManifest.write(to: manifestURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
    }

    func testCheapOpenDoesNotReadReportOrDatabaseContents() throws {
        try XCTSkipIf(geteuid() == 0, "Permission-based read check requires a non-root user")
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeMinimalCoreGeneration(in: generation.directory)
        let dashboard = try generation.publish(
            successful: ["dashboard", "days", "songs"],
            cancelled: { false }
        )
        let directory = dashboard.deletingLastPathComponent()
        let songsURL = directory.appendingPathComponent("songs.json")
        let databaseURL = directory.appendingPathComponent("listening.duckdb")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: songsURL.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
        }
        // Removing read permission would fail if the open path tried to hash file
        // contents; stat-only size validation must still succeed.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: songsURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: databaseURL.path)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertEqual(SnapshotGeneration.verifiedListeningDatabase(in: directory)?.path, databaseURL.path)
        XCTAssertThrowsError(try SnapshotGeneration.verifyIntegrity(in: directory, matching: input))
    }
}
