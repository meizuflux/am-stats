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
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath),
              let rows = try? ListeningDatabase.withReadOnlySession(at: url, { try $0.unattributedSummary() }) else {
            return nil
        }
        var nonCatalog: Int64 = 0
        var radio: Int64 = 0
        var unidentified: Int64 = 0
        var ambiguous: Int64 = 0
        var other: Int64 = 0
        for row in rows {
            let reason = row.matchReason?.lowercased() ?? ""
            let itemType = row.itemType?.lowercased() ?? ""
            if itemType.contains("radio") || itemType.contains("stream") || reason.contains("radio") {
                radio = SafeMath.saturatingAdd(radio, row.milliseconds)
            } else if reason.contains("conflict") || reason.contains("ambiguous") {
                ambiguous = SafeMath.saturatingAdd(ambiguous, row.milliseconds)
            } else if reason.contains("no_identity") || reason.contains("missing") || reason.contains("unidentified") {
                unidentified = SafeMath.saturatingAdd(unidentified, row.milliseconds)
            } else if reason.contains("unmatched") || reason.contains("non_catalog") || reason.contains("not_in_library") {
                nonCatalog = SafeMath.saturatingAdd(nonCatalog, row.milliseconds)
            } else {
                other = SafeMath.saturatingAdd(other, row.milliseconds)
            }
        }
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

    var isLoadingArtistsForTesting: Bool { artistsLoadTask != nil }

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
