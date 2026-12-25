import AppKit

struct HomeRankItem: Sendable, Equatable {
    let rank: Int
    let title: String
    let subtitle: String?
    let value: String
    let route: MusicRoute
    let song: SongRecord?
    let shareRatio: Double

    init(
        rank: Int,
        title: String,
        subtitle: String?,
        value: String,
        route: MusicRoute,
        song: SongRecord?,
        shareRatio: Double = 0
    ) {
        self.rank = rank
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.route = route
        self.song = song
        self.shareRatio = shareRatio
    }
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
        let topCount = max(1, rows.first?.count ?? 1)
        return rows.prefix(100).enumerated().map { index, row in
            let (song, count) = row
            return HomeRankItem(
                rank: index + 1,
                title: song.title,
                subtitle: song.artist,
                value: "\(FormatSupport.groupedInteger(count)) \(count == 1 ? "play" : "plays")",
                route: .song(id: song.id, title: song.title, artist: song.artist),
                song: song,
                shareRatio: Double(count) / Double(topCount)
            )
        }
    }
}

@MainActor
final class HomeRankings: NSStackView, NSSearchFieldDelegate {
    enum ListKind { case songs, artists }
    private let columns = NSStackView()
    private let songs = HomeRankingColumn(title: "Top songs", artworkStyle: .rounded(radius: 6))
    private let artists = HomeRankingColumn(title: "Top artists", artworkStyle: .circular)
    private lazy var songsWidth = songs.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private lazy var artistsWidth = artists.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private let caption = NSTextField(labelWithString: "")
    private let genreDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let genresRow = NSView()
    private let genresItemsStack = NSStackView()
    private let genresHeaderLabel = NSTextField(labelWithString: "TOP GENRES")
    private let genre = HomeLinkButton(title: "Breakdown", target: nil, action: nil)
    private let emptySearch = NSTextField(labelWithString: "No matches in these rankings.")
    private let search = NSSearchField()
    private let back = HomeLinkButton(title: "Show highlights", target: nil, action: nil)
    private let tools = NSStackView()
    private var songItems: [HomeRankItem] = []
    private var artistItems: [HomeRankItem] = []
    private var currentGenres: [GenreStat] = []
    private var scope: HomeSongScope?
    private var scopeEnd = ""
    private var alwaysShow = false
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
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false

        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 48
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
        back.isBordered = false
        back.font = FontSupport.system(size: 12.5, weight: .medium)
        back.contentTintColor = Theme.raspberryDeep
        back.imagePosition = .imageLeading
        back.imageHugsTitle = true
        back.focusRingType = .exterior
        if let chevron = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold)) {
            chevron.isTemplate = true
            back.image = chevron
        }
        back.setAccessibilityLabel("Back to highlights")
        back.setContentHuggingPriority(.required, for: .horizontal)
        back.setContentCompressionResistancePriority(.required, for: .horizontal)
        search.delegate = self
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.spacing = 12
        tools.addArrangedSubview(back)
        tools.addArrangedSubview(search)
        tools.isHidden = true

        caption.font = FontSupport.system(size: 11, weight: .regular)
        caption.textColor = Theme.textTertiary
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.init(48), for: .horizontal)

        // Slim top genres summary row + Breakdown action
        genresHeaderLabel.attributedStringValue = NSAttributedString(
            string: "TOP GENRES",
            attributes: [
                .font: FontSupport.system(size: 10, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 0.7
            ]
        )
        genresHeaderLabel.setContentHuggingPriority(.required, for: .horizontal)
        genresHeaderLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        genresItemsStack.orientation = .horizontal
        genresItemsStack.alignment = .centerY
        genresItemsStack.spacing = 16
        genresItemsStack.clipsToBounds = true
        genresItemsStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        genresItemsStack.translatesAutoresizingMaskIntoConstraints = false

        genre.isBordered = false
        genre.font = FontSupport.system(size: 12, weight: .medium)
        genre.contentTintColor = Theme.raspberryDeep
        genre.imagePosition = .imageTrailing
        genre.imageHugsTitle = true
        genre.focusRingType = .exterior
        genre.alignment = .right
        genre.setButtonType(.pushOnPushOff)
        genre.target = self
        genre.action = #selector(toggleBreakdown)
        genre.setContentHuggingPriority(.required, for: .horizontal)
        genre.setContentCompressionResistancePriority(.required, for: .horizontal)
        genre.translatesAutoresizingMaskIntoConstraints = false
        updateGenreDisclosureIcon()

        genresHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        genresRow.translatesAutoresizingMaskIntoConstraints = false
        genresRow.addSubview(genresHeaderLabel)
        genresRow.addSubview(genresItemsStack)
        genresRow.addSubview(genre)
        NSLayoutConstraint.activate([
            genresRow.heightAnchor.constraint(equalToConstant: 28),
            genresHeaderLabel.leadingAnchor.constraint(equalTo: genresRow.leadingAnchor),
            genresHeaderLabel.centerYAnchor.constraint(equalTo: genresRow.centerYAnchor),

            genresItemsStack.leadingAnchor.constraint(equalTo: genresHeaderLabel.trailingAnchor, constant: 14),
            genresItemsStack.centerYAnchor.constraint(equalTo: genresRow.centerYAnchor),
            genresItemsStack.trailingAnchor.constraint(lessThanOrEqualTo: genre.leadingAnchor, constant: -14),

            genre.trailingAnchor.constraint(equalTo: genresRow.trailingAnchor),
            genre.centerYAnchor.constraint(equalTo: genresRow.centerYAnchor)
        ])

        songs.setAccessibilityHelp("Song plays come from Daily Tracks.")
        artists.setAccessibilityHelp("Artist listening time comes from Play Activity.")
        setAccessibilityHelp("Top songs are ranked by plays from Daily Tracks. Top artists are ranked by listening time from Play Activity.")

        addFullWidth(tools)
        addFullWidth(columns)
        emptySearch.textColor = Theme.textSecondary
        emptySearch.isHidden = true
        addFullWidth(emptySearch)
        addFullWidth(caption)
        setCustomSpacing(4, after: caption)
        addFullWidth(genreDivider)
        setCustomSpacing(4, after: genreDivider)
        addFullWidth(genresRow)
        isHidden = true
    }

    private func updateGenreDisclosureIcon() {
        let expandedBreakdown = genre.state == .on
        genresItemsStack.isHidden = expandedBreakdown
        genre.title = expandedBreakdown ? "Hide breakdown" : "Breakdown"
        let symbol = expandedBreakdown ? "chevron.down" : "chevron.right"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        genre.image = image?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        genre.contentTintColor = expandedBreakdown ? Theme.textPrimary : Theme.raspberryDeep
        genre.setAccessibilityLabel(expandedBreakdown ? "Hide genre breakdown" : "Show genre breakdown")
        genre.setAccessibilityValue(expandedBreakdown ? "Expanded" : "Collapsed")
    }

    private func rebuildGenreChips(_ genres: [GenreStat]) {
        let top = Array(genres.filter { !$0.isUnknown && !$0.isOther }.prefix(4))
        guard top != currentGenres else { return }
        currentGenres = top
        for view in genresItemsStack.arrangedSubviews {
            genresItemsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if top.isEmpty {
            let none = NSTextField(labelWithString: "No genre breakdown")
            none.font = FontSupport.system(size: 11.5, weight: .regular)
            none.textColor = Theme.textTertiary
            genresItemsStack.addArrangedSubview(none)
            return
        }
        for item in top {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.layer?.backgroundColor = resolvedCGColor(Theme.genreColor(forKey: item.key, name: item.name))
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true

            let label = NSTextField(labelWithString: "\(item.name) \(FormatSupport.formatWholePercent(item.share))")
            label.font = FontSupport.system(size: 12, weight: .medium)
            label.textColor = Theme.textSecondary
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let pair = NSStackView(views: [dot, label])
            pair.orientation = .horizontal
            pair.alignment = .centerY
            pair.spacing = 6
            pair.setAccessibilityElement(true)
            pair.setAccessibilityRole(.staticText)
            pair.setAccessibilityLabel("\(item.name), \(FormatSupport.formatWholePercent(item.share))")
            genresItemsStack.addArrangedSubview(pair)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let stacked = bounds.width > 0 && bounds.width < 600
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
            songs.setSubtitle(nil)
            caption.stringValue = ""
            caption.isHidden = true
            let note: String
            if scope == nil {
                note = "Song counts are available for All Time, years, and months. \(sourceHelp)"
            } else {
                note = resolved ? "Song plays are unavailable for this export. \(sourceHelp)" : "Loading song history. \(sourceHelp)"
            }
            songs.setAccessibilityHelp(note)
            refresh()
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
                songs.setSubtitle(nil)
                caption.stringValue = "No songs in this period."
                caption.isHidden = false
            } else if archive.through < scopeEnd {
                songs.setSubtitle("Through \(CivilDate.parseISO(archive.through)?.shortMonthDay ?? date)")
                caption.stringValue = ""
                caption.isHidden = true
            } else {
                songs.setSubtitle(nil)
                caption.stringValue = ""
                caption.isHidden = true
            }
            songs.setAccessibilityHelp("Song plays through \(date). \(sourceHelp)")
            refresh()
        }
    }

    func configure(
        scope next: HomeSongScope?,
        snapshot: DashboardSnapshot,
        catalog: ArtworkCatalogIndex?,
        covers: CoverLibrary?,
        alwaysShow: Bool = false
    ) {
        self.covers = covers
        self.alwaysShow = alwaysShow
        isHidden = !alwaysShow && next == nil
        if next != scope || snapshot.endDateISO != scopeEnd {
            scopeEnd = snapshot.endDateISO
            scope = next
            expanded = nil
            search.stringValue = ""
            genre.state = .off
            updateGenreDisclosureIcon()
            loadSongs()
        }
        guard alwaysShow || next != nil else { return }
        let rankedArtists = snapshot.rankedArtists.filter { !$0.isUnknown }
        let topArtistMs = max(1, rankedArtists.first?.milliseconds ?? 1)
        artistItems = rankedArtists.prefix(100).map { artist in
            HomeRankItem(
                rank: artist.rank,
                title: artist.name,
                subtitle: nil,
                value: FormatSupport.formatDuration(milliseconds: artist.milliseconds),
                route: .artist(name: artist.name),
                song: catalog?.resolve(title: nil, artist: artist.name),
                shareRatio: Double(artist.milliseconds) / Double(topArtistMs)
            )
        }
        rebuildGenreChips(snapshot.genreBreakdown)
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

        let showSongsColumn = expanded == .songs || (expanded == nil && (alwaysShow || !songItems.isEmpty))
        let showArtistsColumn = expanded == .artists || (expanded == nil && (alwaysShow || !artistItems.isEmpty))
        songs.isHidden = !showSongsColumn
        artists.isHidden = !showArtistsColumn
        updateColumnWidths(stacked: columns.orientation == .vertical)

        let songEmptyMessage: String? = {
            if scope == nil { return "Song counts are available for All Time, years, and months (unfiltered)." }
            if !resolved { return "Loading song plays…" }
            if archive == nil { return "Song plays aren’t included in this snapshot." }
            return "No songs recorded in this period."
        }()
        let isExpanded = expanded != nil
        func displayItems(_ source: [HomeRankItem]) -> [HomeRankItem] {
            let filtered = source.filter { matches($0) }
            guard isExpanded else { return filtered }
            return filtered.map {
                HomeRankItem(
                    rank: $0.rank,
                    title: $0.title,
                    subtitle: $0.subtitle,
                    value: $0.value,
                    route: $0.route,
                    song: $0.song,
                    shareRatio: 0
                )
            }
        }
        if !songs.isHidden {
            songs.update(
                items: displayItems(songItems),
                limit: isExpanded ? 100 : 5,
                covers: covers,
                emptyMessage: isExpanded ? nil : songEmptyMessage
            )
        }
        if !artists.isHidden {
            artists.update(
                items: displayItems(artistItems),
                limit: isExpanded ? 100 : 5,
                covers: covers,
                emptyMessage: isExpanded ? nil : "No artists recorded in this period."
            )
        }
    }
}
