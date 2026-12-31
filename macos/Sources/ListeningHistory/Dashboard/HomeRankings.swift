import AppKit

@MainActor
final class HomeRankings: NSStackView, NSSearchFieldDelegate {
    private let columns = NSStackView()
    private let songs = HomeRankingColumn(title: "Top songs", artworkStyle: .rounded(radius: 6))
    private let artists = HomeRankingColumn(title: "Top artists", artworkStyle: .circular)
    private lazy var songsWidth = songs.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private lazy var artistsWidth = artists.widthAnchor.constraint(equalTo: columns.widthAnchor)
    private let caption = NSTextField(labelWithString: "")
    private let bottomDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let emptySearch = NSTextField(labelWithString: "No matches in these rankings.")
    private let search = NSSearchField()
    private let resultCount = NSTextField(labelWithString: "")
    private let back = HomeLinkButton(title: "Show highlights", target: nil, action: nil)
    private let tools = NSStackView()
    private var songItems: [HomeRankItem] = []
    private var artistItems: [HomeRankItem] = []
    private var scope: HomeSongScope?
    private var scopeEnd = ""
    private var alwaysShow = false
    private var resolved = false
    private var archive: SongsArchive?
    private var databaseState: HomeDatabaseState?
    private var databaseLoading = false
    private var task: Task<Void, Never>?
    private var covers: CoverLibrary?
    private var lastSnapshot: DashboardSnapshot?
    var onExpansionChange: (() -> Void)?
    var onSeeAll: ((HomeRankingKind) -> Void)? {
        didSet {
            songs.onSeeAll = onSeeAll == nil ? nil : { [weak self] in self?.onSeeAll?(.songs) }
            artists.onSeeAll = onSeeAll == nil ? nil : { [weak self] in self?.onSeeAll?(.artists) }
        }
    }
    private(set) var expanded: HomeRankingKind? { didSet { onExpansionChange?() } }
    private var databaseHasMoreSongs = false
    private var databaseHasMoreArtists = false
    var songsMeasureSubtitleForTesting: String? { songs.subtitleForTesting }
    var artistsMeasureSubtitleForTesting: String? { artists.subtitleForTesting }
    var onOpen: ((MusicRoute) -> Void)? {
        didSet {
            let handler: ((MusicRoute) -> Void)? = onOpen.map { _ in
                { [weak self] route in self?.onOpen?(route) }
            }
            songs.onSelect = handler
            artists.onSelect = handler
        }
    }
    var recoveryActionTitle: String?
    var onRecoveryAction: (() -> Void)?

    func clearHover() {
        songs.clearHover()
        artists.clearHover()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false

        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = HomeLayout.rankingColumnGutter
        columns.addArrangedSubview(songs)
        columns.addArrangedSubview(artists)
        // AppKit retains the previous axis constraints briefly during a stack transition.
        songsWidth.priority = .init(999)
        artistsWidth.priority = .init(999)

        songs.onSelect = nil
        artists.onSelect = nil
        songs.onSeeAll = nil
        artists.onSeeAll = nil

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
        resultCount.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        resultCount.textColor = Theme.textTertiary
        resultCount.setContentHuggingPriority(.required, for: .horizontal)
        resultCount.setContentCompressionResistancePriority(.required, for: .horizontal)
        tools.orientation = .horizontal
        tools.alignment = .centerY
        tools.spacing = 12
        tools.addArrangedSubview(back)
        tools.addArrangedSubview(search)
        tools.addArrangedSubview(resultCount)
        tools.isHidden = true

        caption.font = FontSupport.system(size: 11, weight: .regular)
        caption.textColor = Theme.textTertiary
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.init(48), for: .horizontal)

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
        addFullWidth(bottomDivider)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let stacked = bounds.width > 0 && bounds.width < HomeLayout.rankingsStackThreshold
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
        if let state = databaseState {
            buildDatabaseItems(state)
            refresh()
        } else {
            loadSongs()
        }
    }

    func setDatabaseLoading(_ loading: Bool) {
        guard databaseLoading != loading else { return }
        databaseLoading = loading
        refresh()
    }

    /// Applies DuckDB-backed top five rankings for the current Home scope.
    /// Passing nil restores the existing SongsArchive / snapshot fallback.
    func applyDatabase(_ state: HomeDatabaseState?) {
        if databaseState == state { return }
        let hadDatabase = databaseState != nil
        databaseState = state
        if let state {
            databaseLoading = false
            task?.cancel()
            task = nil
            resolved = true
            buildDatabaseItems(state)
            let current = state.current
            let songUsesPlays = current.dailyTracksCoverage != .none && !current.playsCoverageIsSparse
            let songMeasure = songUsesPlays
                ? "Plays"
                : (current.activityCoverage != .none ? "Listening time" : "Unavailable")
            let songSubtitle = current.dailyTracksCoverage == .partial && songUsesPlays
                ? "\(songMeasure) · partial"
                : songMeasure
            let artistUsesTime = current.activityCoverage != .none
            let artistMeasure = artistUsesTime
                ? "Listening time"
                : (current.dailyTracksCoverage != .none ? "Plays" : "Unavailable")
            let artistSubtitle = current.activityCoverage == .partial && artistUsesTime
                ? "\(artistMeasure) · partial"
                : artistMeasure
            if current.playsCoverageIsSparse {
                caption.stringValue = "Daily Tracks plays cover only \(current.playsCoveredDayCount) of \(current.windowDayCount) days in this range; songs ranked by listening time."
                caption.isHidden = false
            } else if !songUsesPlays && current.activityCoverage != .none {
                caption.stringValue = "Daily Tracks plays are not covered in this range; songs ranked by recorded listening time."
                caption.isHidden = false
            } else {
                caption.stringValue = ""
                caption.isHidden = true
            }
            songs.setSubtitle(songSubtitle)
            artists.setSubtitle(artistSubtitle)
            let range = "\(state.request.startDate) – \(state.request.endDate)"
            let sourceHelp = "Top songs ranked by \(songSubtitle.lowercased()) and top artists ranked by \(artistSubtitle.lowercased()) from the private listening database for \(range). Song plays come only from Daily Tracks; listening time comes from Play Activity; unknown or partial coverage stays visible."
            songs.setAccessibilityHelp(sourceHelp)
            artists.setAccessibilityHelp(sourceHelp)
            caption.setAccessibilityHelp(sourceHelp)
            refresh()
        } else if hadDatabase {
            loadSongs()
        }
    }

    private func buildDatabaseItems(_ state: HomeDatabaseState) {
        let current = state.current
        let covers = self.covers

        let songUsesPlays = current.dailyTracksCoverage != .none && !current.playsCoverageIsSparse
        let previewSongs = songUsesPlays ? current.topSongs.filter { $0.plays != nil } : current.topSongs
        let songMetric: (ListeningRankItem) -> Double = { item in
            if let plays = item.plays { return Double(plays) }
            return Double(item.milliseconds ?? 0)
        }
        let topSongMetric = max(1, previewSongs.map(songMetric).max() ?? 1)
        songItems = previewSongs.enumerated().map { index, item in
            let value: String
            if let plays = item.plays {
                value = "\(FormatSupport.groupedInteger(Int(clamping: plays))) \(plays == 1 ? "play" : "plays")"
            } else if let ms = item.milliseconds {
                value = FormatSupport.formatDuration(milliseconds: ms)
            } else {
                value = "—"
            }
            let canonicalID = item.songKey ?? ListeningDatabase.canonicalSongKey(
                recordingID: item.recordingID,
                trackID: item.trackID
            )
            let route: MusicRoute = .song(
                recordingID: item.recordingID,
                trackID: item.trackID,
                id: canonicalID,
                title: item.title,
                artist: item.artist
            )
            return HomeRankItem(
                rank: index + 1,
                title: item.title,
                subtitle: item.artist,
                value: value,
                route: route,
                song: nil,
                shareRatio: songMetric(item) / topSongMetric
            )
        }

        let artistMetric: (ListeningRankItem) -> Double = { item in
            if let ms = item.milliseconds { return Double(ms) }
            return Double(item.plays ?? 0)
        }
        let topArtistMetric = max(1, current.topArtists.map(artistMetric).max() ?? 1)
        artistItems = current.topArtists.enumerated().map { index, item in
            let value: String
            if let ms = item.milliseconds {
                value = FormatSupport.formatDuration(milliseconds: ms)
            } else if let plays = item.plays {
                value = "\(FormatSupport.groupedInteger(Int(clamping: plays))) \(plays == 1 ? "play" : "plays")"
            } else {
                value = "—"
            }
            return HomeRankItem(
                rank: index + 1,
                title: item.title,
                subtitle: nil,
                value: value,
                route: .artist(id: item.artistID, name: item.title),
                song: nil,
                shareRatio: artistMetric(item) / topArtistMetric
            )
        }
        databaseHasMoreSongs = current.topSongs.count == 5 && (current.distinctSongs ?? Int.max) > 5
        databaseHasMoreArtists = current.topArtists.count == 5 && (current.distinctArtists ?? Int.max) > 5
        _ = covers
    }

    private func loadSongs() {
        task?.cancel()
        if databaseState != nil { return }
        songItems = []
        songs.setSubtitle("Plays")
        artists.setSubtitle("Listening time")
        databaseHasMoreSongs = false
        databaseHasMoreArtists = false
        let sourceHelp = "Song plays come from Daily Tracks. Artist time comes from Play Activity."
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
            guard !Task.isCancelled, let self, self.scope == scope, self.databaseState == nil else { return }
            songItems = result
            let date = archive.through.map { CivilDate.parseISO($0)?.monthDayYear ?? $0 } ?? "Activity only"
            songs.setSubtitle(nil)
            if result.isEmpty {
                caption.stringValue = "No songs in this period."
                caption.isHidden = false
            } else {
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
        lastSnapshot = snapshot
        isHidden = !alwaysShow && next == nil
        if next != scope || snapshot.endDateISO != scopeEnd {
            scopeEnd = snapshot.endDateISO
            scope = next
            databaseState = nil
            expanded = nil
            search.stringValue = ""
            loadSongs()
        }
        guard alwaysShow || next != nil else { return }
        if databaseState == nil {
            songs.setSubtitle("Plays")
            artists.setSubtitle("Listening time")
            let rankedArtists = snapshot.rankedArtists.filter { !$0.isUnknown }
            let topArtistMs = max(1, rankedArtists.first?.milliseconds ?? 1)
            artistItems = rankedArtists.prefix(100).map { artist in
                HomeRankItem(
                    rank: artist.rank,
                    title: artist.name,
                    subtitle: nil,
                    value: FormatSupport.formatDuration(milliseconds: artist.milliseconds),
                    route: .artist(id: nil, name: artist.name),
                    song: catalog?.resolve(title: nil, artist: artist.name),
                    shareRatio: Double(artist.milliseconds) / Double(topArtistMs)
                )
            }
        }
        refresh()
    }

    var expandedQuery: String { search.stringValue }

    func expand(_ kind: HomeRankingKind, query: String = "") {
        expanded = kind
        search.stringValue = query
        search.placeholderString = kind == .songs ? "Search top songs" : "Search top artists"
        refresh()
        layoutSubtreeIfNeeded()
        if let scrollView = enclosingScrollView {
            let targetY = convert(NSPoint.zero, to: scrollView.documentView).y - 12
            let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(maxY, targetY))))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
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
            if let databaseState {
                let current = databaseState.current
                if current.activityCoverage == .none && current.dailyTracksCoverage == .none {
                    return "No listening coverage for this range."
                }
                if current.topSongs.isEmpty {
                    return current.dailyTracksCoverage == .none && current.activityCoverage != .none
                        ? "No recorded time in this period."
                        : "No songs recorded in this period."
                }
                return nil
            }
            if scope == nil { return "Song counts are available for All Time, years, and months (unfiltered)." }
            if !resolved { return "Loading song plays…" }
            if archive == nil { return "Song plays aren’t included in this snapshot." }
            return "No songs recorded in this period."
        }()
        let artistEmptyMessage: String? = {
            if let databaseState {
                let current = databaseState.current
                if current.activityCoverage == .none && current.dailyTracksCoverage == .none {
                    return "No listening coverage for this range."
                }
                return "No artists recorded in this period."
            }
            return "No artists recorded in this period."
        }()
        let isExpanded = expanded != nil
        func displayItems(_ source: [HomeRankItem]) -> [HomeRankItem] {
            source.filter { matches($0) }
        }
        if isExpanded {
            let total = (expanded == .songs ? songItems : artistItems).count
            let shown = displayItems(expanded == .songs ? songItems : artistItems).count
            resultCount.stringValue = query.isEmpty ? "\(total)" : "\(shown) of \(total)"
        }
        let recoveryTitle = scope == nil ? recoveryActionTitle : nil
        let recoveryHandler = scope == nil ? onRecoveryAction : nil
        let showSongLoading = databaseState == nil && (databaseLoading || (scope != nil && !resolved))
        let showArtistLoading = databaseState == nil && databaseLoading
        if !songs.isHidden {
            songs.update(
                items: displayItems(songItems),
                limit: isExpanded ? 100 : 5,
                covers: covers,
                emptyMessage: isExpanded ? nil : songEmptyMessage,
                emptyActionTitle: isExpanded ? nil : recoveryTitle,
                onEmptyAction: isExpanded ? nil : recoveryHandler,
                loading: showSongLoading,
                hasMore: isExpanded ? false : (databaseState != nil && databaseHasMoreSongs)
            )
        }
        if !artists.isHidden {
            artists.update(
                items: displayItems(artistItems),
                limit: isExpanded ? 100 : 5,
                covers: covers,
                emptyMessage: isExpanded ? nil : artistEmptyMessage,
                loading: showArtistLoading,
                hasMore: isExpanded ? false : (databaseState != nil && databaseHasMoreArtists)
            )
        }
    }
}
