import AppKit
import QuartzCore

extension MusicDetailView {
    // MARK: Artist page

    func renderArtist(_ page: MusicArtistPage) {
        setEyebrow("Artists")
        titleLabel.stringValue = page.name
        titleLabel.toolTip = page.name
        let activity = page.dashboardStatus == .available ? page.playActivity : nil
        let songs = page.songsStatus == .available ? page.songs : []
        let albums = page.daysStatus == .available ? page.albums : []
        subtitleLabel.stringValue = [
            page.songsStatus == .available ? "\(songs.count) \(songs.count == 1 ? "song" : "songs")" : nil,
            page.daysStatus == .available ? "\(albums.count) \(albums.count == 1 ? "album" : "albums")" : nil
        ].compactMap { $0 }.joined(separator: " · ")

        // Representative artwork preference: most-played resolved song, then an
        // observed album cover, then placeholder. Never used for identity.
        cover.cornerStyle = .circular
        if let representative = page.songs.first {
            let artistName = representative.artist ?? page.name
            cover.display(using: covers, id: representative.id, title: representative.title, artist: artistName)
            cover.toolTip = "Representative song cover: \(representative.title) · \(artistName)"
            cover.accessibilityText = "Representative song cover for \(representative.title) by \(artistName)"
        } else if let album = page.albums.first {
            let artistName = album.artist ?? page.name
            cover.display(using: covers, artist: album.artist, album: album.title)
            cover.toolTip = "Representative album cover: \(album.title) · \(artistName)"
            cover.accessibilityText = "Representative album cover for \(album.title) by \(artistName)"
        } else {
            cover.toolTip = "Cover for \(page.name)"
            cover.accessibilityText = "Cover for \(page.name)"
        }

        let songsAction = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: "Open songs by \(page.name) in Songs",
            toolTip: "Open the Songs section for this artist",
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: nil, query: page.name))
        }
        actionRow.addArrangedSubview(songsAction)
        actionRow.isHidden = false

        let songMilliseconds = songs.reduce(Int64(0)) { $0 + $1.totalMilliseconds }
        let songPlays = songs.reduce(0) { $0 + $1.totalPlays }
        let albumMilliseconds = albums.reduce(Int64(0)) { $0 + $1.observedMilliseconds }

        // 4-card KPI strip
        let playtimeValue: String
        let playtimeDetail: String
        if let activity {
            playtimeValue = FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)
            playtimeDetail = "credited to artist"
        } else if !songs.isEmpty {
            playtimeValue = FormatSupport.formatDuration(milliseconds: songMilliseconds)
            playtimeDetail = "matched songs only"
        } else {
            playtimeValue = "—"
            playtimeDetail = "unavailable"
        }
        let playsValue = songs.isEmpty ? "—" : FormatSupport.groupedInteger(songPlays)
        let activeDaysValue = activity.map { FormatSupport.groupedInteger($0.activeDayCount) } ?? "—"
        let firstValue: String
        let firstDetail: String
        if let first = activity?.firstDayISO {
            firstValue = dateText(first)
            if let last = activity?.lastDayISO {
                firstDetail = "to \(dateText(last))"
            } else {
                firstDetail = "Play Activity"
            }
        } else {
            firstValue = "—"
            firstDetail = "unavailable"
        }
        setKPIs([
            makeKPICard(title: "Total Playtime", value: playtimeValue, detail: playtimeDetail, toolTip: activity == nil ? "Matched song time from songs.json" : "Credited playtime from dashboard.json"),
            makeKPICard(title: "Total Plays", value: playsValue, detail: songs.isEmpty ? "unavailable" : "matched songs", toolTip: "Sum of songs matched to this artist in songs.json"),
            makeKPICard(title: "Active Days", value: activeDaysValue, detail: activity == nil ? "unavailable" : "with listening", toolTip: "Active days with credited Play Activity"),
            makeKPICard(title: "First Listened", value: firstValue, detail: firstDetail, toolTip: "First credited Play Activity day")
        ])

        // Top Albums card
        var albumBody: [NSView] = []
        if page.daysStatus != .available {
            albumBody.append(stateLabel("Unavailable — \(page.daysStatus.description(for: "days.json")) Album credits need day-detail rows."))
        } else if page.albums.isEmpty {
            albumBody.append(stateLabel("No album credits in days.json match this artist."))
        } else {
            let limit = 10
            for (index, album) in page.albums.prefix(limit).enumerated() {
                let button = makeNavigationButton(
                    title: album.title,
                    accessibilityLabel: "Album \(album.title) by \(album.artist ?? "artist not credited")",
                    route: album.route,
                    identifier: "music-detail-album-\(album.title)"
                )
                let meta = metaLabel("\(FormatSupport.formatDuration(milliseconds: album.observedMilliseconds)) observed · \(album.observedDayCount) \(album.observedDayCount == 1 ? "day" : "days") · \(album.trackCount) \(album.trackCount == 1 ? "track" : "tracks")")
                let fraction = albumMilliseconds > 0
                    ? min(1, max(0, Double(album.observedMilliseconds) / Double(albumMilliseconds)))
                    : 0
                albumBody.append(makeRankedRow(
                    rank: index + 1,
                    titleView: button,
                    meta: meta,
                    artwork: RankedRowArtwork(
                        id: album.representativeSongID,
                        title: album.representativeSongTitle ?? album.title,
                        artist: album.artist ?? page.name,
                        album: album.title
                    ),
                    shareFraction: fraction,
                    color: InsightPalette.violet,
                    shareToolTip: "Share of observed album time for this artist"
                ))
            }
            if page.albums.count > limit {
                albumBody.append(stateLabel("Showing top \(limit) of \(page.albums.count) observed albums."))
            }
        }

        // Top Songs card
        var songBody: [NSView] = []
        if page.songsStatus != .available {
            songBody.append(stateLabel("Unavailable — \(page.songsStatus.description(for: "songs.json")) Run `just songs` to generate song history."))
        } else if page.songs.isEmpty {
            songBody.append(stateLabel("No songs in songs.json credit this artist."))
        } else {
            let limit = 10
            for (index, song) in page.songs.prefix(limit).enumerated() {
                let button = makeNavigationButton(
                    title: song.title,
                    accessibilityLabel: "Song \(song.title) by \(song.artist ?? "artist not listed")",
                    route: song.route,
                    identifier: "music-detail-song-\(song.id)"
                )
                let meta = metaLabel("\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays") · \(song.totalSkips) \(song.totalSkips == 1 ? "skip" : "skips") · \(FormatSupport.formatDuration(milliseconds: song.totalMilliseconds))")
                let fraction = songMilliseconds > 0
                    ? min(1, max(0, Double(song.totalMilliseconds) / Double(songMilliseconds)))
                    : 0
                songBody.append(makeRankedRow(
                    rank: index + 1,
                    titleView: button,
                    meta: meta,
                    artwork: RankedRowArtwork(id: song.id, title: song.title, artist: song.artist ?? page.name, album: nil),
                    shareFraction: fraction,
                    color: Theme.raspberry,
                    shareToolTip: "Share of songs.json time matched to this artist"
                ))
            }
            if page.songs.count > limit {
                songBody.append(stateLabel("Showing top \(limit) of \(page.songs.count) songs."))
            }
        }

        let albumsCard = makeBentoCard(
            title: "Top Albums",
            body: albumBody
        )
        albumsCard.toolTip = "days.json · observed album + credited artist rows"
        let songsCard = makeBentoCard(
            title: "Top Songs",
            body: songBody
        )
        songsCard.toolTip = "songs.json · Daily Tracks plays, skips and time"
        let columns = AdaptiveCardPairView(first: albumsCard, second: songsCard)
        columns.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(columns, to: sectionsStack)

        // Listening summary card: credited activity, genres and coverage notes
        var summaryBody: [NSView] = []
        if page.dashboardStatus != .available {
            summaryBody.append(stateLabel("Unavailable — dashboard.json could not be loaded."))
        } else if let activity = page.playActivity {
            if activity.topGenres.isEmpty {
                summaryBody.append(stateLabel("No genre credits recorded for this artist."))
            } else {
                for genre in activity.topGenres.prefix(4) {
                    summaryBody.append(makeShareBarMetricRow(
                        title: genre.name,
                        value: FormatSupport.formatDuration(milliseconds: genre.milliseconds),
                        fraction: genre.share,
                        color: InsightPalette.violet
                    ))
                }
                if activity.hasUnknownGenreTime {
                    summaryBody.append(stateLabel("Some credited rows have no genre tag."))
                }
            }
        } else {
            summaryBody.append(stateLabel("No credited Play Activity rows match this artist."))
        }
        let summaryCard = makeBentoCard(
            title: "Genres",
            body: summaryBody
        )
        summaryCard.toolTip = "dashboard.json · credited time and genres · all-history"
        appendFullWidth(summaryCard, to: sectionsStack)

        titleLabel.toolTip = ([titleLabel.stringValue] + page.notes).joined(separator: "\n")
        setAccessibilityLabel("Artist detail for \(page.name)")
    }

    // MARK: Album page

    func renderAlbum(_ page: MusicAlbumPage) {
        setEyebrow("Albums")
        titleLabel.stringValue = page.title
        titleLabel.toolTip = page.title
        let artistText = page.artist ?? "Artist not credited"
        subtitleLabel.stringValue = artistText

        cover.cornerStyle = .rounded(radius: 10)
        if let representative = page.tracks.lazy.compactMap({ track -> (id: String, title: String, artist: String?)? in
            if case let .resolved(id, title, artist, _) = track.songResolution {
                return (id, title, artist)
            }
            return nil
        }).first {
            cover.display(
                using: covers,
                id: representative.id,
                title: representative.title,
                artist: representative.artist ?? page.artist,
                album: page.title
            )
        } else {
            cover.display(using: covers, artist: page.artist, album: page.title)
        }
        let coverMessage = "Album cover or representative artwork for \(page.title) · \(artistText)"
        cover.toolTip = coverMessage
        cover.accessibilityText = coverMessage

        if let artistRoute = page.artistRoute, let artist = page.artist {
            let artistButton = makeNavigationButton(
                title: "Artist: \(artist)",
                accessibilityLabel: "View artist \(artist)",
                toolTip: "Open the artist page for \(artist)",
                route: artistRoute,
                identifier: "music-detail-artist-link"
            )
            actionRow.addArrangedSubview(artistButton)
        }
        let songsAction = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: "Open Songs to search for tracks from \(page.title)",
            toolTip: "Open the Songs section",
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: nil, query: page.title))
        }
        actionRow.addArrangedSubview(songsAction)
        actionRow.isHidden = false

        let playtimeValue = FormatSupport.formatDuration(milliseconds: page.observedMilliseconds)
        let observedDaysValue = FormatSupport.groupedInteger(page.observedDayCount)
        let playsKPI = kpiCounter(page.plays, noun: "play")
        let firstObserved = page.firstObservedDate.isEmpty ? "—" : dateText(page.firstObservedDate)
        let firstDetail: String
        if !page.lastObservedDate.isEmpty {
            firstDetail = "to \(dateText(page.lastObservedDate))"
        } else if !page.firstObservedDate.isEmpty {
            firstDetail = "daily history"
        } else {
            firstDetail = "unavailable"
        }

        // 4-card KPI strip
        setKPIs([
            makeKPICard(title: "Total Playtime", value: playtimeValue, detail: "recorded time", toolTip: "Observed album time in days.json"),
            makeKPICard(title: "Total Plays", value: playsKPI.value, detail: page.plays.state == .complete ? "total plays" : playsKPI.detail, toolTip: playsKPI.help),
            makeKPICard(title: "Active Days", value: observedDaysValue, detail: "with listening", toolTip: "Days with observed rows for this album"),
            makeKPICard(title: "First Played", value: firstObserved, detail: firstDetail, toolTip: "First and last observed dates for this album")
        ])

        // Track Breakdown card: rich ranked rows with share bars and skip rate
        var trackBody: [NSView] = []
        if page.tracks.isEmpty {
            trackBody.append(stateLabel("No titled tracks recorded for this album yet."))
        } else {
            trackBody.append(makeTrackColumnHeader())
            for (index, track) in page.tracks.enumerated() {
                let titleView: NSView
                switch track.songResolution {
                case .resolved(let id, let title, let artist, let route):
                    let button = makeNavigationButton(
                        title: title,
                        accessibilityLabel: "Song \(title) by \(artist ?? "artist not listed")",
                        route: route,
                        identifier: "music-detail-track-\(id)"
                    )
                    titleView = button
                case .ambiguous(let route, let count):
                    let button = makeNavigationButton(
                        title: track.title,
                        accessibilityLabel: "Choose among \(count) matching songs for \(track.title)",
                        toolTip: "\(count) songs in songs.json match this title; choose one",
                        route: route,
                        identifier: "music-detail-track-ambiguous"
                    )
                    titleView = button
                case .notInSongs:
                    titleView = stateTitleLabel(track.title)
                case .songsUnavailable:
                    titleView = stateTitleLabel(track.title)
                }
                let datesText: String
                if !track.firstObservedDate.isEmpty, !track.lastObservedDate.isEmpty {
                    if track.firstObservedDate == track.lastObservedDate {
                        datesText = dateText(track.firstObservedDate)
                    } else {
                        datesText = "\(dateText(track.firstObservedDate)) – \(dateText(track.lastObservedDate))"
                    }
                } else {
                    datesText = ""
                }
                var parts: [String] = [
                    FormatSupport.formatDuration(milliseconds: track.observedMilliseconds),
                    "\(track.observedDayCount) \(track.observedDayCount == 1 ? "day" : "days")",
                    counterText(track.plays, noun: "play"),
                    counterText(track.skips, noun: "skip")
                ]
                if !datesText.isEmpty { parts.append(datesText) }
                switch track.songResolution {
                case .notInSongs:
                    parts.append("Not in song history")
                case .songsUnavailable:
                    parts.append("Song link unavailable")
                case .ambiguous(_, let count):
                    parts.append("\(count) song matches")
                case .resolved:
                    break
                }
                let meta = metaLabel(parts.joined(separator: " · "))
                let fraction = page.observedMilliseconds > 0
                    ? min(1, max(0, Double(track.observedMilliseconds) / Double(page.observedMilliseconds)))
                    : 0
                trackBody.append(makeRankedRow(
                    rank: index + 1,
                    titleView: titleView,
                    meta: meta,
                    shareFraction: fraction,
                    color: InsightPalette.violet,
                    shareToolTip: "Share of observed album time",
                    trailingValue: trackSkipRate(plays: track.plays, skips: track.skips),
                    trailingWidth: 72
                ))
            }
        }
        let tracksCard = makeBentoCard(
            title: "Tracks",
            body: trackBody
        )
        tracksCard.toolTip = "days.json · observed titles for this album credit"
        appendFullWidth(tracksCard, to: sectionsStack)

        // Observed coverage card
        var coverageBody: [NSView] = []
        coverageBody.append(metricRow("Skips", counterText(page.skips, noun: "skip")))
        if page.untitledRowCount > 0 {
            coverageBody.append(stateLabel("\(page.untitledRowCount) \(page.untitledRowCount == 1 ? "row" : "rows") lack a title and are included in observed time but not listed as tracks."))
        }
        let coverageCard = makeBentoCard(
            title: "Listening details",
            body: coverageBody
        )
        coverageCard.toolTip = "days.json · \(page.artist ?? "No credited artist")"
        appendFullWidth(coverageCard, to: sectionsStack)

        titleLabel.toolTip = ([titleLabel.stringValue] + page.notes).joined(separator: "\n")
        setAccessibilityLabel("Album detail for \(page.title) by \(artistText)")
    }

    // MARK: Song page

    func renderSong(_ page: MusicSongPage) {
        // Hide the legacy card/gradient chrome completely on Song Detail.
        heroCard.isHidden = true
        kpiRow.isHidden = true
        notesLabel.isHidden = true
        scopeBox.isHidden = true
        sectionsStack.isHidden = true
        songPageLayout.isHidden = false
        songBackButton.isHidden = isSidebarMode ? !canPop : !canGoBack

        // Keep Open in Songs in top bar AND registered in actionButtons.
        let openSongsAction = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: page.record.map { "Open \($0.title) in Songs" } ?? "Open Songs to search for \(page.title)",
            toolTip: nil,
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: page.record?.id, query: page.title))
        }
        openSongsAction.isHidden = true
        songOpenSongsButton.title = "View in Songs"
        songOpenSongsButton.setAccessibilityLabel(openSongsAction.accessibilityLabel())
        songOpenSongsButton.target = openSongsAction
        songOpenSongsButton.action = #selector(NSButton.performClick(_:))

        // Register clickable artist link in navigationButtons for routing tests & keyboard/VoiceOver.
        var registeredArtistButton: MusicLinkButton?
        if let artistRoute = page.artistRoute, let artist = page.artist {
            let navArtist = makeNavigationButton(
                title: artist,
                accessibilityLabel: "View artist \(artist)",
                toolTip: nil,
                route: artistRoute,
                identifier: "music-detail-artist-link"
            )
            navArtist.isHidden = true
            registeredArtistButton = navArtist
        }

        let observed = page.daysStatus == .available ? page.observed : nil

        if let record = page.record {
            songDayOnlyHero.isHidden = true
            songDetailView.isFlatEditorial = true
            songDetailView.isCompactEditorial = isSidebarMode
            songDetailView.expandsPatternsByDefault = activeScope.isAllTime
            songDetailView.hidesPatternsSection = !activeScope.isAllTime
            songDetailView.hidesSingleMonthSummary = !activeScope.isAllTime
            songDetailView.onOpenArtist = registeredArtistButton.map { button in { button.performClick(nil) } }
            if activeScope.isAllTime {
                ensureBehaviorLoaded()
            }
            songDetailView.covers = covers
            songDetailView.update(song: record)
            if activeScope.isAllTime {
                if behaviorLoadTask != nil {
                    showBehaviorLoadingPlaceholder(for: record)
                } else {
                    songDetailView.updateBehavior(archive: behaviorArchive, loadState: behaviorLoadState)
                }
            }
            songDetailView.isHidden = false
            updateSongMonthsHeight(for: record)
            titleLabel.stringValue = record.title
            if page.notes.contains(where: { $0.hasPrefix("Song ID ") }) {
                songNotesLabel.stringValue = "The original song ID was unavailable. Matched by song details."
                songNotesLabel.isHidden = false
            }
        } else {
            songDetailView.isHidden = true
            songDayOnlyHero.isHidden = false
            songDayOnlyTitle.stringValue = page.title
            titleLabel.stringValue = page.title
            let artistText = page.artist ?? "Artist not listed"
            subtitleLabel.stringValue = "\(artistText) · observed in day detail only"
            if let navArtist = registeredArtistButton {
                songDayOnlyArtistButton.title = artistText
                songDayOnlyArtistButton.setAccessibilityLabel("View artist \(artistText)")
                songDayOnlyArtistButton.target = navArtist
                songDayOnlyArtistButton.action = #selector(NSButton.performClick(_:))
                songDayOnlyArtistButton.isHidden = false
                songDayOnlyArtistLabel.isHidden = true
            } else {
                songDayOnlyArtistButton.isHidden = true
                songDayOnlyArtistLabel.stringValue = artistText
                songDayOnlyArtistLabel.isHidden = false
            }
            songDayOnlyCover.display(using: covers, title: page.title, artist: page.artist)
            songDayOnlyCover.accessibilityText = "Song artwork or representative cover for \(page.title) · \(artistText)"

            var statParts: [String] = []
            if let observed {
                if observed.plays.state != .unavailable { statParts.append(counterText(observed.plays, noun: "play")) }
                statParts.append(FormatSupport.formatDuration(milliseconds: observed.observedMilliseconds))
                if observed.skips.state != .unavailable { statParts.append(counterText(observed.skips, noun: "skip")) }
            }
            if activeScope.isAllTime {
                statParts.append("Observed in day detail only")
            } else if observed == nil {
                statParts.append("No listening in \(activeScope.label)")
            }
            songDayOnlyStats.stringValue = statParts.joined(separator: " · ")

            let uniqueNotes = page.notes.filter { !$0.isEmpty }
            if !uniqueNotes.isEmpty {
                let text = uniqueNotes.joined(separator: "\n")
                notesLabel.stringValue = text
                songNotesLabel.stringValue = text
                songNotesLabel.isHidden = false
            }
        }

        // Right inspector sidebar: Listening calendar (always expanded), Appears on, View in Songs button.
        if let observed, !observed.dailyTime.isEmpty {
            let calendar = SongListeningCalendar(
                dailyTime: observed.dailyTime,
                alwaysExpanded: true,
                hidesSingleMonthHeader: !activeScope.isAllTime
            )
            songCalendarView = calendar
            appendFullWidth(calendar, to: songInspectorStack)
        }

        if let observed, !observed.albums.isEmpty {
            if !songInspectorStack.arrangedSubviews.isEmpty {
                appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline), to: songInspectorStack)
            }
            let heading = NSTextField(labelWithString: "Appears on")
            heading.font = FontSupport.system(size: 14.5, weight: .semibold)
            heading.textColor = Theme.textPrimary
            appendFullWidth(heading, to: songInspectorStack)
            songInspectorStack.setCustomSpacing(8, after: heading)

            for (idx, album) in observed.albums.enumerated() {
                let button = makeNavigationButton(
                    title: album.title,
                    accessibilityLabel: "Album \(album.title) by \(album.artist ?? "artist not credited")",
                    toolTip: nil,
                    route: album.route,
                    identifier: "music-detail-observed-album-\(album.title)"
                )
                let meta = metaLabel("\(album.artist ?? "Artist not credited") · \(FormatSupport.formatDuration(milliseconds: album.observedMilliseconds)) · \(album.observedDayCount) \(album.observedDayCount == 1 ? "day" : "days")")
                let row = linkRow(button: button, meta: meta)
                appendFullWidth(row, to: songInspectorStack)
                if idx + 1 < observed.albums.count {
                    appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline.withAlphaComponent(0.6)), to: songInspectorStack)
                }
            }
            if observed.rowsWithMissingAlbum > 0 {
                appendFullWidth(stateLabel("Some listening history has no album credit."), to: songInspectorStack)
            }
        }

        // Coverage footer only on All Time (scoped sidebar already says "Showing <period>" once at the top).
        if activeScope.isAllTime && !scopeLabel.stringValue.isEmpty {
            if !songInspectorStack.arrangedSubviews.isEmpty {
                appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline), to: songInspectorStack)
            }
            songCoverageLabel.stringValue = scopeLabel.stringValue
            songCoverageLabel.setAccessibilityHelp(scopeLabel.toolTip)
            appendFullWidth(songCoverageLabel, to: songInspectorStack)
        }

        // Single clean "View in Songs" action at the bottom of the sidebar.
        if !songInspectorStack.arrangedSubviews.isEmpty {
            songInspectorStack.setCustomSpacing(16, after: songInspectorStack.arrangedSubviews[songInspectorStack.arrangedSubviews.count - 1])
        }
        appendFullWidth(songOpenSongsButton, to: songInspectorStack)

        setAccessibilityLabel("Song detail for \(page.title) by \(page.artist ?? "artist not listed")")
    }

    func updateSongMonthsHeight(for record: SongRecord) {
        let rows = record.months.count
        guard rows >= 2 else {
            songMonthsHeightConstraint?.constant = 0
            return
        }
        let table = songDetailView.monthsTable
        let spacing = table.intercellSpacing.height
        songMonthsHeightConstraint?.constant = CGFloat(rows) * table.rowHeight + CGFloat(max(0, rows - 1)) * spacing
    }

    func ensureBehaviorLoaded() {
        guard !behaviorExternallyProvided else { return }
        guard let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" else {
            behaviorWasSet = true
            behaviorFileStamp = nil
            behaviorArchive = nil
            behaviorLoadState = .missing
            return
        }
        let currentStamp = SongBehaviorArchive.siblingURL(beside: sourcePath)
            .flatMap { MusicDetailFileStamp(path: $0.path) }
        if behaviorWasSet, currentStamp == behaviorFileStamp {
            return
        }
        cancelPendingBehaviorLoad()
        behaviorWasSet = true
        behaviorFileStamp = currentStamp
        behaviorArchive = nil
        behaviorLoadState = .missing
        guard currentStamp != nil else { return }
        let generation = behaviorLoadGeneration
        let path = sourcePath
        behaviorLoadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                SongBehaviorArchive.load(beside: path)
            }.value
            guard !Task.isCancelled, let self, self.behaviorLoadGeneration == generation else { return }
            let latestStamp = SongBehaviorArchive.siblingURL(beside: path)
                .flatMap { MusicDetailFileStamp(path: $0.path) }
            guard latestStamp == currentStamp else {
                self.behaviorLoadTask = nil
                self.behaviorWasSet = false
                self.behaviorFileStamp = nil
                self.applyBehaviorLoadResult(.missing)
                return
            }
            self.behaviorLoadTask = nil
            self.applyBehaviorLoadResult(result)
        }
    }

    /// Renders a neutral in-flight state for `SongDetailView` instead of its
    /// default `.missing` placeholder while the asynchronous behavior load runs.
    func showBehaviorLoadingPlaceholder(for record: SongRecord) {
        songDetailView.behaviorSummaryLabel.stringValue = "Loading behavior data…"
        songDetailView.behaviorSummaryLabel.textColor = InsightPalette.tertiary
        songDetailView.behaviorSummaryLabel.toolTip = nil
        songDetailView.behaviorModeControl.isHidden = true
        songDetailView.behaviorHeatmapView.update(heatmap: nil, mode: songDetailView.behaviorMode)
        songDetailView.behaviorHeatmapView.isHidden = true
        songDetailView.behaviorCaptionLabel.stringValue = ""
        songDetailView.behaviorCaptionLabel.toolTip = nil
        let artist = record.displayArtist ?? "Artist not listed"
        songDetailView.setAccessibilityLabel(
            "Song detail for \(record.title) by \(artist): \(songDetailView.summaryLabel.stringValue). Loading behavior data."
        )
    }

    func applyBehaviorLoadResult(_ result: SongBehaviorLoadResult) {
        behaviorLoadState = result
        if case .loaded(let archive) = result {
            behaviorArchive = archive
        } else {
            behaviorArchive = nil
        }
        if let page = currentPage, case .song(let songPage) = page, songPage.record != nil {
            songDetailView.updateBehavior(archive: behaviorArchive, loadState: behaviorLoadState)
            needsLayout = true
        }
    }

    // MARK: Candidate pickers

    func renderSongChoices(title: String, artist: String?, candidates: [MusicSongCandidate]) {
        setEyebrow("Song matches")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = "Multiple songs match"
        titleLabel.toolTip = title
        let artistSuffix = artist.map { " by \($0)" } ?? ""
        subtitleLabel.stringValue = "\(candidates.count) songs match \"\(title)\"\(artistSuffix). Choose the exact song; similar titles are never merged."

        var body: [NSView] = []
        let rowStack = NSStackView()
        rowStack.orientation = .vertical
        rowStack.alignment = .leading
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        for candidate in candidates {
            let button = makeNavigationButton(
                title: "\(candidate.title) — \(candidate.artist ?? "Artist not listed")",
                accessibilityLabel: "Choose song \(candidate.title) by \(candidate.artist ?? "artist not listed"), \(candidate.totalPlays) \(candidate.totalPlays == 1 ? "play" : "plays")",
                toolTip: "Choose \(candidate.title) by \(candidate.artist ?? "artist not listed") · Song ID \(candidate.id)",
                route: candidate.route,
                identifier: "music-detail-song-candidate-\(candidate.id)"
            )
            button.setAccessibilityHelp("Song ID \(candidate.id)")
            candidateButtons.append(button)
            let meta = metaLabel("\(candidate.totalPlays) \(candidate.totalPlays == 1 ? "play" : "plays") · \(candidate.totalSkips) \(candidate.totalSkips == 1 ? "skip" : "skips") · \(FormatSupport.formatDuration(milliseconds: candidate.totalMilliseconds))")
            meta.toolTip = "Song ID \(candidate.id)"
            let row = linkRow(button: button, meta: meta)
            appendFullWidth(row, to: rowStack)
        }
        body.append(rowStack)
        let choiceCard = makeBentoCard(
            title: "Choose a song",
            source: "songs.json · exact song ID stays distinct",
            body: body
        )
        appendFullWidth(choiceCard, to: sectionsStack)
        setAccessibilityLabel("Multiple songs match \(title)")
    }

    func renderAlbumChoices(title: String, candidates: [MusicAlbumCandidate]) {
        setEyebrow("Album matches")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = "Multiple albums match"
        titleLabel.toolTip = title
        subtitleLabel.stringValue = "\(candidates.count) observed albums share the title \"\(title)\" across different credited artists. Choose an album; credits are never merged."

        var body: [NSView] = []
        let rowStack = NSStackView()
        rowStack.orientation = .vertical
        rowStack.alignment = .leading
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        for candidate in candidates {
            let button = makeNavigationButton(
                title: "\(candidate.title) — \(candidate.artist ?? "Artist not credited")",
                accessibilityLabel: "Choose album \(candidate.title) by \(candidate.artist ?? "artist not credited")",
                toolTip: "Choose \(candidate.title) by \(candidate.artist ?? "artist not credited")",
                route: candidate.route,
                identifier: "music-detail-album-candidate"
            )
            candidateButtons.append(button)
            let meta = metaLabel("\(FormatSupport.formatDuration(milliseconds: candidate.observedMilliseconds)) observed · \(candidate.observedDayCount) \(candidate.observedDayCount == 1 ? "day" : "days") · \(candidate.trackCount) \(candidate.trackCount == 1 ? "track" : "tracks")")
            let row = linkRow(button: button, meta: meta)
            appendFullWidth(row, to: rowStack)
        }
        body.append(rowStack)
        let choiceCard = makeBentoCard(
            title: "Choose an album",
            source: "From daily listening history",
            body: body
        )
        appendFullWidth(choiceCard, to: sectionsStack)
        setAccessibilityLabel("Multiple albums match \(title)")
    }

    // MARK: Unavailable

    func renderUnavailable(_ page: MusicUnavailablePage) {
        setEyebrow("\(page.kind.title) unavailable")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = page.title
        titleLabel.toolTip = page.title
        subtitleLabel.stringValue = page.message
        setNotes(page.notes)
        switch page.reason {
        case .notFound:
            setAccessibilityLabel("\(page.kind.title) not found: \(page.title). \(page.message)")
        case .sourcesUnavailable:
            setAccessibilityLabel("\(page.kind.title) unavailable: \(page.title). \(page.message)")
        case .invalidReference:
            setAccessibilityLabel("\(page.kind.title) link unavailable. \(page.message)")
        case .ambiguous:
            setAccessibilityLabel("\(page.kind.title) is ambiguous. \(page.message)")
        }
    }
}

private final class AdaptiveCardPairView: NSStackView {
    private let firstCard: NSView
    private let secondCard: NSView
    private lazy var firstWidth = firstCard.widthAnchor.constraint(equalTo: widthAnchor)
    private lazy var secondWidth = secondCard.widthAnchor.constraint(equalTo: widthAnchor)

    init(first: NSView, second: NSView) {
        firstCard = first
        secondCard = second
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .top
        distribution = .fillEqually
        spacing = 14
        firstWidth.priority = .init(999)
        secondWidth.priority = .init(999)
        addArrangedSubview(first)
        addArrangedSubview(second)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let shouldStack = bounds.width > 0 && bounds.width < 640
        if shouldStack != (orientation == .vertical) {
            if !shouldStack {
                firstWidth.isActive = false
                secondWidth.isActive = false
            }
            orientation = shouldStack ? .vertical : .horizontal
            alignment = shouldStack ? .leading : .top
            distribution = shouldStack ? .fill : .fillEqually
            if shouldStack {
                firstWidth.isActive = true
                secondWidth.isActive = true
            }
        }
        super.layout()
    }
}
