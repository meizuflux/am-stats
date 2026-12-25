import Foundation
import XCTest
@testable import ListeningHistory

/// Synthetic retention checks for the bounded Discovery and Eras/Replay caches.
private actor RetentionCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private func entryCount(_ object: Any, _ label: String) -> Int {
    Mirror(reflecting: object).children.first { $0.label == label }
        .map { Mirror(reflecting: $0.value).children.count } ?? -1
}

private func discoveryArchive(_ path: String?) -> DiscoveryArchive {
    DiscoveryArchive(schemaVersion: 1, tracks: [
        DiscoveryTrack(id: path ?? "nil", title: "Track", artist: "Artist", neighbors: [])
    ])
}

private func erasReport(_ weeks: Int) -> ListeningErasReport {
    ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [], observedWeeks: weeks,
        supportedWeeks: nil, unsupportedWeeks: nil)
}

private func insight(_ id: String) -> ListeningInsight {
    ListeningInsight(id: id, kind: "kind", period: "2024", title: id,
        detail: id, evidence: id, score: 1, comparison: nil)
}

private func replayArchive(_ through: String) -> ReplayArchive {
    ReplayArchive(schemaVersion: 1, through: through, periods: [])
}

final class DataCacheRetentionRegressionTests: XCTestCase {
    @MainActor
    func testDiscoveryCacheRetainsLRUCapAndResets() async {
        let cap = DashboardSectionLoader.maxDiscoveryCacheEntries
        XCTAssertEqual(cap, 4)
        let loader = DashboardSectionLoader()
        let loads = RetentionCounter()
        loader.discoveryLoader = { path in
            await loads.increment()
            return discoveryArchive(path)
        }
        let sources = (0..<(cap + 3)).map { "s\($0)" }
        for source in sources {
            let archive = await loader.loadDiscoveryArchive(sourcePath: source)
            XCTAssertEqual(archive?.tracks.map(\.id), [source])
            XCTAssertLessThanOrEqual(entryCount(loader, "discoveryCache"), cap)
        }
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap)

        let newest = sources[cap + 2]
        let beforeHit = await loads.count
        let cachedNewest = await loader.loadDiscoveryArchive(sourcePath: newest)
        XCTAssertEqual(cachedNewest?.tracks.map(\.id), [newest])
        let afterHit = await loads.count
        XCTAssertEqual(afterHit, beforeHit)

        let reloadedOldest = await loader.loadDiscoveryArchive(sourcePath: sources[0])
        XCTAssertEqual(reloadedOldest?.tracks.map(\.id), [sources[0]])
        let afterReload = await loads.count
        XCTAssertEqual(afterReload, afterHit + 1)
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap)

        let retained = sources[cap]
        let cachedRetained = await loader.loadDiscoveryArchive(sourcePath: retained)
        XCTAssertEqual(cachedRetained?.tracks.map(\.id), [retained])
        let afterRetained = await loads.count
        XCTAssertEqual(afterRetained, afterReload)

        loader.resetDiscovery(sourcePath: retained)
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap - 1)
        XCTAssertEqual(entryCount(loader, "discoveryCacheOrder"), cap - 1)
        XCTAssertFalse(loader.hasLoadedDiscovery(sourcePath: retained))
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: sources[cap + 1]))

        loader.resetDiscovery()
        XCTAssertEqual(entryCount(loader, "discoveryCache"), 0)
        XCTAssertEqual(entryCount(loader, "discoveryCacheOrder"), 0)
        let nilLoads = RetentionCounter()
        loader.discoveryLoader = { _ in
            await nilLoads.increment()
            return nil
        }
        _ = await loader.loadDiscoveryArchive(sourcePath: "missing")
        _ = await loader.loadDiscoveryArchive(sourcePath: "missing")
        let missingLoads = await nilLoads.count
        XCTAssertEqual(missingLoads, 1)
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: "missing"))
        XCTAssertNil(loader.cachedDiscoveryArchive(sourcePath: "missing"))
        XCTAssertEqual(entryCount(loader, "discoveryCache"), 1)
    }

    @MainActor
    func testErasReplayCachesBoundLRUAndInvalidate() {
        let cap = ErasReplayCache.maxCacheEntries
        XCTAssertEqual(cap, 4)
        XCTAssertEqual(cap, DashboardSectionLoader.maxDiscoveryCacheEntries)
        let cache = ErasReplayCache()
        cache.erasSyncLoader = { path, _ in erasReport(Int(path.dropFirst()) ?? -1) }
        cache.replaySyncLoader = { path in
            ErasReplayCache.ReplayLoad(archive: replayArchive(path),
                insights: [insight(path)], insightsReadable: true)
        }

        for index in 0..<(cap + 2) {
            let source = "s\(index)"
            let report = cache.erasReport(sourcePath: source, expectedRecordedMilliseconds: 100)
            XCTAssertEqual(report?.observedWeeks, index)
            XCTAssertLessThanOrEqual(entryCount(cache, "erasByKey"), cap)
        }
        XCTAssertEqual(entryCount(cache, "erasByKey"), cap)
        XCTAssertEqual(cache.cachedErasReport(sourcePath: "s2", expectedRecordedMilliseconds: 100)?.observedWeeks, 2)
        XCTAssertEqual(cache.erasReport(sourcePath: "s6", expectedRecordedMilliseconds: 100)?.observedWeeks, 6)
        XCTAssertEqual(entryCount(cache, "erasByKey"), cap)
        XCTAssertNotNil(cache.cachedErasReport(sourcePath: "s2", expectedRecordedMilliseconds: 100))
        XCTAssertNil(cache.cachedErasReport(sourcePath: "s3", expectedRecordedMilliseconds: 100))

        cache.recordPreloadedEras(erasReport(99), sourcePath: "pre",
            expectedRecordedMilliseconds: 100, generation: cache.generation)
        XCTAssertEqual(entryCount(cache, "erasByKey"), cap)
        XCTAssertEqual(cache.erasReport(sourcePath: "s7", expectedRecordedMilliseconds: 100)?.observedWeeks, 7)
        XCTAssertEqual(entryCount(cache, "erasByKey"), cap)
        XCTAssertEqual(cache.cachedErasReport(sourcePath: "pre", expectedRecordedMilliseconds: 100)?.observedWeeks, 99)
        XCTAssertNil(cache.cachedErasReport(sourcePath: "s5", expectedRecordedMilliseconds: 100))

        for index in 0..<(cap + 2) {
            let source = "r\(index)"
            let result = cache.replaySources(sourcePath: source)
            XCTAssertEqual(result.0?.through, source)
            XCTAssertEqual(result.1.map(\.id), [source])
            XCTAssertLessThanOrEqual(entryCount(cache, "replayBySourcePath"), cap)
        }
        XCTAssertEqual(entryCount(cache, "replayBySourcePath"), cap)
        XCTAssertEqual(cache.cachedReplayLoad(sourcePath: "r2")?.archive?.through, "r2")
        _ = cache.replaySources(sourcePath: "r6")
        XCTAssertEqual(entryCount(cache, "replayBySourcePath"), cap)
        XCTAssertNotNil(cache.cachedReplayLoad(sourcePath: "r2"))
        XCTAssertNil(cache.cachedReplayLoad(sourcePath: "r3"))

        cache.recordPreloadedReplay(replayArchive("pre"), insights: [insight("pre")],
            sourcePath: "pre", generation: cache.generation)
        XCTAssertEqual(entryCount(cache, "replayBySourcePath"), cap)
        _ = cache.replaySources(sourcePath: "r7")
        XCTAssertEqual(entryCount(cache, "replayBySourcePath"), cap)
        let preloaded = cache.cachedReplaySources(sourcePath: "pre")
        XCTAssertEqual(preloaded?.0?.through, "pre")
        XCTAssertEqual(preloaded?.1.map(\.id), ["pre"])
        XCTAssertNil(cache.cachedReplayLoad(sourcePath: "r5"))

        cache.invalidate()
        XCTAssertEqual(entryCount(cache, "erasByKey"), 0)
        XCTAssertEqual(entryCount(cache, "replayBySourcePath"), 0)
        XCTAssertEqual(entryCount(cache, "erasOrder"), 0)
        XCTAssertEqual(entryCount(cache, "replayOrder"), 0)
        XCTAssertNil(cache.cachedErasReport(sourcePath: "pre", expectedRecordedMilliseconds: 100))
        XCTAssertNil(cache.cachedReplayLoad(sourcePath: "pre"))
    }
}
