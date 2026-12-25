import AppKit

struct HomeRankItem: Sendable, Equatable {
    let rank: Int
    let title: String
    let subtitle: String?
    let value: String
    let route: MusicRoute
    let song: SongRecord?
}

/// Song counts come from Daily Tracks. Monthly buckets cannot answer rolling-day queries.
enum HomeSongScope: Hashable, Sendable {
    case all
    case year(Int)
    case month(Int, Int)

    var prefix: String {
        switch self {
        case .all: return ""
        case .year(let year): return String(year)
        case .month(let year, let month): return String(format: "%04d-%02d", year, month)
        }
    }

    func ranked(_ archive: SongsArchive) -> [HomeRankItem] {
        let key = prefix
        var rows: [(record: SongRecord, count: Int)] = []
        for song in archive.songs {
            if Task.isCancelled { return [] }
            let count = key.isEmpty ? song.totalPlays : song.months.reduce(0) {
                $0 + ($1.month.hasPrefix(key) ? $1.plays : 0)
            }
            if count > 0 { rows.append((song, count)) }
        }
        rows.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.record.title != $1.record.title { return $0.record.title < $1.record.title }
            return $0.record.id < $1.record.id
        }
        return rows.prefix(100).enumerated().map { index, row in
            let (song, count) = row
            return HomeRankItem(rank: index + 1, title: song.title, subtitle: song.artist,
                         value: "\(FormatSupport.groupedInteger(count)) \(count == 1 ? "play" : "plays")",
                         route: .song(id: song.id, title: song.title, artist: song.artist), song: song)
        }
    }
}

@MainActor
final class HomeRankings: NSStackView, NSSearchFieldDelegate {
    enum ListKind { case songs, artists }
    private let columns = NSStackView()
    private let songs = HomeRankingColumn(title: "Top songs")
    private let artists = HomeRankingColumn(title: "Top artists")
    private lazy var songsWidth = songs.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private lazy var artistsWidth = artists.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private let caption = NSTextField(labelWithString: "")
    private let genre = NSButton(title: "", target: nil, action: nil)
    private let emptySearch = NSTextField(labelWithString: "No matches in these rankings.")
    private let search = NSSearchField()
    private let back = NSButton(title: "Show highlights", target: nil, action: nil)
    private let tools = NSStackView()
    private var songItems: [HomeRankItem] = []
    private var artistItems: [HomeRankItem] = []
    private var scope: HomeSongScope?
    private var scopeEnd = ""
    private var resolved = false
    private var archive: SongsArchive?
    private var task: Task<Void, Never>?
    private var covers: CoverLibrary?
    var onExpansionChange: (() -> Void)?
    private(set) var expanded: ListKind? { didSet { onExpansionChange?() } }
    var onOpen: ((MusicRoute) -> Void)?
    var onBreakdown: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        translatesAutoresizingMaskIntoConstraints = false
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 26
        columns.addArrangedSubview(songs)
        columns.addArrangedSubview(artists)
        // AppKit retains the previous axis constraints briefly during a stack transition.
        songsWidth.priority = .init(999)
        artistsWidth.priority = .init(999)
        songs.onSelect = { [weak self] in self?.onOpen?($0) }
        artists.onSelect = songs.onSelect
        songs.onSeeAll = { [weak self] in self?.expand(.songs) }
        artists.onSeeAll = { [weak self] in self?.expand(.artists) }
        back.target = self
        back.action = #selector(closeList)
        back.bezelStyle = .rounded
        search.delegate = self
        tools.addArrangedSubview(back)
        tools.addArrangedSubview(search)
        tools.isHidden = true
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = Theme.textSecondary
        caption.lineBreakMode = .byTruncatingTail
        genre.isBordered = false
        genre.font = FontSupport.system(size: 12.5, weight: .medium)
        genre.contentTintColor = Theme.textSecondary
        genre.imagePosition = .imageTrailing
        genre.imageHugsTitle = true
        genre.focusRingType = .exterior
        genre.alignment = .left
        genre.cell?.lineBreakMode = .byTruncatingTail
        genre.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        caption.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        genre.setButtonType(.pushOnPushOff)
        genre.target = self
        genre.action = #selector(toggleBreakdown)
        updateGenreDisclosureIcon()
        songs.setAccessibilityHelp("Song plays come from Daily Tracks.")
        artists.setAccessibilityHelp("Artist listening time comes from Play Activity.")
        setAccessibilityHelp("Top songs are ranked by plays from Daily Tracks. Top artists are ranked by listening time from Play Activity.")
        addFullWidth(tools)
        addFullWidth(columns)
        emptySearch.textColor = Theme.textSecondary
        emptySearch.isHidden = true
        addFullWidth(emptySearch)
        addFullWidth(caption)
        addArrangedSubview(genre)
        genre.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
        isHidden = true
    }

    private func updateGenreDisclosureIcon() {
        let symbol = genre.state == .on ? "chevron.down" : "chevron.right"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        genre.image = image?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        genre.contentTintColor = genre.state == .on ? Theme.textPrimary : Theme.textSecondary
        genre.setAccessibilityValue(genre.state == .on ? "Expanded" : "Collapsed")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let stacked = bounds.width > 0 && bounds.width < 580
        if stacked != (columns.orientation == .vertical) {
            if !stacked { updateColumnWidths(stacked: false) }
            columns.orientation = stacked ? .vertical : .horizontal
            columns.alignment = stacked ? .leading : .top
            columns.distribution = stacked ? .fill : .fillEqually
            if stacked { updateColumnWidths(stacked: true) }
        }
        super.layout()
    }

    private func updateColumnWidths(stacked: Bool) {
        songsWidth.isActive = stacked && !songs.isHidden
        artistsWidth.isActive = stacked && !artists.isHidden
    }

    func load(_ archive: SongsArchive?) {
        resolved = true
        self.archive = archive
        loadSongs()
    }

    private func loadSongs() {
        task?.cancel()
        songItems = []
        let sourceHelp = "Song plays come from Daily Tracks. Artist time comes from Play Activity."
        caption.toolTip = sourceHelp
        caption.setAccessibilityHelp(sourceHelp)
        guard let archive, let scope else {
            caption.stringValue = ""
            caption.isHidden = true
            let note = resolved ? "Song plays are unavailable for this export. \(sourceHelp)" : "Loading song history. \(sourceHelp)"
            songs.setAccessibilityHelp(note)
            return
        }
        caption.stringValue = ""
        caption.isHidden = true
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { scope.ranked(archive) }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.scope == scope else { return }
            songItems = result
            let date = CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through
            if result.isEmpty {
                caption.stringValue = "No songs in this period."
                caption.isHidden = false
            } else if archive.through < scopeEnd {
                caption.stringValue = "Through \(date)"
                caption.isHidden = false
            } else {
                caption.stringValue = ""
                caption.isHidden = true
            }
            songs.setAccessibilityHelp("Song plays through \(date). \(sourceHelp)")
            refresh()
        }
    }

    func configure(scope next: HomeSongScope?, snapshot: DashboardSnapshot,
                   catalog: ArtworkCatalogIndex?, covers: CoverLibrary?) {
        self.covers = covers
        isHidden = next == nil
        if next != scope || snapshot.endDateISO != scopeEnd {
            scopeEnd = snapshot.endDateISO
            scope = next
            expanded = nil
            search.stringValue = ""
            genre.state = .off
            updateGenreDisclosureIcon()
            loadSongs()
        }
        guard next != nil else { return }
        artistItems = snapshot.rankedArtists.lazy.filter { !$0.isUnknown }.prefix(100).map { artist in
            HomeRankItem(rank: artist.rank, title: artist.name, subtitle: nil,
                         value: FormatSupport.formatDuration(milliseconds: artist.milliseconds),
                         route: .artist(name: artist.name), song: catalog?.resolve(title: nil, artist: artist.name))
        }
        let top = snapshot.genreBreakdown.first { !$0.isUnknown && !$0.isOther }
        genre.title = top.map { "Leading genre · \($0.name)" } ?? "Listening breakdown"
        genre.setAccessibilityLabel(top.map { "Leading genre \($0.name), show breakdown" } ?? "Show listening breakdown")
        updateGenreDisclosureIcon()
        refresh()
    }

    var showsBreakdown: Bool { !isHidden && genre.state == .on }

    @objc private func toggleBreakdown() {
        updateGenreDisclosureIcon()
        onBreakdown?(showsBreakdown)
    }

    var expandedQuery: String { search.stringValue }

    func expand(_ kind: ListKind, query: String = "") {
        expanded = kind
        search.stringValue = query
        search.placeholderString = kind == .songs ? "Search top songs" : "Search top artists"
        refresh()
        window?.makeFirstResponder(search)
    }

    @discardableResult
    func collapseIfNeeded() -> Bool {
        guard !isHidden, expanded != nil else { return false }
        closeList()
        return true
    }

    @objc private func closeList() {
        expanded = nil
        search.stringValue = ""
        refresh()
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private func refresh() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ item: HomeRankItem) -> Bool {
            query.isEmpty || item.title.localizedCaseInsensitiveContains(query) ||
                item.subtitle?.localizedCaseInsensitiveContains(query) == true
        }
        tools.isHidden = expanded == nil
        emptySearch.isHidden = expanded == nil || query.isEmpty ||
            (expanded == .songs ? songItems : artistItems).contains(where: { matches($0) })
        songs.isHidden = expanded == .artists || (songItems.isEmpty && expanded == nil)
        artists.isHidden = expanded == .songs || (artistItems.isEmpty && expanded == nil)
        updateColumnWidths(stacked: columns.orientation == .vertical)
        if !songs.isHidden {
            songs.update(items: songItems.filter { matches($0) }, limit: expanded == nil ? 5 : 100, covers: covers)
        }
        if !artists.isHidden {
            artists.update(items: artistItems.filter { matches($0) }, limit: expanded == nil ? 5 : 100, covers: covers)
        }
    }
}
