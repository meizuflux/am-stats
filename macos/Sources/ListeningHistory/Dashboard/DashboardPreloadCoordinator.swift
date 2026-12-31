import Foundation

@MainActor
final class DashboardPreloadCoordinator {
    enum Update {
        case catalog(ArtworkCatalogIndex?)
        case archiveSongCount(Int?)
        case rankings(SongsArchive)
        case songs(SongExplorerPreparedData?)
        case library(LibraryInsights?)
    }

    private var background: Task<Void, Never>?
    private var catalog: Task<Void, Never>?

    deinit {
        background?.cancel()
        catalog?.cancel()
    }

    func cancelBackgroundLoad() {
        background?.cancel()
        background = nil
    }

    /// Test seam: awaits the preload tasks started by `start(beside:apply:)`.
    func start(beside path: String?, apply: @escaping @MainActor (Update) -> Void) {
        cancelBackgroundLoad()
        catalog?.cancel()
        catalog = Task {
            let index = await ArtworkCatalogIndex.load(beside: path)
            guard !Task.isCancelled else { return }
            apply(.catalog(index))
        }
        let databaseURL = ListeningDatabaseLocation.url(beside: path)
        guard let path, ListeningDatabaseLocation.acceptsSourcePath(path) else { return }
        background = Task {
            // DuckDB reads Home directly and loads Songs on demand.
            if let databaseURL {
                let songCount = await Task.detached(priority: .utility) {
                    try? ListeningDatabase.allTimeDistinctSongs(at: databaseURL)
                }.value
                guard !Task.isCancelled else { return }
                apply(.archiveSongCount(songCount))
            } else {
                async let songs = SongsArchive.loadPrepared(beside: path)
                // Show rankings without waiting for the full search index.
                let archive = await Task.detached(priority: .userInitiated) {
                    SongsArchive.load(beside: path)
                }.value
                guard !Task.isCancelled else { return }
                if let archive { apply(.rankings(archive)) }
                let prepared: SongExplorerPreparedData?
                if case .loaded(let data) = await songs {
                    prepared = data
                } else {
                    prepared = nil
                }
                guard !Task.isCancelled else { return }
                apply(.songs(prepared))
            }
            let insights = await Task.detached(priority: .utility) { () -> LibraryInsights? in
                guard case .loaded(let insights) = LibraryInsights.loadResult(beside: path) else { return nil }
                return insights
            }.value
            guard !Task.isCancelled else { return }
            apply(.library(insights))
        }
    }
}
