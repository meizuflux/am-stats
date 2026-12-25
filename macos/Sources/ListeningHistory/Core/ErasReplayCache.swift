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
    private struct InFlight<Value: Sendable> {
        let generation: UInt64
        let token: UInt64
        let task: Task<Value, Never>
    }

    typealias ErasLoader = @Sendable (String, Int64?) -> ListeningErasReport?
    typealias ReplayLoader = @Sendable (String) -> ReplayLoad

    private var erasByKey: [ErasKey: ListeningErasReport] = [:]
    private var replayBySourcePath: [String: ReplayEntry] = [:]
    private var erasInFlight: [ErasKey: InFlight<ListeningErasReport?>] = [:]
    private var replayInFlight: [String: InFlight<ReplayLoad>] = [:]
    private var nextLoadToken: UInt64 = 0
    private(set) var generation: UInt64 = 0

    var erasLoader: ErasLoader = { sourcePath, expectedRecordedMilliseconds in
        ListeningErasReport.load(
            beside: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds
        )
    }

    var replayLoader: ReplayLoader = { sourcePath in
        guard let archive = ReplayArchive.load(beside: sourcePath) else {
            return ReplayLoad(archive: nil, insights: [], insightsReadable: false)
        }
        let insightsReadable = ReplayArchive.insightsFileIsReadable(
            beside: sourcePath, matchingThrough: archive.through)
        let insights = insightsReadable ? archive.insights(beside: sourcePath) : []
        return ReplayLoad(archive: archive, insights: insights, insightsReadable: insightsReadable)
    }

    func cachedErasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        return erasByKey[ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)]
    }

    func cachedReplaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight])? {
        guard let sourcePath, let cached = replayBySourcePath[sourcePath] else { return nil }
        return (cached.archive, cached.insights)
    }
    func erasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        let key = ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
        if let cached = erasByKey[key] { return cached }
        guard let report = erasLoader(sourcePath, expectedRecordedMilliseconds) else { return nil }
        erasByKey[key] = report
        return report
    }

    func loadErasReport(sourcePath: String?, expectedRecordedMilliseconds: Int64?) async -> ListeningErasReport? {
        guard let sourcePath else { return nil }
        let key = ErasKey(sourcePath: sourcePath, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
        if let cached = erasByKey[key] { return cached }
        guard !Task.isCancelled else { return nil }
        let generation = self.generation
        let pending: InFlight<ListeningErasReport?>
        if let existing = erasInFlight[key], existing.generation == generation {
            pending = existing
        } else {
            let loader = erasLoader
            let task = Task.detached(priority: .utility) {
                loader(sourcePath, expectedRecordedMilliseconds)
            }
            nextLoadToken &+= 1
            pending = InFlight(generation: generation, token: nextLoadToken, task: task)
            erasInFlight[key] = pending
        }
        // Awaiting the shared task lets an interactive caller escalate its utility preload.
        let report = await pending.task.value
        if erasInFlight[key]?.token == pending.token { erasInFlight.removeValue(forKey: key) }
        guard generation == self.generation, !Task.isCancelled, let report else { return nil }
        if let cached = erasByKey[key] { return cached }
        erasByKey[key] = report
        return report
    }

    func replaySources(sourcePath: String?) -> (ReplayArchive?, [ListeningInsight]) {
        guard let sourcePath else { return (nil, []) }
        if let cached = replayBySourcePath[sourcePath] {
            return (cached.archive, cached.insights)
        }
        return storeReplayLoad(replayLoader(sourcePath), sourcePath: sourcePath)
    }

    func loadReplaySources(sourcePath: String?) async -> (ReplayArchive?, [ListeningInsight]) {
        guard let sourcePath else { return (nil, []) }
        if let cached = replayBySourcePath[sourcePath] {
            return (cached.archive, cached.insights)
        }
        guard !Task.isCancelled else { return (nil, []) }
        let generation = self.generation
        let pending: InFlight<ReplayLoad>
        if let existing = replayInFlight[sourcePath], existing.generation == generation {
            pending = existing
        } else {
            let loader = replayLoader
            let task = Task.detached(priority: .utility) { loader(sourcePath) }
            nextLoadToken &+= 1
            pending = InFlight(generation: generation, token: nextLoadToken, task: task)
            replayInFlight[sourcePath] = pending
        }
        let loaded = await pending.task.value
        if replayInFlight[sourcePath]?.token == pending.token {
            replayInFlight.removeValue(forKey: sourcePath)
        }
        guard generation == self.generation, !Task.isCancelled else { return (nil, []) }
        return storeReplayLoad(loaded, sourcePath: sourcePath)
    }

    private func storeReplayLoad(_ loaded: ReplayLoad, sourcePath: String)
        -> (ReplayArchive?, [ListeningInsight]) {
        if let cached = replayBySourcePath[sourcePath] {
            return (cached.archive, cached.insights)
        }
        guard let archive = loaded.archive else {
            replayBySourcePath.removeValue(forKey: sourcePath)
            return (nil, [])
        }
        guard loaded.insightsReadable else {
            // Failed insights reads are never cached or paired with older insights.
            replayBySourcePath.removeValue(forKey: sourcePath)
            return (archive, [])
        }
        replayBySourcePath[sourcePath] = ReplayEntry(archive: archive, insights: loaded.insights)
        return (archive, loaded.insights)
    }

    func invalidate() {
        generation &+= 1
        erasByKey.removeAll()
        replayBySourcePath.removeAll()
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
        erasByKey[ErasKey(sourcePath: sourcePath,
            expectedRecordedMilliseconds: expectedRecordedMilliseconds)] = report
    }

    func recordPreloadedReplay(
        _ archive: ReplayArchive?,
        insights: [ListeningInsight],
        sourcePath: String?,
        generation: UInt64,
        insightsReadable: Bool = true
    ) {
        guard generation == self.generation, let sourcePath, let archive, insightsReadable else { return }
        replayBySourcePath[sourcePath] = ReplayEntry(archive: archive, insights: insights)
    }
}
