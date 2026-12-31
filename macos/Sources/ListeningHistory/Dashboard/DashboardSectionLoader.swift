import Foundation

@MainActor
final class DashboardSectionLoader {
    private(set) var preloadedSongsData: SongExplorerPreparedData?

    func resetPreloadedData() {
        preloadedSongsData = nil
    }

    private var artistsLoadTask: Task<Void, Never>?
    private var albumsLoadTask: Task<Void, Never>?
    private var artistsLoadGeneration = 0
    private var albumsLoadGeneration = 0

    var isLoadingArtistsForTesting: Bool { artistsLoadTask != nil }
    var isLoadingAlbumsForTesting: Bool { albumsLoadTask != nil }

    deinit {
        artistsLoadTask?.cancel()
        albumsLoadTask?.cancel()
    }

    func loadArtists(into view: ArtistsBrowseView, store: DashboardStore) {
        artistsLoadTask?.cancel()
        artistsLoadGeneration &+= 1
        let generation = artistsLoadGeneration
        let path = store.sourcePath
        artistsLoadTask = Task { [weak self, weak view] in
            async let result = MusicDetailIndexCache.shared.load(store: store, beside: path)
            let preview = await Task.detached(priority: .userInitiated) {
                MusicArtistBrowseEntry.preview(from: store)
            }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            view?.applyOrdinaryPreview(preview)
            guard case .loaded(let index) = await result else {
                guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
                view?.markOrdinaryPreviewOnly()
                self?.artistsLoadTask = nil
                return
            }
            let entries = await Task.detached(priority: .userInitiated) { index.artistBrowseEntries }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            self?.artistsLoadTask = nil
            view?.configure(index: index, artists: entries)
        }
    }

    func loadAlbums(
        into view: AlbumsBrowseView,
        store: DashboardStore,
        indexLoader: @escaping @Sendable (DashboardStore, String?) async -> MusicDetailLoadResult = { store, path in
            await MusicDetailIndexCache.shared.load(store: store, beside: path)
        }
    ) {
        albumsLoadTask?.cancel()
        albumsLoadGeneration &+= 1
        let generation = albumsLoadGeneration
        let path = store.sourcePath
        albumsLoadTask = Task { [weak self, weak view] in
            let result = await indexLoader(store, path)
            guard !Task.isCancelled, self?.albumsLoadGeneration == generation else { return }
            self?.albumsLoadTask = nil
            switch result {
            case .loaded(let index):
                view?.configure(index: index)
            case .failed:
                // No album preview exists without the index (album titles
                // come only from day detail), so surface the failure
                // explicitly instead of leaving Albums blank.
                view?.markOrdinaryLoadFailed()
            case .stale, .cancelled:
                break
            }
        }
    }
}
