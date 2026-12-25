import Foundation

/// Isolated main-actor cache for Eras and Replay handoffs. Async misses load off
/// the main actor; successful reads are retained by source/expected-total key,
/// while failed reads and failed insights-file reads are never cached.
/// Generation tokens discard results that finish after `invalidate()`.
@MainActor
final class ErasReplayCache {
    struct ReplayLoad: Sendable {
        let archive: ReplayArchive?
        let insights: [ListeningInsight]
        let insightsReadable: Bool
    }

    private struct ErasKey: Hashable {
        let sourcePath: String
        let expectedRecordedMilliseconds: Int64?
    }

    private struct ReplayEntry {
        let archive: ReplayArchive
        let insights: [ListeningInsight]
    }
    private final class InFlight<Value: Sendable> {
        let generation: UInt64
        let token: UInt64
        let task: Task<Value, Never>
        var waiters = 0
        init(generation: UInt64, token: UInt64, task: Task<Value, Never>) {
            self.generation = generation; self.token = token; self.task = task
        }
    }

    typealias ErasLoader = @Sendable (String, Int64?) async -> ListeningErasReport?
    typealias ReplayLoader = @Sendable (String) async -> ReplayLoad
    typealias SyncErasLoader = @Sendable (String, Int64?) -> ListeningErasReport?
    typealias SyncReplayLoader = @Sendable (String) -> ReplayLoad

    static let maxCacheEntries = 4

    private var erasByKey: [ErasKey: ListeningErasReport] = [:]
    private var replayBySourcePath: [String: ReplayEntry] = [:]
    private var erasOrder: [ErasKey] = []
    private var replayOrder: [String] = []
    private var erasInFlight: [ErasKey: InFlight<ListeningErasReport?>] = [:]
    private var replayInFlight: [String: InFlight<ReplayLoad>] = [:]
    private var nextLoadToken: UInt64 = 0
    private(set) var generation: UInt64 = 0
    private(set) var activeErasWaiters = 0
    private(set) var activeReplayWaiters = 0

    nonisolated private static func loadEras(
        _ sourcePath: String,
        _ expectedRecordedMilliseconds: Int64?
    ) -> ListeningErasReport? {
        ListeningErasReport.load(
            beside: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds
        )
    }

    nonisolated private static func loadReplay(_ sourcePath: String) -> ReplayLoad {
        guard let archive = ReplayArchive.load(beside: sourcePath) else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        let loaded = archive.loadInsights(beside: sourcePath)
        return ReplayLoad(archive: archive, insights: loaded.insights, insightsReadable: loaded.isReadable)
    }

    var erasLoader: ErasLoader = { sourcePath, expectedRecordedMilliseconds in
        loadEras(sourcePath, expectedRecordedMilliseconds)
    }

    var replayLoader: ReplayLoader = { sourcePath in
        loadReplay(sourcePath)
    }

    var erasSyncLoader: SyncErasLoader = { sourcePath, expectedRecordedMilliseconds in
        loadEras(sourcePath, expectedRecordedMilliseconds)
    }

    var replaySyncLoader: SyncReplayLoader = { sourcePath in
        loadReplay(sourcePath)
    }

    func erasInFlightWaiters(
        sourcePath: String,
        expectedRecordedMilliseconds: Int64?
    ) -> Int? {
        let key = ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
        return erasInFlight[key]?.waiters
    }

    func replayInFlightWaiters(sourcePath: String) -> Int? {
        replayInFlight[sourcePath]?.waiters
    }

    private func touchEras(_ key: ErasKey) {
        erasOrder.removeAll { $0 == key }
        erasOrder.append(key)
    }
    private func cachedEras(_ key: ErasKey) -> ListeningErasReport? {
        guard let cached = erasByKey[key] else { return nil }
        touchEras(key)
        return cached
    }
    private func storeEras(_ report: ListeningErasReport, forKey key: ErasKey) {
        erasByKey[key] = report
        touchEras(key)
        while erasOrder.count > Self.maxCacheEntries {
            erasByKey.removeValue(forKey: erasOrder.removeFirst())
        }
    }
    private func touchReplay(_ sourcePath: String) {
        replayOrder.removeAll { $0 == sourcePath }
        replayOrder.append(sourcePath)
    }
    private func cachedReplayEntry(_ sourcePath: String) -> ReplayEntry? {
        guard let cached = replayBySourcePath[sourcePath] else { return nil }
        touchReplay(sourcePath)
        return cached
    }
    private func storeReplay(_ entry: ReplayEntry, forSourcePath sourcePath: String) {
        replayBySourcePath[sourcePath] = entry
        touchReplay(sourcePath)
        while replayOrder.count > Self.maxCacheEntries {
            replayBySourcePath.removeValue(forKey: replayOrder.removeFirst())
        }
    }
    private func removeReplay(_ sourcePath: String) {
        replayBySourcePath.removeValue(forKey: sourcePath)
        replayOrder.removeAll { $0 == sourcePath }
    }

    func cachedErasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        return cachedEras(ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds))
    }

    func cachedReplayLoad(sourcePath: String?) -> ReplayLoad? {
        guard let sourcePath, let cached = cachedReplayEntry(sourcePath) else { return nil }
        return ReplayLoad(archive: cached.archive, insights: cached.insights, insightsReadable: true)
    }
    func cachedReplaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight])? {
        guard let load = cachedReplayLoad(sourcePath: sourcePath) else { return nil }
        return (load.archive, load.insights)
    }
    func erasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        let key = ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
        if let cached = cachedEras(key) { return cached }
        guard let report = erasSyncLoader(sourcePath, expectedRecordedMilliseconds) else { return nil }
        storeEras(report, forKey: key)
        return report
    }

    func loadErasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) async -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        let key = ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
        if let cached = cachedEras(key) { return cached }
        guard !Task.isCancelled else { return nil }
        let generation = self.generation
        let pending: InFlight<ListeningErasReport?>
        if let existing = erasInFlight[key], existing.generation == generation {
            pending = existing
        } else {
            let loader = erasLoader
            let task = Task.detached(priority: .utility) {
                await loader(sourcePath, expectedRecordedMilliseconds)
            }
            nextLoadToken &+= 1
            pending = InFlight(generation: generation, token: nextLoadToken, task: task)
            erasInFlight[key] = pending
        }
        // Awaiting the shared task lets an interactive caller escalate its utility preload.
        pending.waiters += 1
        activeErasWaiters += 1
        let report = await pending.task.value
        pending.waiters -= 1
        activeErasWaiters -= 1
        if erasInFlight[key]?.token == pending.token { erasInFlight.removeValue(forKey: key) }
        guard generation == self.generation, !Task.isCancelled, let report else { return nil }
        if let cached = cachedEras(key) { return cached }
        storeEras(report, forKey: key)
        return report
    }

    func replayLoad(sourcePath: String?) -> ReplayLoad {
        guard let sourcePath else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        if let cached = cachedReplayLoad(sourcePath: sourcePath) { return cached }
        return storeReplayLoad(replaySyncLoader(sourcePath), sourcePath: sourcePath)
    }

    func replaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight]) {
        let load = replayLoad(sourcePath: sourcePath)
        return (load.archive, load.insights)
    }

    func loadReplayLoad(sourcePath: String?) async -> ReplayLoad {
        guard let sourcePath else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        if let cached = cachedReplayLoad(sourcePath: sourcePath) { return cached }
        guard !Task.isCancelled else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        let generation = self.generation
        let pending: InFlight<ReplayLoad>
        if let existing = replayInFlight[sourcePath], existing.generation == generation {
            pending = existing
        } else {
            let loader = replayLoader
            let task = Task.detached(priority: .utility) { await loader(sourcePath) }
            nextLoadToken &+= 1
            pending = InFlight(generation: generation, token: nextLoadToken, task: task)
            replayInFlight[sourcePath] = pending
        }
        pending.waiters += 1
        activeReplayWaiters += 1
        let loaded = await pending.task.value
        pending.waiters -= 1
        activeReplayWaiters -= 1
        if replayInFlight[sourcePath]?.token == pending.token {
            replayInFlight.removeValue(forKey: sourcePath)
        }
        guard generation == self.generation, !Task.isCancelled else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        return storeReplayLoad(loaded, sourcePath: sourcePath)
    }

    func loadReplaySources(sourcePath: String?) async -> (ReplayArchive?, [ListeningInsight]) {
        let load = await loadReplayLoad(sourcePath: sourcePath)
        return (load.archive, load.insights)
    }

    private func storeReplayLoad(_ loaded: ReplayLoad, sourcePath: String) -> ReplayLoad {
        if let cached = cachedReplayLoad(sourcePath: sourcePath) { return cached }
        guard let archive = loaded.archive else {
            removeReplay(sourcePath)
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        guard loaded.insightsReadable else {
            // Failed insights reads are never cached or paired with older insights.
            removeReplay(sourcePath)
            return ReplayLoad(archive: archive, insights: [], insightsReadable: false)
        }
        storeReplay(ReplayEntry(archive: archive, insights: loaded.insights), forSourcePath: sourcePath)
        return ReplayLoad(archive: archive, insights: loaded.insights, insightsReadable: true)
    }

    func invalidate() {
        generation &+= 1
        erasByKey.removeAll()
        replayBySourcePath.removeAll()
        erasOrder.removeAll()
        replayOrder.removeAll()
        erasInFlight.removeAll()
        replayInFlight.removeAll()
    }

    func recordPreloadedEras(
        _ report: ListeningErasReport?,
        sourcePath: String?,
        expectedRecordedMilliseconds: Int64?,
        generation: UInt64
    ) {
        guard generation == self.generation, let sourcePath, let report else { return }
        storeEras(report, forKey: ErasKey(sourcePath: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds))
    }

    func recordPreloadedReplay(
        _ archive: ReplayArchive?,
        insights: [ListeningInsight],
        sourcePath: String?,
        generation: UInt64,
        insightsReadable: Bool = true
    ) {
        guard generation == self.generation, let sourcePath, let archive, insightsReadable else { return }
        storeReplay(ReplayEntry(archive: archive, insights: insights), forSourcePath: sourcePath)
    }
}
