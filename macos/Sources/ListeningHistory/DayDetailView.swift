import AppKit

/// Native inline day drilldown panel rendered inside the Overview detail pane
/// directly below the daily bar chart. Supports full `days.json` detail and
/// honest legacy fallback to `dashboard.json` aggregates.
final class DayDetailView: NSView {
    var covers: CoverLibrary?
    static let initialSongLimit = 15
    static let initialArtistLimit = 8
    private static let immediateSongExpansionLimit = 80
    private static let firstAsyncSongBatch = 30
    private static let subsequentAsyncSongBatch = 30

    var onClose: (() -> Void)?
    var onStepDay: ((Int) -> Void)?
    var onToggleArtist: ((Int) -> Void)?
    var onOpenDetail: ((MusicRoute) -> Void)?

    private(set) var summary: DayDetailSummary?
    private(set) var showAllSongs = false
    private(set) var showAllArtists = false
    private(set) var displayedSongRows: [DayDetailSummary.SongItem] = []
    private(set) var displayedArtistRows: [DayDetailSummary.ArtistItem] = []
    private(set) var displayedReasonRows: [DayDetailSummary.ReasonItem] = []

    let previousButton = NSButton()
    let nextButton = NSButton()
    let closeButton = NSButton()
    let showAllSongsButton = AccentButton(title: "Show all")
    let showAllArtistsButton = AccentButton(title: "Show all")
    let statusBannerLabel = NSTextField(wrappingLabelWithString: "")

    private let eyebrowLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let filterPill = NSView()
    private let filterPillLabel = NSTextField(labelWithString: "")

    private let totalMetric = DayMetricChip(title: "RECORDED")
    private let artistsMetric = DayMetricChip(title: "ARTISTS")
    private let songsMetric = DayMetricChip(title: "SONGS")
    private let unassignedMetric = DayMetricChip(title: "UNASSIGNED")

    private let statusBanner = NSView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")

    private let splitContainer = NSView()
    private let songsSection = NSView()
    private let songsHeaderCount = NSTextField(labelWithString: "")
    private let songsListStack = DaySongListContainerView()
    private var songRowViews: [DaySongRowView] = []
    private var songExpansionTask: Task<Void, Never>?
    private var songExpansionGeneration = 0
    private var renderedSongShowPlays = false
    private var renderedSongMaxPlays = 1
    private var renderedSongMaxMs: Int64 = 1
    var realizedSongRows: [NSView] { songRowViews }

    private let sideColumn = NSStackView()
    private let artistsSection = NSView()
    private let artistsHeaderCount = NSTextField(labelWithString: "")
    private let artistsListStack = NSStackView()
    private let reasonsSection = NSView()
    private let reasonsHeaderCount = NSTextField(labelWithString: "")
    private let reasonsListStack = NSStackView()

    private var wideConstraints: [NSLayoutConstraint] = []
    private var narrowConstraints: [NSLayoutConstraint] = []
    private var noSongsConstraints: [NSLayoutConstraint] = []
    private enum LayoutMode { case wide, compact, sideOnly }
    private var layoutMode: LayoutMode = .wide
    private let dividerRule = HairlineView(axis: .vertical, color: Theme.hairline)

    // Async drill-down loading state. Generation increments on every request so
    // a late completion for an earlier day or artist filter is discarded.
    private var loadGeneration = 0
    private var activeLoadTask: Task<Void, Never>?
    internal var loadCache: DayDetailLoadCache = .shared

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        activeLoadTask?.cancel()
        songExpansionTask?.cancel()
    }

    override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue {
                cancelSongExpansion()
            }
        }
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        layer?.shadowColor = Theme.cardShadowColor.cgColor
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        applySurfaceColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Day detail")

        eyebrowLabel.font = FontSupport.system(size: 9.5, weight: .semibold)
        eyebrowLabel.textColor = Theme.raspberryDeep

        dateLabel.font = FontSupport.system(size: 17, weight: .semibold)
        dateLabel.textColor = Theme.textPrimary
        dateLabel.lineBreakMode = .byTruncatingTail
        dateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = FontSupport.system(size: 12, weight: .regular)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterPill.wantsLayer = true
        filterPill.layer?.cornerRadius = 10
        filterPill.layer?.cornerCurve = .continuous
        filterPill.isHidden = true
        filterPill.translatesAutoresizingMaskIntoConstraints = false
        filterPillLabel.font = FontSupport.system(size: 11, weight: .semibold)
        filterPillLabel.textColor = Theme.raspberryDeep
        filterPillLabel.lineBreakMode = .byTruncatingTail
        filterPillLabel.translatesAutoresizingMaskIntoConstraints = false
        filterPill.addSubview(filterPillLabel)
        NSLayoutConstraint.activate([
            filterPillLabel.leadingAnchor.constraint(equalTo: filterPill.leadingAnchor, constant: 8),
            filterPillLabel.trailingAnchor.constraint(equalTo: filterPill.trailingAnchor, constant: -8),
            filterPillLabel.topAnchor.constraint(equalTo: filterPill.topAnchor, constant: 2.5),
            filterPillLabel.bottomAnchor.constraint(equalTo: filterPill.bottomAnchor, constant: -2.5),
            filterPill.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
        ])

        let eyebrowRow = NSStackView(views: [eyebrowLabel, filterPill])
        eyebrowRow.orientation = .horizontal
        eyebrowRow.alignment = .centerY
        eyebrowRow.spacing = 8

        let titleStack = NSStackView(views: [eyebrowRow, dateLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        configureIconButton(previousButton, symbol: "chevron.left", label: "Previous day", tip: "Previous day (←)")
        previousButton.target = self
        previousButton.action = #selector(previousAction)

        configureIconButton(nextButton, symbol: "chevron.right", label: "Next day", tip: "Next day (→)")
        nextButton.target = self
        nextButton.action = #selector(nextAction)

        configureIconButton(closeButton, symbol: "xmark", label: "Close day detail", tip: "Clear selected day (Esc)")
        closeButton.target = self
        closeButton.action = #selector(closeAction)

        let controlsStack = NSStackView(views: [previousButton, nextButton, closeButton])
        controlsStack.orientation = .horizontal
        controlsStack.alignment = .centerY
        controlsStack.spacing = 4
        controlsStack.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(controlsStack)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: controlsStack.leadingAnchor, constant: -12),
            controlsStack.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            controlsStack.topAnchor.constraint(equalTo: headerRow.topAnchor, constant: 2)
        ])

        let metricsRow = NSStackView(views: [totalMetric, artistsMetric, songsMetric, unassignedMetric])
        metricsRow.orientation = .horizontal
        metricsRow.alignment = .top
        metricsRow.spacing = 20
        metricsRow.translatesAutoresizingMaskIntoConstraints = false

        statusBanner.wantsLayer = true
        statusBanner.layer?.cornerRadius = 8
        statusBanner.layer?.cornerCurve = .continuous
        statusBanner.isHidden = true
        statusBanner.translatesAutoresizingMaskIntoConstraints = false
        statusBannerLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        statusBannerLabel.textColor = Theme.textSecondary
        statusBannerLabel.maximumNumberOfLines = 0
        statusBannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        statusBanner.addSubview(statusBannerLabel)
        NSLayoutConstraint.activate([
            statusBannerLabel.leadingAnchor.constraint(equalTo: statusBanner.leadingAnchor, constant: 12),
            statusBannerLabel.trailingAnchor.constraint(equalTo: statusBanner.trailingAnchor, constant: -12),
            statusBannerLabel.topAnchor.constraint(equalTo: statusBanner.topAnchor, constant: 8),
            statusBannerLabel.bottomAnchor.constraint(equalTo: statusBanner.bottomAnchor, constant: -8)
        ])

        emptyLabel.font = FontSupport.system(size: 13, weight: .regular)
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.isHidden = true

        // Songs section
        let songsTitle = NSTextField(labelWithString: "Songs")
        songsTitle.font = FontSupport.system(size: 13, weight: .semibold)
        songsTitle.textColor = Theme.textPrimary
        songsHeaderCount.font = FontSupport.monospacedDigit(size: 11.5, weight: .regular)
        songsHeaderCount.textColor = Theme.textTertiary
        showAllSongsButton.activeStyle = true
        showAllSongsButton.target = self
        showAllSongsButton.action = #selector(toggleAllSongsAction)
        showAllSongsButton.isHidden = true

        let songsHeaderLeft = NSStackView(views: [songsTitle, songsHeaderCount])
        songsHeaderLeft.orientation = .horizontal
        songsHeaderLeft.alignment = .firstBaseline
        songsHeaderLeft.spacing = 6
        songsHeaderLeft.translatesAutoresizingMaskIntoConstraints = false
        showAllSongsButton.translatesAutoresizingMaskIntoConstraints = false

        let songsHeader = NSView()
        songsHeader.translatesAutoresizingMaskIntoConstraints = false
        songsHeader.addSubview(songsHeaderLeft)
        songsHeader.addSubview(showAllSongsButton)
        NSLayoutConstraint.activate([
            songsHeaderLeft.leadingAnchor.constraint(equalTo: songsHeader.leadingAnchor),
            songsHeaderLeft.topAnchor.constraint(equalTo: songsHeader.topAnchor),
            songsHeaderLeft.bottomAnchor.constraint(equalTo: songsHeader.bottomAnchor),
            showAllSongsButton.trailingAnchor.constraint(equalTo: songsHeader.trailingAnchor),
            showAllSongsButton.centerYAnchor.constraint(equalTo: songsHeader.centerYAnchor),
            showAllSongsButton.leadingAnchor.constraint(greaterThanOrEqualTo: songsHeaderLeft.trailingAnchor, constant: 8)
        ])

        songsListStack.translatesAutoresizingMaskIntoConstraints = false

        songsSection.translatesAutoresizingMaskIntoConstraints = false
        songsSection.addSubview(songsHeader)
        songsSection.addSubview(songsListStack)
        NSLayoutConstraint.activate([
            songsHeader.leadingAnchor.constraint(equalTo: songsSection.leadingAnchor),
            songsHeader.trailingAnchor.constraint(equalTo: songsSection.trailingAnchor),
            songsHeader.topAnchor.constraint(equalTo: songsSection.topAnchor),
            songsListStack.leadingAnchor.constraint(equalTo: songsSection.leadingAnchor),
            songsListStack.trailingAnchor.constraint(equalTo: songsSection.trailingAnchor),
            songsListStack.topAnchor.constraint(equalTo: songsHeader.bottomAnchor, constant: 6),
            songsListStack.bottomAnchor.constraint(lessThanOrEqualTo: songsSection.bottomAnchor)
        ])

        // Artists section
        let artistsTitle = NSTextField(labelWithString: "Artists")
        artistsTitle.font = FontSupport.system(size: 13, weight: .semibold)
        artistsTitle.textColor = Theme.textPrimary
        artistsHeaderCount.font = FontSupport.monospacedDigit(size: 11.5, weight: .regular)
        artistsHeaderCount.textColor = Theme.textTertiary
        showAllArtistsButton.activeStyle = true
        showAllArtistsButton.target = self
        showAllArtistsButton.action = #selector(toggleAllArtistsAction)
        showAllArtistsButton.isHidden = true

        let artistsHeaderLeft = NSStackView(views: [artistsTitle, artistsHeaderCount])
        artistsHeaderLeft.orientation = .horizontal
        artistsHeaderLeft.alignment = .firstBaseline
        artistsHeaderLeft.spacing = 6
        artistsHeaderLeft.translatesAutoresizingMaskIntoConstraints = false
        showAllArtistsButton.translatesAutoresizingMaskIntoConstraints = false

        let artistsHeader = NSView()
        artistsHeader.translatesAutoresizingMaskIntoConstraints = false
        artistsHeader.addSubview(artistsHeaderLeft)
        artistsHeader.addSubview(showAllArtistsButton)
        NSLayoutConstraint.activate([
            artistsHeaderLeft.leadingAnchor.constraint(equalTo: artistsHeader.leadingAnchor),
            artistsHeaderLeft.topAnchor.constraint(equalTo: artistsHeader.topAnchor),
            artistsHeaderLeft.bottomAnchor.constraint(equalTo: artistsHeader.bottomAnchor),
            showAllArtistsButton.trailingAnchor.constraint(equalTo: artistsHeader.trailingAnchor),
            showAllArtistsButton.centerYAnchor.constraint(equalTo: artistsHeader.centerYAnchor),
            showAllArtistsButton.leadingAnchor.constraint(greaterThanOrEqualTo: artistsHeaderLeft.trailingAnchor, constant: 8)
        ])

        artistsListStack.orientation = .vertical
        artistsListStack.alignment = .width
        artistsListStack.spacing = 2
        artistsListStack.translatesAutoresizingMaskIntoConstraints = false

        artistsSection.translatesAutoresizingMaskIntoConstraints = false
        artistsSection.addSubview(artistsHeader)
        artistsSection.addSubview(artistsListStack)
        NSLayoutConstraint.activate([
            artistsHeader.leadingAnchor.constraint(equalTo: artistsSection.leadingAnchor),
            artistsHeader.trailingAnchor.constraint(equalTo: artistsSection.trailingAnchor),
            artistsHeader.topAnchor.constraint(equalTo: artistsSection.topAnchor),
            artistsListStack.leadingAnchor.constraint(equalTo: artistsSection.leadingAnchor),
            artistsListStack.trailingAnchor.constraint(equalTo: artistsSection.trailingAnchor),
            artistsListStack.topAnchor.constraint(equalTo: artistsHeader.bottomAnchor, constant: 6),
            artistsListStack.bottomAnchor.constraint(lessThanOrEqualTo: artistsSection.bottomAnchor)
        ])

        // Unassigned reasons section
        let reasonsTitle = NSTextField(labelWithString: "Unassigned reasons")
        reasonsTitle.font = FontSupport.system(size: 13, weight: .semibold)
        reasonsTitle.textColor = Theme.textPrimary
        reasonsHeaderCount.font = FontSupport.monospacedDigit(size: 11.5, weight: .regular)
        reasonsHeaderCount.textColor = Theme.textTertiary

        let reasonsHeader = NSStackView(views: [reasonsTitle, reasonsHeaderCount])
        reasonsHeader.orientation = .horizontal
        reasonsHeader.alignment = .firstBaseline
        reasonsHeader.spacing = 6
        reasonsHeader.translatesAutoresizingMaskIntoConstraints = false

        reasonsListStack.orientation = .vertical
        reasonsListStack.alignment = .width
        reasonsListStack.spacing = 4
        reasonsListStack.translatesAutoresizingMaskIntoConstraints = false

        reasonsSection.translatesAutoresizingMaskIntoConstraints = false
        reasonsSection.addSubview(reasonsHeader)
        reasonsSection.addSubview(reasonsListStack)
        NSLayoutConstraint.activate([
            reasonsHeader.leadingAnchor.constraint(equalTo: reasonsSection.leadingAnchor),
            reasonsHeader.trailingAnchor.constraint(equalTo: reasonsSection.trailingAnchor),
            reasonsHeader.topAnchor.constraint(equalTo: reasonsSection.topAnchor),
            reasonsListStack.leadingAnchor.constraint(equalTo: reasonsSection.leadingAnchor),
            reasonsListStack.trailingAnchor.constraint(equalTo: reasonsSection.trailingAnchor),
            reasonsListStack.topAnchor.constraint(equalTo: reasonsHeader.bottomAnchor, constant: 6),
            reasonsListStack.bottomAnchor.constraint(lessThanOrEqualTo: reasonsSection.bottomAnchor)
        ])

        sideColumn.orientation = .vertical
        sideColumn.alignment = .width
        sideColumn.spacing = 16
        sideColumn.translatesAutoresizingMaskIntoConstraints = false
        sideColumn.addArrangedSubview(artistsSection)
        sideColumn.addArrangedSubview(reasonsSection)

        splitContainer.translatesAutoresizingMaskIntoConstraints = false
        splitContainer.addSubview(songsSection)
        splitContainer.addSubview(dividerRule)
        splitContainer.addSubview(sideColumn)

        wideConstraints = [
            songsSection.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),
            songsSection.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            songsSection.bottomAnchor.constraint(lessThanOrEqualTo: splitContainer.bottomAnchor),

            dividerRule.leadingAnchor.constraint(equalTo: songsSection.trailingAnchor, constant: 20),
            dividerRule.topAnchor.constraint(equalTo: splitContainer.topAnchor, constant: 2),
            dividerRule.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor, constant: -2),

            sideColumn.leadingAnchor.constraint(equalTo: dividerRule.trailingAnchor, constant: 20),
            sideColumn.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            sideColumn.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            sideColumn.bottomAnchor.constraint(lessThanOrEqualTo: splitContainer.bottomAnchor),
            sideColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 230),
            sideColumn.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            sideColumn.widthAnchor.constraint(equalTo: songsSection.widthAnchor, multiplier: 0.6).withDayPriority(.defaultLow)
        ]

        narrowConstraints = [
            songsSection.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),
            songsSection.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            songsSection.topAnchor.constraint(equalTo: splitContainer.topAnchor),

            sideColumn.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),
            sideColumn.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            sideColumn.topAnchor.constraint(equalTo: songsSection.bottomAnchor, constant: 16),
            sideColumn.bottomAnchor.constraint(lessThanOrEqualTo: splitContainer.bottomAnchor)
        ]

        noSongsConstraints = [
            songsSection.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),
            songsSection.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            songsSection.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            songsSection.bottomAnchor.constraint(lessThanOrEqualTo: splitContainer.bottomAnchor),

            sideColumn.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),
            sideColumn.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            sideColumn.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            sideColumn.bottomAnchor.constraint(lessThanOrEqualTo: splitContainer.bottomAnchor)
        ]

        NSLayoutConstraint.activate(wideConstraints)

        let topRule = HairlineView(axis: .horizontal, color: Theme.borderSubtle)
        let rootStack = NSStackView(views: [headerRow, metricsRow, statusBanner, topRule, emptyLabel, splitContainer])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),

            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            metricsRow.widthAnchor.constraint(lessThanOrEqualTo: rootStack.widthAnchor),
            statusBanner.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            topRule.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            splitContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])
    }

    private func applySurfaceColors() {
        setLayerBackground(Theme.surface)
        setLayerBorder(Theme.border)
        layer?.shadowOpacity = 0.4
        filterPill.setLayerBackground(Theme.raspberryTint)
        statusBanner.setLayerBackground(Theme.surfaceSubtle)
    }

    func refreshAppearance() {
        guard layer != nil else { return }
        applySurfaceColors()
        for button in [previousButton, nextButton, closeButton] {
            button.layer?.backgroundColor = resolvedCGColor(Theme.surfaceSubtle)
            button.contentTintColor = Theme.textSecondary
        }
        eyebrowLabel.textColor = Theme.raspberryDeep
        filterPillLabel.textColor = Theme.raspberryDeep
        dateLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textSecondary
        statusBannerLabel.textColor = Theme.textSecondary
        for row in songRowViews {
            row.refreshAppearance()
        }
    }

    private func configureIconButton(_ button: NSButton, symbol: String, label: String, tip: String) {
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.cornerCurve = .continuous
        button.setLayerBackground(Theme.surfaceSubtle)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.symbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
        button.contentTintColor = Theme.textSecondary
        button.toolTip = tip
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    override func layout() {
        super.layout()
        updateLayoutMode()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: 14,
            cornerHeight: 14,
            transform: nil
        )
    }

    private func updateLayoutMode() {
        let showSongs = !songsSection.isHidden
        let compact = bounds.width > 0 && bounds.width < 690
        let mode: LayoutMode = !showSongs ? .sideOnly : (compact ? .compact : .wide)
        guard mode != layoutMode else {
            dividerRule.isHidden = !showSongs || mode != .wide
            return
        }
        switch layoutMode {
        case .wide:
            NSLayoutConstraint.deactivate(wideConstraints)
        case .compact:
            NSLayoutConstraint.deactivate(narrowConstraints)
        case .sideOnly:
            NSLayoutConstraint.deactivate(noSongsConstraints)
        }
        layoutMode = mode
        switch mode {
        case .wide:
            NSLayoutConstraint.activate(wideConstraints)
        case .compact:
            NSLayoutConstraint.activate(narrowConstraints)
        case .sideOnly:
            NSLayoutConstraint.activate(noSongsConstraints)
        }
        dividerRule.isHidden = !showSongs || mode != .wide
    }

    func configure(
        summary: DayDetailSummary,
        canStepPrevious: Bool,
        canStepNext: Bool,
        resetExpansion: Bool = false
    ) {
        if resetExpansion || self.summary?.isoDay != summary.isoDay {
            showAllSongs = false
            showAllArtists = false
        }
        self.summary = summary
        previousButton.isEnabled = canStepPrevious
        nextButton.isEnabled = canStepNext
        previousButton.alphaValue = canStepPrevious ? 1 : 0.4
        nextButton.alphaValue = canStepNext ? 1 : 0.4

        let eyebrowText: String
        switch summary.source {
        case .daysFile:
            eyebrowText = summary.filteredArtistName != nil ? "DAY DETAIL · FILTERED" : "DAY DETAIL"
        case .legacyFallback:
            eyebrowText = "DAY SUMMARY · LEGACY FALLBACK"
        case .loadingDaysFile:
            eyebrowText = "DAY SUMMARY · LOADING SONGS"
        }
        eyebrowLabel.attributedStringValue = NSAttributedString(
            string: eyebrowText,
            attributes: [
                .font: FontSupport.system(size: 9.5, weight: .semibold),
                .foregroundColor: Theme.raspberryDeep,
                .kern: 0.85
            ]
        )
        dateLabel.stringValue = summary.displayDate

        if let artist = summary.filteredArtistName {
            filterPillLabel.stringValue = artist
            filterPill.isHidden = false
            subtitleLabel.stringValue = "\(FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)) of \(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds)) day total"
        } else {
            filterPill.isHidden = true
            if summary.source == .daysFile {
                let rowWord = summary.songs.count == 1 ? "row" : "rows"
                let artistWord = summary.attributedArtistCount == 1 ? "artist" : "artists"
                var parts = [
                    "\(summary.songs.count) grouped \(rowWord)",
                    "\(summary.attributedArtistCount) \(artistWord)"
                ]
                if summary.missingTitleRowCount > 0 {
                    parts.append("\(summary.missingTitleRowCount) missing \(summary.missingTitleRowCount == 1 ? "title" : "titles")")
                }
                subtitleLabel.stringValue = parts.joined(separator: " · ")
            } else {
                let artistWord = summary.attributedArtistCount == 1 ? "artist" : "artists"
                subtitleLabel.stringValue = "\(summary.attributedArtistCount) \(artistWord) from dashboard aggregates"
            }
        }

        totalMetric.update(value: FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds))
        artistsMetric.update(value: "\(summary.attributedArtistCount)")
        if summary.source == .daysFile {
            songsMetric.isHidden = false
            songsMetric.update(value: "\(summary.songs.count)")
        } else {
            songsMetric.isHidden = true
        }
        unassignedMetric.isHidden = !summary.hasUnassigned
        unassignedMetric.update(value: FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds))

        // Status banner for fallback, loading, or total mismatch.
        if !summary.totalsMatchDashboard {
            statusBannerLabel.stringValue = "Note: days.json total (\(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds))) differs from dashboard.json for this date. Regenerate both with `just dashboard`."
            statusBanner.isHidden = false
        } else if summary.source == .loadingDaysFile {
            statusBannerLabel.stringValue = "Loading song-level detail from analysis/local/days.json… Showing dashboard totals in the meantime."
            statusBanner.isHidden = false
        } else if summary.source == .legacyFallback {
            statusBannerLabel.stringValue = "Song titles, albums, and unassigned reasons require analysis/local/days.json beside dashboard.json. Run `just dashboard` to generate it. Showing daily totals from dashboard.json."
            statusBanner.isHidden = false
        } else {
            statusBanner.isHidden = true
        }

        // Empty state handling
        if let emptyMessage = summary.emptyMessage {
            clearSongRows()
            emptyLabel.stringValue = emptyMessage
            emptyLabel.isHidden = false
            splitContainer.isHidden = true
            displayedSongRows = []
            displayedArtistRows = []
            displayedReasonRows = []
            setAccessibilityLabel("Day detail for \(summary.displayDate). \(emptyMessage)")
            return
        }
        emptyLabel.isHidden = true
        splitContainer.isHidden = false

        // Populate songs list (only when days.json is loaded).
        let showSongs = (summary.source == .daysFile)
        songsSection.isHidden = !showSongs
        dividerRule.isHidden = !showSongs || layoutMode != .wide
        updateLayoutMode()

        clearSongRows()
        if showSongs {
            renderedSongShowPlays = summary.playCountsAvailable
            renderedSongMaxPlays = max(summary.songs.reduce(0) { max($0, $1.plays ?? 0) }, 1)
            renderedSongMaxMs = max(summary.songs.reduce(Int64(0)) { max($0, $1.milliseconds) }, 1)
            let total = summary.songs.count
            if showAllSongs {
                displayedSongRows = summary.songs
                if total <= Self.immediateSongExpansionLimit {
                    appendSongRows(summary: summary, start: 0, end: total)
                } else {
                    let firstTarget = min(total, Self.firstAsyncSongBatch)
                    appendSongRows(summary: summary, start: 0, end: firstTarget)
                    scheduleSongExpansion(summary: summary, start: firstTarget, total: total)
                }
                updateSongsHeaderAndButton(summary: summary, displayedCount: total, fullExpansion: true)
            } else {
                let target = min(total, Self.initialSongLimit)
                appendSongRows(summary: summary, start: 0, end: target)
                displayedSongRows = Array(summary.songs.prefix(target))
                updateSongsHeaderAndButton(summary: summary, displayedCount: target, fullExpansion: false)
            }
        } else {
            displayedSongRows = []
            showAllSongsButton.isHidden = true
        }

        // Populate artists list.
        for sub in artistsListStack.arrangedSubviews {
            artistsListStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let maxArtistMs = max(summary.artists.map(\.milliseconds).max() ?? 0, 1)
        let visibleArtists = showAllArtists ? summary.artists : Array(summary.artists.prefix(Self.initialArtistLimit))
        displayedArtistRows = visibleArtists
        artistsHeaderCount.stringValue = summary.artists.count > visibleArtists.count
            ? "\(visibleArtists.count) of \(summary.artists.count)"
            : "\(summary.artists.count)"
        if summary.artists.count > Self.initialArtistLimit {
            showAllArtistsButton.isHidden = false
            showAllArtistsButton.title = showAllArtists ? "Show top \(Self.initialArtistLimit)" : "Show all \(summary.artists.count)"
        } else {
            showAllArtistsButton.isHidden = true
        }
        for item in visibleArtists {
            let isFiltered = (summary.filteredArtistName != nil) && (
                (item.isUnassigned && summary.filteredArtistIsUnassigned)
                    || (!item.isUnassigned && !summary.filteredArtistIsUnassigned && item.name == summary.filteredArtistName)
            )
            let row = DayArtistRowControl(
                item: item,
                ratio: Double(item.milliseconds) / Double(maxArtistMs),
                isSelected: isFiltered
            ) { [weak self] artistIdx in
                self?.onToggleArtist?(artistIdx)
            }
            artistsListStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: artistsListStack.widthAnchor).isActive = true
        }

        // Populate unassigned reasons section.
        for sub in reasonsListStack.arrangedSubviews {
            reasonsListStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let showReasons = !summary.unassignedReasons.isEmpty
        reasonsSection.isHidden = !showReasons
        displayedReasonRows = summary.unassignedReasons
        if showReasons {
            reasonsHeaderCount.stringValue = FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds)
            for reason in summary.unassignedReasons {
                let row = DayReasonRowView(item: reason)
                reasonsListStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: reasonsListStack.widthAnchor).isActive = true
            }
        }

        setAccessibilityLabel(
            "Day detail for \(summary.displayDate), \(FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)), \(summary.attributedArtistCount) artists"
        )
    }

    // MARK: - Async drill-down loading
    //
    // Controller wiring (owned by DashboardWindowController, intentionally not
    // edited here):
    // 1. Add `private var selectedDayISO: String?` and
    //    `private var dayDetailView: DayDetailView?` to the controller.
    // 2. Insert the DayDetailView into the Overview `mainStack` directly after
    //    `chartSection` (before `sectionDivider`), initially hidden, and pin
    //    its width to `mainStack.widthAnchor`. Keep the synchronous
    //    `configure(summary:canStepPrevious:canStepNext:resetExpansion:)` path
    //    for callers that already hold a summary.
    // 3. Wire callbacks:
    //    - `onClose`: clear `selectedDayISO`, hide the view, and call
    //      `barChartView.setSelectedIndex(nil, notify: false)`.
    //    - `onStepDay`: compute the new index in
    //      `store.snapshot.chartBuckets` (the exact series passed to
    //      `barChartView.update`), set `selectedDayISO = bucket.isoStart`, and
    //      call `barChartView.setSelectedKey(bucket.key, notify: false)`.
    //    - `onToggleArtist`: if `dayDetailView.summary?.filteredArtistName != nil`
    //      and the clicked index matches the active artist (or both are
    //      unassigned), call `store.clearArtistFilter()`; otherwise call
    //      `store.toggleArtist(index:)`. Then `render(store.snapshot)`.
    // 4. Set `barChartView.onSelectBucket = { [weak self] index in ... }`.
    //    When day granularity is active, a non-nil index maps to
    //    `store.snapshot.chartBuckets[index].isoStart`; nil clears the day and
    //    hides the detail view. Also clear the day on Escape before clearing
    //    the artist filter, and hide it when switching away from Overview.
    // 5. Every time the selected day, store snapshot, or artist filter changes
    //    (including `render(_:)` after `toggleArtist`/`setRange`/`resetView`),
    //    call:
    //
    //        let detail = ensureDayDetailView()
    //        let buckets = store.snapshot.chartBuckets
    //        let dayIndex = buckets.firstIndex { $0.isoStart == selectedDayISO }
    //        detail.load(
    //            isoDay: selectedDayISO,
    //            store: store,
    //            dashboardPath: store.sourcePath,
    //            selectedArtistIndex: store.selectedArtistIndex,
    //            canStepPrevious: (dayIndex ?? 0) > 0,
    //            canStepNext: (dayIndex ?? buckets.count - 1) < buckets.count - 1
    //        )
    //
    //    This method updates the visible loading state immediately, parses
    //    `days.json` off the main actor through `DayDetailLoadCache.shared`,
    //    and ignores completions superseded by newer day/filter requests. Do
    //    not call `DayDetailArchive.load(beside:)` synchronously from the
    //    controller on drill-down.

    /// Starts an asynchronous day drill-down. Shows an immediate loading
    /// summary from dashboard aggregates, then applies the `days.json` summary
    /// only if this request is still the latest one. Duplicate requests share
    /// the cache's in-flight decode; a replaced file yields a fresh snapshot.
    @discardableResult
    func load(
        isoDay: String,
        store: DashboardStore,
        dashboardPath: String? = nil,
        selectedArtistIndex: Int? = nil,
        canStepPrevious: Bool,
        canStepNext: Bool,
        resetExpansion: Bool = false
    ) -> Task<Void, Never>? {
        loadGeneration &+= 1
        let generation = loadGeneration
        activeLoadTask?.cancel()
        activeLoadTask = nil

        guard let siblingURL = DayDetailArchive.siblingURL(beside: dashboardPath) else {
            guard let fallback = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: nil,
                isArchiveLoading: false,
                selectedArtistIndex: selectedArtistIndex
            ) else {
                summary = nil
                return nil
            }
            configure(
                summary: fallback,
                canStepPrevious: canStepPrevious,
                canStepNext: canStepNext,
                resetExpansion: resetExpansion
            )
            return nil
        }

        if let loading = DayDetailBuilder.build(
            isoDay: isoDay,
            store: store,
            archive: nil,
            isArchiveLoading: true,
            selectedArtistIndex: selectedArtistIndex
        ) {
            configure(
                summary: loading,
                canStepPrevious: canStepPrevious,
                canStepNext: canStepNext,
                resetExpansion: resetExpansion
            )
        }

        let cache = loadCache
        let task = Task { [weak self] in
            var result = await cache.load(fileURL: siblingURL)
            if case .stale = result, !Task.isCancelled {
                result = await cache.load(fileURL: siblingURL)
            }
            guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }

            let archive: DayDetailArchive?
            switch result {
            case .loaded(let loaded, _):
                archive = loaded
            case .missing, .invalid, .stale:
                archive = nil
            case .cancelled:
                return
            }
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: archive,
                isArchiveLoading: false,
                selectedArtistIndex: selectedArtistIndex
            ) else { return }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            self.configure(
                summary: summary,
                canStepPrevious: canStepPrevious,
                canStepNext: canStepNext
            )
        }
        activeLoadTask = task
        return task
    }

    @objc private func closeAction() {
        onClose?()
    }

    @objc private func previousAction() {
        onStepDay?(-1)
    }

    @objc private func nextAction() {
        onStepDay?(1)
    }

    private func clearSongRows() {
        cancelSongExpansion()
        songsListStack.removeAllRows()
        songRowViews.removeAll()
    }

    private func cancelSongExpansion() {
        songExpansionGeneration &+= 1
        songExpansionTask?.cancel()
        songExpansionTask = nil
    }

    private func appendSongRows(summary: DayDetailSummary, start: Int, end: Int) {
        guard start < end, start >= 0, end <= summary.songs.count else { return }
        for idx in start..<end {
            let item = summary.songs[idx]
            let ratio: Double
            if renderedSongShowPlays {
                ratio = item.plays.map { Double($0) / Double(renderedSongMaxPlays) } ?? 0
            } else {
                ratio = Double(item.milliseconds) / Double(renderedSongMaxMs)
            }
            let onOpenDetail = onOpenDetail
            let row = DaySongRowView(
                rank: idx + 1,
                item: item,
                covers: covers,
                ratio: ratio,
                showsPlayCounts: renderedSongShowPlays,
                onOpen: onOpenDetail == nil || item.title == nil ? nil : { [weak self] in
                    guard let self,
                          let route = MusicRoute.songLink(id: nil, title: item.title, artist: item.artist) else { return }
                    self.onOpenDetail?(route)
                }
            )
            songsListStack.appendRow(row)
            songRowViews.append(row)
        }
    }

    private func updateSongsHeaderAndButton(summary: DayDetailSummary, displayedCount: Int, fullExpansion: Bool) {
        let baseCount = summary.songs.count > displayedCount
            ? "\(displayedCount) of \(summary.songs.count)"
            : "\(summary.songs.count)"
        let sortNote = renderedSongShowPlays ? "sorted by plays" : "time · play counts not covered"
        songsHeaderCount.stringValue = "\(baseCount) · \(sortNote)"
        if summary.songs.count > Self.initialSongLimit {
            showAllSongsButton.isHidden = false
            let title = showAllSongs ? "Show top \(Self.initialSongLimit)" : "Show all \(summary.songs.count)"
            if showAllSongsButton.title != title { showAllSongsButton.title = title }
        } else {
            showAllSongsButton.isHidden = true
        }
    }

    private func trimSongRows(to target: Int) {
        guard songRowViews.count > target else { return }
        songsListStack.removeRows(from: target)
        songRowViews.removeSubrange(target...)
    }

    @objc private func toggleAllSongsAction() {
        guard let summary, summary.source == .daysFile else {
            showAllSongs.toggle()
            return
        }
        showAllSongs.toggle()
        cancelSongExpansion()
        renderedSongShowPlays = summary.playCountsAvailable
        renderedSongMaxPlays = max(summary.songs.reduce(0) { max($0, $1.plays ?? 0) }, 1)
        renderedSongMaxMs = max(summary.songs.reduce(Int64(0)) { max($0, $1.milliseconds) }, 1)

        if !showAllSongs {
            let target = min(summary.songs.count, Self.initialSongLimit)
            trimSongRows(to: target)
            let existing = min(songRowViews.count, target)
            if existing < target {
                appendSongRows(summary: summary, start: existing, end: target)
            }
            displayedSongRows = Array(summary.songs.prefix(target))
            updateSongsHeaderAndButton(summary: summary, displayedCount: target, fullExpansion: false)
            return
        }

        let total = summary.songs.count
        displayedSongRows = summary.songs
        if total <= Self.immediateSongExpansionLimit {
            appendSongRows(summary: summary, start: songRowViews.count, end: total)
            updateSongsHeaderAndButton(summary: summary, displayedCount: total, fullExpansion: true)
            return
        }

        let firstTarget = min(total, songRowViews.count + Self.firstAsyncSongBatch)
        appendSongRows(summary: summary, start: songRowViews.count, end: firstTarget)
        updateSongsHeaderAndButton(summary: summary, displayedCount: total, fullExpansion: true)
        scheduleSongExpansion(summary: summary, start: firstTarget, total: total)
    }

    private func scheduleSongExpansion(summary: DayDetailSummary, start: Int, total: Int) {
        let generation = songExpansionGeneration
        songExpansionTask = Task { @MainActor [weak self] in
            var next = start
            while next < total {
                try? await Task.sleep(nanoseconds: 1_000_000)
                guard let self, !Task.isCancelled, self.songExpansionGeneration == generation else { return }
                let end = min(total, next + Self.subsequentAsyncSongBatch)
                self.appendSongRows(summary: summary, start: next, end: end)
                next = end
            }
            guard let self, self.songExpansionGeneration == generation else { return }
            self.songExpansionTask = nil
        }
    }

    @objc private func toggleAllArtistsAction() {
        showAllArtists.toggle()
        if let summary {
            configure(summary: summary, canStepPrevious: previousButton.isEnabled, canStepNext: nextButton.isEnabled)
        }
    }
}

// MARK: - Subviews

private final class DayMetricChip: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "—")

    init(title: String) {
        super.init(frame: .zero)
        titleLabel.attributedStringValue = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 9.5, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 0.7
            ]
        )
        valueLabel.font = FontSupport.monospacedDigit(size: 16, weight: .semibold)
        valueLabel.textColor = Theme.textPrimary

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String) {
        valueLabel.stringValue = value
    }
}

private final class DaySongListContainerView: NSView {
    private var rows: [NSView] = []
    private var heightConstraint: NSLayoutConstraint?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let height = heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        heightConstraint = height
    }

    required init?(coder: NSCoder) { fatalError() }

    func appendRow(_ row: NSView) {
        rows.append(row)
        addSubview(row)
        updateHeight()
    }

    func removeRows(from index: Int) {
        guard index < rows.count else { return }
        for row in rows[index...] { row.removeFromSuperview() }
        rows.removeSubrange(index...)
        updateHeight()
    }

    func removeAllRows() {
        for row in rows { row.removeFromSuperview() }
        rows.removeAll()
        updateHeight()
    }

    private func updateHeight() {
        heightConstraint?.constant = CGFloat(rows.count) * 46
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        var y: CGFloat = 0
        for row in rows {
            let target = NSRect(x: 0, y: y, width: width, height: 46)
            if row.frame != target {
                row.frame = target
                row.needsLayout = true
            }
            y += 46
        }
    }
}

private final class DaySongRowView: NSView {
    private static let rankFont = FontSupport.monospacedDigit(size: 10.5, weight: .medium)
    private static let valueFont = FontSupport.monospacedDigit(size: 12, weight: .semibold)
    private static let detailFont = FontSupport.monospacedDigit(size: 10, weight: .regular)
    private static let rightParagraph: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        paragraph.lineBreakMode = .byTruncatingTail
        return paragraph
    }()

    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private var cover: AlbumArtView?
    private let rank: Int
    private var valueText = ""
    private var detailText = ""
    private var valueColor: NSColor = Theme.textPrimary
    private let isUnassigned: Bool
    private let clampedRatio: CGFloat
    private var valueTextWidth: CGFloat = 0
    private var detailTextWidth: CGFloat = 0
    private let onOpen: (() -> Void)?

    override var isFlipped: Bool { true }

    init(
        rank: Int,
        item: DayDetailSummary.SongItem,
        covers: CoverLibrary?,
        ratio: Double,
        showsPlayCounts: Bool = false,
        onOpen: (() -> Void)? = nil
    ) {
        self.rank = rank
        self.isUnassigned = item.isUnassignedArtist
        let clamped = ratio > 0 ? max(0.03, min(1.0, ratio)) : 0
        self.clampedRatio = CGFloat(clamped)
        self.onOpen = onOpen
        super.init(frame: .zero)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let title = item.title {
            titleLabel.stringValue = title
            titleLabel.font = FontSupport.system(size: 12.5, weight: .medium)
            titleLabel.textColor = Theme.textPrimary
        } else {
            titleLabel.stringValue = "Missing title"
            titleLabel.font = NSFontManager.shared.convert(FontSupport.system(size: 12.5, weight: .regular), toHaveTrait: .italicFontMask)
            titleLabel.textColor = Theme.textTertiary
        }
        titleLabel.toolTip = titleLabel.stringValue

        var metaParts: [String] = []
        metaParts.append(item.artist ?? UnassignedArtistStat.displayName)
        if let album = item.album { metaParts.append(album) }
        if let genre = item.genre { metaParts.append(genre) }
        if item.isUnassignedArtist, let reason = item.reason {
            metaParts.append(DayDetailReasonPresentation.label(for: reason))
        }
        metaLabel.stringValue = metaParts.joined(separator: " · ")
        metaLabel.font = FontSupport.system(size: 11, weight: .regular)
        metaLabel.textColor = item.isUnassignedArtist ? Theme.textTertiary : Theme.textSecondary
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.toolTip = metaLabel.stringValue

        let durationText = FormatSupport.formatDuration(milliseconds: item.milliseconds)
        var secondarySpeech = ""
        var valueColor = item.isUnassignedArtist ? Theme.textSecondary : Theme.textPrimary
        if showsPlayCounts {
            if let plays = item.plays {
                valueText = "\(plays) \(plays == 1 ? "play" : "plays")"
            } else {
                valueText = "— plays"
                valueColor = Theme.textTertiary
            }
            var secondary = durationText
            if let skips = item.skips, skips > 0 {
                secondary += " · \(skips) \(skips == 1 ? "skip" : "skips")"
            }
            detailText = secondary
            secondarySpeech = ", \(valueText), \(secondary)"
        } else {
            valueText = durationText
            detailText = ""
            secondarySpeech = ", \(durationText)"
        }
        self.valueColor = valueColor
        valueTextWidth = ceil((valueText as NSString).size(withAttributes: [.font: Self.valueFont]).width)
        detailTextWidth = detailText.isEmpty
            ? 0
            : ceil((detailText as NSString).size(withAttributes: [.font: Self.detailFont]).width)

        var artView: AlbumArtView?
        if let covers {
            let art = AlbumArtView(cornerStyle: .rounded(radius: 5))
            art.setAccessibilityElement(false)
            art.display(using: covers, title: item.title, artist: item.artist, album: item.album)
            addSubview(art)
            artView = art
        }
        cover = artView
        addSubview(titleLabel)
        addSubview(metaLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let titleSpeech = item.title ?? "Missing title"
        setAccessibilityLabel("\(titleSpeech), \(metaLabel.stringValue)\(secondarySpeech)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if let onOpen {
            onOpen()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return super.accessibilityPerformPress() }
        onOpen()
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onOpen != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        cover?.frame = NSRect(x: 32, y: 7, width: 32, height: 32)
        let rightLimit = width - 2
        let textLeft: CGFloat = cover != nil ? 72 : 32
        let textRight = max(textLeft, rightLimit - max(valueTextWidth, detailTextWidth) - 10)
        let textWidth = max(0, textRight - textLeft)
        titleLabel.frame = NSRect(x: textLeft, y: 6, width: textWidth, height: 16)
        metaLabel.frame = NSRect(x: textLeft, y: 24, width: textWidth, height: 15)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let width = bounds.width
        let height = bounds.height > 0 ? bounds.height : 46
        guard width > 0 else { return }
        let rightLimit = width - 2
        let valueX = rightLimit - valueTextWidth

        let rankAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.rankFont,
            .foregroundColor: Theme.textTertiary,
            .paragraphStyle: Self.rightParagraph
        ]
        ("\(rank)" as NSString).draw(
            in: NSRect(x: 0, y: 7, width: 24, height: 16),
            withAttributes: rankAttrs
        )
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.valueFont,
            .foregroundColor: valueColor,
            .paragraphStyle: Self.rightParagraph
        ]
        (valueText as NSString).draw(
            in: NSRect(x: valueX, y: 5, width: valueTextWidth, height: 16),
            withAttributes: valueAttrs
        )
        if !detailText.isEmpty {
            let detailX = rightLimit - detailTextWidth
            let detailAttrs: [NSAttributedString.Key: Any] = [
                .font: Self.detailFont,
                .foregroundColor: Theme.textTertiary,
                .paragraphStyle: Self.rightParagraph
            ]
            (detailText as NSString).draw(
                in: NSRect(x: detailX, y: 22, width: detailTextWidth, height: 14),
                withAttributes: detailAttrs
            )
        }

        let trackX: CGFloat = cover != nil ? 72 : 32
        let trackWidth = max(0, width - 2 - trackX)
        Theme.surfaceSubtle.setFill()
        NSBezierPath(roundedRect: NSRect(x: trackX, y: 40, width: trackWidth, height: 2), xRadius: 1.5, yRadius: 1.5).fill()
        if clampedRatio > 0 {
            let fillColor = isUnassigned
                ? Theme.unknownGenreColor.withAlphaComponent(0.7)
                : Theme.raspberrySoft.withAlphaComponent(0.8)
            fillColor.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: trackX, y: 40, width: trackWidth * clampedRatio, height: 2),
                xRadius: 1.5,
                yRadius: 1.5
            ).fill()
        }
        Theme.borderSubtle.setFill()
        NSRect(x: trackX, y: max(0, height - 0.5), width: max(0, width - trackX), height: 0.5).fill()
    }

    func refreshAppearance() {
        needsDisplay = true
    }
}

private final class DayArtistRowControl: NSControl {
    private let artistIndex: Int?
    private let onToggle: ((Int) -> Void)?
    private let isSelected: Bool
    private let isUnassigned: Bool
    private let dotColor: NSColor
    private let dot = NSView()
    private let track = NSView()
    private let fill = NSView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        item: DayDetailSummary.ArtistItem,
        ratio: Double,
        isSelected: Bool,
        onToggle: ((Int) -> Void)?
    ) {
        self.artistIndex = item.artistIndex
        self.isSelected = isSelected
        self.isUnassigned = item.isUnassigned
        self.dotColor = item.isUnassigned ? Theme.unknownGenreColor : Theme.genreColor(for: item.genre)
        self.onToggle = onToggle
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.name), \(FormatSupport.formatDuration(milliseconds: item.milliseconds)), \(FormatSupport.formatPercent(item.shareOfTotal))")

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: item.name)
        nameLabel.font = FontSupport.system(size: 12, weight: isSelected ? .semibold : .medium)
        nameLabel.textColor = isSelected ? Theme.raspberryDeep : (item.isUnassigned ? Theme.textSecondary : Theme.textPrimary)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.toolTip = item.name
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(labelWithString: FormatSupport.formatDuration(milliseconds: item.milliseconds))
        valueLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        valueLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textSecondary
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        track.wantsLayer = true
        track.layer?.cornerRadius = 1.5
        track.translatesAutoresizingMaskIntoConstraints = false

        fill.wantsLayer = true
        fill.layer?.cornerRadius = 1.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)
        refreshAppearance()

        [dot, nameLabel, valueLabel, track].forEach { addSubview($0) }

        let clamped = max(0.04, min(1.0, ratio))
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            nameLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: valueLabel.leadingAnchor, constant: -8),

            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            valueLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),

            track.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 2.5),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: clamped)
        ])

        toolTip = artistIndex != nil
            ? (isSelected ? "Click to clear \(item.name) filter" : "Filter dashboard and day detail to \(item.name)")
            : item.name
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
        trackingArea = trackingAreas.last
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func mouseDown(with event: NSEvent) {
        if let artistIndex { onToggle?(artistIndex) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let artistIndex else { return false }
        onToggle?(artistIndex)
        return true
    }

    override func resetCursorRects() {
        if artistIndex != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    func refreshAppearance() {
        dot.layer?.backgroundColor = resolvedCGColor(dotColor)
        track.setLayerBackground(Theme.surfaceSubtle)
        fill.setLayerBackground(
            isSelected
                ? Theme.raspberry
                : (isUnassigned ? Theme.unknownGenreColor.withAlphaComponent(0.7) : Theme.raspberrySoft.withAlphaComponent(0.78))
        )
        updateBackground()
        needsDisplay = true
    }

    private func updateBackground() {
        if isSelected {
            setLayerBackground(Theme.raspberryTint)
        } else if isHovered && artistIndex != nil {
            setLayerBackground(Theme.surfaceHover)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

private final class DayReasonRowView: NSView {
    init(item: DayDetailSummary.ReasonItem) {
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(Theme.surfaceSubtle.withAlphaComponent(0.75))
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: item.label)
        label.font = FontSupport.system(size: 11.5, weight: .medium)
        label.textColor = Theme.textPrimary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        let rowWord = item.rowCount == 1 ? "row" : "rows"
        let detail = NSTextField(labelWithString: "\(item.rowCount) \(rowWord) · \(FormatSupport.formatPercent(item.shareOfDay)) of day")
        detail.font = FontSupport.system(size: 10.5, weight: .regular)
        detail.textColor = Theme.textTertiary
        detail.translatesAutoresizingMaskIntoConstraints = false

        let value = NSTextField(labelWithString: FormatSupport.formatDuration(milliseconds: item.milliseconds))
        value.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        value.textColor = Theme.textSecondary
        value.alignment = .right
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        value.translatesAutoresizingMaskIntoConstraints = false

        [label, detail, value].forEach { addSubview($0) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -8),

            detail.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            detail.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            detail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -8),

            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            value.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(item.label), \(item.rowCount) \(rowWord), \(value.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        setLayerBackground(Theme.surfaceSubtle.withAlphaComponent(0.75))
    }
}

private extension NSLayoutConstraint {
    func withDayPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
