import AppKit

// MARK: - Missing discovery state

@MainActor
final class DiscoveryMissingStateView: NSView {
    static let discoveryCommand = DiscoveryPresentation.missingCommand

    let titleText: String
    let messageText: String
    let commandLabel = NSTextField(labelWithString: DiscoveryMissingStateView.discoveryCommand)
    private let card = InsightSurfaceView()

    init(title: String, message: String) {
        titleText = title
        messageText = message
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityLabel("Discovery unavailable")

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = 20
        addSubview(card)

        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violet
        icon.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(20, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: message)
        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = InsightPalette.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let commandBox = NSView()
        commandBox.wantsLayer = true
        commandBox.layer?.cornerRadius = 10
        commandBox.layer?.cornerCurve = .continuous
        commandBox.layer?.backgroundColor = InsightPalette.violetSoft.cgColor
        commandBox.layer?.borderColor = InsightPalette.violetBorder.cgColor
        commandBox.layer?.borderWidth = 1
        commandBox.translatesAutoresizingMaskIntoConstraints = false

        let prompt = NSTextField(labelWithString: "$")
        prompt.font = InsightType.digits(13, .semibold)
        prompt.textColor = InsightPalette.violet
        prompt.translatesAutoresizingMaskIntoConstraints = false

        commandLabel.font = InsightType.digits(13.5, .semibold)
        commandLabel.textColor = InsightPalette.graphite
        commandLabel.isSelectable = true
        commandLabel.setAccessibilityLabel("Run \(DiscoveryMissingStateView.discoveryCommand)")
        commandLabel.translatesAutoresizingMaskIntoConstraints = false

        commandBox.addSubview(prompt)
        commandBox.addSubview(commandLabel)

        let stack = NSStackView(views: [icon, titleLabel, detailLabel, commandBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 26),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -26),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            prompt.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: 14),
            prompt.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            commandLabel.leadingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: 10),
            commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: commandBox.trailingAnchor, constant: -14),
            commandLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            commandBox.heightAnchor.constraint(equalToConstant: 38)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Seed search result

@MainActor
final class DiscoverySeedResultButton: NSButton {
    let track: DiscoveryTrack

    init(track: DiscoveryTrack) {
        self.track = track
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = InsightPalette.surfaceMuted.cgColor
        layer?.borderColor = InsightPalette.borderSubtle.cgColor
        layer?.borderWidth = 1
        alignment = .left

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let display = DiscoveryPresentation.trackLabel(title: track.title, artist: track.artist)
        attributedTitle = NSAttributedString(string: display, attributes: [
            .font: InsightType.system(12.5, .medium),
            .foregroundColor: InsightPalette.graphite,
            .paragraphStyle: paragraph
        ])
        toolTip = "Use \(display) as the seed song"
        setAccessibilityLabel("Seed \(track.title), \(DiscoveryPresentation.artistText(track.artist))")
        setAccessibilityHelp("Uses this song as the seed for ranked similar songs.")
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Ranked neighbor row

@MainActor
final class DiscoveryNeighborRowView: NSView {
    let neighbor: DiscoveryResolvedNeighbor
    let rank: Int
    let rankLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let scoreLabel = NSTextField(labelWithString: "")
    let similarityLabel = NSTextField(labelWithString: "cosine similarity")
    private let separator = NSView()

    init(neighbor: DiscoveryResolvedNeighbor, rank: Int) {
        self.neighbor = neighbor
        self.rank = rank
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        rankLabel.font = InsightType.digits(11.5, .medium)
        rankLabel.textColor = InsightPalette.tertiary
        rankLabel.alignment = .right
        rankLabel.stringValue = "\(rank)"
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = InsightType.system(13.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = neighbor.track.title
        titleLabel.toolTip = neighbor.track.title
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let artistText = DiscoveryPresentation.artistText(neighbor.track.artist)
        artistLabel.font = InsightType.system(11.5, .regular)
        artistLabel.textColor = InsightPalette.secondary
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.stringValue = artistText
        artistLabel.toolTip = artistText
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artistLabel.translatesAutoresizingMaskIntoConstraints = false

        scoreLabel.font = InsightType.digits(15, .semibold)
        scoreLabel.textColor = InsightPalette.violetDeep
        scoreLabel.alignment = .right
        scoreLabel.stringValue = DiscoveryPresentation.scoreText(neighbor.score)
        scoreLabel.setContentHuggingPriority(.required, for: .horizontal)
        scoreLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        scoreLabel.translatesAutoresizingMaskIntoConstraints = false

        similarityLabel.font = InsightType.system(10.5, .medium)
        similarityLabel.textColor = InsightPalette.tertiary
        similarityLabel.alignment = .right
        similarityLabel.setContentHuggingPriority(.required, for: .horizontal)
        similarityLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        similarityLabel.translatesAutoresizingMaskIntoConstraints = false

        let scoreStack = NSStackView(views: [scoreLabel, similarityLabel])
        scoreStack.orientation = .vertical
        scoreStack.alignment = .trailing
        scoreStack.spacing = 1
        scoreStack.setContentHuggingPriority(.required, for: .horizontal)
        scoreStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        scoreStack.translatesAutoresizingMaskIntoConstraints = false

        separator.wantsLayer = true
        separator.layer?.backgroundColor = InsightPalette.borderSubtle.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false

        for view in [rankLabel, titleLabel, artistLabel, scoreStack, separator] as [NSView] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 26),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: scoreStack.leadingAnchor, constant: -12),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(equalTo: scoreStack.leadingAnchor, constant: -12),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            artistLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),

            scoreStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            scoreStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            scoreStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            scoreStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])

        let scoreText = DiscoveryPresentation.scoreText(neighbor.score)
        setAccessibilityLabel("Neighbor \(rank), \(neighbor.track.title), \(artistText), cosine similarity \(scoreText). Reflects shared listening patterns in this history, not audio or musical resemblance.")
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Discovery view

@MainActor
final class DiscoveryView: NSView, NSSearchFieldDelegate {
    let sourcePath: String?
    private(set) var archive: DiscoveryArchive?
    let missingStateView: DiscoveryMissingStateView?

    private(set) var searchQuery: String = ""
    private(set) var seedResults: [DiscoveryTrack] = []
    private(set) var seedMatchCount: Int = 0
    private(set) var selectedSeedID: String?
    private(set) var selectedSeed: DiscoveryTrack?
    private(set) var neighbors: [DiscoveryResolvedNeighbor] = []
    private(set) var seedButtons: [DiscoverySeedResultButton] = []
    private(set) var neighborRows: [DiscoveryNeighborRowView] = []

    let scrollView = NSScrollView()
    let document = FlippedView()
    let searchField = NSSearchField()
    let seedResultsLabel = NSTextField(labelWithString: "")
    let seedResultsStack = NSStackView()
    let seedCard = InsightSurfaceView()
    let seedBadge = InsightBadgeLabel(
        text: "SEED",
        textColor: InsightPalette.violetDeep,
        background: InsightPalette.violetSoft,
        border: InsightPalette.violetBorder.withAlphaComponent(0.7)
    )
    let seedTitleLabel = NSTextField(labelWithString: "")
    let seedArtistLabel = NSTextField(labelWithString: "")
    let seedSummaryLabel = NSTextField(labelWithString: "")
    let neighborsCard = InsightSurfaceView()
    let neighborsTitleLabel = NSTextField(labelWithString: "Ranked similar songs")
    let neighborsCountLabel = NSTextField(labelWithString: "")
    let neighborsStack = NSStackView()
    let neighborsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let explanationLabel = NSTextField(wrappingLabelWithString: DiscoveryPresentation.similarityExplanation)
    let sourceLabel = NSTextField(labelWithString: "")

    private let contentStack = NSStackView()

    init(snapshotPath: String?) {
        self.sourcePath = snapshotPath
        let loaded = DiscoveryArchive.load(beside: snapshotPath)
        self.archive = loaded

        if loaded == nil {
            missingStateView = DiscoveryMissingStateView(
                title: "Discovery not found",
                message: "Place the private discovery.json (schema version 1) beside dashboard.json, then reopen this section. It must contain unique tracks and neighbors that reference only included track IDs. Run from the repository root:"
            )
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = InsightPalette.ivory.cgColor
            setAccessibilityLabel("Discovery unavailable")
            let state = missingStateView!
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
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityLabel("Similar songs")
        buildContent()
        refreshSeedResults()
        refreshSeedCard()
        refreshNeighbors()
    }

    required init?(coder: NSCoder) { fatalError() }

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
        titleLabel.font = InsightType.system(30, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitleLabel = NSTextField(wrappingLabelWithString: "Choose a seed song, then browse neighbors ranked by cosine similarity from this listening history.")
        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = InsightPalette.secondary
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 5
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: titleStack.widthAnchor)
        ])

        // Seed search card.
        let searchCard = InsightSurfaceView()
        searchCard.cornerRadius = 16
        searchCard.fillColor = InsightPalette.surface
        searchCard.borderColor = InsightPalette.border
        searchCard.shadowOpacity = 0.03
        searchCard.translatesAutoresizingMaskIntoConstraints = false

        let searchCaption = NSTextField(labelWithString: "FIND A SEED SONG")
        searchCaption.attributedStringValue = NSAttributedString(string: "FIND A SEED SONG", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.8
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
        searchField.toolTip = "Search included discovery tracks by title or artist to choose a seed"
        searchField.setAccessibilityLabel("Search songs or artists for a seed")
        searchField.setAccessibilityHelp("Filters the songs included in discovery.json. Choose a song to show its ranked similar neighbors.")
        searchField.translatesAutoresizingMaskIntoConstraints = false

        seedResultsLabel.font = InsightType.system(11.5, .regular)
        seedResultsLabel.textColor = InsightPalette.secondary
        seedResultsLabel.lineBreakMode = .byTruncatingTail
        seedResultsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        seedResultsLabel.translatesAutoresizingMaskIntoConstraints = false

        seedResultsStack.orientation = .vertical
        seedResultsStack.alignment = .width
        seedResultsStack.spacing = 6
        seedResultsStack.translatesAutoresizingMaskIntoConstraints = false

        let searchStack = NSStackView(views: [searchCaption, searchField, seedResultsLabel, seedResultsStack])
        searchStack.orientation = .vertical
        searchStack.alignment = .leading
        searchStack.spacing = 9
        searchStack.translatesAutoresizingMaskIntoConstraints = false
        searchCard.addSubview(searchStack)

        NSLayoutConstraint.activate([
            searchStack.leadingAnchor.constraint(equalTo: searchCard.leadingAnchor, constant: 20),
            searchStack.trailingAnchor.constraint(equalTo: searchCard.trailingAnchor, constant: -20),
            searchStack.topAnchor.constraint(equalTo: searchCard.topAnchor, constant: 16),
            searchStack.bottomAnchor.constraint(equalTo: searchCard.bottomAnchor, constant: -16),
            searchField.widthAnchor.constraint(equalTo: searchStack.widthAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            seedResultsLabel.widthAnchor.constraint(equalTo: searchStack.widthAnchor),
            seedResultsStack.widthAnchor.constraint(equalTo: searchStack.widthAnchor)
        ])

        // Selected seed card.
        seedCard.cornerRadius = 16
        seedCard.fillColor = InsightPalette.surface
        seedCard.borderColor = InsightPalette.border
        seedCard.shadowOpacity = 0.03
        seedCard.translatesAutoresizingMaskIntoConstraints = false

        seedBadge.translatesAutoresizingMaskIntoConstraints = false
        seedBadge.setContentHuggingPriority(.required, for: .horizontal)
        seedBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        seedTitleLabel.font = InsightType.system(18, .semibold)
        seedTitleLabel.textColor = InsightPalette.graphite
        seedTitleLabel.lineBreakMode = .byTruncatingTail
        seedTitleLabel.maximumNumberOfLines = 0
        seedTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seedArtistLabel.font = InsightType.system(12.5, .medium)
        seedArtistLabel.textColor = InsightPalette.secondary
        seedArtistLabel.lineBreakMode = .byTruncatingTail
        seedArtistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seedSummaryLabel.font = InsightType.system(11.5, .regular)
        seedSummaryLabel.textColor = InsightPalette.tertiary
        seedSummaryLabel.lineBreakMode = .byTruncatingTail
        seedSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let seedHeader = NSStackView(views: [seedBadge, seedSummaryLabel])
        seedHeader.orientation = .horizontal
        seedHeader.alignment = .centerY
        seedHeader.spacing = 8
        seedHeader.translatesAutoresizingMaskIntoConstraints = false

        let seedStack = NSStackView(views: [seedHeader, seedTitleLabel, seedArtistLabel])
        seedStack.orientation = .vertical
        seedStack.alignment = .leading
        seedStack.spacing = 6
        seedStack.translatesAutoresizingMaskIntoConstraints = false
        seedCard.addSubview(seedStack)

        NSLayoutConstraint.activate([
            seedStack.leadingAnchor.constraint(equalTo: seedCard.leadingAnchor, constant: 20),
            seedStack.trailingAnchor.constraint(equalTo: seedCard.trailingAnchor, constant: -20),
            seedStack.topAnchor.constraint(equalTo: seedCard.topAnchor, constant: 15),
            seedStack.bottomAnchor.constraint(equalTo: seedCard.bottomAnchor, constant: -16),
            seedTitleLabel.widthAnchor.constraint(equalTo: seedStack.widthAnchor),
            seedArtistLabel.widthAnchor.constraint(equalTo: seedStack.widthAnchor)
        ])

        // Ranked neighbors card.
        neighborsCard.cornerRadius = 16
        neighborsCard.fillColor = InsightPalette.surface
        neighborsCard.borderColor = InsightPalette.border
        neighborsCard.shadowOpacity = 0.03
        neighborsCard.translatesAutoresizingMaskIntoConstraints = false

        neighborsTitleLabel.font = InsightType.system(16, .semibold)
        neighborsTitleLabel.textColor = InsightPalette.graphite
        neighborsTitleLabel.lineBreakMode = .byTruncatingTail
        neighborsTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        neighborsCountLabel.font = InsightType.system(11.5, .medium)
        neighborsCountLabel.textColor = InsightPalette.tertiary
        neighborsCountLabel.alignment = .right
        neighborsCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        neighborsCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let neighborsHeader = NSView()
        neighborsHeader.translatesAutoresizingMaskIntoConstraints = false
        neighborsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        neighborsCountLabel.translatesAutoresizingMaskIntoConstraints = false
        neighborsHeader.addSubview(neighborsTitleLabel)
        neighborsHeader.addSubview(neighborsCountLabel)

        neighborsEmptyLabel.font = InsightType.system(12.5, .regular)
        neighborsEmptyLabel.textColor = InsightPalette.secondary
        neighborsEmptyLabel.maximumNumberOfLines = 0
        neighborsEmptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        neighborsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        neighborsStack.orientation = .vertical
        neighborsStack.alignment = .width
        neighborsStack.spacing = 0
        neighborsStack.translatesAutoresizingMaskIntoConstraints = false

        let explanationBox = InsightSurfaceView()
        explanationBox.cornerRadius = 11
        explanationBox.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.6)
        explanationBox.borderColor = InsightPalette.violetBorder.withAlphaComponent(0.55)
        explanationBox.shadowOpacity = 0
        explanationBox.translatesAutoresizingMaskIntoConstraints = false

        let explanationCaption = NSTextField(labelWithString: "HOW SIMILARITY IS SCORED")
        explanationCaption.attributedStringValue = NSAttributedString(string: "HOW SIMILARITY IS SCORED", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.violetDeep,
            .kern: 0.75
        ])
        explanationCaption.translatesAutoresizingMaskIntoConstraints = false

        explanationLabel.font = InsightType.system(12, .regular)
        explanationLabel.textColor = InsightPalette.graphite
        explanationLabel.maximumNumberOfLines = 0
        explanationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        explanationLabel.setAccessibilityLabel("Similarity explanation: \(DiscoveryPresentation.similarityExplanation)")
        explanationLabel.translatesAutoresizingMaskIntoConstraints = false

        explanationBox.addSubview(explanationCaption)
        explanationBox.addSubview(explanationLabel)

        let neighborsStackView = NSStackView(views: [neighborsHeader, neighborsStack, neighborsEmptyLabel, explanationBox])
        neighborsStackView.orientation = .vertical
        neighborsStackView.alignment = .leading
        neighborsStackView.spacing = 10
        neighborsStackView.translatesAutoresizingMaskIntoConstraints = false
        neighborsCard.addSubview(neighborsStackView)

        NSLayoutConstraint.activate([
            neighborsStackView.leadingAnchor.constraint(equalTo: neighborsCard.leadingAnchor, constant: 20),
            neighborsStackView.trailingAnchor.constraint(equalTo: neighborsCard.trailingAnchor, constant: -20),
            neighborsStackView.topAnchor.constraint(equalTo: neighborsCard.topAnchor, constant: 16),
            neighborsStackView.bottomAnchor.constraint(equalTo: neighborsCard.bottomAnchor, constant: -16),

            neighborsHeader.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            neighborsHeader.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
            neighborsTitleLabel.leadingAnchor.constraint(equalTo: neighborsHeader.leadingAnchor),
            neighborsTitleLabel.centerYAnchor.constraint(equalTo: neighborsHeader.centerYAnchor),
            neighborsTitleLabel.topAnchor.constraint(greaterThanOrEqualTo: neighborsHeader.topAnchor),
            neighborsTitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: neighborsHeader.bottomAnchor),
            neighborsCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: neighborsTitleLabel.trailingAnchor, constant: 10),
            neighborsCountLabel.trailingAnchor.constraint(equalTo: neighborsHeader.trailingAnchor),
            neighborsCountLabel.centerYAnchor.constraint(equalTo: neighborsHeader.centerYAnchor),

            neighborsStack.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            neighborsEmptyLabel.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),
            explanationBox.widthAnchor.constraint(equalTo: neighborsStackView.widthAnchor),

            explanationCaption.leadingAnchor.constraint(equalTo: explanationBox.leadingAnchor, constant: 13),
            explanationCaption.trailingAnchor.constraint(lessThanOrEqualTo: explanationBox.trailingAnchor, constant: -13),
            explanationCaption.topAnchor.constraint(equalTo: explanationBox.topAnchor, constant: 10),
            explanationLabel.leadingAnchor.constraint(equalTo: explanationBox.leadingAnchor, constant: 13),
            explanationLabel.trailingAnchor.constraint(equalTo: explanationBox.trailingAnchor, constant: -13),
            explanationLabel.topAnchor.constraint(equalTo: explanationCaption.bottomAnchor, constant: 4),
            explanationLabel.bottomAnchor.constraint(equalTo: explanationBox.bottomAnchor, constant: -11)
        ])

        // Source footer.
        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)!)
        sourceIcon.contentTintColor = InsightPalette.tertiary
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        let edgeCount = archive?.tracks.reduce(0) { $0 + $1.neighbors.count } ?? 0
        let trackCount = archive?.tracks.count ?? 0
        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = InsightPalette.secondary
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.stringValue = DiscoveryPresentation.sourceSummary(trackCount: trackCount, neighborCount: edgeCount)
        sourceLabel.toolTip = "\(DiscoveryArchive.fileName) beside dashboard.json"
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        let sourceRow = NSView()
        sourceRow.translatesAutoresizingMaskIntoConstraints = false
        sourceRow.addSubview(sourceIcon)
        sourceRow.addSubview(sourceLabel)
        NSLayoutConstraint.activate([
            sourceIcon.leadingAnchor.constraint(equalTo: sourceRow.leadingAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceIcon.trailingAnchor, constant: 6),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceRow.trailingAnchor),
            sourceLabel.topAnchor.constraint(equalTo: sourceRow.topAnchor),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceRow.bottomAnchor)
        ])

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerRow, searchCard, seedCard, neighborsCard, sourceRow] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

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

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30),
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

    func setSearchQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        guard searchQuery != trimmed else { return }
        searchQuery = trimmed
        refreshSeedResults()
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        setSearchQuery(sender.stringValue)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        setSearchQuery(field.stringValue)
    }

    func selectSeed(id: String) {
        guard let archive, let track = archive.tracks.first(where: { $0.id == id }) else { return }
        selectedSeedID = id
        selectedSeed = track
        refreshSeedCard()
        refreshNeighbors()
        document.scroll(.zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc private func chooseSeed(_ sender: DiscoverySeedResultButton) {
        selectSeed(id: sender.track.id)
    }

    private func refreshSeedResults() {
        for view in seedResultsStack.arrangedSubviews {
            seedResultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        seedButtons = []

        guard let tracks = archive?.tracks else {
            seedMatchCount = 0
            seedResults = []
            return
        }
        guard !searchQuery.isEmpty else {
            seedMatchCount = 0
            seedResults = []
            seedResultsLabel.stringValue = "Type a song title or artist to find a seed."
            seedResultsStack.isHidden = true
            return
        }
        let allMatches = DiscoveryPresentation.searchResults(tracks, query: searchQuery)
        seedMatchCount = allMatches.count
        seedResults = Array(allMatches.prefix(DiscoveryPresentation.maxSeedResults))
        if seedResults.isEmpty {
            seedResultsLabel.stringValue = "No songs in discovery.json match “\(searchQuery)”."
            seedResultsStack.isHidden = true
            return
        }
        if seedMatchCount > seedResults.count {
            seedResultsLabel.stringValue = "Showing \(seedResults.count) of \(seedMatchCount) matches for “\(searchQuery)”. Refine your search or choose a seed."
        } else {
            seedResultsLabel.stringValue = "\(seedMatchCount) \(seedMatchCount == 1 ? "match" : "matches") for “\(searchQuery)”. Choose a seed song."
        }
        seedResultsStack.isHidden = false
        seedButtons = seedResults.map { track in
            let button = DiscoverySeedResultButton(track: track)
            button.target = self
            button.action = #selector(chooseSeed(_:))
            seedResultsStack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: seedResultsStack.widthAnchor).isActive = true
            return button
        }
    }

    private func refreshSeedCard() {
        if let seed = selectedSeed {
            seedBadge.isHidden = false
            seedTitleLabel.stringValue = seed.title
            seedTitleLabel.toolTip = seed.title
            seedArtistLabel.stringValue = DiscoveryPresentation.artistText(seed.artist)
            let count = DiscoveryPresentation.rankedNeighbors(for: seed, in: archive ?? DiscoveryArchive(schemaVersion: 1, tracks: [])).count
            let summary = count == 1 ? "1 ranked neighbor" : "\(count) ranked neighbors"
            seedSummaryLabel.stringValue = summary
            seedCard.setAccessibilityLabel("Seed song: \(seed.title), by \(DiscoveryPresentation.artistText(seed.artist)), \(summary)")
        } else {
            seedBadge.isHidden = true
            seedTitleLabel.stringValue = "No seed selected"
            seedTitleLabel.toolTip = nil
            seedArtistLabel.stringValue = "Search above and choose a song to explore its neighbors."
            seedSummaryLabel.stringValue = "Nothing selected"
            seedCard.setAccessibilityLabel("No seed song selected. Search above and choose a song to explore its neighbors.")
        }
    }

    private func refreshNeighbors() {
        for view in neighborsStack.arrangedSubviews {
            neighborsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        neighborRows = []

        guard let archive, let seed = selectedSeed else {
            neighbors = []
            neighborsCountLabel.stringValue = "No seed"
            neighborsEmptyLabel.stringValue = "Choose a seed song to see ranked similar songs from discovery.json."
            neighborsEmptyLabel.isHidden = false
            neighborsStack.isHidden = true
            return
        }

        neighbors = DiscoveryPresentation.rankedNeighbors(for: seed, in: archive)
        neighborsCountLabel.stringValue = neighbors.count == 1 ? "1 neighbor" : "\(neighbors.count) neighbors"
        if neighbors.isEmpty {
            neighborsStack.isHidden = true
            neighborsEmptyLabel.isHidden = false
            neighborsEmptyLabel.stringValue = "No similar songs are listed for “\(seed.title)” in discovery.json."
            return
        }
        neighborsStack.isHidden = false
        neighborsEmptyLabel.isHidden = true
        neighborRows = neighbors.enumerated().map { index, neighbor in
            let row = DiscoveryNeighborRowView(neighbor: neighbor, rank: index + 1)
            neighborsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: neighborsStack.widthAnchor).isActive = true
            return row
        }
    }
}
