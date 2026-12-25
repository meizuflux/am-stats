import Foundation

@MainActor
final class DashboardSectionLoader {
    typealias DiscoveryLoader = @Sendable (String?) async -> DiscoveryArchive?

    static let maxDiscoveryCacheEntries = 4

    var discoveryLoader: DiscoveryLoader = { await DiscoveryArchive.loadPrepared(beside: $0) }
    let erasReplayCache = ErasReplayCache()
    private var discoveryCache: [String: DiscoveryArchive?] = [:]
    private var discoveryCacheOrder: [String] = []
    private var discoveryTask: Task<DiscoveryArchive?, Never>?
    private var discoveryTaskSource: String?
    private var discoveryGeneration: UInt64 = 0
    private var discoveryWaiters: [UUID: CheckedContinuation<DiscoveryArchive?, Never>] = [:]
    var discoveryWaiterCount: Int { discoveryWaiters.count }
    private(set) var preloadedSongsData: SongExplorerPreparedData?
    private var preloadedStatisticsLoaded = false
    private var preloadedStatisticsArchive: StatisticsArchive?
    private var unassignedBreakdownLoaded = false
    private var unassignedBreakdownSummary: String?

    func resetPreloadedStatisticsAndSongs() {
        preloadedStatisticsLoaded = false
        preloadedStatisticsArchive = nil
        preloadedSongsData = nil
    }

    var erasReplayGeneration: UInt64 { erasReplayCache.generation }

    // Memory-hit lookups for interactive mounting; misses use async loads.
    func cachedErasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        erasReplayCache.cachedErasReport(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
    }
    func cachedReplayLoad(sourcePath: String?) -> ErasReplayCache.ReplayLoad? {
        erasReplayCache.cachedReplayLoad(sourcePath: sourcePath)
    }
    func cachedReplaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight])? {
        erasReplayCache.cachedReplaySources(sourcePath: sourcePath)
    }
    // Synchronous capture/test seams; interactive Eras/Replay/Insights load async.
    func erasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        erasReplayCache.erasReport(
            sourcePath: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds
        )
    }

    func loadErasReport(
        sourcePath: String?,
        expectedRecordedMilliseconds: Int64?
    ) async -> ListeningErasReport? {
        await erasReplayCache.loadErasReport(
            sourcePath: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds
        )
    }

    func replayLoad(sourcePath: String?) -> ErasReplayCache.ReplayLoad {
        erasReplayCache.replayLoad(sourcePath: sourcePath)
    }
    func replaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight]) {
        erasReplayCache.replaySources(sourcePath: sourcePath)
    }

    func loadReplayLoad(sourcePath: String?) async -> ErasReplayCache.ReplayLoad {
        await erasReplayCache.loadReplayLoad(sourcePath: sourcePath)
    }
    func loadReplaySources(sourcePath: String?) async -> (ReplayArchive?, [ListeningInsight]) {
        await erasReplayCache.loadReplaySources(sourcePath: sourcePath)
    }

    func invalidateErasAndReplay() {
        erasReplayCache.invalidate()
    }

    private func touchDiscoveryCache(_ sourcePath: String) {
        discoveryCacheOrder.removeAll { $0 == sourcePath }
        discoveryCacheOrder.append(sourcePath)
    }

    private func storeDiscoveryCache(_ archive: DiscoveryArchive?, forKey sourcePath: String) {
        discoveryCache.updateValue(archive, forKey: sourcePath)
        touchDiscoveryCache(sourcePath)
        while discoveryCacheOrder.count > Self.maxDiscoveryCacheEntries {
            discoveryCache.removeValue(forKey: discoveryCacheOrder.removeFirst())
        }
    }

    private func lookupDiscoveryCache(_ sourcePath: String) -> DiscoveryArchive?? {
        guard let entry = discoveryCache[sourcePath] else { return nil }
        touchDiscoveryCache(sourcePath)
        return .some(entry)
    }

    func hasLoadedDiscovery(sourcePath: String?) -> Bool {
        guard let sourcePath else { return false }
        return lookupDiscoveryCache(sourcePath) != nil
    }

    func cachedDiscoveryArchive(sourcePath: String?) -> DiscoveryArchive? {
        guard let sourcePath else { return nil }
        return lookupDiscoveryCache(sourcePath) ?? nil
    }

    func synchronousDiscoveryArchive(sourcePath: String?) -> DiscoveryArchive? {
        cancelDiscoveryLoad()
        let archive = DiscoveryArchive.load(beside: sourcePath)
        if let sourcePath { storeDiscoveryCache(archive, forKey: sourcePath) }
        return archive
    }

    func cancelDiscoveryLoad() {
        discoveryGeneration &+= 1
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryTaskSource = nil
        for continuation in discoveryWaiters.values { continuation.resume(returning: nil) }
        discoveryWaiters.removeAll()
    }

    private func cancelDiscoveryWaiter(_ id: UUID) {
        discoveryWaiters.removeValue(forKey: id)?.resume(returning: nil)
    }

    func resetDiscovery(sourcePath: String? = nil) {
        if let sourcePath {
            discoveryCache.removeValue(forKey: sourcePath)
            discoveryCacheOrder.removeAll { $0 == sourcePath }
        } else {
            discoveryCache.removeAll()
            discoveryCacheOrder.removeAll()
        }
        if sourcePath == nil || discoveryTaskSource == sourcePath { cancelDiscoveryLoad() }
    }

    func loadDiscoveryArchive(sourcePath: String?) async -> DiscoveryArchive? {
        if let sourcePath, let entry = lookupDiscoveryCache(sourcePath) { return entry }
        guard !Task.isCancelled else { return nil }
        if discoveryTask == nil || discoveryTaskSource != sourcePath {
            cancelDiscoveryLoad()
            let priority: TaskPriority = Task.currentPriority <= .utility
                ? Task.currentPriority : .userInitiated
            beginDiscoveryLoad(sourcePath: sourcePath, priority: priority)
        }
        let generation = discoveryGeneration
        let waiterID = UUID()
        let archive = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<DiscoveryArchive?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    discoveryWaiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelDiscoveryWaiter(waiterID) }
        }
        discoveryWaiters.removeValue(forKey: waiterID)
        return generation == discoveryGeneration && !Task.isCancelled ? archive : nil
    }

    private func beginDiscoveryLoad(sourcePath: String?, priority: TaskPriority) {
        let generation = discoveryGeneration
        let loader = discoveryLoader
        discoveryTask = Task.detached(priority: priority) { [weak self] in
            let archive = await loader(sourcePath)
            await MainActor.run {
                self?.finishDiscoveryLoad(generation: generation, sourcePath: sourcePath, archive: archive)
            }
            return archive
        }
        discoveryTaskSource = sourcePath
    }

    private func finishDiscoveryLoad(generation: UInt64, sourcePath: String?, archive: DiscoveryArchive?) {
        guard generation == discoveryGeneration else { return }
        discoveryTask = nil
        discoveryTaskSource = nil
        if let sourcePath { storeDiscoveryCache(archive, forKey: sourcePath) }
        let waiters = discoveryWaiters
        discoveryWaiters.removeAll()
        for continuation in waiters.values { continuation.resume(returning: archive) }
    }

    func statisticsArchive(sourcePath: String?) -> StatisticsArchive? {
        (preloadedStatisticsLoaded ? preloadedStatisticsArchive : nil)
            ?? StatisticsArchive.load(beside: sourcePath)
    }

    func unassignedBreakdownSummary(sourcePath: String?) -> String? {
        if unassignedBreakdownLoaded { return unassignedBreakdownSummary }
        unassignedBreakdownLoaded = true
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        let reportURL = URL(fileURLWithPath: sourcePath)
            .deletingLastPathComponent()
            .appendingPathComponent("dashboard-report.json")
        guard let data = try? Data(contentsOf: reportURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let breakdown = root["unassignedArtistBreakdown"] as? [String: Any] else {
            return nil
        }
        func ms(for key: String) -> Int64 {
            (breakdown[key] as? [String: Any])?["ms"] as? Int64
                ?? ((breakdown[key] as? [String: Any])?["ms"] as? Int).map(Int64.init)
                ?? 0
        }
        let nonCatalog = ms(for: "nonCatalogAggregate")
        let radio = ms(for: "radioStream")
        let unidentified = ms(for: "unidentifiedTracks")
        let ambiguous = ms(for: "ambiguous")
        let other = ms(for: "other")
        var parts: [String] = []
        if nonCatalog > 0 { parts.append("\(FormatSupport.formatDuration(milliseconds: nonCatalog)) non-catalog") }
        if radio > 0 { parts.append("\(FormatSupport.formatDuration(milliseconds: radio)) radio/stream") }
        if unidentified > 0 { parts.append("\(FormatSupport.formatDuration(milliseconds: unidentified)) unidentified tracks") }
        if ambiguous > 0 { parts.append("\(FormatSupport.formatDuration(milliseconds: ambiguous)) ambiguous") }
        if other > 0 { parts.append("\(FormatSupport.formatDuration(milliseconds: other)) other") }
        unassignedBreakdownSummary = parts.isEmpty ? nil : parts.joined(separator: " · ")
        return unassignedBreakdownSummary
    }

    func recordPreloadedStatistics(_ stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        preloadedStatisticsArchive = stats
        preloadedStatisticsLoaded = true
        preloadedSongsData = songsData
    }
}
