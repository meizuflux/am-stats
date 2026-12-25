import AppKit
import QuartzCore

extension MusicDetailView {
    // MARK: Artist page

    func renderArtist(_ page: MusicArtistPage) {
        setEyebrow("Artists › \(page.name)")
        titleLabel.stringValue = page.name
        titleLabel.toolTip = page.name
        let activity = page.dashboardStatus == .available ? page.playActivity : nil
        let songs = page.songsStatus == .available ? page.songs : []
        let albums = page.daysStatus == .available ? page.albums : []
        let activityText: String
        if let activity {
            activityText = "\(FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)) credited Play Activity"
        } else {
            activityText = "Play Activity unavailable"
        }
        subtitleLabel.stringValue = "\(activityText) · \(page.songs.count) \(page.songs.count == 1 ? "song" : "songs") · \(page.albums.count) \(page.albums.count == 1 ? "album" : "albums")"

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

        // Hero pills: verified totals only
        if let activity {
            addPill("\(FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)) credited", emphasized: true)
        }
        if !songs.isEmpty {
            addPill("\(FormatSupport.groupedInteger(songPlays)) plays")
        }
        if let activity {
            addPill("\(FormatSupport.groupedInteger(activity.activeDayCount)) active \(activity.activeDayCount == 1 ? "day" : "days")")
        }
        if heroPillsStack.arrangedSubviews.isEmpty {
            addPill("No verified totals")
        }

        // 4-card KPI strip
        let playtimeValue: String
        let playtimeDetail: String
        if let activity {
            playtimeValue = FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)
            playtimeDetail = "credited Play Activity"
        } else if !songs.isEmpty {
            playtimeValue = FormatSupport.formatDuration(milliseconds: songMilliseconds)
            playtimeDetail = "songs.json total"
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
            makeKPICard(title: "Total Playtime", value: playtimeValue, detail: playtimeDetail, toolTip: "All-history playtime"),
            makeKPICard(title: "Total Plays", value: playsValue, detail: "songs.json sum", toolTip: "Sum of songs matched to this artist in songs.json"),
            makeKPICard(title: "Active Days", value: activeDaysValue, detail: "Play Activity", toolTip: "Active days with credited Play Activity"),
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
                let meta = metaLabel("\(song.totalPlays) plays · \(song.totalSkips) skips · \(FormatSupport.formatDuration(milliseconds: song.totalMilliseconds))")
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
                songBody.append(stateLabel("Showing top \(limit) of \(page.songs.count) songs in songs.json."))
            }
        }

        let albumsCard = makeBentoCard(
            title: "Top Albums",
            source: "days.json · observed album + credited artist rows",
            body: albumBody
        )
        let songsCard = makeBentoCard(
            title: "Top Songs",
            source: "songs.json · Daily Tracks plays, skips and time",
            body: songBody
        )
        let columns = NSStackView(views: [albumsCard, songsCard])
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 14
        columns.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(columns, to: sectionsStack)

        // Listening summary card: credited activity, genres and coverage notes
        var summaryBody: [NSView] = []
        if page.dashboardStatus != .available {
            summaryBody.append(stateLabel("Unavailable — dashboard.json could not be loaded."))
        } else if let activity = page.playActivity {
            summaryBody.append(metricRow("Credited time", FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)))
            summaryBody.append(metricRow("Active days", FormatSupport.groupedInteger(activity.activeDayCount)))
            if let first = activity.firstDayISO, let last = activity.lastDayISO {
                summaryBody.append(metricRow("Observed span", "\(dateText(first)) – \(dateText(last))"))
            }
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
            title: "Listening Summary",
            source: "dashboard.json · credited time and genres · all-history",
            body: summaryBody
        )
        appendFullWidth(summaryCard, to: sectionsStack)

        setNotes(page.notes)
        setAccessibilityLabel("Artist detail for \(page.name)")
    }

    // MARK: Album page

    func renderAlbum(_ page: MusicAlbumPage) {
        setEyebrow("Albums › \(page.title)")
        titleLabel.stringValue = page.title
        titleLabel.toolTip = page.title
        let artistText = page.artist ?? "Artist not credited"
        subtitleLabel.stringValue = "\(artistText) · \(FormatSupport.formatDuration(milliseconds: page.observedMilliseconds)) observed across \(page.observedDayCount) \(page.observedDayCount == 1 ? "day" : "days")"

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
            firstDetail = "days.json"
        } else {
            firstDetail = "unavailable"
        }

        // Hero pills: verified observed totals only
        addPill("\(playtimeValue) observed", emphasized: true)
        switch page.plays.state {
        case .complete:
            addPill("\(FormatSupport.groupedInteger(page.plays.value ?? 0)) plays")
        case .partial:
            addPill("\(FormatSupport.groupedInteger(page.plays.value ?? 0)) plays partial")
        case .unavailable:
            break
        }
        addPill("\(observedDaysValue) observed \(page.observedDayCount == 1 ? "day" : "days")")

        // 4-card KPI strip
        setKPIs([
            makeKPICard(title: "Total Playtime", value: playtimeValue, detail: "days.json observed", toolTip: "Observed album time in days.json"),
            makeKPICard(title: "Total Plays", value: playsKPI.value, detail: playsKPI.detail, toolTip: playsKPI.help),
            makeKPICard(title: "Observed Days", value: observedDaysValue, detail: "days.json", toolTip: "Days with observed rows for this album"),
            makeKPICard(title: "First Observed", value: firstObserved, detail: firstDetail, toolTip: "First and last observed dates for this album")
        ])

        // Track Breakdown card: rich ranked rows with share bars and skip rate
        var trackBody: [NSView] = []
        if page.tracks.isEmpty {
            trackBody.append(stateLabel("No titled tracks were observed for this album in days.json."))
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
                    parts.append("Not listed in songs.json")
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
            title: "Track Breakdown",
            source: "days.json · observed titles for this album credit",
            body: trackBody
        )
        appendFullWidth(tracksCard, to: sectionsStack)

        // Observed coverage card
        var coverageBody: [NSView] = []
        coverageBody.append(metricRow("Observed time", FormatSupport.formatDuration(milliseconds: page.observedMilliseconds)))
        coverageBody.append(metricRow("Observed days", FormatSupport.groupedInteger(page.observedDayCount)))
        if !page.firstObservedDate.isEmpty, !page.lastObservedDate.isEmpty {
            coverageBody.append(metricRow("Observed span", "\(dateText(page.firstObservedDate)) – \(dateText(page.lastObservedDate))"))
        }
        coverageBody.append(metricRow("Plays", counterText(page.plays, noun: "play")))
        coverageBody.append(metricRow("Skips", counterText(page.skips, noun: "skip")))
        coverageBody.append(metricRow("Rows / tracks", "\(page.rowCount) \(page.rowCount == 1 ? "row" : "rows") · \(page.tracks.count) \(page.tracks.count == 1 ? "track" : "tracks")"))
        if page.untitledRowCount > 0 {
            coverageBody.append(stateLabel("\(page.untitledRowCount) \(page.untitledRowCount == 1 ? "row" : "rows") lack a title and are included in observed time but not listed as tracks."))
        }
        let coverageCard = makeBentoCard(
            title: "Observed coverage",
            source: "days.json · \(page.artist ?? "No credited artist")",
            body: coverageBody
        )
        appendFullWidth(coverageCard, to: sectionsStack)

        setNotes(page.notes)
        setAccessibilityLabel("Album detail for \(page.title) by \(artistText)")
    }

    // MARK: Song page

    func renderSong(_ page: MusicSongPage) {
        setEyebrow("Songs › \(page.title)")

        let openSongs = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: page.record.map { "Open \($0.title) in Songs" } ?? "Open Songs to search for \(page.title)",
            toolTip: page.record == nil ? "Open the Songs section to search for this title" : "Open this song in the Songs section",
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: page.record?.id, query: page.title))
        }
        actionRow.addArrangedSubview(openSongs)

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
        actionRow.isHidden = false

        let observed = page.daysStatus == .available ? page.observed : nil

        if let record = page.record {
            // Full song page reuses the established SongDetailView (monthly
            // table, highlights, cover and behavior heatmap).
            identityRow.isHidden = true
            cover.isHidden = true
            titleLabel.stringValue = record.title
            ensureBehaviorLoaded()
            songDetailView.covers = covers
            songDetailView.update(song: record)
            if behaviorLoadTask != nil {
                showBehaviorLoadingPlaceholder(for: record)
            } else {
                songDetailView.updateBehavior(archive: behaviorArchive, loadState: behaviorLoadState)
            }
            songDetailView.isHidden = false
            updateSongMonthsHeight(for: record)
        } else {
            titleLabel.stringValue = page.title
            titleLabel.toolTip = page.title
            let artistText = page.artist ?? "Artist not listed"
            subtitleLabel.stringValue = "\(artistText) · observed in day detail only"
            cover.cornerStyle = .rounded(radius: 10)
            cover.display(using: covers, title: page.title, artist: page.artist)
            let coverMessage = "Song artwork or representative cover for \(page.title) · \(artistText)"
            cover.toolTip = coverMessage
            cover.accessibilityText = coverMessage
        }

        // Hero pills: verified totals only
        if let record = page.record {
            addPill("\(FormatSupport.formatDuration(milliseconds: record.totalMilliseconds)) Daily Tracks", emphasized: true)
            addPill("\(FormatSupport.groupedInteger(record.totalPlays)) plays")
            addPill("\(FormatSupport.groupedInteger(record.totalSkips)) skips")
        } else if let observed {
            addPill("\(FormatSupport.formatDuration(milliseconds: observed.observedMilliseconds)) observed", emphasized: true)
            if observed.plays.state != .unavailable {
                addPill("\(FormatSupport.groupedInteger(observed.plays.value ?? 0)) plays")
            }
            addPill("\(FormatSupport.groupedInteger(observed.observedDayCount)) observed \(observed.observedDayCount == 1 ? "day" : "days")")
        } else {
            addPill("No verified totals")
        }

        // 4-card KPI strip
        let playtimeValue: String
        let playtimeDetail: String
        if let record = page.record {
            playtimeValue = FormatSupport.formatDuration(milliseconds: record.totalMilliseconds)
            playtimeDetail = "Daily Tracks time"
        } else if let observed {
            playtimeValue = FormatSupport.formatDuration(milliseconds: observed.observedMilliseconds)
            playtimeDetail = "days.json observed"
        } else {
            playtimeValue = "—"
            playtimeDetail = "unavailable"
        }

        let playsValue: String
        let playsDetail: String
        let playsHelp: String?
        if let record = page.record {
            playsValue = FormatSupport.groupedInteger(record.totalPlays)
            playsDetail = "songs.json"
            playsHelp = "\(FormatSupport.groupedInteger(record.totalPlays)) plays in songs.json"
        } else if let observed {
            let kpi = kpiCounter(observed.plays, noun: "play")
            playsValue = kpi.value
            playsDetail = kpi.detail
            playsHelp = kpi.help
        } else {
            playsValue = "—"
            playsDetail = "unavailable"
            playsHelp = nil
        }

        let skipsValue: String
        let skipsDetail: String
        let skipsHelp: String?
        if let record = page.record {
            skipsValue = FormatSupport.groupedInteger(record.totalSkips)
            skipsDetail = "songs.json"
            skipsHelp = "\(FormatSupport.groupedInteger(record.totalSkips)) skips in songs.json"
        } else if let observed {
            let kpi = kpiCounter(observed.skips, noun: "skip")
            skipsValue = kpi.value
            skipsDetail = kpi.detail
            skipsHelp = kpi.help
        } else {
            skipsValue = "—"
            skipsDetail = "unavailable"
            skipsHelp = nil
        }

        let firstValue: String
        let firstDetail: String
        if let observed, let first = observed.firstObservationDate {
            firstValue = dateText(first)
            if let last = observed.lastObservationDate {
                firstDetail = "to \(dateText(last))"
            } else {
                firstDetail = "days.json observed"
            }
        } else {
            firstValue = "—"
            firstDetail = "no day detail"
        }

        setKPIs([
            makeKPICard(title: "Total Playtime", value: playtimeValue, detail: playtimeDetail, toolTip: "All-history song playtime"),
            makeKPICard(title: "Total Plays", value: playsValue, detail: playsDetail, toolTip: playsHelp ?? "All-history plays"),
            makeKPICard(title: "Skips", value: skipsValue, detail: skipsDetail, toolTip: skipsHelp ?? "All-history skips"),
            makeKPICard(title: "First Observed", value: firstValue, detail: firstDetail, toolTip: "First day observed in day detail")
        ])

        let contextSource = "days.json · observed dates and album credits, not added to Daily Tracks totals"
        if page.daysStatus != .available {
            let historyCard = makeBentoCard(
                title: "Observed History",
                source: contextSource,
                body: [stateLabel("Unavailable — \(page.daysStatus.description(for: "days.json")) Observed dates and album credits need day-detail rows.")]
            )
            appendFullWidth(historyCard, to: sectionsStack)
        } else if let observed {
            var songContextBody: [NSView] = []
            songContextBody.append(metricRow("Observed time", FormatSupport.formatDuration(milliseconds: observed.observedMilliseconds)))
            songContextBody.append(metricRow("Observed days", FormatSupport.groupedInteger(observed.observedDayCount)))
            songContextBody.append(metricRow("Plays", counterText(observed.plays, noun: "play")))
            songContextBody.append(metricRow("Skips", counterText(observed.skips, noun: "skip")))
            if let first = observed.firstObservationDate, let last = observed.lastObservationDate {
                songContextBody.append(metricRow("Observed span", "\(dateText(first)) – \(dateText(last))"))
            }
            if observed.rowsWithMissingAlbum > 0 {
                songContextBody.append(stateLabel("\(observed.rowsWithMissingAlbum) \(observed.rowsWithMissingAlbum == 1 ? "row has" : "rows have") no album credit."))
            }
            if !observed.observationDates.isEmpty {
                let dates = observed.observationDates.map(dateText).joined(separator: " · ")
                songContextBody.append(metricRow("Observed dates", dates))
            }
            let historyCard = makeBentoCard(
                title: "Observed History",
                source: contextSource,
                body: songContextBody
            )
            appendFullWidth(historyCard, to: sectionsStack)

            if !observed.albums.isEmpty {
                var albumBody: [NSView] = []
                for album in observed.albums {
                    let button = makeNavigationButton(
                        title: album.title,
                        accessibilityLabel: "Album \(album.title) by \(album.artist ?? "artist not credited")",
                        route: album.route,
                        identifier: "music-detail-observed-album-\(album.title)"
                    )
                    let meta = metaLabel("\(album.artist ?? "Artist not credited") · \(FormatSupport.formatDuration(milliseconds: album.observedMilliseconds)) · \(album.observedDayCount) \(album.observedDayCount == 1 ? "day" : "days")")
                    albumBody.append(linkRow(button: button, meta: meta))
                }
                let albumCard = makeBentoCard(
                    title: "Observed Albums",
                    source: "days.json · observed album + credited artist rows",
                    body: albumBody
                )
                appendFullWidth(albumCard, to: sectionsStack)
            }
        } else {
            let historyCard = makeBentoCard(
                title: "Observed History",
                source: contextSource,
                body: [stateLabel("No day-detail rows match this song.")]
            )
            appendFullWidth(historyCard, to: sectionsStack)
        }

        if page.record == nil, page.songsStatus != .available {
            let unavailableCard = makeBentoCard(
                title: "Daily Tracks",
                source: "songs.json",
                body: [stateLabel("Unavailable — \(page.songsStatus.description(for: "songs.json"))")]
            )
            appendFullWidth(unavailableCard, to: sectionsStack)
        }

        setNotes(page.notes)
        setAccessibilityLabel("Song detail for \(page.title) by \(page.artist ?? "artist not listed")")
    }

    func updateSongMonthsHeight(for record: SongRecord) {
        let rows = record.months.count
        guard rows > 0 else {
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
                accessibilityLabel: "Choose song \(candidate.title) by \(candidate.artist ?? "artist not listed"), \(candidate.totalPlays) plays",
                toolTip: "Choose \(candidate.title) by \(candidate.artist ?? "artist not listed") · Song ID \(candidate.id)",
                route: candidate.route,
                identifier: "music-detail-song-candidate-\(candidate.id)"
            )
            button.setAccessibilityHelp("Song ID \(candidate.id)")
            candidateButtons.append(button)
            let meta = metaLabel("\(candidate.totalPlays) plays · \(candidate.totalSkips) skips · \(FormatSupport.formatDuration(milliseconds: candidate.totalMilliseconds))")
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
            source: "days.json · observed album + credited artist",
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
