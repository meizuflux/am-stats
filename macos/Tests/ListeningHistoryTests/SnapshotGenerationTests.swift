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

        let topographyURL = directory.appendingPathComponent("topography.json")
        let original = try Data(contentsOf: topographyURL)
        // Same byte count, different content must fail the digest check.
        try Data(repeating: 32, count: original.count).write(to: topographyURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        try original.write(to: topographyURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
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
        try Data(repeating: 32, count: original.count).write(to: topographyURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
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

        try setManifestVersion(3, in: directory)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(TopographyArchive.load(beside: dashboard.path))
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
                if command.id == "dashboard",
                   let index = command.arguments.firstIndex(of: "--output"),
                   index + 1 < command.arguments.count {
                    let destination = URL(fileURLWithPath: command.arguments[index + 1])
                    try writeSyntheticSnapshotReports(
                        in: destination.deletingLastPathComponent(),
                        discovery: false
                    )
                    try Data("{\"rows\":{}}".utf8).write(to: destination)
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
                if command.id == "dashboard",
                   let index = command.arguments.firstIndex(of: "--output"),
                   index + 1 < command.arguments.count {
                    let destination = URL(fileURLWithPath: command.arguments[index + 1])
                    let directory = destination.deletingLastPathComponent()
                    try writeSyntheticSnapshotReports(in: directory, discovery: false)
                    try Data("{\"rows\":{}}".utf8).write(to: destination)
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
        try Data(repeating: 32, count: original.count).write(to: databaseURL)
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
        XCTAssertNil(ListeningDatabaseLocation.url(beside: dashboard.path))
        try original.write(to: databaseURL)
        XCTAssertNoThrow(try SnapshotGeneration.checkedDashboard(in: directory, matching: input))
    }
}
