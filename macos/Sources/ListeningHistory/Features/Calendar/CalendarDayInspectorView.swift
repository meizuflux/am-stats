import AppKit

/// Docked trailing Day Inspector drawer for `CalendarJournalView`.
/// Today it renders the existing `DayDetailSummary` fallback (`days.json` or
/// `DashboardStore` aggregates); Phase 3 can supply DuckDB-backed summaries
/// through `provider` without modifying the drawer layout.
@MainActor
final class CalendarDayInspectorView: NSView {
    static let defaultWidth: CGFloat = 336

    var onClose: (() -> Void)?
    var onStepDay: ((Int) -> Void)?
    var onToggleArtist: ((Int) -> Void)?
    var onOpenDetail: ((MusicRoute) -> Void)?

    /// Optional Phase 3 async seam (e.g. DuckDB day detail query). When `nil`,
    /// the drawer uses `DayDetailLoadCache` / `days.json` fallback automatically.
    var externalProvider: ((String) async -> DayDetailSummary?)?

    private(set) var summary: DayDetailSummary?
    private(set) var selectedDayISO: String?
    var loadCache: DayDetailLoadCache = .shared

    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0

    private let headerDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let leadingDivider = HairlineView(axis: .vertical, color: Theme.hairline)
    private let dateLabel = NSTextField(labelWithString: "Select a day")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let totalLabel = NSTextField(labelWithString: "—")
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()
    private let statusBanner = NSTextField(wrappingLabelWithString: "")
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let artistsHeader = NSTextField(labelWithString: "ARTISTS")
    private let artistsStack = NSStackView()
    private let songsHeader = NSTextField(labelWithString: "TRACKS")
    private let songsStack = NSStackView()
    private let unassignedLabel = NSTextField(wrappingLabelWithString: "")
    private let showAllButton = AccentButton(title: "Show all")
    private var showingAllSongs = false
    private let initialSongCap = 14

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        loadTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        setLayerBackground(Theme.sidebar)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Day inspector drawer")

        dateLabel.font = FontSupport.system(size: 16, weight: .semibold)
        dateLabel.textColor = Theme.textPrimary
        dateLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        subtitleLabel.textColor = Theme.textTertiary

        totalLabel.font = FontSupport.monospacedDigit(size: 22, weight: .semibold)
        totalLabel.textColor = Theme.textPrimary

        for (btn, symbol, label, action) in [
            (prevButton, "chevron.left", "Previous day", #selector(prevPressed)),
            (nextButton, "chevron.right", "Next day", #selector(nextPressed)),
            (closeButton, "xmark", "Close day inspector", #selector(closePressed))
        ] {
            btn.isBordered = false
            btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            btn.symbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
            btn.contentTintColor = Theme.textSecondary
            btn.setAccessibilityLabel(label)
            btn.target = self
            btn.action = action
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 24),
                btn.heightAnchor.constraint(equalToConstant: 24)
            ])
        }

        let navStack = NSStackView(views: [prevButton, nextButton, closeButton])
        navStack.orientation = .horizontal
        navStack.alignment = .centerY
        navStack.spacing = 2
        navStack.translatesAutoresizingMaskIntoConstraints = false

        let headerText = NSStackView(views: [dateLabel, subtitleLabel])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 2
        headerText.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerText)
        header.addSubview(navStack)
        header.addSubview(totalLabel)
        NSLayoutConstraint.activate([
            headerText.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            headerText.topAnchor.constraint(equalTo: header.topAnchor, constant: 14),
            headerText.trailingAnchor.constraint(lessThanOrEqualTo: navStack.leadingAnchor, constant: -8),

            navStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            navStack.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),

            totalLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            totalLabel.topAnchor.constraint(equalTo: headerText.bottomAnchor, constant: 10),
            totalLabel.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -12)
        ])

        statusBanner.font = FontSupport.system(size: 11, weight: .regular)
        statusBanner.textColor = Theme.textTertiary
        statusBanner.maximumNumberOfLines = 0
        statusBanner.isHidden = true

        for hdr in [artistsHeader, songsHeader] {
            hdr.font = FontSupport.system(size: 10.5, weight: .semibold)
            hdr.textColor = Theme.textTertiary
        }

        artistsStack.orientation = .vertical
        artistsStack.alignment = .width
        artistsStack.spacing = 4

        songsStack.orientation = .vertical
        songsStack.alignment = .width
        songsStack.spacing = 4

        unassignedLabel.font = FontSupport.system(size: 11, weight: .regular)
        unassignedLabel.textColor = Theme.textTertiary
        unassignedLabel.maximumNumberOfLines = 0
        unassignedLabel.isHidden = true

        showAllButton.target = self
        showAllButton.action = #selector(toggleShowAll)
        showAllButton.isHidden = true

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 20, right: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for v in [statusBanner, artistsHeader, artistsStack, songsHeader, songsStack, showAllButton, unassignedLabel] as [NSView] {
            contentStack.addArrangedSubview(v)
            if v !== showAllButton {
                v.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32).isActive = true
            }
        }

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: doc.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor)
        ])

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = doc
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        leadingDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leadingDivider)
        addSubview(header)
        addSubview(headerDivider)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            leadingDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            leadingDivider.topAnchor.constraint(equalTo: topAnchor),
            leadingDivider.bottomAnchor.constraint(equalTo: bottomAnchor),

            header.leadingAnchor.constraint(equalTo: leadingDivider.trailingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),

            headerDivider.leadingAnchor.constraint(equalTo: leadingDivider.trailingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),

            scrollView.leadingAnchor.constraint(equalTo: leadingDivider.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor)
        ])
    }

    func refreshAppearance() {
        setLayerBackground(Theme.sidebar)
        dateLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textTertiary
        totalLabel.textColor = Theme.textPrimary
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func clear() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        selectedDayISO = nil
        summary = nil
        showingAllSongs = false
        dateLabel.stringValue = "Select a day"
        subtitleLabel.stringValue = "Click any day cell to inspect"
        totalLabel.stringValue = "—"
        statusBanner.isHidden = true
        artistsHeader.isHidden = true
        songsHeader.isHidden = true
        showAllButton.isHidden = true
        unassignedLabel.isHidden = true
        clearStack(artistsStack)
        clearStack(songsStack)
    }

    /// Loads day detail using Phase 3 `externalProvider` if installed, or falls back to
    /// `DayDetailLoadCache` / `DayDetailBuilder` for snapshots without DuckDB.
    func load(
        isoDay: String,
        store: DashboardStore,
        selectedArtistIndex: Int?,
        canStepPrevious: Bool,
        canStepNext: Bool
    ) {
        selectedDayISO = isoDay
        showingAllSongs = false
        prevButton.isEnabled = canStepPrevious
        nextButton.isEnabled = canStepNext

        loadGeneration &+= 1
        let gen = loadGeneration
        loadTask?.cancel()
        loadTask = nil

        if let provider = externalProvider {
            let placeholder = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: nil,
                isArchiveLoading: true,
                selectedArtistIndex: selectedArtistIndex
            )
            if let placeholder { apply(summary: placeholder) }
            loadTask = Task { [weak self] in
                let result = await provider(isoDay)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == gen, let result else { return }
                    self.apply(summary: result)
                }
            }
            return
        }

        let hasDaysFile: Bool = {
            guard let url = DayDetailArchive.siblingURL(beside: store.sourcePath) else { return false }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }()

        if !hasDaysFile {
            if let fallback = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: nil,
                isArchiveLoading: false,
                selectedArtistIndex: selectedArtistIndex
            ) {
                apply(summary: fallback)
            }
            return
        }

        if let loading = DayDetailBuilder.build(
            isoDay: isoDay,
            store: store,
            archive: nil,
            isArchiveLoading: true,
            selectedArtistIndex: selectedArtistIndex
        ) {
            apply(summary: loading)
        }

        let cache = loadCache
        let path = store.sourcePath
        loadTask = Task { [weak self] in
            let result = await cache.load(beside: path)
            guard !Task.isCancelled else { return }
            let archive: DayDetailArchive?
            if case .loaded(let loaded, _) = result {
                archive = loaded
            } else {
                archive = nil
            }
            await MainActor.run {
                guard let self, self.loadGeneration == gen else { return }
                if let resolved = DayDetailBuilder.build(
                    isoDay: isoDay,
                    store: store,
                    archive: archive,
                    isArchiveLoading: false,
                    selectedArtistIndex: selectedArtistIndex
                ) {
                    self.apply(summary: resolved)
                }
            }
        }
    }

    func apply(summary: DayDetailSummary) {
        self.summary = summary
        if let civil = CivilDate.parseISO(summary.isoDay) {
            dateLabel.stringValue = civil.monthDayYear
            subtitleLabel.stringValue = CivilDate.weekdayNames[civil.weekdayIndex]
        } else {
            dateLabel.stringValue = summary.isoDay
            subtitleLabel.stringValue = ""
        }
        totalLabel.stringValue = FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)

        switch summary.source {
        case .loadingDaysFile:
            statusBanner.stringValue = "Loading track breakdown…"
            statusBanner.isHidden = false
        case .legacyFallback:
            statusBanner.stringValue = "Showing store aggregates (no sibling days.json or DuckDB detail yet)."
            statusBanner.isHidden = false
        case .daysFile:
            if let filter = summary.filteredArtistName {
                statusBanner.stringValue = "Filtered to \(filter) · day total \(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds))"
                statusBanner.isHidden = false
            } else {
                statusBanner.isHidden = true
            }
        }

        rebuildArtists(summary.artists)
        rebuildSongs(summary.songs)

        if summary.unassignedTotalMilliseconds > 0 {
            unassignedLabel.stringValue = "Unassigned: \(FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds))"
            unassignedLabel.isHidden = false
        } else {
            unassignedLabel.isHidden = true
        }
    }

    private func rebuildArtists(_ artists: [DayDetailSummary.ArtistItem]) {
        clearStack(artistsStack)
        artistsHeader.isHidden = artists.isEmpty
        let maxMs = max(1, artists.map(\.milliseconds).max() ?? 1)
        for artist in artists.prefix(12) {
            let row = InspectorArtistRow(artist: artist, ratio: CGFloat(artist.milliseconds) / CGFloat(maxMs)) { [weak self] idx in
                if let idx { self?.onToggleArtist?(idx) }
            }
            artistsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: artistsStack.widthAnchor).isActive = true
        }
    }

    private func rebuildSongs(_ songs: [DayDetailSummary.SongItem]) {
        clearStack(songsStack)
        songsHeader.isHidden = songs.isEmpty
        let visible = showingAllSongs ? songs : Array(songs.prefix(initialSongCap))
        for song in visible {
            let row = InspectorSongRow(song: song) { [weak self] in
                guard let title = song.title, !title.isEmpty else { return }
                self?.onOpenDetail?(.song(id: nil, title: title, artist: song.artist))
            }
            songsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: songsStack.widthAnchor).isActive = true
        }
        let hasMore = songs.count > initialSongCap
        showAllButton.isHidden = !hasMore
        showAllButton.title = showingAllSongs ? "Show fewer" : "Show all \(songs.count)"
    }

    private func clearStack(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    @objc private func prevPressed() { onStepDay?(-1) }
    @objc private func nextPressed() { onStepDay?(1) }
    @objc private func closePressed() { onClose?() }

    @objc private func toggleShowAll() {
        showingAllSongs.toggle()
        if let summary { rebuildSongs(summary.songs) }
    }
}

// MARK: - Compact Drawer Rows

private final class InspectorArtistRow: NSControl {
    private let artistIndex: Int?
    private let onClick: (Int?) -> Void

    init(artist: DayDetailSummary.ArtistItem, ratio: CGFloat, onClick: @escaping (Int?) -> Void) {
        self.artistIndex = artist.isUnassigned ? nil : artist.artistIndex
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: artist.name)
        name.font = FontSupport.system(size: 12, weight: .medium)
        name.textColor = artist.isUnassigned ? Theme.textTertiary : Theme.textPrimary
        name.lineBreakMode = .byTruncatingTail
        name.translatesAutoresizingMaskIntoConstraints = false

        let dur = NSTextField(labelWithString: FormatSupport.formatDuration(milliseconds: artist.milliseconds))
        dur.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
        dur.textColor = Theme.textSecondary
        dur.setContentCompressionResistancePriority(.required, for: .horizontal)
        dur.translatesAutoresizingMaskIntoConstraints = false

        let track = NSView()
        track.wantsLayer = true
        track.layer?.backgroundColor = Theme.hairline.cgColor
        track.layer?.cornerRadius = 1.5
        track.translatesAutoresizingMaskIntoConstraints = false

        let fill = NSView()
        fill.wantsLayer = true
        fill.layer?.backgroundColor = (artist.isUnassigned ? Theme.mutedBar : Theme.raspberrySoft).withAlphaComponent(0.75).cgColor
        fill.layer?.cornerRadius = 1.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        addSubview(name)
        addSubview(dur)
        addSubview(track)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),

            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            name.trailingAnchor.constraint(lessThanOrEqualTo: dur.leadingAnchor, constant: -8),

            dur.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            dur.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),

            track.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 3),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.03, min(1.0, ratio)))
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel("\(artist.name), \(dur.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onClick(artistIndex)
    }
}

private final class InspectorSongRow: NSControl {
    private let onClick: () -> Void

    init(song: DayDetailSummary.SongItem, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: song.title ?? "Untitled / missing metadata")
        title.font = FontSupport.system(size: 12, weight: .medium)
        title.textColor = song.title == nil ? Theme.textTertiary : Theme.textPrimary
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let artist = NSTextField(labelWithString: song.artist ?? "Unknown artist")
        artist.font = FontSupport.system(size: 10.5, weight: .regular)
        artist.textColor = Theme.textTertiary
        artist.lineBreakMode = .byTruncatingTail
        artist.translatesAutoresizingMaskIntoConstraints = false

        let dur = NSTextField(labelWithString: FormatSupport.formatDuration(milliseconds: song.milliseconds))
        dur.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
        dur.textColor = Theme.textSecondary
        dur.setContentCompressionResistancePriority(.required, for: .horizontal)
        dur.translatesAutoresizingMaskIntoConstraints = false

        addSubview(title)
        addSubview(artist)
        addSubview(dur)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),

            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            title.trailingAnchor.constraint(lessThanOrEqualTo: dur.leadingAnchor, constant: -8),

            artist.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            artist.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            artist.trailingAnchor.constraint(lessThanOrEqualTo: dur.leadingAnchor, constant: -8),

            dur.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            dur.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel("\(title.stringValue) by \(artist.stringValue), \(dur.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}
