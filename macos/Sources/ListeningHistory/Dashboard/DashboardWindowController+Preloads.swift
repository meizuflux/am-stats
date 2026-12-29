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
            if catalog != nil { render(store.snapshot) }
        case .archiveSongCount(let count):
            navigation.updateArchiveSongCount(count)
        case .topography(let archive):
            applyTopography(archive)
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
        case .statistics(let stats, let data):
            homeStatsArchive = stats
            updateHomeMetrics(for: store.snapshot, scope: currentHomeSongScope(for: store.snapshot))
            sectionLoader.recordPreloadedSongsData(data)
        case .library(let insights):
            homeLibraryInsights = insights
            hasLoadedHomeLibrary = true
            homePlaylistsView.update(insights: insights, covers: covers, resolved: true)
        }
    }

    func applyTopography(_ archive: TopographyArchive?) {
        homeChartsPair.topographyArchive = archive
        let database = currentHomeDatabaseState(for: store.snapshot)
        homeChartsPair.update(
            snapshot: store.snapshot,
            period: effectiveHomePeriod(for: store.snapshot),
            selectedDayISO: selectedDayISO,
            database: database,
            loading: currentSection == .overview && database == nil && homeDatabaseCoordinator.isLoading
        )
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
