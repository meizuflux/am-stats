import AppKit
import QuartzCore

// MARK: - Library section view

@MainActor
final class LibraryInsightsView: NSView {
    let sourcePath: String?
    private(set) var insights: LibraryInsights?
    let missingStateView: LibraryMissingStateView?
    var onOpenArtistDetail: ((String) -> Void)?

    let scrollView = NSScrollView()
    let document = FlippedView()
    private let contentStack = NSStackView()

    // Header
    let throughLabel = NSTextField(labelWithString: "")

    // Summary
    let metricGrid = LibraryMetricGrid()
    let extendedTabsView = LibraryExtendedTabsView()

    // Growth
    let growthCard = InsightSurfaceView()
    let growthMetricControl = LibraryPillControl(
        titles: ["Tracks", "Albums", "Artists", "Playlists", "Favorites"],
        accessibilityLabel: "Growth metric",
        toolTip: "Choose whether the timeline counts tracks, albums, artists, playlists or favorites"
    )
    let growthRangeControl = LibraryPillControl(
        titles: ["By year", "By month"],
        accessibilityLabel: "Growth range",
        toolTip: "Choose yearly or monthly additions"
    )
    let growthRowsStack = NSStackView()
    let growthEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let growthFootnoteLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var growthRows: [LibraryBarRowView] = []
    private(set) var growthMetric: LibraryGrowthMetric = .tracks
    private(set) var growthRange: LibraryGrowthRange = .year

    // Listening
    let listeningCard = InsightSurfaceView()
    let overlapBar = LibraryOverlapBarView()
    let listeningNoteBox = InsightSurfaceView()
    let overlapSection = NSStackView()
    let inLibraryValueLabel = NSTextField(labelWithString: "")
    let notInLibraryValueLabel = NSTextField(labelWithString: "")
    let listeningEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let topArtistsTitleLabel = NSTextField(labelWithString: "")
    let topArtistsStack = NSStackView()
    let topArtistsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var topArtistRows: [LibraryArtistRowView] = []

    // Playlists
    let playlistsCard = InsightSurfaceView()
    let playlistSummaryLabel = NSTextField(labelWithString: "")
    let playlistByTypeLabel = NSTextField(wrappingLabelWithString: "")
    let playlistContentStack = NSStackView()
    let playlistEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let playlistColumns = NSStackView()
    let playlistLeftColumn = NSStackView()
    let playlistRightColumn = NSStackView()
    let largestStack = NSStackView()
    let recentlyStack = NSStackView()
    let largestEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let recentlyEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var largestRows: [LibraryPlaylistRowView] = []
    private(set) var recentRows: [LibraryPlaylistRowView] = []

    // Favorites
    let favoritesCard = InsightSurfaceView()
    let favoritesSummaryLabel = NSTextField(labelWithString: "")
    let favoritesByTypeLabel = NSTextField(wrappingLabelWithString: "")
    let favoritesByYearStack = NSStackView()
    let favoritesByYearEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let favoritesContentStack = NSStackView()
    let favoritesEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var favoritesRows: [LibraryBarRowView] = []

    // Activity
    let activityCard = InsightSurfaceView()
    let activitySummaryLabel = NSTextField(wrappingLabelWithString: "")
    let activityChartTitleLabel = NSTextField(labelWithString: "")
    let activityRangeControl = LibraryPillControl(
        titles: ["By year", "By month"],
        accessibilityLabel: "Activity chart range",
        toolTip: "Choose yearly or monthly activity"
    )
    let activityChartLegendStack = NSStackView()
    let activityChartRowsStack = NSStackView()
    let activityChartEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var activityChartRows: [LibraryActivityChartRowView] = []
    private(set) var activityChartRange: LibraryGrowthRange = .year
    let activityRowsStack = NSStackView()
    let activityRowsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let transactionTitleLabel = NSTextField(labelWithString: "")
    let transactionStack = NSStackView()
    let activityContentStack = NSStackView()
    let activityEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var activityRows: [LibraryActivityRowView] = []
    private(set) var transactionRows: [LibraryKeyValueRowView] = []

    // Footnote
    let limitationsStack = NSStackView()
    let limitationsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    private(set) var limitationLabels: [NSTextField] = []

    init(snapshotPath: String?) {
        self.sourcePath = snapshotPath
        let loaded = LibraryInsights.load(beside: snapshotPath)
        self.insights = loaded

        if loaded == nil {
            let unreadable = HandoffContract.siblingExists(LibraryInsights.fileName, beside: snapshotPath)
            missingStateView = LibraryMissingStateView(
                title: unreadable ? "Library insights unavailable" : "Library insights not found",
                message: unreadable
                    ? "library_insights.json could not be read as schema version 1. Rebuild it beside dashboard.json with complete summary, additions, playlists, favorites, activity and listening fields, then reopen this section. Run this from the repository root:"
                    : "Place the private library_insights.json (schema version 1) beside dashboard.json, then reopen this section. It must include complete summary, additions, playlists, favorites, activity and listening fields. Run this from the repository root:"
            )
            super.init(frame: .zero)
            wantsLayer = true
            setAccessibilityRole(.group)
            setAccessibilityLabel("Library unavailable")
            applyRootAppearance()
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
        setAccessibilityRole(.group)
        setAccessibilityLabel("Saved library")
        buildContent()
        updateContent()
        applyAppearance()
    }

    private func applyRootAppearance() {
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        needsDisplay = true
    }

    private func applyAppearance() {
        applyRootAppearance()
        for card in [growthCard, listeningCard, playlistsCard, favoritesCard, activityCard] {
            card.fillColor = InsightPalette.surface
            card.borderColor = Theme.hairline
            card.needsDisplay = true
        }
        listeningNoteBox.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.55)
        listeningNoteBox.borderColor = .clear
        listeningNoteBox.needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Construction helpers

    private func configureCard(_ card: InsightSurfaceView) {
        card.cornerRadius = 16
        card.fillColor = InsightPalette.surface
        card.borderColor = Theme.hairline
        card.borderWidth = 0.5
        card.shadowOpacity = 0.032
        card.translatesAutoresizingMaskIntoConstraints = false
    }

    private func makeCard() -> InsightSurfaceView {
        let card = InsightSurfaceView()
        configureCard(card)
        return card
    }

    private func makeCardStack(_ card: InsightSurfaceView, spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ])
        return stack
    }

    private func makeTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = InsightType.system(16.5, .semibold)
        label.textColor = InsightPalette.graphite
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeSubtitle(_ text: String, fontSize: CGFloat = 12.5) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(fontSize, .regular)
        label.textColor = InsightPalette.secondary
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func configureCaption(_ label: NSTextField, text: String, toolTip: String? = nil) {
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.7
        ])
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = toolTip ?? text
    }

    private func makeCaption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        configureCaption(label, text: text)
        return label
    }

    private func configureEmptyLabel(_ label: NSTextField, fontSize: CGFloat = 12.5,
                                     color: NSColor = InsightPalette.secondary,
                                     compressible: Bool = false) {
        label.font = InsightType.system(fontSize, .regular)
        label.textColor = color
        label.maximumNumberOfLines = 0
        if compressible {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
    }

    private func configureVerticalStack(_ stack: NSStackView, spacing: CGFloat) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
    }

    private var fullWidthConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]

    private func addFullWidth(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        let constraint = view.widthAnchor.constraint(equalTo: stack.widthAnchor)
        constraint.isActive = true
        fullWidthConstraints[ObjectIdentifier(view)] = constraint
    }

    private func setVisible(_ view: NSView, _ visible: Bool) {
        let key = ObjectIdentifier(view)
        if visible {
            view.isHidden = false
            fullWidthConstraints[key]?.isActive = true
        } else {
            fullWidthConstraints[key]?.isActive = false
            view.isHidden = true
        }
    }

    private func removeArranged(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            if let constraint = fullWidthConstraints.removeValue(forKey: ObjectIdentifier(view)) {
                constraint.isActive = false
            }
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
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

        let header = makeHeader()
        let metricCard = makeMetricCard()
        let growth = makeGrowthCard()
        let listening = makeListeningCard()
        let playlists = makePlaylistsCard()
        let favorites = makeFavoritesCard()
        let activity = makeActivityCard()
        let footnote = makeFootnote()

        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [header, metricCard, extendedTabsView, growth, listening, playlists, favorites, activity, footnote] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)
        contentStack.setContentHuggingPriority(.required, for: .vertical)

        let bottomPin = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -30)
        let bottomMatch = contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30)
        bottomMatch.priority = .defaultHigh
        let heightMatch = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        heightMatch.priority = .defaultLow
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
            heightMatch,

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            bottomPin,
            bottomMatch,
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1000)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func makeHeader() -> NSView {
        let titleLabel = NSTextField(labelWithString: "Library")
        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let badge = InsightBadgeLabel(
            text: "SAVED LIBRARY · INDEPENDENT OF LISTENING",
            textColor: InsightPalette.violetDeep,
            background: InsightPalette.violetSoft,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addSubview(titleLabel)
        titleRow.addSubview(badge)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor),

            badge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 12),
            badge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor)
        ])

        let subtitle = makeSubtitle("What you've saved, independent of what you've played.", fontSize: 13)

        throughLabel.font = InsightType.digits(11.5, .medium)
        throughLabel.textColor = InsightPalette.tertiary
        throughLabel.lineBreakMode = .byTruncatingTail
        throughLabel.toolTip = throughLabel.stringValue
        throughLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(titleRow, to: stack)
        addFullWidth(subtitle, to: stack)
        addFullWidth(throughLabel, to: stack)
        stack.setCustomSpacing(10, after: titleRow)
        return stack
    }

    private func makeMetricCard() -> NSView {
        let card = makeCard()
        let stack = makeCardStack(card, spacing: 12)
        let caption = makeCaption("AT A GLANCE")
        addFullWidth(caption, to: stack)
        addFullWidth(metricGrid, to: stack)
        return card
    }

    private func makeGrowthCard() -> NSView {
        configureCard(growthCard)
        let stack = makeCardStack(growthCard, spacing: 9)

        growthMetricControl.selectedSegment = 0
        growthMetricControl.target = self
        growthMetricControl.action = #selector(growthControlsChanged(_:))

        growthRangeControl.selectedSegment = 0
        growthRangeControl.target = self
        growthRangeControl.action = #selector(growthControlsChanged(_:))

        configureVerticalStack(growthRowsStack, spacing: 4)
        configureEmptyLabel(growthEmptyLabel, compressible: true)

        growthFootnoteLabel.font = InsightType.system(11.5, .regular)
        growthFootnoteLabel.textColor = InsightPalette.tertiary
        growthFootnoteLabel.maximumNumberOfLines = 0
        growthFootnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let divider = HairlineView(axis: .horizontal, color: Theme.hairline)

        let title = makeTitle("Growth timeline")
        let subtitle = makeSubtitle("What entered the library, read as tracks, albums, artists, playlists and favorites over time.")
        addFullWidth(title, to: stack)
        addFullWidth(subtitle, to: stack)
        stack.setCustomSpacing(12, after: subtitle)
        addFullWidth(growthMetricControl, to: stack)
        addFullWidth(growthRangeControl, to: stack)
        addFullWidth(growthRowsStack, to: stack)
        addFullWidth(growthEmptyLabel, to: stack)
        stack.setCustomSpacing(12, after: growthEmptyLabel)
        addFullWidth(divider, to: stack)
        addFullWidth(growthFootnoteLabel, to: stack)
        return growthCard
    }

    private func makeListeningCard() -> NSView {
        configureCard(listeningCard)
        let stack = makeCardStack(listeningCard, spacing: 10)

        overlapBar.heightAnchor.constraint(equalToConstant: 14).isActive = true

        func legend(caption: String, valueLabel: NSTextField, valueColor: NSColor) -> NSStackView {
            let captionLabel = makeCaption(caption)
            valueLabel.font = InsightType.digits(14, .semibold)
            valueLabel.textColor = valueColor
            valueLabel.lineBreakMode = .byTruncatingTail
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 3
            column.translatesAutoresizingMaskIntoConstraints = false
            addFullWidth(captionLabel, to: column)
            addFullWidth(valueLabel, to: column)
            return column
        }

        let inLegend = legend(caption: "IN LIBRARY", valueLabel: inLibraryValueLabel, valueColor: InsightPalette.violetDeep)
        let notLegend = legend(caption: "NOT IN LIBRARY", valueLabel: notInLibraryValueLabel, valueColor: InsightPalette.secondary)
        let legendRow = NSStackView(views: [inLegend, notLegend])
        legendRow.orientation = .horizontal
        legendRow.alignment = .top
        legendRow.distribution = .fillEqually
        legendRow.spacing = 16
        legendRow.translatesAutoresizingMaskIntoConstraints = false
        inLegend.widthAnchor.constraint(equalTo: legendRow.widthAnchor, multiplier: 0.5, constant: -8).isActive = true
        notLegend.widthAnchor.constraint(equalTo: legendRow.widthAnchor, multiplier: 0.5, constant: -8).isActive = true

        configureVerticalStack(overlapSection, spacing: 10)
        addFullWidth(overlapBar, to: overlapSection)
        addFullWidth(legendRow, to: overlapSection)

        listeningEmptyLabel.stringValue = "No recorded listening to compare with the saved library yet."
        configureEmptyLabel(listeningEmptyLabel)

        configureCaption(topArtistsTitleLabel,
                         text: "TOP LIBRARY ARTISTS BY LISTENING TIME",
                         toolTip: "Top library artists by listening time")
        configureVerticalStack(topArtistsStack, spacing: 0)

        topArtistsEmptyLabel.stringValue = "No library artists with recorded listening in this snapshot."
        configureEmptyLabel(topArtistsEmptyLabel)

        let noteBox = listeningNoteBox
        noteBox.cornerRadius = 11
        noteBox.borderColor = .clear
        noteBox.borderWidth = 0
        noteBox.shadowOpacity = 0
        noteBox.translatesAutoresizingMaskIntoConstraints = false

        let noteCaption = makeCaption("ABOUT THIS MEASURE")
        noteCaption.translatesAutoresizingMaskIntoConstraints = false
        let caveatLabel = NSTextField(wrappingLabelWithString: LibraryInsightsPresentation.caveat)
        caveatLabel.font = InsightType.system(11.5, .regular)
        caveatLabel.textColor = InsightPalette.graphite
        caveatLabel.maximumNumberOfLines = 0
        caveatLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caveatLabel.setAccessibilityLabel("About listening overlap: \(LibraryInsightsPresentation.caveat)")
        caveatLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBox.addSubview(noteCaption)
        noteBox.addSubview(caveatLabel)
        NSLayoutConstraint.activate([
            noteCaption.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 14),
            noteCaption.trailingAnchor.constraint(lessThanOrEqualTo: noteBox.trailingAnchor, constant: -14),
            noteCaption.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 10),
            caveatLabel.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 14),
            caveatLabel.trailingAnchor.constraint(equalTo: noteBox.trailingAnchor, constant: -14),
            caveatLabel.topAnchor.constraint(equalTo: noteCaption.bottomAnchor, constant: 4),
            caveatLabel.bottomAnchor.constraint(equalTo: noteBox.bottomAnchor, constant: -11)
        ])

        addFullWidth(makeTitle("Listening overlap"), to: stack)
        addFullWidth(makeSubtitle("How recorded listening time divides between saved library tracks and everything else."), to: stack)
        addFullWidth(overlapSection, to: stack)
        addFullWidth(listeningEmptyLabel, to: stack)
        addFullWidth(topArtistsTitleLabel, to: stack)
        addFullWidth(topArtistsStack, to: stack)
        addFullWidth(topArtistsEmptyLabel, to: stack)
        stack.setCustomSpacing(14, after: topArtistsEmptyLabel)
        addFullWidth(noteBox, to: stack)
        return listeningCard
    }

    private func makePlaylistsCard() -> NSView {
        configureCard(playlistsCard)
        let stack = makeCardStack(playlistsCard, spacing: 10)

        playlistSummaryLabel.font = InsightType.digits(12.5, .medium)
        playlistSummaryLabel.textColor = InsightPalette.graphite
        playlistSummaryLabel.lineBreakMode = .byWordWrapping
        playlistSummaryLabel.maximumNumberOfLines = 0
        playlistSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let byTypeCaption = makeCaption("BY TYPE")
        playlistByTypeLabel.font = InsightType.system(12, .regular)
        playlistByTypeLabel.textColor = InsightPalette.secondary
        playlistByTypeLabel.maximumNumberOfLines = 0
        playlistByTypeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let byTypeStack = NSStackView()
        byTypeStack.orientation = .vertical
        byTypeStack.alignment = .leading
        byTypeStack.spacing = 3
        byTypeStack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(byTypeCaption, to: byTypeStack)
        addFullWidth(playlistByTypeLabel, to: byTypeStack)

        configureVerticalStack(largestStack, spacing: 2)
        configureVerticalStack(recentlyStack, spacing: 2)
        largestEmptyLabel.stringValue = "No largest playlists reported in this snapshot."
        configureEmptyLabel(largestEmptyLabel, fontSize: 12)
        recentlyEmptyLabel.stringValue = "No recent playlist additions reported in this snapshot."
        configureEmptyLabel(recentlyEmptyLabel, fontSize: 12)

        configureVerticalStack(playlistColumns, spacing: 16)
        configureVerticalStack(playlistLeftColumn, spacing: 6)
        configureVerticalStack(playlistRightColumn, spacing: 6)
        addFullWidth(playlistLeftColumn, to: playlistColumns)
        addFullWidth(playlistRightColumn, to: playlistColumns)
        addFullWidth(makeCaption("LARGEST PLAYLISTS"), to: playlistLeftColumn)
        addFullWidth(largestStack, to: playlistLeftColumn)
        addFullWidth(largestEmptyLabel, to: playlistLeftColumn)
        addFullWidth(makeCaption("RECENTLY ADDED"), to: playlistRightColumn)
        addFullWidth(recentlyStack, to: playlistRightColumn)
        addFullWidth(recentlyEmptyLabel, to: playlistRightColumn)

        configureVerticalStack(playlistContentStack, spacing: 10)
        addFullWidth(playlistSummaryLabel, to: playlistContentStack)
        addFullWidth(byTypeStack, to: playlistContentStack)
        addFullWidth(playlistColumns, to: playlistContentStack)

        playlistEmptyLabel.stringValue = "No playlists saved in this library."
        configureEmptyLabel(playlistEmptyLabel)

        addFullWidth(makeTitle("Playlists"), to: stack)
        addFullWidth(makeSubtitle("Saved playlists, what they contain, and which ones arrived most recently."), to: stack)
        addFullWidth(playlistContentStack, to: stack)
        addFullWidth(playlistEmptyLabel, to: stack)
        return playlistsCard
    }

    private func makeFavoritesCard() -> NSView {
        configureCard(favoritesCard)
        let stack = makeCardStack(favoritesCard, spacing: 10)

        favoritesSummaryLabel.font = InsightType.digits(13, .semibold)
        favoritesSummaryLabel.textColor = InsightPalette.graphite
        favoritesSummaryLabel.lineBreakMode = .byTruncatingTail

        let byTypeCaption = makeCaption("BY TYPE")
        favoritesByTypeLabel.font = InsightType.system(12, .regular)
        favoritesByTypeLabel.textColor = InsightPalette.secondary
        favoritesByTypeLabel.maximumNumberOfLines = 0
        favoritesByTypeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let byTypeStack = NSStackView()
        byTypeStack.orientation = .vertical
        byTypeStack.alignment = .leading
        byTypeStack.spacing = 3
        byTypeStack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(byTypeCaption, to: byTypeStack)
        addFullWidth(favoritesByTypeLabel, to: byTypeStack)

        let byYearCaption = makeCaption("FAVORITES BY YEAR ADDED")
        configureVerticalStack(favoritesByYearStack, spacing: 4)
        favoritesByYearEmptyLabel.stringValue = "No favorite additions by year reported in this snapshot."
        configureEmptyLabel(favoritesByYearEmptyLabel, fontSize: 12)

        configureVerticalStack(favoritesContentStack, spacing: 10)
        addFullWidth(favoritesSummaryLabel, to: favoritesContentStack)
        addFullWidth(byTypeStack, to: favoritesContentStack)
        addFullWidth(byYearCaption, to: favoritesContentStack)
        addFullWidth(favoritesByYearStack, to: favoritesContentStack)
        addFullWidth(favoritesByYearEmptyLabel, to: favoritesContentStack)

        favoritesEmptyLabel.stringValue = "No favorites saved in this library."
        configureEmptyLabel(favoritesEmptyLabel)

        addFullWidth(makeTitle("Favorites"), to: stack)
        addFullWidth(makeSubtitle("Favorites saved across tracks, albums, artists and playlists."), to: stack)
        addFullWidth(favoritesContentStack, to: stack)
        addFullWidth(favoritesEmptyLabel, to: stack)
        return favoritesCard
    }

    private func makeActivityCard() -> NSView {
        configureCard(activityCard)
        let stack = makeCardStack(activityCard, spacing: 10)

        activitySummaryLabel.font = InsightType.digits(12, .medium)
        activitySummaryLabel.textColor = InsightPalette.secondary
        activitySummaryLabel.maximumNumberOfLines = 0
        activitySummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureCaption(activityChartTitleLabel,
                         text: "ACTIVITY OVER TIME",
                         toolTip: "Added versus removed tracks and playlists over time")

        activityRangeControl.selectedSegment = 0
        activityRangeControl.target = self
        activityRangeControl.action = #selector(activityRangeChanged(_:))

        activityChartLegendStack.orientation = .horizontal
        activityChartLegendStack.alignment = .centerY
        activityChartLegendStack.spacing = 14
        activityChartLegendStack.translatesAutoresizingMaskIntoConstraints = false
        let legendItems: [(String, NSColor)] = [
            ("Added tracks", InsightPalette.violet),
            ("Removed tracks", InsightPalette.coral),
            ("Added playlists", InsightPalette.apricot),
            ("Removed playlists", InsightPalette.coral.withAlphaComponent(0.55))
        ]
        for (title, color) in legendItems {
            let swatch = NSView()
            swatch.wantsLayer = true
            swatch.layer?.backgroundColor = color.cgColor
            swatch.layer?.cornerRadius = 3
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.widthAnchor.constraint(equalToConstant: 8).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let label = NSTextField(labelWithString: title)
            label.font = InsightType.system(10.5, .regular)
            label.textColor = InsightPalette.secondary
            label.lineBreakMode = .byTruncatingTail
            let item = NSStackView(views: [swatch, label])
            item.orientation = .horizontal
            item.alignment = .centerY
            item.spacing = 5
            item.translatesAutoresizingMaskIntoConstraints = false
            activityChartLegendStack.addArrangedSubview(item)
        }

        configureVerticalStack(activityChartRowsStack, spacing: 4)
        activityChartEmptyLabel.stringValue = "No dated activity to chart in this snapshot."
        configureEmptyLabel(activityChartEmptyLabel, fontSize: 12)

        configureVerticalStack(activityRowsStack, spacing: 2)
        activityRowsEmptyLabel.stringValue = "No yearly activity breakdown reported in this snapshot."
        configureEmptyLabel(activityRowsEmptyLabel, fontSize: 12)

        configureCaption(transactionTitleLabel,
                         text: "TRANSACTION TYPES",
                         toolTip: "Transaction types recorded in library activity")
        configureVerticalStack(transactionStack, spacing: 0)

        configureVerticalStack(activityContentStack, spacing: 10)
        addFullWidth(activitySummaryLabel, to: activityContentStack)
        addFullWidth(activityChartTitleLabel, to: activityContentStack)
        addFullWidth(activityRangeControl, to: activityContentStack)
        addFullWidth(activityChartLegendStack, to: activityContentStack)
        addFullWidth(activityChartRowsStack, to: activityContentStack)
        addFullWidth(activityChartEmptyLabel, to: activityContentStack)
        addFullWidth(activityRowsStack, to: activityContentStack)
        addFullWidth(activityRowsEmptyLabel, to: activityContentStack)
        addFullWidth(transactionTitleLabel, to: activityContentStack)
        addFullWidth(transactionStack, to: activityContentStack)

        activityEmptyLabel.stringValue = "No library change activity recorded in this snapshot."
        configureEmptyLabel(activityEmptyLabel)

        addFullWidth(makeTitle("Activity"), to: stack)
        addFullWidth(makeSubtitle("Library additions and removals recorded in this snapshot."), to: stack)
        addFullWidth(activityContentStack, to: stack)
        addFullWidth(activityEmptyLabel, to: stack)
        return activityCard
    }

    private func makeFootnote() -> NSView {
        let caption = makeCaption("LIMITATIONS")
        configureVerticalStack(limitationsStack, spacing: 4)
        limitationsEmptyLabel.stringValue = "No limitations reported for this snapshot."
        configureEmptyLabel(limitationsEmptyLabel, fontSize: 11.5, color: InsightPalette.tertiary)

        let divider = HairlineView(axis: .horizontal, color: Theme.hairline)
        sourceLabel.font = InsightType.digits(11, .medium)
        sourceLabel.textColor = InsightPalette.tertiary
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.toolTip = sourceLabel.stringValue
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel("Library limitations and source")
        addFullWidth(caption, to: stack)
        addFullWidth(limitationsStack, to: stack)
        addFullWidth(limitationsEmptyLabel, to: stack)
        stack.setCustomSpacing(10, after: limitationsEmptyLabel)
        addFullWidth(divider, to: stack)
        addFullWidth(sourceLabel, to: stack)
        return stack
    }

    // MARK: Updates

    private func updateContent() {
        guard let insights else { return }
        let through = insights.throughDate.map { LibraryInsightsPresentation.formatDate($0) } ?? "date not reported"
        throughLabel.stringValue = "Through \(through)"
        throughLabel.toolTip = throughLabel.stringValue

        let s = insights.summary
        let tiles = [
            LibraryMetricTile(caption: "Tracks", value: LibraryInsightsPresentation.formatInteger(s.tracks),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.importedTracks)) imported"),
            LibraryMetricTile(caption: "Albums", value: LibraryInsightsPresentation.formatInteger(s.albums),
                              detail: "Saved albums"),
            LibraryMetricTile(caption: "Artists", value: LibraryInsightsPresentation.formatInteger(s.artists),
                              detail: "Saved artists"),
            LibraryMetricTile(caption: "Playlists", value: LibraryInsightsPresentation.formatInteger(s.playlists),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.playlistsWithItems)) with items"),
            LibraryMetricTile(caption: "Imported", value: LibraryInsightsPresentation.formatInteger(s.importedTracks),
                              detail: "From imports"),
            LibraryMetricTile(caption: "Playlist-only", value: LibraryInsightsPresentation.formatInteger(s.playlistOnlyTracks),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.tracksInNoPlaylist)) in no playlist")
        ]
        metricGrid.setTiles(tiles)

        if let ext = insights.extended {
            extendedTabsView.isHidden = false
            extendedTabsView.configure(with: ext)
            growthCard.isHidden = true
            playlistsCard.isHidden = true
            favoritesCard.isHidden = true
            activityCard.isHidden = true
        } else {
            extendedTabsView.isHidden = true
            growthCard.isHidden = false
            playlistsCard.isHidden = false
            favoritesCard.isHidden = false
            activityCard.isHidden = false
        }

        growthMetricControl.selectedSegment = growthMetric.rawValue
        growthRangeControl.selectedSegment = growthRange.rawValue
        activityRangeControl.selectedSegment = activityChartRange.rawValue
        updateGrowth(with: insights)

        updateListening(with: insights)
        updatePlaylists(with: insights)
        updateFavorites(with: insights)
        updateActivity(with: insights)
        updateFootnote(with: insights)
    }

    @objc private func growthControlsChanged(_ sender: LibraryPillControl) {
        if sender === growthMetricControl {
            growthMetric = LibraryGrowthMetric(rawValue: max(0, sender.selectedSegment)) ?? .tracks
        } else if sender === growthRangeControl {
            growthRange = LibraryGrowthRange(rawValue: max(0, sender.selectedSegment)) ?? .year
        }
        if let insights { updateGrowth(with: insights) }
    }

    @objc private func activityRangeChanged(_ sender: LibraryPillControl) {
        activityChartRange = LibraryGrowthRange(rawValue: max(0, sender.selectedSegment)) ?? .year
        if let insights { updateActivity(with: insights) }
    }

    func selectActivityRange(_ range: LibraryGrowthRange) {
        activityChartRange = range
        activityRangeControl.selectedSegment = range.rawValue
        if let insights { updateActivity(with: insights) }
    }

    func selectGrowth(metric: LibraryGrowthMetric, range: LibraryGrowthRange) {
        growthMetric = metric
        growthRange = range
        growthMetricControl.selectedSegment = metric.rawValue
        growthRangeControl.selectedSegment = range.rawValue
        if let insights { updateGrowth(with: insights) }
    }

    private func updateGrowth(with insights: LibraryInsights) {
        removeArranged(growthRowsStack)
        growthRows = []
        let points = LibraryInsightsPresentation.growthPoints(for: insights, metric: growthMetric, range: growthRange)
        let maxCount = points.map(\.count).max() ?? 0
        for point in points {
            let accessibility = LibraryInsightsPresentation.growthAccessibilityLabel(
                metric: growthMetric, range: growthRange, point: point
            )
            let row = LibraryBarRowView(
                label: point.label,
                count: point.count,
                maxCount: maxCount,
                accessibilityLabel: accessibility
            )
            addFullWidth(row, to: growthRowsStack)
            growthRows.append(row)
        }
        growthEmptyLabel.stringValue = LibraryInsightsPresentation.growthEmptyMessage(metric: growthMetric, range: growthRange)
        setVisible(growthEmptyLabel, points.isEmpty)
        setVisible(growthRowsStack, !points.isEmpty)
        growthFootnoteLabel.stringValue = LibraryInsightsPresentation.growthFootnote(for: insights)
    }

    private func updateListening(with insights: LibraryInsights) {
        let listening = insights.listening
        let total = listening.inLibraryMs + listening.notInLibraryMs
        if total <= 0 {
            setVisible(overlapSection, false)
            setVisible(listeningEmptyLabel, true)
            overlapBar.inLibraryFraction = 0
        } else {
            setVisible(overlapSection, true)
            setVisible(listeningEmptyLabel, false)
            let share = CGFloat(listening.inLibraryShare)
            overlapBar.inLibraryFraction = share
            inLibraryValueLabel.stringValue = "\(LibraryInsightsPresentation.formatDuration(milliseconds: listening.inLibraryMs)) · \(LibraryInsightsPresentation.formatShare(listening.inLibraryShare))"
            notInLibraryValueLabel.stringValue = "\(LibraryInsightsPresentation.formatDuration(milliseconds: listening.notInLibraryMs)) · \(LibraryInsightsPresentation.formatShare(1 - listening.inLibraryShare))"
            inLibraryValueLabel.toolTip = "In library: \(inLibraryValueLabel.stringValue)"
            notInLibraryValueLabel.toolTip = "Not in library: \(notInLibraryValueLabel.stringValue)"
        }

        removeArranged(topArtistsStack)
        topArtistRows = []
        let artists = LibraryInsightsPresentation.sortedTopArtists(listening.topArtists)
        let maxMs = artists.map(\.listenedMs).max() ?? 0
        for (index, artist) in artists.enumerated() {
            let row = LibraryArtistRowView(rank: index + 1, name: artist.name,
                                           milliseconds: artist.listenedMs, maxMilliseconds: maxMs)
            row.onOpen = { [weak self] in self?.onOpenArtistDetail?(artist.name) }
            addFullWidth(row, to: topArtistsStack)
            topArtistRows.append(row)
        }
        let hasArtists = !artists.isEmpty
        setVisible(topArtistsTitleLabel, hasArtists)
        setVisible(topArtistsStack, hasArtists)
        setVisible(topArtistsEmptyLabel, !hasArtists)
    }

    private func updatePlaylists(with insights: LibraryInsights) {
        let playlists = insights.playlists
        let isEmpty = playlists.total == 0 && playlists.withItems == 0
            && playlists.totalItems == 0 && playlists.averageItems == 0
            && playlists.byType.isEmpty && playlists.largest.isEmpty && playlists.recentlyAdded.isEmpty
        setVisible(playlistEmptyLabel, isEmpty)
        setVisible(playlistContentStack, !isEmpty)
        guard !isEmpty else { return }

        playlistSummaryLabel.stringValue = LibraryInsightsPresentation.playlistSummary(playlists)
        playlistByTypeLabel.stringValue = LibraryInsightsPresentation.byTypeSummary(playlists.byType)

        removeArranged(largestStack)
        largestRows = []
        for playlist in playlists.largest {
            let badges = LibraryInsightsPresentation.playlistBadges(playlist)
            let meta = LibraryInsightsPresentation.playlistLargestMeta(playlist)
            let badgeText = badges.isEmpty ? "" : ", \(badges.joined(separator: ", "))"
            let summary = "\(playlist.title), \(meta)\(badgeText)"
            let row = LibraryPlaylistRowView(title: playlist.title, meta: meta, badges: badges,
                                             accessibilityLabel: summary)
            addFullWidth(row, to: largestStack)
            largestRows.append(row)
        }
        setVisible(largestStack, !largestRows.isEmpty)
        setVisible(largestEmptyLabel, largestRows.isEmpty)

        removeArranged(recentlyStack)
        recentRows = []
        for playlist in playlists.recentlyAdded {
            let meta = LibraryInsightsPresentation.playlistRecentMeta(playlist)
            let summary = "\(playlist.title), \(meta)"
            let row = LibraryPlaylistRowView(title: playlist.title, meta: meta, badges: [],
                                             accessibilityLabel: summary)
            addFullWidth(row, to: recentlyStack)
            recentRows.append(row)
        }
        setVisible(recentlyStack, !recentRows.isEmpty)
        setVisible(recentlyEmptyLabel, recentRows.isEmpty)
    }

    private func updateFavorites(with insights: LibraryInsights) {
        let favorites = insights.favorites
        let isEmpty = favorites.total == 0 && favorites.byType.isEmpty
            && favorites.byYear.isEmpty && favorites.byMonth.isEmpty
        setVisible(favoritesEmptyLabel, isEmpty)
        setVisible(favoritesContentStack, !isEmpty)
        guard !isEmpty else { return }

        favoritesSummaryLabel.stringValue = LibraryInsightsPresentation.formatCount(
            favorites.total, singular: "favorite"
        )
        favoritesByTypeLabel.stringValue = LibraryInsightsPresentation.byTypeSummary(favorites.byType)

        removeArranged(favoritesByYearStack)
        favoritesRows = []
        let years = LibraryInsightsPresentation.sortedYearCounts(favorites.byYear)
        let maxCount = years.map(\.count).max() ?? 0
        for item in years {
            let accessibility = "\(LibraryInsightsPresentation.formatInteger(item.count)) favorites in \(item.year)"
            let row = LibraryBarRowView(label: item.year, count: item.count, maxCount: maxCount,
                                        accessibilityLabel: accessibility)
            addFullWidth(row, to: favoritesByYearStack)
            favoritesRows.append(row)
        }
        setVisible(favoritesByYearStack, !favoritesRows.isEmpty)
        setVisible(favoritesByYearEmptyLabel, favoritesRows.isEmpty)
    }

    private func updateActivity(with insights: LibraryInsights) {
        let activity = insights.activity
        let isEmpty = activity.byYear.isEmpty && activity.byMonth.isEmpty
            && activity.transactionTypes.isEmpty
            && activity.firstDate == nil && activity.lastDate == nil
            && activity.addedTracks == 0 && activity.removedTracks == 0
            && activity.addedPlaylists == 0 && activity.removedPlaylists == 0
        setVisible(activityEmptyLabel, isEmpty)
        setVisible(activityContentStack, !isEmpty)
        guard !isEmpty else { return }

        activitySummaryLabel.stringValue = LibraryInsightsPresentation.activitySummary(activity)
        activityRangeControl.selectedSegment = activityChartRange.rawValue
        updateActivityChart(with: insights)

        removeArranged(activityRowsStack)
        activityRows = []
        for year in LibraryInsightsPresentation.sortedActivity(activity.byYear) {
            let row = LibraryActivityRowView(year: year)
            addFullWidth(row, to: activityRowsStack)
            activityRows.append(row)
        }
        setVisible(activityRowsStack, !activityRows.isEmpty)
        setVisible(activityRowsEmptyLabel, activityRows.isEmpty)

        removeArranged(transactionStack)
        transactionRows = []
        for item in LibraryInsightsPresentation.sortedTypes(activity.transactionTypes) {
            let title = LibraryInsightsPresentation.typeLabel(item.type)
            let value = LibraryInsightsPresentation.formatInteger(item.count)
            let summary = "\(title): \(value)"
            let row = LibraryKeyValueRowView(title: title, value: value, accessibilityLabel: summary)
            addFullWidth(row, to: transactionStack)
            transactionRows.append(row)
        }
        let hasTransactions = !transactionRows.isEmpty
        setVisible(transactionTitleLabel, hasTransactions)
        setVisible(transactionStack, hasTransactions)
    }

    private func updateActivityChart(with insights: LibraryInsights) {
        removeArranged(activityChartRowsStack)
        activityChartRows = []
        let points = LibraryInsightsPresentation.activityChartPoints(for: insights, range: activityChartRange)
        let maxTracks = points.map { max($0.addedTracks, $0.removedTracks) }.max() ?? 0
        let maxPlaylists = points.map { max($0.addedPlaylists, $0.removedPlaylists) }.max() ?? 0
        for point in points {
            let row = LibraryActivityChartRowView(point: point, maxTracks: maxTracks, maxPlaylists: maxPlaylists)
            addFullWidth(row, to: activityChartRowsStack)
            activityChartRows.append(row)
        }
        activityChartEmptyLabel.stringValue = LibraryInsightsPresentation.activityChartEmptyMessage(range: activityChartRange)
        setVisible(activityChartRowsStack, !points.isEmpty)
        setVisible(activityChartEmptyLabel, points.isEmpty)
        setVisible(activityChartLegendStack, !points.isEmpty)
    }

    private func updateFootnote(with insights: LibraryInsights) {
        removeArranged(limitationsStack)
        limitationLabels = []
        for limitation in insights.limitations {
            let label = NSTextField(wrappingLabelWithString: "• \(limitation)")
            label.font = InsightType.system(11.5, .regular)
            label.textColor = InsightPalette.tertiary
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addFullWidth(label, to: limitationsStack)
            limitationLabels.append(label)
        }
        let hasLimitations = !limitationsStack.arrangedSubviews.isEmpty
        setVisible(limitationsStack, hasLimitations)
        setVisible(limitationsEmptyLabel, !hasLimitations)
        let through = insights.throughDate.map { LibraryInsightsPresentation.formatDate($0) } ?? "unknown date"
        sourceLabel.stringValue = "Through \(through)"
        sourceLabel.toolTip = LibraryInsightsPresentation.sourceSummary(throughDate: insights.throughDate)
        sourceLabel.setAccessibilityLabel("Library insights source: \(LibraryInsightsPresentation.sourceSummary(throughDate: insights.throughDate))")
    }
}
