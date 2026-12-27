import DuckDB
import XCTest
@testable import ListeningHistory

private let optionalSnapshotReports = [
    "replay", "insights", "statistics", "song_behavior", "eras"
]
private let disposableCoreReports = ["dashboard", "days", "songs", "library_insights"]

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

private func writeSyntheticDatabase(
    to database: URL,
    schemaVersion: String = "1",
    includeBaseTables: Bool = true,
    includeSongsTables: Bool = false
) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: database.path) { try fm.removeItem(at: database) }
    let db = try Database(store: .file(at: database))
    let con = try db.connect()
    try con.execute("""
        CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
        INSERT INTO metadata VALUES ('schema_version', '\(schemaVersion)');
        """)
    if includeBaseTables {
        try con.execute("""
            CREATE TABLE activity_duration (local_date VARCHAR, duration_ms BIGINT);
            CREATE TABLE daily_song_plays (local_date VARCHAR, plays BIGINT);
            """)
    }
    if includeSongsTables {
        try con.execute("""
            CREATE TABLE songs_metadata (id INTEGER, schema_version INTEGER, through DATE);
            INSERT INTO songs_metadata VALUES (1, 1, DATE '2024-03-15');
            CREATE TABLE songs_catalog (id VARCHAR, position INTEGER, title VARCHAR, artist VARCHAR);
            CREATE TABLE songs_monthly (song_id VARCHAR, position INTEGER, month VARCHAR,
                plays BIGINT, skips BIGINT, milliseconds BIGINT);
            """)
    }
    try con.execute("CHECKPOINT")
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
    try writeSyntheticDatabase(
        to: directory.appendingPathComponent("listening.duckdb"),
        includeSongsTables: true
    )
}

private func writeDisposableCoreReports(in directory: URL) throws {
    try FileManager.default.copyItem(
        at: snapshotFixtureURL(),
        to: directory.appendingPathComponent("dashboard.json")
    )
    try writeSnapshotJSON(["schemaVersion": 1, "days": [String: Any]()],
                          to: directory.appendingPathComponent("days.json"))
    try writeSnapshotJSON(["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()],
                          to: directory.appendingPathComponent("songs.json"))
    try writeSnapshotJSON(
        ["schemaVersion": 1, "throughDate": "2024-03-15", "summary": ["tracks": 0]],
        to: directory.appendingPathComponent("library_insights.json")
    )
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
    try writeDisposableCoreReports(in: directory)
    let reports: [(String, [String: Any])] = [
        ("replay", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("insights", ["schemaVersion": 1, "through": "2024-03-15", "insights": [Any]()]),
        ("statistics", ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()]),
        ("song_behavior", ["schemaVersion": 1, "through": "2024-03-15", "songs": [Any]()]),
        ("eras", ["schema_version": 1, "through": "2024-03-15", "primary": [String: Any]()])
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
    try writeSyntheticDatabase(to: directory.appendingPathComponent("listening.duckdb"))
}

final class SnapshotGenerationTests: XCTestCase {
    func testTopographyIsPublishedAndListed() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory, topography: syntheticTopographyReport())
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports + ["topography", "discovery"]),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()

        XCTAssertEqual(database.lastPathComponent, "listening.duckdb")
        XCTAssertEqual(try SnapshotGeneration.current(in: root, matching: input).standardizedFileURL.path,
                       database.standardizedFileURL.path)
        XCTAssertEqual(try SnapshotGeneration.checkedDashboard(in: directory, matching: input).standardizedFileURL.path,
                       database.standardizedFileURL.path)
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? Int, 3)
        let reports = try XCTUnwrap(manifest["reports"] as? [String: Any])
        XCTAssertNotNil(reports["topography"])
        for name in disposableCoreReports {
            XCTAssertNil(reports[name])
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("\(name).json").path
            ))
        }
        let topographyURL = try XCTUnwrap(SnapshotGeneration.verifiedTopography(in: directory))
        let archive = try XCTUnwrap(TopographyArchive.decode(try Data(contentsOf: topographyURL)))
        XCTAssertEqual(archive.byHour.count, 24)
        XCTAssertEqual(topographyURL.lastPathComponent, "topography.json")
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
        let partialDatabase = try partialGeneration.publish(
            successful: Set(optionalSnapshotReports),
            cancelled: { false }
        )
        let partialDirectory = partialDatabase.deletingLastPathComponent()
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
        let invalidDatabase = try invalidGeneration.publish(
            successful: Set(optionalSnapshotReports + ["topography"]),
            cancelled: { false }
        )
        let invalidDirectory = invalidDatabase.deletingLastPathComponent()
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
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports + ["discovery"]),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("topography.json").path))
        XCTAssertNoThrow(try SnapshotGeneration.current(in: root))
        XCTAssertNoThrow(try SnapshotGeneration.current(in: root, matching: input))
    }

    func testUnlistedSiblingIsIgnoredAndUnknownManifestVersionIsRejected() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        let injected = directory.appendingPathComponent("topography.json")
        try writeSnapshotJSON(syntheticTopographyReport(), to: injected)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
        try FileManager.default.removeItem(at: injected)

        try setManifestVersion(4, in: directory)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
    }

    func testDatabaseOnlyPublicationRemovesDisposableCoreReportsAndKeepsWIP() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }

        // A new pipeline may stage only the database (plus optional WIP JSON).
        let onlyDatabase = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticDatabase(to: onlyDatabase.directory.appendingPathComponent("listening.duckdb"))
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()],
            to: onlyDatabase.directory.appendingPathComponent("replay.json")
        )
        let database = try onlyDatabase.publish(successful: ["replay"], cancelled: { false })
        let directory = database.deletingLastPathComponent()
        XCTAssertEqual(database.lastPathComponent, "listening.duckdb")
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        XCTAssertEqual(manifest["version"] as? Int, 3)
        XCTAssertNotNil(manifest["database"])
        let reports = try XCTUnwrap(manifest["reports"] as? [String: Any])
        XCTAssertEqual(Set(reports.keys), ["replay"])
        XCTAssertEqual(
            try SnapshotGeneration.current(in: root, matching: input).standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertEqual(
            try SnapshotGeneration.checkedDashboard(in: directory, matching: input).standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertEqual(
            SnapshotGeneration.verifiedListeningDatabase(in: directory)?.path,
            database.path
        )

        // Known disposable staged duplicates are removed after successful DB creation,
        // while optional WIP reports continue to publish.
        let mixedRoot = try snapshotTestDirectory("mixed-root")
        defer { try? FileManager.default.removeItem(at: mixedRoot) }
        let mixed = try SnapshotGeneration(root: mixedRoot, input: input)
        try writeSyntheticSnapshotReports(in: mixed.directory)
        let mixedDatabase = try mixed.publish(
            successful: Set(optionalSnapshotReports + ["discovery"]),
            cancelled: { false }
        )
        let mixedDirectory = mixedDatabase.deletingLastPathComponent()
        for name in disposableCoreReports {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: mixedDirectory.appendingPathComponent("\(name).json").path
            ), "\(name).json should not be published")
        }
        let mixedManifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: mixedDirectory.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let mixedReports = try XCTUnwrap(mixedManifest["reports"] as? [String: Any])
        XCTAssertEqual(Set(mixedReports.keys), Set(optionalSnapshotReports + ["discovery"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mixedDirectory.appendingPathComponent("replay.json").path))
    }

    func testInvalidOrMissingDatabasePreventsPublicationAndLeavesStagedFiles() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }

        let invalidSchema = try SnapshotGeneration(root: root, input: input)
        try writeDisposableCoreReports(in: invalidSchema.directory)
        try writeSyntheticDatabase(
            to: invalidSchema.directory.appendingPathComponent("listening.duckdb"),
            schemaVersion: "2"
        )
        XCTAssertThrowsError(try invalidSchema.publish(successful: [], cancelled: { false })) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("current.json").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: invalidSchema.directory.appendingPathComponent("manifest.json").path
        ))
        // Disposable staged files are only removed after a valid database exists.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: invalidSchema.directory.appendingPathComponent("dashboard.json").path
        ))

        let missingDatabase = try SnapshotGeneration(root: root, input: input)
        try writeDisposableCoreReports(in: missingDatabase.directory)
        XCTAssertThrowsError(try missingDatabase.publish(successful: [], cancelled: { false }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("current.json").path))

        // A v3 manifest without database is rejected on validation.
        let tampered = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticDatabase(to: tampered.directory.appendingPathComponent("listening.duckdb"))
        let tamperedDatabase = try tampered.publish(successful: [], cancelled: { false })
        let tamperedDir = tamperedDatabase.deletingLastPathComponent()
        try modifyManifest(tamperedDir) { manifest in
            manifest.removeValue(forKey: "database")
        }
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: tamperedDir, matching: input))
    }

    func testSnapshotValidatorValidatesDatabaseSchemaAndBaseTables() throws {
        let dir = try snapshotTestDirectory("validator")
        defer { try? FileManager.default.removeItem(at: dir) }
        let valid = dir.appendingPathComponent("valid.duckdb")
        try writeSyntheticDatabase(to: valid)
        XCTAssertTrue(SnapshotValidator.isValid(valid))
        XCTAssertNil(SnapshotValidator.errorMessage(for: valid))
        XCTAssertNoThrow(try SnapshotValidator.validate(valid))

        let schema2 = dir.appendingPathComponent("schema2.duckdb")
        try writeSyntheticDatabase(to: schema2, schemaVersion: "2")
        XCTAssertFalse(SnapshotValidator.isValid(schema2))
        XCTAssertNotNil(SnapshotValidator.errorMessage(for: schema2))
        XCTAssertThrowsError(try SnapshotValidator.validate(schema2))

        let missingTables = dir.appendingPathComponent("missing-tables.duckdb")
        try writeSyntheticDatabase(to: missingTables, includeBaseTables: false)
        XCTAssertFalse(SnapshotValidator.isValid(missingTables))
        XCTAssertNotNil(SnapshotValidator.errorMessage(for: missingTables))

        let missing = dir.appendingPathComponent("missing.duckdb")
        XCTAssertFalse(SnapshotValidator.isValid(missing))
        XCTAssertNotNil(SnapshotValidator.errorMessage(for: missing))
    }

    func testCurrentWithoutPointerResolvesFlatListeningDatabase() throws {
        let root = try snapshotTestDirectory("flat-current")
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("listening.duckdb")
        try writeSyntheticDatabase(to: database)
        XCTAssertEqual(
            try SnapshotGeneration.current(in: root).standardizedFileURL.path,
            database.standardizedFileURL.path
        )
    }

    func testUnknownManifestReportKeysAreRejected() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory)
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports + ["discovery"]),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        try modifyManifest(directory) { manifest in
            var reports = manifest["reports"] as? [String: Any] ?? [:]
            reports["mystery"] = reports["replay"]
            manifest["reports"] = reports
        }
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed for unknown key, got \(error)")
            }
        }
        XCTAssertNil(SnapshotGeneration.verifiedTopography(in: directory))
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
        let database = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            skipDiscovery: true,
            runner: Runner()
        )
        let directory = database.deletingLastPathComponent()
        XCTAssertEqual(database.lastPathComponent, "listening.duckdb")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("reconciliation.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("dashboard.json").path))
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

    func testListeningDatabaseIsPublishedWithManifest() throws {
        let root = try snapshotTestDirectory()
        let input = try snapshotTestDirectory("input")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        let generation = try SnapshotGeneration(root: root, input: input)
        try writeSyntheticSnapshotReports(in: generation.directory, discovery: false)
        let databaseURL = generation.directory.appendingPathComponent("listening.duckdb")
        try writeSyntheticDatabase(to: databaseURL)
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        XCTAssertEqual(database.standardizedFileURL.path, databaseURL.standardizedFileURL.path)
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let asset = try XCTUnwrap(manifest["database"] as? [String: Any])
        let expectedBytes = try FileManager.default.attributesOfItem(atPath: databaseURL.path)[.size] as? Int
        XCTAssertEqual(asset["bytes"] as? Int, expectedBytes)
        XCTAssertEqual(
            SnapshotGeneration.verifiedListeningDatabase(in: directory)?.path,
            databaseURL.path
        )

        let original = try Data(contentsOf: databaseURL)
        try Data(repeating: 32, count: original.count).write(to: databaseURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try original.write(to: databaseURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
    }

    func testCheapValidationRejectsMissingOrResizedFilesAndManifestMismatch() throws {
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
        let database = try generation.publish(
            successful: Set(optionalSnapshotReports),
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Changed byte size still fails cheap open validation.
        let replayURL = directory.appendingPathComponent("replay.json")
        let originalReplay = try Data(contentsOf: replayURL)
        try Data(repeating: 32, count: originalReplay.count + 1).write(to: replayURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalReplay.write(to: replayURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Missing listed report fails cheap open validation.
        try FileManager.default.removeItem(at: replayURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalReplay.write(to: replayURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Resized or missing database fails cheap open validation.
        let originalDatabase = try Data(contentsOf: database)
        try Data(repeating: 32, count: originalDatabase.count + 1).write(to: database)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try FileManager.default.removeItem(at: database)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        try originalDatabase.write(to: database)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))

        // Unlisted reports are ignored.
        let unexpected = directory.appendingPathComponent("topography.json")
        try writeSnapshotJSON(syntheticTopographyReport(), to: unexpected)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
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
        let database = try generation.publish(
            successful: [],
            cancelled: { false }
        )
        let directory = database.deletingLastPathComponent()
        let replayURL = directory.appendingPathComponent("replay.json")
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()],
            to: replayURL
        )
        let second = try SnapshotGeneration(root: root, input: input)
        try writeMinimalCoreGeneration(in: second.directory)
        try writeSnapshotJSON(
            ["schemaVersion": 1, "through": "2024-03-15", "periods": [Any]()],
            to: second.directory.appendingPathComponent("replay.json")
        )
        let secondDatabase = try second.publish(successful: ["replay"], cancelled: { false })
        let secondDirectory = secondDatabase.deletingLastPathComponent()
        let secondReplayURL = secondDirectory.appendingPathComponent("replay.json")
        let databaseURL = secondDirectory.appendingPathComponent("listening.duckdb")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secondReplayURL.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
        }
        // Removing read permission would fail if the open path tried to hash file
        // contents; stat-only size validation must still succeed.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secondReplayURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: databaseURL.path)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: secondDirectory, matching: input))
        XCTAssertEqual(SnapshotGeneration.verifiedListeningDatabase(in: secondDirectory)?.path, databaseURL.path)
    }
}
