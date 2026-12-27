import Foundation

@MainActor
final class DashboardSectionLoader {
    private(set) var preloadedSongsData: SongExplorerPreparedData?
    private var unassignedBreakdownLoaded = false
    private var unassignedBreakdownSummary: String?

    func resetPreloadedData() {
        preloadedSongsData = nil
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

    func recordPreloadedSongsData(_ songsData: SongExplorerPreparedData?) {
        preloadedSongsData = songsData
    }

    private var artistsLoadTask: Task<Void, Never>?
    private var albumsLoadTask: Task<Void, Never>?
    private var artistsLoadGeneration = 0
    private var albumsLoadGeneration = 0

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
            view?.store.setItems(preview)
            guard case .loaded(let index) = await result else {
                guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
                view?.store.previewOnly = true
                self?.artistsLoadTask = nil
                return
            }
            let entries = await Task.detached(priority: .userInitiated) { index.artistBrowseEntries }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            self?.artistsLoadTask = nil
            view?.configure(index: index, artists: entries)
        }
    }

    func loadAlbums(into view: AlbumsBrowseView, store: DashboardStore) {
        albumsLoadTask?.cancel()
        albumsLoadGeneration &+= 1
        let generation = albumsLoadGeneration
        let path = store.sourcePath
        albumsLoadTask = Task { [weak self, weak view] in
            let result = await MusicDetailIndexCache.shared.load(store: store, beside: path)
            guard !Task.isCancelled, self?.albumsLoadGeneration == generation else { return }
            self?.albumsLoadTask = nil
            guard case .loaded(let index) = result else { return }
            view?.configure(index: index)
        }
    }
}
