import XCTest
@testable import ListeningHistory

final class InsightsReadRegressionTests: XCTestCase {
    private func write(_ archive: InsightArchive, to dir: URL) throws {
        try JSONEncoder().encode(archive).write(to: dir.appendingPathComponent("insights.json"), options: .atomic)
    }

    @MainActor
    func testLoadInsightsDistinguishesValidEmptyFromMissingAndMalformed() throws {
        let dir = try InsightTestSupport.makeDirectory(includeInsights: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))

        let empty = archive.loadInsights(beside: dashboard)
        XCTAssertTrue(empty.isReadable)
        XCTAssertTrue(empty.insights.isEmpty)

        try Data("{not json".utf8).write(to: dir.appendingPathComponent("insights.json"), options: .atomic)
        let malformed = archive.loadInsights(beside: dashboard)
        XCTAssertFalse(malformed.isReadable)
        XCTAssertTrue(malformed.insights.isEmpty)

        try write(InsightArchive(schemaVersion: 1, through: "2024-03-14", insights: InsightTestSupport.insights()), to: dir)
        XCTAssertFalse(archive.loadInsights(beside: dashboard).isReadable)

        try write(InsightArchive(schemaVersion: 1, through: InsightTestSupport.through, insights: InsightTestSupport.insights()), to: dir)
        let populated = archive.loadInsights(beside: dashboard)
        XCTAssertTrue(populated.isReadable)
        XCTAssertEqual(populated.insights.map(\.id), ["a", "c", "b", "d", "e"])

        try FileManager.default.removeItem(at: dir.appendingPathComponent("insights.json"))
        XCTAssertFalse(archive.loadInsights(beside: dashboard).isReadable)
    }

    @MainActor
    func testValidEmptyIsCachedAndFailureRetriesAfterFileRepair() async throws {
        let dir = try InsightTestSupport.makeDirectory(includeInsights: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let emptyLoader = DashboardSectionLoader()
        let empty = await emptyLoader.loadReplayLoad(sourcePath: dashboard)
        XCTAssertTrue(empty.insightsReadable)
        XCTAssertTrue(empty.insights.isEmpty)
        XCTAssertNotNil(emptyLoader.cachedReplayLoad(sourcePath: dashboard))
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("insights.json"), options: .atomic)
        let cachedEmpty = await emptyLoader.loadReplayLoad(sourcePath: dashboard)
        XCTAssertTrue(cachedEmpty.insightsReadable)
        XCTAssertTrue(cachedEmpty.insights.isEmpty)

        try Data("{broken".utf8).write(to: dir.appendingPathComponent("insights.json"), options: .atomic)
        let retryLoader = DashboardSectionLoader()
        let failed = await retryLoader.loadReplayLoad(sourcePath: dashboard)
        XCTAssertFalse(failed.insightsReadable)
        XCTAssertNotNil(failed.archive)
        XCTAssertNil(retryLoader.cachedReplayLoad(sourcePath: dashboard))

        try write(InsightArchive(schemaVersion: 1, through: InsightTestSupport.through, insights: [InsightTestSupport.insights()[0]]), to: dir)
        let repaired = await retryLoader.loadReplayLoad(sourcePath: dashboard)
        XCTAssertTrue(repaired.insightsReadable)
        XCTAssertEqual(repaired.insights.map(\.id), ["c"])
        XCTAssertNotNil(retryLoader.cachedReplayLoad(sourcePath: dashboard))
    }

    @MainActor
    func testMountedInsightsUsesPreloadedStatusWithoutRereadAndKeepsWording() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory(includeInsights: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let store = DashboardStore.load(path: dashboard)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }

        let preloaded = await controller.sectionLoader.loadReplayLoad(sourcePath: dashboard)
        XCTAssertTrue(preloaded.insightsReadable)
        XCTAssertTrue(preloaded.insights.isEmpty)
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("insights.json"), options: .atomic)
        controller.navigation.select(.insights)
        let ready = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(ready)
        XCTAssertTrue(controller.insightsView?.missingStateView?.titleText.contains("No ranked insights") ?? false)

        let archive = try XCTUnwrap(preloaded.archive)
        let unreadable = InsightsView(archive: archive, insights: [], sourcePath: dashboard, insightsReadable: false)
        XCTAssertTrue(unreadable.missingStateView?.titleText.contains("Ranked insights unavailable") ?? false)
        XCTAssertTrue(unreadable.missingStateView?.messageText.contains("could not be read") ?? false)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("insights.json"))
        let missing = InsightsView(archive: archive, insights: [], sourcePath: dashboard, insightsReadable: false)
        XCTAssertTrue(missing.missingStateView?.titleText.contains("No ranked insights") ?? false)
    }
}
