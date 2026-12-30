import AppKit

extension DashboardWindowController {
    func startBackgroundPreloads() {
        if let path = store.sourcePath, ListeningDatabaseLocation.acceptsSourcePath(path),
           covers?.canFetchRemotely == true {
            scheduleTier1ArtworkPrefetch()
        }
        preloads.start(beside: store.sourcePath) { [weak self] update in
            self?.applyPreload(update)
        }
    }

    private func applyPreload(_ update: DashboardPreloadCoordinator.Update) {
        switch update {
        case .catalog(let catalog):
            artworkCatalog = catalog
            guard catalog != nil else { return }
            let s = store.snapshot
            let scope = currentHomeSongScope(for: s, effectivePeriod: effectiveHomePeriod(for: s))
            homeRankings.configure(
                scope: scope,
                snapshot: s,
                catalog: artworkCatalog,
                covers: covers,
                alwaysShow: true
            )
        case .archiveSongCount(let count):
            navigation.updateArchiveSongCount(count)
        case .rankings(let archive):
            homeRankings.load(archive)
            if homeSongsArchive == nil {
                homeSongsArchive = archive
                updateHomeMetrics(for: store.snapshot, scope: currentHomeSongScope(for: store.snapshot))
            }
        case .songs(let data):
            homeSongsArchive = data?.archive
            homeSongScopeIndex = data.map { HomeMetricsBuilder.buildSongScopeIndex(from: $0.archive) } ?? [:]
            navigation.updateArchiveSongCount(homeSongScopeIndex[.all]?.uniqueSongs)
            homeRankings.load(data?.archive)
            updateHomeMetrics(for: store.snapshot, scope: currentHomeSongScope(for: store.snapshot))
            if let explorer = songsView?.explorer, let data, explorer.archive == nil {
                explorer.applyPrepared(data)
            }
        case .library(let insights):
            homeLibraryInsights = insights
            hasLoadedHomeLibrary = true
            homePlaylistsView.update(insights: insights, covers: covers, resolved: true)
        }
    }

    func scheduleTier1ArtworkPrefetch() {
        guard let covers, let path = store.sourcePath else { return }
        ArtworkPrefetchCoordinator.shared.scheduleTier1(
            beside: path,
            covers: covers,
            landingYear: ListeningPeriod.latestListeningYear(in: store)?.startYear
        )
    }

    func scheduleTier2ArtworkPrefetch() {
        guard let covers, let path = store.sourcePath else { return }
        ArtworkPrefetchCoordinator.shared.scheduleTier2(
            beside: path,
            covers: covers,
            landingYear: ListeningPeriod.latestListeningYear(in: store)?.startYear
        )
    }
}
