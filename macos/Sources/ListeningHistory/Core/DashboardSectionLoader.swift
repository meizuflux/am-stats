import Foundation

@MainActor
final class DashboardSectionLoader {
    typealias DiscoveryLoader = @Sendable (String?) async -> DiscoveryArchive?

    var discoveryLoader: DiscoveryLoader = { await DiscoveryArchive.loadPrepared(beside: $0) }
    private var discoveryCache: [String: DiscoveryArchive?] = [:]
    private var discoveryTask: Task<DiscoveryArchive?, Never>?
    private var discoveryTaskSource: String?
    private var discoveryGeneration: UInt64 = 0
    private var discoveryWaiters: [UUID: CheckedContinuation<DiscoveryArchive?, Never>] = [:]
    var discoveryWaiterCount: Int { discoveryWaiters.count }
    private(set) var preloadedSongsData: SongExplorerPreparedData?
    private var preloadedStatisticsLoaded = false
    private var preloadedStatisticsArchive: StatisticsArchive?
    private var didLoadErasReport = false
    private var cachedErasReport: ListeningErasReport?
    private var didLoadReplaySources = false
    private var cachedReplayArchive: ReplayArchive?
    private var cachedReplayInsights: [ListeningInsight] = []
    private var unassignedBreakdownLoaded = false
    private var unassignedBreakdownSummary: String?

    func resetPreloadedStatisticsAndSongs() {
        preloadedStatisticsLoaded = false
        preloadedStatisticsArchive = nil
        preloadedSongsData = nil
    }

    func erasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        if !didLoadErasReport {
            didLoadErasReport = true
            cachedErasReport = sourcePath.flatMap {
                ListeningErasReport.load(
                    beside: $0,
                    expectedRecordedMilliseconds: expectedRecordedMilliseconds
                )
            }
        }
        return cachedErasReport
    }

    func replaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight]) {
        if !didLoadReplaySources {
            didLoadReplaySources = true
            let archive = ReplayArchive.load(beside: sourcePath)
            cachedReplayArchive = archive
            cachedReplayInsights = archive?.insights(beside: sourcePath) ?? []
        }
        return (cachedReplayArchive, cachedReplayInsights)
    }

    func hasLoadedDiscovery(sourcePath: String?) -> Bool {
        guard let sourcePath else { return false }
        return discoveryCache[sourcePath] != nil
    }

    func cachedDiscoveryArchive(sourcePath: String?) -> DiscoveryArchive? {
        guard let sourcePath else { return nil }
        return discoveryCache[sourcePath] ?? nil
    }

    func synchronousDiscoveryArchive(sourcePath: String?) -> DiscoveryArchive? {
        cancelDiscoveryLoad()
        let archive = DiscoveryArchive.load(beside: sourcePath)
        if let sourcePath { discoveryCache.updateValue(archive, forKey: sourcePath) }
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
        if let sourcePath { discoveryCache.removeValue(forKey: sourcePath) } else { discoveryCache.removeAll() }
        if sourcePath == nil || discoveryTaskSource == sourcePath { cancelDiscoveryLoad() }
    }

    func loadDiscoveryArchive(sourcePath: String?) async -> DiscoveryArchive? {
        if let sourcePath, let entry = discoveryCache[sourcePath] { return entry }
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
        if let sourcePath { discoveryCache.updateValue(archive, forKey: sourcePath) }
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

    func recordPreloaded(
        eras: ListeningErasReport?,
        replay: ReplayArchive?,
        insights: [ListeningInsight]
    ) {
        if !didLoadErasReport {
            didLoadErasReport = true
            cachedErasReport = eras
        }
        if !didLoadReplaySources {
            didLoadReplaySources = true
            cachedReplayArchive = replay
            cachedReplayInsights = insights
        }
    }

    func recordPreloadedStatistics(_ stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        preloadedStatisticsArchive = stats
        preloadedStatisticsLoaded = true
        preloadedSongsData = songsData
    }
}
