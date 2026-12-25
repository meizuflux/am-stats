import Foundation

@MainActor
final class DashboardSectionLoader {
    private(set) var preloadedSongsData: SongExplorerPreparedData?
    private var preloadedStatisticsLoaded = false
    private var preloadedStatisticsArchive: StatisticsArchive?
    private var didLoadErasReport = false
    private var cachedErasReport: ListeningErasReport?
    private var didLoadReplaySources = false
    private var cachedReplayArchive: ReplayArchive?
    private var cachedReplayInsights: [ListeningInsight] = []
    private var didLoadDiscoveryArchive = false
    private var cachedDiscoveryArchive: DiscoveryArchive?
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

    func discoveryArchive(sourcePath: String?) -> DiscoveryArchive? {
        if !didLoadDiscoveryArchive {
            didLoadDiscoveryArchive = true
            cachedDiscoveryArchive = DiscoveryArchive.load(beside: sourcePath)
        }
        return cachedDiscoveryArchive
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
        insights: [ListeningInsight],
        discovery: DiscoveryArchive?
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
        if !didLoadDiscoveryArchive {
            didLoadDiscoveryArchive = true
            cachedDiscoveryArchive = discovery
        }
    }

    func recordPreloadedStatistics(_ stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        preloadedStatisticsArchive = stats
        preloadedStatisticsLoaded = true
        preloadedSongsData = songsData
    }
}
