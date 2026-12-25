import XCTest
@testable import ListeningHistory

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { storage = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}
private final class BlockingProbe<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let responses: [Value]
    private var calls = 0
    private let release = DispatchSemaphore(value: 0)
    private var startLoadPriority: TaskPriority?
    private var finalLoadPriority: TaskPriority?
    init(_ responses: [Value]) { self.responses = responses }
    func next() -> Value {
        let priority = Task.currentPriority
        lock.lock()
        let index = calls
        calls += 1
        let response = responses[min(index, responses.count - 1)]
        if index == 0 { startLoadPriority = priority }
        lock.unlock()
        if index == 0 {
            release.wait()
            lock.lock()
            finalLoadPriority = Task.currentPriority
            lock.unlock()
        }
        return response
    }
    var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
    var firstLoadPriorities: (start: TaskPriority, final: TaskPriority)? {
        lock.lock()
        defer { lock.unlock() }
        guard let startLoadPriority, let finalLoadPriority else { return nil }
        return (startLoadPriority, finalLoadPriority)
    }
    func releaseFirst() { release.signal() }
}
final class ErasReplayCacheTests: XCTestCase, @unchecked Sendable {
    private static func report(_ observedWeeks: Int) -> ListeningErasReport {
        ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [],
            observedWeeks: observedWeeks, supportedWeeks: nil, unsupportedWeeks: nil)
    }
    private static func archive(_ through: String) -> ReplayArchive { ReplayArchive(schemaVersion: 1, through: through, periods: []) }
    private static func insight(_ id: String) -> ListeningInsight {
        ListeningInsight(id: id, kind: "kind", period: "2024", title: id,
            detail: id, evidence: id, score: 1, comparison: nil)
    }
    private static func load(
        _ through: String?,
        insights: [ListeningInsight] = [],
        readable: Bool = true
    ) -> ErasReplayCache.ReplayLoad {
        .init(archive: through.map(archive), insights: insights, insightsReadable: readable)
    }
    @MainActor private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }
    @MainActor func testSourceSwitchKeepsEntriesSeparateAndCachesHits() {
        let cache = ErasReplayCache()
        let eraCalls = Locked<[String]>([])
        let replayCalls = Locked<[String]>([])
        cache.erasLoader = { path, _ in
            eraCalls.withLock { $0.append(path) }
            return Self.report(path == "a" ? 1 : 2)
        }
        cache.replayLoader = { path in
            replayCalls.withLock { $0.append(path) }
            return Self.load(path, insights: [Self.insight(path)])
        }
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 1)
        XCTAssertEqual(cache.erasReport(sourcePath: "b", expectedRecordedMilliseconds: 100)?.observedWeeks, 2)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 1)
        XCTAssertEqual(eraCalls.withLock { $0 }, ["a", "b"])
        XCTAssertEqual(cache.replaySources(sourcePath: "a").0?.through, "a")
        XCTAssertEqual(cache.replaySources(sourcePath: "b").0?.through, "b")
        XCTAssertEqual(cache.replaySources(sourcePath: "a").1.map(\.id), ["a"])
        XCTAssertEqual(replayCalls.withLock { $0 }, ["a", "b"])
    }
    @MainActor func testChangedExpectedTotalUsesNewKeyAndReloads() {
        let cache = ErasReplayCache()
        let expectedValues = Locked<[Int64?]>([])
        cache.erasLoader = { _, expected in
            expectedValues.withLock { $0.append(expected) }
            return Self.report(Int(expected ?? 0))
        }
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 100)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 200)?.observedWeeks, 200)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 100)
        XCTAssertEqual(expectedValues.withLock { $0 }, [100, 200])
    }
    @MainActor func testLatePreloadFromOlderGenerationIsDeclined() {
        let cache = ErasReplayCache()
        cache.erasLoader = { _, _ in Self.report(2) }
        cache.replayLoader = { _ in Self.load("fresh", insights: [Self.insight("fresh")]) }
        let stale = cache.generation
        cache.invalidate()
        let current = cache.generation
        XCTAssertNotEqual(stale, current)
        cache.recordPreloadedEras(Self.report(1), sourcePath: "a",
            expectedRecordedMilliseconds: 100, generation: stale)
        cache.recordPreloadedReplay(Self.archive("stale"), insights: [Self.insight("stale")],
            sourcePath: "a", generation: stale)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 2)
        XCTAssertEqual(cache.replaySources(sourcePath: "a").0?.through, "fresh")
        XCTAssertEqual(cache.replaySources(sourcePath: "a").1.map(\.id), ["fresh"])
        cache.recordPreloadedEras(Self.report(3), sourcePath: "a",
            expectedRecordedMilliseconds: 100, generation: current)
        cache.recordPreloadedReplay(Self.archive("preloaded"), insights: [Self.insight("preloaded")],
            sourcePath: "a", generation: current)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 3)
        XCTAssertEqual(cache.replaySources(sourcePath: "a").0?.through, "preloaded")
    }
    @MainActor func testFailedReadsAreNotCachedAndRetry() {
        let cache = ErasReplayCache()
        let eraAttempts = Locked(0)
        let replayAttempts = Locked(0)
        cache.erasLoader = { _, _ in
            eraAttempts.withLock { $0 += 1 }
            return eraAttempts.withLock { $0 } == 1 ? nil : Self.report(7)
        }
        cache.replayLoader = { _ in
            replayAttempts.withLock { $0 += 1 }
            return replayAttempts.withLock { $0 } == 1
                ? Self.load(nil, readable: false)
                : Self.load("ok", insights: [Self.insight("ok")])
        }
        XCTAssertNil(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100))
        XCTAssertNil(cache.replaySources(sourcePath: "a").0)
        XCTAssertEqual(cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 7)
        XCTAssertEqual(cache.replaySources(sourcePath: "a").0?.through, "ok")
        XCTAssertEqual(cache.replaySources(sourcePath: "a").1.map(\.id), ["ok"])
        XCTAssertEqual(eraAttempts.withLock { $0 }, 2)
        XCTAssertEqual(replayAttempts.withLock { $0 }, 2)
        _ = cache.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        _ = cache.replaySources(sourcePath: "a")
        XCTAssertEqual(eraAttempts.withLock { $0 }, 2)
        XCTAssertEqual(replayAttempts.withLock { $0 }, 2)
    }
    @MainActor func testAsyncMissesLoadOffMainActorAndReuseSectionLoaderCache() async {
        let loader = DashboardSectionLoader()
        let erasOnMain = Locked<[Bool]>([])
        let replayOnMain = Locked<[Bool]>([])
        loader.erasReplayCache.erasLoader = { path, _ in
            erasOnMain.withLock { $0.append(Thread.isMainThread) }
            return Self.report(path == "a" ? 1 : 2)
        }
        loader.erasReplayCache.replayLoader = { path in
            replayOnMain.withLock { $0.append(Thread.isMainThread) }
            return Self.load(path, insights: [Self.insight(path)])
        }
        let report = await loader.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        let replay = await loader.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(report?.observedWeeks, 1)
        XCTAssertEqual(replay.0?.through, "a")
        XCTAssertEqual(replay.1.map(\.id), ["a"])
        XCTAssertEqual(erasOnMain.withLock { $0 }, [false])
        XCTAssertEqual(replayOnMain.withLock { $0 }, [false])
        _ = await loader.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        _ = await loader.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(erasOnMain.withLock { $0 }.count, 1)
        XCTAssertEqual(replayOnMain.withLock { $0 }.count, 1)
        XCTAssertEqual(loader.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 1)
        XCTAssertEqual(loader.replaySources(sourcePath: "a").0?.through, "a")
        XCTAssertEqual(erasOnMain.withLock { $0 }.count, 1)
        XCTAssertEqual(replayOnMain.withLock { $0 }.count, 1)
    }
    @MainActor func testInvalidateDiscardsInFlightMissesAndReloadsFreshResults() async {
        let cache = ErasReplayCache()
        let erasProbe = BlockingProbe<ListeningErasReport?>([Self.report(1), Self.report(2)])
        cache.erasLoader = { _, _ in erasProbe.next() }
        let replayProbe = BlockingProbe<ErasReplayCache.ReplayLoad>([
            Self.load("old", insights: [Self.insight("old")]),
            Self.load("new", insights: [Self.insight("new")])
        ])
        cache.replayLoader = { _ in replayProbe.next() }
        let pendingEras = Task { await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100) }
        let pendingReplay = Task { await cache.loadReplaySources(sourcePath: "a") }
        let started = await waitUntil { erasProbe.callCount == 1 && replayProbe.callCount == 1 }
        XCTAssertTrue(started)
        cache.invalidate()
        erasProbe.releaseFirst()
        replayProbe.releaseFirst()
        let staleEras = await pendingEras.value
        let staleReplay = await pendingReplay.value
        XCTAssertNil(staleEras)
        XCTAssertNil(staleReplay.0)
        XCTAssertTrue(staleReplay.1.isEmpty)
        let freshEras = await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        let freshReplay = await cache.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(freshEras?.observedWeeks, 2)
        XCTAssertEqual(freshReplay.0?.through, "new")
        XCTAssertEqual(freshReplay.1.map(\.id), ["new"])
        XCTAssertEqual(erasProbe.callCount, 2)
        XCTAssertEqual(replayProbe.callCount, 2)
    }
    @MainActor func testFailedInsightsAreNotCachedButValidEmptyIs() {
        let cache = ErasReplayCache()
        let responses = Locked<[ErasReplayCache.ReplayLoad]>([
            Self.load("same", readable: false),
            Self.load("same", insights: [Self.insight("ok")]),
            Self.load("empty")
        ])
        let calls = Locked(0)
        cache.replayLoader = { _ in
            calls.withLock { $0 += 1 }
            return responses.withLock { $0.removeFirst() }
        }
        let failed = cache.replaySources(sourcePath: "a")
        XCTAssertEqual(failed.0?.through, "same")
        XCTAssertTrue(failed.1.isEmpty)
        XCTAssertEqual(calls.withLock { $0 }, 1)
        let retried = cache.replaySources(sourcePath: "a")
        XCTAssertEqual(retried.1.map(\.id), ["ok"])
        XCTAssertEqual(calls.withLock { $0 }, 2)
        _ = cache.replaySources(sourcePath: "a")
        XCTAssertEqual(calls.withLock { $0 }, 2)
        let empty = cache.replaySources(sourcePath: "b")
        XCTAssertEqual(empty.0?.through, "empty")
        XCTAssertTrue(empty.1.isEmpty)
        _ = cache.replaySources(sourcePath: "b")
        XCTAssertEqual(calls.withLock { $0 }, 3)
    }
    @MainActor func testInvalidateClearsCachedEntriesAndReloads() {
        let loader = DashboardSectionLoader()
        let eraWeeks = Locked(1)
        let replayThrough = Locked("first")
        loader.erasReplayCache.erasLoader = { _, _ in Self.report(eraWeeks.withLock { $0 }) }
        loader.erasReplayCache.replayLoader = { _ in
            let through = replayThrough.withLock { $0 }
            return Self.load(through, insights: [Self.insight(through)])
        }
        XCTAssertEqual(loader.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 1)
        XCTAssertEqual(loader.replaySources(sourcePath: "a").0?.through, "first")
        eraWeeks.withLock { $0 = 2 }
        replayThrough.withLock { $0 = "second" }
        XCTAssertEqual(loader.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 1)
        XCTAssertEqual(loader.replaySources(sourcePath: "a").0?.through, "first")
        loader.invalidateErasAndReplay()
        XCTAssertEqual(loader.erasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 2)
        XCTAssertEqual(loader.replaySources(sourcePath: "a").0?.through, "second")
        XCTAssertEqual(loader.replaySources(sourcePath: "a").1.map(\.id), ["second"])
    }
    @MainActor func testConcurrentSameKeyMissesCoalesceForErasAndReplay() async {
        let cache = ErasReplayCache()
        let erasProbe = BlockingProbe<ListeningErasReport?>([Self.report(4)])
        let replayProbe = BlockingProbe<ErasReplayCache.ReplayLoad>([Self.load("same", insights: [Self.insight("same")])])
        cache.erasLoader = { _, _ in erasProbe.next() }
        cache.replayLoader = { _ in replayProbe.next() }
        let eras = (0..<3).map { _ in Task { await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100) } }
        let replays = (0..<3).map { _ in Task { await cache.loadReplaySources(sourcePath: "a") } }
        let started = await waitUntil { erasProbe.callCount == 1 && replayProbe.callCount == 1 }
        XCTAssertTrue(started)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(erasProbe.callCount, 1)
        XCTAssertEqual(replayProbe.callCount, 1)
        erasProbe.releaseFirst()
        replayProbe.releaseFirst()
        for task in eras {
            let report = await task.value
            XCTAssertEqual(report?.observedWeeks, 4)
        }
        for task in replays {
            let result = await task.value
            XCTAssertEqual(result.0?.through, "same")
            XCTAssertEqual(result.1.map(\.id), ["same"])
        }
        XCTAssertEqual(cache.cachedErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 4)
        XCTAssertEqual(cache.cachedReplaySources(sourcePath: "a")?.0?.through, "same")
    }
    @MainActor func testUtilityPreloadEscalatesOnlyForInteractiveWaiter() async {
        let cache = ErasReplayCache()
        let probe = BlockingProbe<ListeningErasReport?>([Self.report(3)])
        cache.erasLoader = { _, _ in probe.next() }
        let preload = Task.detached(priority: .utility) { await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100) }
        let started = await waitUntil { probe.callCount == 1 }
        XCTAssertTrue(started)
        let interactive = Task.detached(priority: .userInitiated) { await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(probe.callCount, 1)
        probe.releaseFirst()
        let preloaded = await preload.value
        let interacted = await interactive.value
        XCTAssertEqual(preloaded?.observedWeeks, 3)
        XCTAssertEqual(interacted?.observedWeeks, 3)
        XCTAssertEqual(probe.firstLoadPriorities?.start, .utility)
        XCTAssertEqual(probe.firstLoadPriorities?.final, .userInitiated)
    }
    @MainActor func testFailedInsightsNeverCrossPairCacheOrRetainFailure() async {
        let cache = ErasReplayCache()
        let probe = BlockingProbe<ErasReplayCache.ReplayLoad>([
            Self.load("failed", readable: false), Self.load("failed", readable: false),
            Self.load("ok", insights: [Self.insight("ok")])
        ])
        cache.replayLoader = { _ in probe.next() }
        let first = Task { await cache.loadReplaySources(sourcePath: "a") }
        let second = Task { await cache.loadReplaySources(sourcePath: "a") }
        let started = await waitUntil { probe.callCount == 1 }
        XCTAssertTrue(started)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(probe.callCount, 1)
        cache.recordPreloadedReplay(Self.archive("preloaded"), insights: [Self.insight("preloaded")], sourcePath: "a", generation: cache.generation)
        probe.releaseFirst()
        let firstResult = await first.value
        let secondResult = await second.value
        for result in [firstResult, secondResult] {
            XCTAssertEqual(result.0?.through, "preloaded")
            XCTAssertEqual(result.1.map(\.id), ["preloaded"])
        }
        XCTAssertEqual(probe.callCount, 1)
        cache.recordPreloadedReplay(Self.archive("late"), insights: [], sourcePath: "a", generation: cache.generation, insightsReadable: false)
        let preserved = cache.cachedReplaySources(sourcePath: "a")
        XCTAssertEqual(preserved?.0?.through, "preloaded")
        XCTAssertEqual(preserved?.1.map(\.id), ["preloaded"])
        cache.invalidate()
        let failed = await cache.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(failed.0?.through, "failed")
        XCTAssertTrue(failed.1.isEmpty)
        XCTAssertNil(cache.cachedReplaySources(sourcePath: "a"))
        let retried = await cache.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(retried.0?.through, "ok")
        XCTAssertEqual(retried.1.map(\.id), ["ok"])
        XCTAssertEqual(probe.callCount, 3)
        XCTAssertEqual(cache.cachedReplaySources(sourcePath: "a")?.0?.through, "ok")
    }
    @MainActor func testStaleFailureAfterInvalidationDoesNotClobberFreshGeneration() async {
        let cache = ErasReplayCache()
        let erasProbe = BlockingProbe<ListeningErasReport?>([nil, Self.report(2)])
        let replayProbe = BlockingProbe<ErasReplayCache.ReplayLoad>([
            .init(archive: nil, insights: [], insightsReadable: false), Self.load("fresh", insights: [Self.insight("fresh")])
        ])
        cache.erasLoader = { _, _ in erasProbe.next() }
        cache.replayLoader = { _ in replayProbe.next() }
        let staleEras = Task { await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100) }
        let staleReplay = Task { await cache.loadReplaySources(sourcePath: "a") }
        let started = await waitUntil { erasProbe.callCount == 1 && replayProbe.callCount == 1 }
        XCTAssertTrue(started)
        cache.invalidate()
        let freshEras = await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        let freshReplay = await cache.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(freshEras?.observedWeeks, 2)
        XCTAssertEqual(freshReplay.0?.through, "fresh")
        XCTAssertEqual(freshReplay.1.map(\.id), ["fresh"])
        erasProbe.releaseFirst()
        replayProbe.releaseFirst()
        let staleEraResult = await staleEras.value
        let staleReplayResult = await staleReplay.value
        XCTAssertNil(staleEraResult)
        XCTAssertNil(staleReplayResult.0)
        XCTAssertTrue(staleReplayResult.1.isEmpty)
        XCTAssertEqual(cache.cachedErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)?.observedWeeks, 2)
        let cachedReplay = cache.cachedReplaySources(sourcePath: "a")
        XCTAssertEqual(cachedReplay?.0?.through, "fresh")
        XCTAssertEqual(cachedReplay?.1.map(\.id), ["fresh"])
        _ = await cache.loadErasReport(sourcePath: "a", expectedRecordedMilliseconds: 100)
        _ = await cache.loadReplaySources(sourcePath: "a")
        XCTAssertEqual(erasProbe.callCount, 2)
        XCTAssertEqual(replayProbe.callCount, 2)
    }
}
