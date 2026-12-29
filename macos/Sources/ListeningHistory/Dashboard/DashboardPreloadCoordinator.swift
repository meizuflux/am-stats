import Foundation

/// Test seam for the full Songs Explorer index preload. Production always
/// forwards directly to `SongsArchive.loadPrepared`.
enum HomeBackgroundPreloadHooks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var preparedSongsLoader:
        (@Sendable (String) async -> SongExplorerLoadResult)?

    static func setPreparedSongsLoader(
        _ loader: (@Sendable (String) async -> SongExplorerLoadResult)?
    ) {
        lock.withLock { preparedSongsLoader = loader }
    }

    static func loadPreparedSongs(beside path: String) async -> SongExplorerLoadResult {
        let loader = lock.withLock { preparedSongsLoader }
        if let loader { return await loader(path) }
        return await SongsArchive.loadPrepared(beside: path)
    }
}

@MainActor
final class DashboardPreloadCoordinator {
    enum Update {
        case catalog(ArtworkCatalogIndex?)
        case archiveSongCount(Int?)
        case topography(TopographyArchive?)
        case rankings(SongsArchive)
        case songs(SongExplorerPreparedData?)
        case statistics(StatisticsArchive?, SongExplorerPreparedData?)
        case library(LibraryInsights?)
    }

    private var background: Task<Void, Never>?
    private var catalog: Task<Void, Never>?
    private var topography: Task<Void, Never>?

    deinit {
        background?.cancel()
        catalog?.cancel()
        topography?.cancel()
    }

    func cancelBackgroundLoad() {
        background?.cancel()
        background = nil
    }

    /// Test seam: awaits the preload tasks started by `start(beside:apply:)`.
    func waitForCompletion() async {
        let tasks = [background, catalog, topography].compactMap { $0 }
        for task in tasks {
            _ = await task.value
        }
    }

    func start(beside path: String?, apply: @escaping @MainActor (Update) -> Void) {
        cancelBackgroundLoad()
        catalog?.cancel()
        topography?.cancel()
        catalog = Task {
            let index = await ArtworkCatalogIndex.load(beside: path)
            guard !Task.isCancelled else { return }
            apply(.catalog(index))
        }
        let databaseURL = ListeningDatabaseLocation.url(beside: path)
        let hasDatabase = databaseURL != nil
        if !hasDatabase {
            topography = Task.detached(priority: .utility) {
                let archive = TopographyArchive.load(beside: path)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    apply(.topography(archive))
                }
            }
        }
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
                async let stats = StatisticsArchive.loadPrepared(beside: path)
                async let songs = HomeBackgroundPreloadHooks.loadPreparedSongs(beside: path)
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
                let statistics = await stats
                guard !Task.isCancelled else { return }
                apply(.statistics(statistics, prepared))
            }
            let insights = await Task.detached(priority: .utility) {
                LibraryInsights.load(beside: path)
            }.value
            guard !Task.isCancelled else { return }
            apply(.library(insights))
        }
    }
}
