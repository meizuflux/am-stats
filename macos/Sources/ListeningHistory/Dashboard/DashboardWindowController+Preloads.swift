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
        scheduleMusicDetailPreload()
    }

    /// Warms the song/artist panel index once the Overview queries have settled,
    /// so startup and the first Overview render are not slowed by it. Re-runs
    /// whenever settings change, because the data scope is part of the cache key.
    func scheduleMusicDetailPreload() {
        guard !usesSynchronousStatisticsCapture, store.loadError == nil,
              let path = store.sourcePath, ListeningDatabaseLocation.acceptsSourcePath(path) else { return }
        musicDetailPreloadGate?.cancel()
        musicDetailPreloadGate = Task { @MainActor [weak self] in
            // Wait (bounded) for the Overview database load, then a short grace.
            var waited = 0
            while let self, self.homeDatabaseCoordinator.isLoading, waited < 150 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            guard !Task.isCancelled, let self else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self.startMusicDetailPreload()
        }
        if musicDetailSettingsObserver == nil {
            musicDetailSettingsObserver = NotificationCenter.default.addObserver(
                forName: .appSettingsDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleMusicDetailPreload() }
            }
        }
    }

    func startMusicDetailPreload() {
        musicDetailCoordinator.preloadIndex()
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
