import AppKit

// MARK: - Discovery view

@MainActor
final class DiscoveryView: NSView, NSSearchFieldDelegate {
    let sourcePath: String?
    let dashboardEndDate: String?
    private(set) var archive: DiscoveryArchive?
    var onOpenDetail: ((MusicRoute) -> Void)?
    private let searchIndex: DiscoverySearchIndex?
    let missingStateView: DiscoveryMissingStateView?

    private(set) var searchQuery: String = ""
    private(set) var seedResults: [DiscoveryTrack] = []
    private(set) var seedGroups: [DiscoverySearchGroup] = []
    private(set) var expandedGroupKeys: Set<String> = []
    private(set) var seedMatchCount: Int = 0
    private(set) var selectedSeedID: String?
    private(set) var selectedSeed: DiscoveryTrack?
    private(set) var neighbors: [DiscoveryResolvedNeighbor] = []
    private(set) var seedButtons: [DiscoverySeedResultButton] = []
    private var seedButtonPool: [DiscoverySeedResultButton] = []
    private(set) var seedGroupButtons: [DiscoverySeedGroupButton] = []
    private(set) var neighborRows: [DiscoveryNeighborRowView] = []
    private var neighborRowPool: [DiscoveryNeighborRowView] = []
    private var neighborArtworkTask: Task<Void, Never>?
    private var neighborArtworkGeneration: UInt64 = 0
    private var seedHistory: [String] = []

    let scrollView = NSScrollView()
    let document = FlippedView()
    let searchField = NSSearchField()
    private let clearSearchButton = InsightActionButton(title: "Clear", style: .quiet)
    let seedResultsLabel = NSTextField(labelWithString: "")
    let seedResultsStack = NSStackView()
    private let quickSeedContainer = NSStackView()
    private var quickSeedsBuilt = false
    let forgottenCard = InsightSurfaceView()
    let forgottenTitleLabel = NSTextField(labelWithString: DiscoveryPresentation.forgottenFavoritesTitle)
    let forgottenSubtitleLabel = NSTextField(wrappingLabelWithString: DiscoveryPresentation.forgottenFavoritesSubtitle)
    let forgottenStack = NSStackView()
    private(set) var forgottenFavorites: [DiscoveryForgottenFavorite] = []
    private(set) var forgottenButtons: [DiscoveryForgottenFavoriteButton] = []
    private var forgottenLoadTask: Task<Void, Never>?
    let seedCard = InsightSurfaceView()
    private lazy var covers = CoverLibrary(sourcePath: sourcePath)
    let seedCover = AlbumArtView(cornerStyle: .rounded(radius: 9))
    let seedBadge = InsightBadgeLabel(
        text: "SEED",
        textColor: InsightPalette.violetDeep,
        background: InsightPalette.violetSoft,
        border: nil
    )
    private let previousSeedButton = InsightActionButton(title: "Back", symbolName: "arrow.left", style: .quiet)
    let seedTitleLabel = NSTextField(labelWithString: "")
    let seedArtistLabel = NSTextField(labelWithString: "")
    let seedSummaryLabel = NSTextField(labelWithString: "")
    let neighborsCard = InsightSurfaceView()
    let neighborsTitleLabel = NSTextField(labelWithString: "Ranked similar songs")
    let neighborsCountLabel = NSTextField(labelWithString: "")
    let neighborsStack = NSStackView()
    private let connections = DiscoveryConnectionView(frame: .zero)
    private let connectionToggle = NSButton(title: "Group by artist", target: nil, action: nil)
    let neighborsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let explanationLabel = NSTextField(wrappingLabelWithString: DiscoveryCopy.similarityExplanation)
    let sourceLabel = NSTextField(labelWithString: "")

    private let contentStack = NSStackView()

    init(
        snapshotPath: String?,
        dashboardEndDate: String? = nil,
        preloadedArchive: DiscoveryArchive? = nil,
        hasPreloadedArchive: Bool = false,
        preloadedSongs: SongsArchive? = nil,
        hasPreloadedSongs: Bool = false
    ) {
        self.sourcePath = snapshotPath
        self.dashboardEndDate = dashboardEndDate
        let loaded = hasPreloadedArchive ? preloadedArchive : DiscoveryArchive.load(beside: snapshotPath)
        self.archive = loaded
        self.searchIndex = loaded.map { DiscoverySearchIndex(archive: $0) }

        if loaded == nil {
            let unreadable = HandoffContract.siblingExists(DiscoveryArchive.fileName, beside: snapshotPath)
            let state = DiscoveryMissingStateView(
                title: unreadable ? "Discovery unavailable" : "Discovery not found",
                message: unreadable
                    ? "discovery.json could not be read as schema version 1. Rebuild it beside dashboard.json with unique tracks and neighbors that reference only included track IDs, then reopen this section. Run from the repository root:"
                    : "Place the private discovery.json (schema version 1) beside dashboard.json, then reopen this section. It must contain unique tracks and neighbors that reference only included track IDs. Run from the repository root:"
            )
            missingStateView = state
            super.init(frame: .zero)
            wantsLayer = true
            setLayerBackground(InsightPalette.ivory)
            setAccessibilityLabel("Discovery unavailable")
            state.translatesAutoresizingMaskIntoConstraints = false
            addSubview(state)
            NSLayoutConstraint.activate([
                state.leadingAnchor.constraint(equalTo: leadingAnchor),
                state.trailingAnchor.constraint(equalTo: trailingAnchor),
                state.topAnchor.constraint(equalTo: topAnchor),
                state.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityLabel("Similar songs")
        buildContent()
        refreshQuickSeeds()
        refreshSeedResults()
        refreshSeedCard()
        refreshNeighbors()
        if hasPreloadedSongs {
            if let preloadedSongs {
                applySongsArchive(preloadedSongs)
            }
        } else if snapshotPath != nil {
            forgottenLoadTask = Task { [weak self] in
                await self?.loadForgottenFavorites()
            }
        }
    }

    deinit {
        forgottenLoadTask?.cancel()
        neighborArtworkTask?.cancel()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightPalette.ivory) }
        forgottenCard.refreshAppearance()
        for button in forgottenButtons {
            button.refreshAppearance()
        }
        needsDisplay = true
    }

    // MARK: Construction

    private func buildContent() {
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        let titleLabel = NSTextField(labelWithString: "Similar songs")
        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let inferredBadge = InsightBadgeLabel(
            text: "INFERRED FROM HISTORY",
            textColor: InsightPalette.violetDeep,
            background: InsightPalette.violetSoft,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        inferredBadge.setAccessibilityLabel("Inferred from listening history embeddings, not audio analysis")
        inferredBadge.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addSubview(titleLabel)
        titleRow.addSubview(inferredBadge)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),
            inferredBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 12),
            inferredBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            inferredBadge.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor)
        ])

        let subtitleLabel = NSTextField(wrappingLabelWithString: "See which songs share listening patterns in your history.")
        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = DiscoveryTone.secondaryInk
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [titleRow, subtitleLabel])
        headerRow.orientation = .vertical
        headerRow.alignment = .leading
        headerRow.spacing = 4
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.widthAnchor.constraint(equalTo: headerRow.widthAnchor).isActive = true
        subtitleLabel.widthAnchor.constraint(equalTo: headerRow.widthAnchor).isActive = true

        // Seed search card (hairline-bordered dark sheet).
        let searchCard = InsightSurfaceView()
        searchCard.cornerRadius = 16
        searchCard.fillColor = InsightPalette.surface
        searchCard.borderColor = DiscoveryTone.hairline
        searchCard.borderWidth = 0.5
        searchCard.shadowOpacity = 0.032
        searchCard.translatesAutoresizingMaskIntoConstraints = false

        let searchCaption = NSTextField(labelWithString: "FIND A SONG")
        searchCaption.attributedStringValue = NSAttributedString(string: "FIND A SONG", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: DiscoveryTone.mutedInk,
            .kern: 0.75
        ])
        searchCaption.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "Search songs or artists"
        searchField.controlSize = .regular
        searchField.font = InsightType.system(13, .regular)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.toolTip = "Search by song title or artist"
        searchField.setAccessibilityLabel("Search songs or artists")
        searchField.setAccessibilityHelp("Filters available songs. Choose a song to see similar songs from your listening history.")
        searchField.translatesAutoresizingMaskIntoConstraints = false

        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearchPressed)
        clearSearchButton.isHidden = true
        clearSearchButton.toolTip = "Clear song search"
        clearSearchButton.setAccessibilityLabel("Clear song search")
        clearSearchButton.translatesAutoresizingMaskIntoConstraints = false

        let searchFieldRow = NSStackView(views: [searchField, clearSearchButton])
        searchFieldRow.orientation = .horizontal
        searchFieldRow.alignment = .centerY
        searchFieldRow.spacing = 8
        searchFieldRow.translatesAutoresizingMaskIntoConstraints = false

        seedResultsLabel.font = InsightType.system(11.5, .regular)
        seedResultsLabel.textColor = DiscoveryTone.secondaryInk
        seedResultsLabel.lineBreakMode = .byTruncatingTail
        seedResultsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        seedResultsLabel.translatesAutoresizingMaskIntoConstraints = false

        quickSeedContainer.orientation = .horizontal
        quickSeedContainer.alignment = .centerY
        quickSeedContainer.spacing = 7
        quickSeedContainer.translatesAutoresizingMaskIntoConstraints = false

        seedResultsStack.orientation = .vertical
        seedResultsStack.alignment = .width
        seedResultsStack.spacing = 5
        seedResultsStack.translatesAutoresizingMaskIntoConstraints = false

        let searchStack = NSStackView(views: [searchCaption, searchFieldRow, seedResultsLabel, quickSeedContainer, seedResultsStack])
        searchStack.orientation = .vertical
        searchStack.alignment = .leading
        searchStack.spacing = 8
        searchStack.setCustomSpacing(10, after: seedResultsLabel)
        searchStack.translatesAutoresizingMaskIntoConstraints = false
        searchCard.addSubview(searchStack)

        NSLayoutConstraint.activate([
            searchStack.leadingAnchor.constraint(equalTo: searchCard.leadingAnchor, constant: 20),
            searchStack.trailingAnchor.constraint(equalTo: searchCard.trailingAnchor, constant: -20),
            searchStack.topAnchor.constraint(equalTo: searchCard.topAnchor, constant: 16),
            searchStack.bottomAnchor.constraint(equalTo: searchCard.bottomAnchor, constant: -16),
            searchFieldRow.widthAnchor.constraint(equalTo: searchStack.widthAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            seedResultsLabel.widthAnchor.constraint(equalTo: searchStack.widthAnchor),
            seedResultsStack.widthAnchor.constraint(equalTo: searchStack.widthAnchor)
        ])

        // Curated starting point from existing listening history (songs.json).
        forgottenCard.cornerRadius = 16
        forgottenCard.fillColor = InsightPalette.surface
        forgottenCard.borderColor = DiscoveryTone.hairline
        forgottenCard.borderWidth = 0.5
        forgottenCard.shadowOpacity = 0.032
        forgottenCard.translatesAutoresizingMaskIntoConstraints = false
        forgottenCard.isHidden = true
        forgottenCard.setAccessibilityRole(.group)
        forgottenCard.setAccessibilityLabel(DiscoveryPresentation.forgottenFavoritesTitle)

        forgottenTitleLabel.font = InsightType.system(16.5, .semibold)
        forgottenTitleLabel.textColor = InsightPalette.graphite
        forgottenTitleLabel.lineBreakMode = .byTruncatingTail
        forgottenTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        forgottenSubtitleLabel.font = InsightType.system(12, .regular)
        forgottenSubtitleLabel.textColor = DiscoveryTone.secondaryInk
        forgottenSubtitleLabel.maximumNumberOfLines = 0
        forgottenSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        forgottenStack.orientation = .vertical
        forgottenStack.alignment = .width
        forgottenStack.spacing = 6
        forgottenStack.translatesAutoresizingMaskIntoConstraints = false

        let forgottenContentStack = NSStackView(views: [forgottenTitleLabel, forgottenSubtitleLabel, forgottenStack])
        forgottenContentStack.orientation = .vertical
        forgottenContentStack.alignment = .leading
        forgottenContentStack.spacing = 6
        forgottenContentStack.setCustomSpacing(10, after: forgottenSubtitleLabel)
        forgottenContentStack.translatesAutoresizingMaskIntoConstraints = false
        forgottenCard.addSubview(forgottenContentStack)

        NSLayoutConstraint.activate([
            forgottenContentStack.leadingAnchor.constraint(equalTo: forgottenCard.leadingAnchor, constant: 20),
            forgottenContentStack.trailingAnchor.constraint(equalTo: forgottenCard.trailingAnchor, constant: -20),
            forgottenContentStack.topAnchor.constraint(equalTo: forgottenCard.topAnchor, constant: 16),
            forgottenContentStack.bottomAnchor.constraint(equalTo: forgottenCard.bottomAnchor, constant: -16),
            forgottenTitleLabel.widthAnchor.constraint(equalTo: forgottenContentStack.widthAnchor),
            forgottenSubtitleLabel.widthAnchor.constraint(equalTo: forgottenContentStack.widthAnchor),
            forgottenStack.widthAnchor.constraint(equalTo: forgottenContentStack.widthAnchor)
        ])

        // Selected seed card — quiet tint distinguishes the active anchor song.
        seedCard.cornerRadius = 16
        seedCard.fillColor = InsightPalette.surface
        seedCard.borderColor = DiscoveryTone.hairline
        seedCard.borderWidth = 0.5
        seedCard.shadowOpacity = 0.03
        seedCard.translatesAutoresizingMaskIntoConstraints = false

        seedBadge.translatesAutoresizingMaskIntoConstraints = false
        seedBadge.setContentHuggingPriority(.required, for: .horizontal)
        seedBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        previousSeedButton.target = self
        previousSeedButton.action = #selector(goBackToPreviousSeed)
        previousSeedButton.isHidden = true
        previousSeedButton.toolTip = "Return to the previously selected song"
        previousSeedButton.translatesAutoresizingMaskIntoConstraints = false

        seedTitleLabel.font = InsightType.system(19, .semibold)
        seedTitleLabel.textColor = InsightPalette.graphite
        seedTitleLabel.lineBreakMode = .byTruncatingTail
        seedTitleLabel.maximumNumberOfLines = 0
        seedTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seedArtistLabel.font = InsightType.system(13, .medium)
        seedArtistLabel.textColor = DiscoveryTone.secondaryInk
        seedArtistLabel.lineBreakMode = .byTruncatingTail
        seedArtistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seedSummaryLabel.font = InsightType.digits(11.5, .medium)
        seedSummaryLabel.textColor = DiscoveryTone.mutedInk
        seedSummaryLabel.lineBreakMode = .byTruncatingTail
        seedSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let seedHeaderLeft = NSStackView(views: [seedBadge, seedSummaryLabel])
        seedHeaderLeft.orientation = .horizontal
        seedHeaderLeft.alignment = .centerY
        seedHeaderLeft.spacing = 8
        seedHeaderLeft.translatesAutoresizingMaskIntoConstraints = false

        let seedHeader = NSView()
        seedHeader.translatesAutoresizingMaskIntoConstraints = false
        seedHeader.addSubview(seedHeaderLeft)
        seedHeader.addSubview(previousSeedButton)
        NSLayoutConstraint.activate([
            seedHeaderLeft.leadingAnchor.constraint(equalTo: seedHeader.leadingAnchor),
            seedHeaderLeft.topAnchor.constraint(equalTo: seedHeader.topAnchor),
            seedHeaderLeft.bottomAnchor.constraint(equalTo: seedHeader.bottomAnchor),
            seedHeaderLeft.trailingAnchor.constraint(lessThanOrEqualTo: previousSeedButton.leadingAnchor, constant: -10),
            previousSeedButton.trailingAnchor.constraint(equalTo: seedHeader.trailingAnchor),
            previousSeedButton.centerYAnchor.constraint(equalTo: seedHeaderLeft.centerYAnchor)
        ])

        let seedStack = NSStackView(views: [seedHeader, seedTitleLabel, seedArtistLabel])
        seedStack.orientation = .vertical
        seedStack.alignment = .leading
        seedStack.spacing = 5
        seedStack.translatesAutoresizingMaskIntoConstraints = false
        seedCard.addSubview(seedStack)
        seedCover.translatesAutoresizingMaskIntoConstraints = false
        seedCover.setAccessibilityElement(false)
        seedCard.addSubview(seedCover)

        NSLayoutConstraint.activate([
            seedCover.leadingAnchor.constraint(equalTo: seedCard.leadingAnchor, constant: 18),
            seedCover.centerYAnchor.constraint(equalTo: seedCard.centerYAnchor),
            seedCover.widthAnchor.constraint(equalToConstant: 66),
            seedCover.heightAnchor.constraint(equalTo: seedCover.widthAnchor),
            seedStack.leadingAnchor.constraint(equalTo: seedCover.trailingAnchor, constant: 14),
            seedStack.trailingAnchor.constraint(equalTo: seedCard.trailingAnchor, constant: -20),
            seedStack.topAnchor.constraint(equalTo: seedCard.topAnchor, constant: 15),
            seedStack.bottomAnchor.constraint(equalTo: seedCard.bottomAnchor, constant: -16),
            seedHeader.widthAnchor.constraint(equalTo: seedStack.widthAnchor),
            seedTitleLabel.widthAnchor.constraint(equalTo: seedStack.widthAnchor),
            seedArtistLabel.widthAnchor.constraint(equalTo: seedStack.widthAnchor)
        ])

        // Ranked neighbors card.
        neighborsCard.cornerRadius = 16
        neighborsCard.fillColor = InsightPalette.surface
        neighborsCard.borderColor = DiscoveryTone.hairline
        neighborsCard.borderWidth = 0.5
        neighborsCard.shadowOpacity = 0.032
        neighborsCard.translatesAutoresizingMaskIntoConstraints = false

        neighborsTitleLabel.font = InsightType.system(16.5, .semibold)
        neighborsTitleLabel.textColor = InsightPalette.graphite
        neighborsTitleLabel.lineBreakMode = .byTruncatingTail
        neighborsTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        neighborsCountLabel.font = InsightType.digits(11.5, .medium)
        neighborsCountLabel.textColor = DiscoveryTone.mutedInk
        neighborsCountLabel.alignment = .right
        neighborsCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        neighborsCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let neighborsHeader = NSView()
        neighborsHeader.translatesAutoresizingMaskIntoConstraints = false
        neighborsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        neighborsCountLabel.translatesAutoresizingMaskIntoConstraints = false
        neighborsHeader.addSubview(neighborsTitleLabel)
        neighborsHeader.addSubview(neighborsCountLabel)
        neighborsHeader.setContentHuggingPriority(.required, for: .vertical)

        neighborsEmptyLabel.font = InsightType.system(12.5, .regular)
        neighborsEmptyLabel.textColor = DiscoveryTone.secondaryInk
        neighborsEmptyLabel.maximumNumberOfLines = 0
        neighborsEmptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        neighborsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        neighborsStack.orientation = .vertical
        neighborsStack.alignment = .width
        neighborsStack.spacing = 0
        neighborsStack.translatesAutoresizingMaskIntoConstraints = false

        // Borderless tonal explanation box (no nested border inside the card).
        let explanationBox = InsightSurfaceView()
        explanationBox.cornerRadius = 11
        explanationBox.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.6)
        explanationBox.borderColor = .clear
        explanationBox.borderWidth = 0
        explanationBox.shadowOpacity = 0
        explanationBox.translatesAutoresizingMaskIntoConstraints = false

        let explanationCaption = NSTextField(labelWithString: "HOW SIMILARITY WORKS")
        explanationCaption.attributedStringValue = NSAttributedString(string: "HOW SIMILARITY WORKS", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.violetDeep,
            .kern: 0.7
        ])
        explanationCaption.translatesAutoresizingMaskIntoConstraints = false

        explanationLabel.font = InsightType.system(12, .regular)
        explanationLabel.textColor = InsightPalette.graphite
        explanationLabel.maximumNumberOfLines = 0
        explanationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        explanationLabel.setAccessibilityLabel("Similarity explanation: \(DiscoveryCopy.similarityExplanation)")
        explanationLabel.translatesAutoresizingMaskIntoConstraints = false

        explanationBox.addSubview(explanationCaption)
        explanationBox.addSubview(explanationLabel)

        connectionToggle.bezelStyle = .inline
        connectionToggle.target = self
        connectionToggle.action = #selector(toggleConnections)
        connections.onSelect = { [weak self] id in self?.selectSeed(id: id) }
        connections.onOpenArtist = { [weak self] route in self?.onOpenDetail?(route) }
        connections.translatesAutoresizingMaskIntoConstraints = false
        connections.isHidden = true
        let neighborsStackView = NSStackView(views: [
            neighborsHeader, connectionToggle, connections, neighborsStack, neighborsEmptyLabel, explanationBox
        ])
        neighborsStackView.orientation = .vertical
        neighborsStackView.alignment = .leading
        neighborsStackView.spacing = 10
        neighborsStackView.setCustomSpacing(14, after: neighborsEmptyLabel)
        neighborsStackView.setCustomSpacing(12, after: neighborsStack)
        neighborsStackView.translatesAutoresizingMaskIntoConstraints = false
        neighborsCard.addSubview(neighborsStackView)

        NSLayoutConstraint.activate([
            neighborsStackView.leadingAnchor.constraint(equalTo: neighborsCard.leadingAnchor, constant: 20),
            neighborsStackView.trailingAnchor.constraint(equalTo: neighborsCard.trailingAnchor, constant: -20),
            neighborsStackView.topAnchor.constraint(equalTo: neighborsCard.topAnchor, constant: 17),
            neighborsStackView.bottomAnchor.constraint(equalTo: neighborsCard.bottomAnchor, constant: -17),

            neighborsHeader.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            neighborsHeader.heightAnchor.constraint(equalToConstant: 24),
            neighborsTitleLabel.leadingAnchor.constraint(equalTo: neighborsHeader.leadingAnchor),
            neighborsTitleLabel.centerYAnchor.constraint(equalTo: neighborsHeader.centerYAnchor),
            neighborsCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: neighborsTitleLabel.trailingAnchor, constant: 10),
            neighborsCountLabel.trailingAnchor.constraint(equalTo: neighborsHeader.trailingAnchor),
            neighborsCountLabel.centerYAnchor.constraint(equalTo: neighborsHeader.centerYAnchor),

            connections.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            neighborsStack.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            neighborsEmptyLabel.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            explanationBox.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),

            explanationCaption.leadingAnchor.constraint(equalTo: explanationBox.leadingAnchor, constant: 14),
            explanationCaption.trailingAnchor.constraint(lessThanOrEqualTo: explanationBox.trailingAnchor, constant: -14),
            explanationCaption.topAnchor.constraint(equalTo: explanationBox.topAnchor, constant: 10),
            explanationLabel.leadingAnchor.constraint(equalTo: explanationBox.leadingAnchor, constant: 14),
            explanationLabel.trailingAnchor.constraint(equalTo: explanationBox.trailingAnchor, constant: -14),
            explanationLabel.topAnchor.constraint(equalTo: explanationCaption.bottomAnchor, constant: 4),
            explanationLabel.bottomAnchor.constraint(equalTo: explanationBox.bottomAnchor, constant: -11)
        ])

        // Quiet source & privacy footer.
        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) ?? NSImage())
        sourceIcon.contentTintColor = DiscoveryTone.mutedInk
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        let edgeCount = archive?.tracks.reduce(0) { $0 + $1.neighbors.count } ?? 0
        let trackCount = archive?.tracks.count ?? 0
        let sourceDetail = DiscoveryPresentation.sourceSummary(trackCount: trackCount, neighborCount: edgeCount)
        let trackLabel = "\(trackCount) \(trackCount == 1 ? "song" : "songs")"
        let linkLabel = "\(edgeCount) ranked \(edgeCount == 1 ? "link" : "links")"
        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = DiscoveryTone.secondaryInk
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.stringValue = "\(trackLabel) · \(linkLabel)"
        sourceLabel.toolTip = sourceDetail
        sourceLabel.setAccessibilityLabel("Discovery source: \(sourceDetail)")
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        let lockIcon = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil) ?? NSImage())
        lockIcon.contentTintColor = DiscoveryTone.mutedInk
        lockIcon.symbolConfiguration = .init(pointSize: 9.5, weight: .medium)
        lockIcon.translatesAutoresizingMaskIntoConstraints = false

        let localLabel = NSTextField(labelWithString: "On-device only")
        localLabel.font = InsightType.system(11, .medium)
        localLabel.textColor = DiscoveryTone.mutedInk
        localLabel.setContentHuggingPriority(.required, for: .horizontal)
        localLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        localLabel.translatesAutoresizingMaskIntoConstraints = false

        let sourceRow = NSView()
        sourceRow.translatesAutoresizingMaskIntoConstraints = false
        sourceRow.addSubview(sourceIcon)
        sourceRow.addSubview(sourceLabel)
        sourceRow.addSubview(lockIcon)
        sourceRow.addSubview(localLabel)
        NSLayoutConstraint.activate([
            sourceIcon.leadingAnchor.constraint(equalTo: sourceRow.leadingAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceIcon.trailingAnchor, constant: 6),
            sourceLabel.trailingAnchor.constraint(lessThanOrEqualTo: lockIcon.leadingAnchor, constant: -12),
            sourceLabel.topAnchor.constraint(equalTo: sourceRow.topAnchor),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceRow.bottomAnchor),
            lockIcon.trailingAnchor.constraint(equalTo: localLabel.leadingAnchor, constant: -4),
            lockIcon.centerYAnchor.constraint(equalTo: localLabel.centerYAnchor),
            localLabel.trailingAnchor.constraint(equalTo: sourceRow.trailingAnchor),
            localLabel.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor)
        ])

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        // Order preserves neighborsCard below seedCard (required by layout tests).
        for view in [headerRow, searchCard, forgottenCard, seedCard, neighborsCard, sourceRow] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        // Pin content stack to top with hugging priority so empty cards stay compact.
        contentStack.setContentHuggingPriority(.required, for: .vertical)
        neighborsCard.setContentHuggingPriority(.required, for: .vertical)
        let bottomPin = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -30)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
            bottomPin,
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1000)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    // MARK: Search and selection

    /// Restores the initial section state when the cached view is shown again.
    func resetForReentry() {
        if searchQuery.isEmpty, selectedSeed == nil, seedHistory.isEmpty,
           expandedGroupKeys.isEmpty, searchField.stringValue.isEmpty {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            return
        }
        searchQuery = ""
        if searchField.stringValue != "" { searchField.stringValue = "" }
        selectedSeedID = nil
        selectedSeed = nil
        seedHistory = []
        expandedGroupKeys = []
        refreshQuickSeeds()
        refreshSeedResults()
        refreshSeedCard()
        refreshNeighbors()
        document.scroll(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func setSearchQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        guard searchQuery != trimmed else { return }
        searchQuery = trimmed
        refreshQuickSeeds()
        refreshSeedResults()
        if seedResultsStack.isHidden {
            Motion.settle(seedResultsStack)
        } else {
            Motion.pulse(seedResultsStack, from: 0.88, duration: Motion.micro, curve: .enter, key: "motion.searchResults")
        }
    }

    @objc private func clearSearchPressed() {
        setSearchQuery("")
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        setSearchQuery(sender.stringValue)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        setSearchQuery(field.stringValue)
    }

    func selectSeed(id: String) {
        selectSeed(id: id, recordHistory: true)
    }

    private func selectSeed(id: String, recordHistory: Bool) {
        guard let archive, let track = archive.tracks.first(where: { $0.id == id }) else { return }
        if recordHistory, let current = selectedSeedID, current != id {
            seedHistory.append(current)
            if seedHistory.count > 12 { seedHistory.removeFirst() }
        }
        selectedSeedID = id
        selectedSeed = track
        refreshQuickSeeds()
        refreshSeedResults()
        refreshSeedCard()
        refreshNeighbors()
        document.scroll(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)

        if window?.isVisible == true, !Motion.systemReduceMotion {
            Motion.pulse(neighborsCard, from: 0.74, duration: Motion.quick, curve: .enter, key: "seedSwitch")
            Motion.pulse(seedCard, from: 0.86, duration: Motion.quick, curve: .enter, key: "seedCardSwitch")
        } else {
            Motion.settle(neighborsCard)
            Motion.settle(seedCard)
        }
    }

    @objc private func goBackToPreviousSeed() {
        guard let previousID = seedHistory.popLast() else { return }
        selectSeed(id: previousID, recordHistory: false)
    }

    @objc private func chooseSeed(_ sender: DiscoverySeedResultButton) {
        selectSeed(id: sender.track.id)
    }

    @objc private func chooseStarterSeed(_ sender: DiscoveryStarterPillButton) {
        selectSeed(id: sender.track.id)
    }

    @objc private func chooseForgottenFavorite(_ sender: DiscoveryForgottenFavoriteButton) {
        selectSeed(id: sender.favorite.track.id)
    }

    func applySongsArchive(_ songs: SongsArchive) {
        guard let archive else { return }
        forgottenSubtitleLabel.stringValue = DiscoveryPresentation.forgottenFavoritesSubtitle(
            through: songs.through,
            dashboardEndDate: dashboardEndDate
        )
        let favorites = DiscoveryRevisit.forgottenFavorites(from: songs, in: archive)
        guard favorites != forgottenFavorites else { return }
        forgottenFavorites = favorites
        for view in forgottenStack.arrangedSubviews {
            forgottenStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        forgottenButtons = []
        for favorite in favorites {
            let button = DiscoveryForgottenFavoriteButton(favorite: favorite)
            button.target = self
            button.action = #selector(chooseForgottenFavorite(_:))
            forgottenStack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: forgottenStack.widthAnchor).isActive = true
            forgottenButtons.append(button)
        }
        refreshForgottenFavoritesVisibility()
    }

    /// Loads `songs.json` off the main thread through the shared song cache so
    /// the Discovery empty state can surface forgotten favorites on launch.
    func loadForgottenFavorites() async {
        guard let sourcePath, archive != nil else { return }
        let result = await SongsArchive.loadPrepared(beside: sourcePath)
        guard !Task.isCancelled, case .loaded(let prepared) = result else { return }
        applySongsArchive(prepared.archive)
    }

    private func refreshForgottenFavoritesVisibility() {
        let shouldShow = selectedSeed == nil && searchQuery.isEmpty && !forgottenFavorites.isEmpty
        if forgottenCard.isHidden == shouldShow {
            forgottenCard.isHidden = !shouldShow
        }
    }

    private func refreshQuickSeeds() {
        defer { refreshForgottenFavoritesVisibility() }
        guard selectedSeed == nil, searchQuery.isEmpty, let index = searchIndex else {
            quickSeedContainer.isHidden = true
            return
        }
        guard !index.quickStarters.isEmpty else {
            quickSeedContainer.isHidden = true
            return
        }
        if !quickSeedsBuilt {
            quickSeedsBuilt = true
            let caption = NSTextField(labelWithString: "Try a song:")
            caption.font = InsightType.system(11, .medium)
            caption.textColor = DiscoveryTone.mutedInk
            quickSeedContainer.addArrangedSubview(caption)
            for track in index.quickStarters {
                let pill = DiscoveryStarterPillButton(track: track)
                pill.target = self
                pill.action = #selector(chooseStarterSeed(_:))
                quickSeedContainer.addArrangedSubview(pill)
            }
        }
        quickSeedContainer.isHidden = false
    }

    @objc private func toggleGroupButton(_ sender: DiscoverySeedGroupButton) {
        toggleGroup(key: sender.group.key)
    }

    func toggleGroup(key: String) {
        if expandedGroupKeys.contains(key) {
            expandedGroupKeys.remove(key)
        } else {
            expandedGroupKeys.insert(key)
        }
        refreshSeedResults()
    }

    private func refreshSeedResults() {
        for view in seedResultsStack.arrangedSubviews {
            seedResultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        seedButtonPool.append(contentsOf: seedButtons.reversed())
        seedButtons = []
        seedGroupButtons = []
        clearSearchButton.isHidden = searchQuery.isEmpty

        guard let index = searchIndex else {
            seedMatchCount = 0
            seedResults = []
            seedGroups = []
            seedResultsLabel.stringValue = ""
            seedResultsLabel.isHidden = true
            seedResultsStack.isHidden = true
            return
        }
        guard !searchQuery.isEmpty else {
            seedMatchCount = 0
            seedResults = []
            seedGroups = []
            seedResultsLabel.stringValue = ""
            seedResultsLabel.isHidden = true
            seedResultsStack.isHidden = true
            return
        }
        seedResultsLabel.isHidden = false
        let searched = index.searchLimited(query: searchQuery, limit: DiscoveryPresentation.maxSeedResults)
        let allGroupCount = searched.groupCount
        seedMatchCount = searched.matchCount
        seedGroups = searched.groups
        seedResults = searched.matches
        if allGroupCount == 0 {
            seedResultsLabel.stringValue = "No songs match “\(searchQuery)”."
            seedResultsStack.isHidden = true
            return
        }
        if allGroupCount > seedGroups.count {
            seedResultsLabel.stringValue = "Showing \(seedGroups.count) of \(allGroupCount) matches (\(seedMatchCount) tracks) for “\(searchQuery)”. Refine your search or choose a song."
        } else if allGroupCount != seedMatchCount {
            seedResultsLabel.stringValue = "\(allGroupCount) \(allGroupCount == 1 ? "result" : "results") (\(seedMatchCount) recordings) for “\(searchQuery)”. Expand grouped rows to pick a version."
        } else {
            seedResultsLabel.stringValue = "\(seedMatchCount) \(seedMatchCount == 1 ? "match" : "matches") for “\(searchQuery)”. Choose a song."
        }
        seedResultsStack.isHidden = false
        for group in seedGroups {
            if !group.isGrouped {
                let track = group.representative
                let button: DiscoverySeedResultButton
                if let pooled = seedButtonPool.popLast() {
                    pooled.configure(track: track, isSelected: track.id == selectedSeedID)
                    button = pooled
                } else {
                    button = DiscoverySeedResultButton(track: track, isSelected: track.id == selectedSeedID)
                    button.target = self
                    button.action = #selector(chooseSeed(_:))
                }
                seedResultsStack.addArrangedSubview(button)
                button.widthAnchor.constraint(equalTo: seedResultsStack.widthAnchor).isActive = true
                seedButtons.append(button)
            } else {
                let isExpanded = expandedGroupKeys.contains(group.key)
                let containsSelected = group.tracks.contains { $0.id == selectedSeedID }
                let header = DiscoverySeedGroupButton(
                    group: group,
                    isExpanded: isExpanded,
                    containsSelectedSeed: containsSelected
                )
                header.target = self
                header.action = #selector(toggleGroupButton(_:))
                seedResultsStack.addArrangedSubview(header)
                header.widthAnchor.constraint(equalTo: seedResultsStack.widthAnchor).isActive = true
                seedGroupButtons.append(header)
                if isExpanded {
                    for (idx, track) in group.tracks.enumerated() {
                        let versionLabel = DiscoveryPresentation.versionLabel(for: track, index: idx)
                        let button: DiscoverySeedResultButton
                        if let pooled = seedButtonPool.popLast() {
                            pooled.configure(
                                track: track,
                                isSelected: track.id == selectedSeedID,
                                disambiguator: versionLabel,
                                indented: true
                            )
                            button = pooled
                        } else {
                            button = DiscoverySeedResultButton(
                                track: track,
                                isSelected: track.id == selectedSeedID,
                                disambiguator: versionLabel,
                                indented: true
                            )
                            button.target = self
                            button.action = #selector(chooseSeed(_:))
                        }
                        seedResultsStack.addArrangedSubview(button)
                        button.widthAnchor.constraint(equalTo: seedResultsStack.widthAnchor).isActive = true
                        seedButtons.append(button)
                    }
                }
            }
        }
    }

    private func refreshSeedCard() {
        // Cancel pending neighbor artwork before starting the seed cover so its
        // load is always requested first when the seed changes.
        neighborArtworkTask?.cancel()
        neighborArtworkTask = nil
        neighborArtworkGeneration &+= 1
        seedCover.display(using: covers, id: selectedSeed?.id, title: selectedSeed?.title,
                          artist: selectedSeed?.artist, album: selectedSeed?.album)
        if let seed = selectedSeed {
            seedCard.isHidden = false
            seedBadge.isHidden = false
            seedCard.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.32)
            seedCard.borderColor = InsightPalette.violetBorder.withAlphaComponent(0.65)
            seedTitleLabel.stringValue = seed.title
            seedTitleLabel.toolTip = seed.title
            seedArtistLabel.stringValue = DiscoveryPresentation.artistAlbumText(artist: seed.artist, album: seed.album)
            seedArtistLabel.toolTip = seedArtistLabel.stringValue
            let count = searchIndex?.rankedNeighbors(for: seed).count ?? 0
            let summary = count == 1 ? "1 ranked neighbor" : "\(count) ranked neighbors"
            seedSummaryLabel.stringValue = summary
            if let prevID = seedHistory.last,
               let prevTrack = archive?.tracks.first(where: { $0.id == prevID }) {
                previousSeedButton.title = "Back to \(prevTrack.title)"
                previousSeedButton.setAccessibilityLabel("Back to previous seed \(prevTrack.title)")
                previousSeedButton.isHidden = false
            } else {
                previousSeedButton.isHidden = true
            }
            seedCard.setAccessibilityLabel("Seed song: \(seed.title), by \(DiscoveryPresentation.artistText(seed.artist)), \(summary)")
        } else {
            seedCard.isHidden = true
            seedBadge.isHidden = true
            previousSeedButton.isHidden = true
            seedCard.fillColor = InsightPalette.surface
            seedCard.borderColor = DiscoveryTone.hairline
            seedTitleLabel.stringValue = ""
            seedTitleLabel.toolTip = nil
            seedArtistLabel.stringValue = ""
            seedArtistLabel.toolTip = nil
            seedSummaryLabel.stringValue = ""
            seedCard.setAccessibilityLabel("")
        }
    }

    private var groupingByArtist = false

    @objc private func toggleConnections() {
        groupingByArtist.toggle()
        updateConnections()
    }

    private func updateConnections() {
        connectionToggle.isHidden = neighbors.isEmpty || !connections.available
        let grouped = groupingByArtist && !connectionToggle.isHidden
        connections.isHidden = !grouped
        neighborsStack.isHidden = grouped || neighbors.isEmpty
        connectionToggle.title = grouped ? "Show ranked list" : "Group by artist"
        neighborsTitleLabel.stringValue = grouped ? "Similar songs by artist" : "Ranked similar songs"
        connections.configure(grouped ? neighbors : [])
    }

    private func refreshNeighbors() {
        defer { updateConnections() }
        neighborArtworkTask?.cancel()
        neighborArtworkTask = nil
        neighborArtworkGeneration &+= 1
        let artworkGeneration = neighborArtworkGeneration
        guard let index = searchIndex, let seed = selectedSeed else {
            for view in neighborsStack.arrangedSubviews {
                neighborsStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            neighborRowPool = neighborRows + neighborRowPool
            neighborRows = []
            neighbors = []
            neighborsCountLabel.stringValue = ""
            neighborsCountLabel.isHidden = true
            neighborsEmptyLabel.stringValue = DiscoveryCopy.emptyResultsPrompt
            neighborsEmptyLabel.isHidden = false
            neighborsStack.isHidden = true
            return
        }

        neighbors = index.rankedNeighbors(for: seed)
        neighborsCountLabel.isHidden = false
        neighborsCountLabel.stringValue = neighbors.count == 1 ? "1 neighbor" : "\(neighbors.count) neighbors"
        if neighbors.isEmpty {
            for view in neighborsStack.arrangedSubviews {
                neighborsStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            neighborRowPool.append(contentsOf: neighborRows)
            neighborRows = []
            neighborsStack.isHidden = true
            neighborsEmptyLabel.isHidden = false
            neighborsEmptyLabel.stringValue = "No similar songs are listed for “\(seed.title)”."
            return
        }
        neighborsStack.isHidden = false
        neighborsEmptyLabel.isHidden = true

        var rows: [DiscoveryNeighborRowView] = []
        rows.reserveCapacity(neighbors.count)
        for (position, neighbor) in neighbors.enumerated() {
            let row: DiscoveryNeighborRowView
            if position < neighborRows.count {
                row = neighborRows[position]
                row.configure(neighbor: neighbor, rank: position + 1, isLast: position == neighbors.count - 1)
            } else if let pooled = neighborRowPool.popLast() {
                row = pooled
                row.configure(neighbor: neighbor, rank: position + 1, isLast: position == neighbors.count - 1)
                row.onPivotToSeed = { [weak self] id in
                    self?.selectSeed(id: id)
                }
                neighborsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: neighborsStack.widthAnchor).isActive = true
            } else {
                row = DiscoveryNeighborRowView(
                    neighbor: neighbor,
                    rank: position + 1,
                    isLast: position == neighbors.count - 1
                )
                row.onPivotToSeed = { [weak self] id in
                    self?.selectSeed(id: id)
                }
                neighborsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: neighborsStack.widthAnchor).isActive = true
            }
            let track = neighbor.track
            row.onOpenDetail = { [weak self] in
                guard let self,
                      let route = MusicRoute.songLink(id: track.id, title: track.title, artist: track.artist) else { return }
                self.onOpenDetail?(route)
            }
            rows.append(row)
        }
        if neighborRows.count > neighbors.count {
            for row in neighborRows[neighbors.count...] {
                neighborsStack.removeArrangedSubview(row)
                row.removeFromSuperview()
                neighborRowPool.append(row)
            }
            neighborRows.removeSubrange(neighbors.count...)
        }
        neighborRows = rows

        // Defer neighbor artwork to the next main-actor turn so the seed cover
        // starts loading first. The generation check prevents a stale task from
        // painting rows after a newer seed selection.
        neighborArtworkTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled,
                  self.neighborArtworkGeneration == artworkGeneration else { return }
            for (position, row) in self.neighborRows.enumerated() where position < self.neighbors.count {
                guard self.neighborArtworkGeneration == artworkGeneration else { return }
                let track = self.neighbors[position].track
                row.cover.display(using: self.covers, id: track.id, title: track.title,
                                  artist: track.artist, album: track.album)
            }
        }
    }
}
