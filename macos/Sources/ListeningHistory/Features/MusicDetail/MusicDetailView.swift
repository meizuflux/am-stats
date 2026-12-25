import AppKit
import QuartzCore

// MARK: - Explicit Songs destination action

/// A request to jump to the dedicated Songs section. `songID` selects an exact
/// song when one exists; otherwise `query` can prefill the explorer search.
struct MusicSongsAction: Equatable, Sendable {
    let songID: String?
    let query: String?

    init(songID: String? = nil, query: String? = nil) {
        self.songID = songID
        self.query = query
    }
}

// MARK: - Link button

final class MusicLinkButton: NSButton {
    var onClick: (() -> Void)?
    var route: MusicRoute?

    init(
        title: String,
        accessibilityLabel: String? = nil,
        toolTip: String? = nil,
        identifier: String? = nil,
        color: NSColor = InsightPalette.violetDeep,
        fontSize: CGFloat = 13,
        weight: NSFont.Weight = .medium
    ) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        alignment = .left
        focusRingType = .exterior
        self.title = title
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: InsightType.system(fontSize, weight),
            .foregroundColor: color
        ])
        contentTintColor = color
        cell?.lineBreakMode = .byTruncatingTail
        cell?.wraps = false
        cell?.isScrollable = false
        target = self
        action = #selector(clicked)
        setAccessibilityLabel(accessibilityLabel ?? title)
        self.toolTip = toolTip ?? title
        if let identifier { self.identifier = NSUserInterfaceItemIdentifier(identifier) }
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.init(48), for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func clicked() {
        onClick?()
    }
}

// MARK: - Share bar

/// Thin capsule meter used by bento list rows. The track stays muted while the
/// fill uses the iris-violet accent tokens.
final class BentoShareBarView: NSView {
    private let fraction: Double
    private let fillColor: NSColor
    private let fillView = NSView()

    init(fraction: Double, fillColor: NSColor) {
        self.fraction = max(0, min(1, fraction))
        self.fillColor = fillColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        fillView.wantsLayer = true
        fillView.layer?.cornerCurve = .continuous
        addSubview(fillView)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        layer?.backgroundColor = resolvedCGColor(InsightPalette.violetSoft)
        fillView.layer?.backgroundColor = resolvedCGColor(fillColor)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let radius = bounds.height / 2
        layer?.cornerRadius = radius
        fillView.layer?.cornerRadius = radius
        fillView.frame = CGRect(
            x: 0,
            y: 0,
            width: bounds.width * CGFloat(fraction),
            height: bounds.height
        )
    }
}

// MARK: - Hero ambient wash

/// Quiet iris-violet wash behind the hero identity, clipped to the card radius.
final class HeroAmbientWashView: NSView {
    private let gradient = CAGradientLayer()

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.0, y: 1.0)
        gradient.endPoint = CGPoint(x: 1.0, y: 0.0)
        gradient.locations = [0, 0.55, 1]
        layer?.addSublayer(gradient)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        gradient.colors = [
            resolvedCGColor(Theme.raspberry.withAlphaComponent(0.22)),
            resolvedCGColor(Theme.raspberry.withAlphaComponent(0.08)),
            resolvedCGColor(NSColor.clear)
        ]
        gradient.frame = bounds
        needsLayout = true
    }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

struct RankedRowArtwork {
    let id: String?
    let title: String?
    let artist: String?
    let album: String?
}

// MARK: - Detail view

/// Cohesive all-history detail surface for artist, album and song routes.
/// The view is display-only: navigation and origin restoration are owned by
/// `MusicNavigationModel` and the hosting controller through the callbacks
/// below. Artwork is loaded through the existing `CoverLibrary`/`AlbumArtView`
/// preference (local first, optional remote fallback); artwork resolution never
/// decides which entity is displayed.
final class MusicDetailView: NSView {
    let scrollView = NSScrollView()
    let document = FlippedView()
    let contentStack = NSStackView()

    let backButton = NSButton(title: "‹ Back", target: nil, action: nil)
    let eyebrowLabel = NSTextField(labelWithString: "")
    let identityRow = NSView()
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 10))
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let actionRow = NSStackView()
    let notesLabel = NSTextField(wrappingLabelWithString: "")
    let scopeBox = NSStackView()
    let scopeLabel = NSTextField(wrappingLabelWithString: "")
    let coverageNoteLabel = NSTextField(wrappingLabelWithString: MusicDetailIndex.scopeNote)
    let songDetailView = SongDetailView()
    let songPageLayout = NSView()
    let songTopBar = NSView()
    let songBackButton = HomeLinkButton(title: "Back", target: nil, action: nil)
    let songOpenSongsButton = HomeLinkButton(title: "Open in Songs", target: nil, action: nil)
    let songCloseButton = HomeLinkButton(title: "", target: nil, action: nil)
    let headerCloseButton = HomeLinkButton(title: "", target: nil, action: nil)
    private var contentTopConstraint: NSLayoutConstraint?
    private var contentBottomConstraint: NSLayoutConstraint?
    private var contentLeadingConstraint: NSLayoutConstraint?
    private var contentTrailingConstraint: NSLayoutConstraint?
    private var contentFillConstraint: NSLayoutConstraint?
    private var songDayOnlyCoverSizeConstraint: NSLayoutConstraint?
    var isSidebarMode = false {
        didSet {
            guard oldValue != isSidebarMode else { return }
            applySidebarMode()
        }
    }
    var canPop = false
    let songColumnsView = SongPageColumnsView()
    let songMainStack = NSStackView()
    let songDayOnlyHero = NSView()
    let songDayOnlyCover = AlbumArtView(cornerStyle: .rounded(radius: 8))
    let songDayOnlyTitle = NSTextField(wrappingLabelWithString: "")
    let songDayOnlyArtistButton = HomeLinkButton(title: "", target: nil, action: nil)
    let songDayOnlyArtistLabel = NSTextField(labelWithString: "")
    let songDayOnlyStats = NSTextField(labelWithString: "")
    let songNotesLabel = NSTextField(wrappingLabelWithString: "")
    let songInspectorStack = NSStackView()
    let songCoverageLabel = NSTextField(wrappingLabelWithString: "")
    var songCalendarView: SongListeningCalendar?
    let sectionsStack = NSStackView()
    let heroCard = InsightSurfaceView()
    let heroWash = HeroAmbientWashView(cornerRadius: 15)
    let heroPillsStack = NSStackView()
    let kpiRow = NSStackView()

    var onBack: (() -> Void)?
    var onClose: (() -> Void)?
    var onNavigate: ((MusicRoute) -> Void)?
    var onOpenSongs: ((MusicSongsAction) -> Void)?
    var onExploreMore: (() -> Void)?
    var onReturnToScope: (() -> Void)?
    private(set) var activeScope: MusicDetailScope = .allTime
    private(set) var originScope: MusicDetailScope = .allTime
    let songScopeBar = NSView()
    let songScopeLabel = NSTextField(labelWithString: "")
    let songExploreButton = HomeLinkButton(title: "Explore more", target: nil, action: nil)
    let headerScopeBar = NSView()
    let headerScopeLabel = NSTextField(labelWithString: "")
    let headerExploreButton = HomeLinkButton(title: "Explore more", target: nil, action: nil)

    var covers: CoverLibrary? {
        didSet {
            guard oldValue !== covers else { return }
            songDetailView.covers = covers
            if let page = currentPage {
                display(page: page, route: currentRoute, canGoBack: canGoBack)
            }
        }
    }

    private(set) var index: MusicDetailIndex?
    private(set) var currentRoute: MusicRoute?
    private(set) var currentPage: MusicDetailPage?
    private(set) var canGoBack = false
    private(set) var navigationButtons: [MusicLinkButton] = []
    var candidateButtons: [MusicLinkButton] = []
    private(set) var actionButtons: [MusicLinkButton] = []

    let sourcePath: String?
    var behaviorExternallyProvided = false
    var behaviorWasSet = false
    var behaviorFileStamp: MusicDetailFileStamp?
    var behaviorLoadGeneration = 0
    var behaviorArchive: SongBehaviorArchive?
    var behaviorLoadState: SongBehaviorLoadResult = .missing
    var behaviorLoadTask: Task<Void, Never>?
    var songMonthsHeightConstraint: NSLayoutConstraint?

    init(covers: CoverLibrary? = nil, sourcePath: String? = nil) {
        self.covers = covers
        self.sourcePath = sourcePath
        super.init(frame: .zero)
        buildContent()
    }

    convenience init(sourcePath: String?) {
        self.init(covers: CoverLibrary(sourcePath: sourcePath), sourcePath: sourcePath)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        behaviorLoadTask?.cancel()
    }

    /// Cancels an in-flight `song_behavior.json` load. If the load had not yet
    /// completed, resets the stamp latch so reopening the song page retries.
    func cancelPendingBehaviorLoad() {
        let hadInFlight = behaviorLoadTask != nil
        behaviorLoadGeneration &+= 1
        behaviorLoadTask?.cancel()
        behaviorLoadTask = nil
        if hadInFlight {
            behaviorWasSet = false
            behaviorFileStamp = nil
        }
    }

    /// Optional behavior payload supplied by the host after loading
    /// `song_behavior.json` off-main. When omitted and `sourcePath` is set, the
    /// view loads it lazily for the song page.
    func setBehavior(archive: SongBehaviorArchive?, loadState: SongBehaviorLoadResult) {
        cancelPendingBehaviorLoad()
        behaviorExternallyProvided = true
        behaviorWasSet = true
        behaviorFileStamp = nil
        behaviorArchive = archive
        behaviorLoadState = loadState
        if let page = currentPage {
            display(page: page, route: currentRoute, canGoBack: canGoBack)
        }
    }

    var displayedTitle: String {
        if case .song(let page) = currentPage {
            return page.record != nil ? songDetailView.titleLabel.stringValue : songDayOnlyTitle.stringValue
        }
        return titleLabel.stringValue
    }

    // MARK: Build

    func buildContent() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Music detail")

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

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        // Back / eyebrow row
        backButton.isBordered = false
        backButton.bezelStyle = .inline
        backButton.setButtonType(.momentaryChange)
        backButton.focusRingType = .exterior
        backButton.attributedTitle = NSAttributedString(string: "‹ Back", attributes: [
            .font: InsightType.system(12.5, .semibold),
            .foregroundColor: InsightPalette.violetDeep
        ])
        backButton.contentTintColor = InsightPalette.violetDeep
        backButton.target = self
        backButton.action = #selector(backPressed)
        backButton.identifier = NSUserInterfaceItemIdentifier("music-detail-back")
        backButton.setAccessibilityLabel("Back")
        backButton.toolTip = nil
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.isHidden = true

        eyebrowLabel.font = InsightType.system(9.5, .semibold)
        eyebrowLabel.textColor = InsightPalette.tertiary
        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false

        let topSpacer = NSView()
        topSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        topSpacer.translatesAutoresizingMaskIntoConstraints = false

        configureCloseButton(headerCloseButton, identifier: "music-detail-close")

        let topRow = NSStackView(views: [backButton, eyebrowLabel, topSpacer, headerCloseButton])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10
        topRow.translatesAutoresizingMaskIntoConstraints = false

        // Hero bento surface: breadcrumb, artwork/identity, verified pills, actions
        heroCard.cornerRadius = 16
        heroCard.fillColor = InsightPalette.surface
        heroCard.borderColor = InsightPalette.borderSubtle
        heroCard.borderWidth = 1
        heroCard.shadowOpacity = 0
        heroCard.translatesAutoresizingMaskIntoConstraints = false
        heroCard.setAccessibilityRole(.group)
        heroCard.setAccessibilityLabel("Detail summary")

        heroCard.addSubview(heroWash)
        NSLayoutConstraint.activate([
            heroWash.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor),
            heroWash.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor),
            heroWash.topAnchor.constraint(equalTo: heroCard.topAnchor),
            heroWash.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor)
        ])

        let heroStack = NSStackView()
        heroStack.orientation = .vertical
        heroStack.alignment = .leading
        heroStack.spacing = 12
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(heroStack)
        NSLayoutConstraint.activate([
            heroStack.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 20),
            heroStack.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -20),
            heroStack.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 16),
            heroStack.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -16)
        ])

        heroStack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        buildScopeBar(headerScopeBar, label: headerScopeLabel, button: headerExploreButton, identifier: "music-detail-explore-more")
        heroStack.addArrangedSubview(headerScopeBar)
        headerScopeBar.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        // Identity header: cover + title + subtitle
        identityRow.translatesAutoresizingMaskIntoConstraints = false
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(true)
        identityRow.addSubview(cover)

        titleLabel.font = InsightType.system(26, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.maximumNumberOfLines = 3
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.cell?.isScrollable = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = InsightType.system(12.5, .regular)
        subtitleLabel.textColor = InsightPalette.secondary
        subtitleLabel.maximumNumberOfLines = 4
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.usesSingleLineMode = false
        subtitleLabel.cell?.wraps = true
        subtitleLabel.cell?.isScrollable = false
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        identityRow.addSubview(titleStack)

        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: identityRow.leadingAnchor),
            cover.topAnchor.constraint(equalTo: identityRow.topAnchor),
            cover.widthAnchor.constraint(equalToConstant: 76),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            identityRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 76),

            titleStack.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 14),
            titleStack.trailingAnchor.constraint(equalTo: identityRow.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: identityRow.topAnchor),
            titleStack.bottomAnchor.constraint(lessThanOrEqualTo: identityRow.bottomAnchor),
            titleLabel.widthAnchor.constraint(equalTo: titleStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: titleStack.widthAnchor)
        ])
        let hugCover = identityRow.bottomAnchor.constraint(equalTo: cover.bottomAnchor)
        hugCover.priority = .init(749)
        hugCover.isActive = true
        let hugTitle = identityRow.bottomAnchor.constraint(equalTo: titleStack.bottomAnchor)
        hugTitle.priority = .init(748)
        hugTitle.isActive = true

        heroStack.addArrangedSubview(identityRow)
        identityRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        heroPillsStack.orientation = .horizontal
        heroPillsStack.alignment = .centerY
        heroPillsStack.spacing = 8
        heroPillsStack.translatesAutoresizingMaskIntoConstraints = false
        heroPillsStack.isHidden = true
        heroStack.addArrangedSubview(heroPillsStack)
        let pillsTrailing = heroPillsStack.trailingAnchor.constraint(lessThanOrEqualTo: heroStack.trailingAnchor)
        pillsTrailing.priority = .init(999)
        pillsTrailing.isActive = true

        // Action links
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 14
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.isHidden = true
        heroStack.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        // Notes / disclosures
        notesLabel.font = InsightType.system(11.5, .regular)
        notesLabel.textColor = InsightPalette.tertiary
        notesLabel.maximumNumberOfLines = 0
        notesLabel.lineBreakMode = .byWordWrapping
        notesLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notesLabel.translatesAutoresizingMaskIntoConstraints = false
        notesLabel.isHidden = true

        // Shared all-history scope + coverage labels
        scopeLabel.font = InsightType.system(11.5, .medium)
        scopeLabel.textColor = InsightPalette.secondary
        scopeLabel.maximumNumberOfLines = 0
        scopeLabel.lineBreakMode = .byWordWrapping
        scopeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scopeLabel.translatesAutoresizingMaskIntoConstraints = false
        scopeLabel.isHidden = true

        coverageNoteLabel.font = InsightType.system(11, .regular)
        coverageNoteLabel.textColor = InsightPalette.tertiary
        coverageNoteLabel.maximumNumberOfLines = 0
        coverageNoteLabel.lineBreakMode = .byWordWrapping
        coverageNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageNoteLabel.translatesAutoresizingMaskIntoConstraints = false

        scopeBox.orientation = .vertical
        scopeBox.alignment = .leading
        scopeBox.spacing = 3
        scopeBox.translatesAutoresizingMaskIntoConstraints = false
        scopeBox.addArrangedSubview(scopeLabel)
        scopeBox.addArrangedSubview(coverageNoteLabel)
        scopeLabel.widthAnchor.constraint(equalTo: scopeBox.widthAnchor).isActive = true
        coverageNoteLabel.widthAnchor.constraint(equalTo: scopeBox.widthAnchor).isActive = true

        // Reused SongDetailView for exact songs.json records.
        songDetailView.translatesAutoresizingMaskIntoConstraints = false
        songDetailView.showsOpenHistoryAction = false
        songDetailView.covers = covers
        songDetailView.isHidden = true
        let monthsHeight = songDetailView.monthsScroll.heightAnchor.constraint(equalToConstant: 0)
        songMonthsHeightConstraint = monthsHeight
        monthsHeight.isActive = true

        // Flat two-column editorial layout for Song Detail pages.
        buildSongPageLayout()

        sectionsStack.orientation = .vertical
        sectionsStack.alignment = .leading
        sectionsStack.spacing = 12
        sectionsStack.translatesAutoresizingMaskIntoConstraints = false

        // KPI strip: four equal-width metric cards
        kpiRow.orientation = .horizontal
        kpiRow.alignment = .top
        kpiRow.distribution = .fillEqually
        kpiRow.spacing = 12
        kpiRow.translatesAutoresizingMaskIntoConstraints = false
        kpiRow.isHidden = true

        for view in [songPageLayout, heroCard, kpiRow, notesLabel, scopeBox, sectionsStack] {
            contentStack.addArrangedSubview(view)
        }
        NSLayoutConstraint.activate([
            songPageLayout.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            heroCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            kpiRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            notesLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            scopeBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            sectionsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor)
        ])

        let topInset = contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20)
        let bottomInset = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -28)
        let leadingInset = contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28)
        let trailingInset = contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28)
        contentTopConstraint = topInset
        contentBottomConstraint = bottomInset
        contentLeadingConstraint = leadingInset
        contentTrailingConstraint = trailingInset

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

            topInset,
            bottomInset,
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            leadingInset,
            trailingInset,
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1120)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
        contentFillConstraint = fill
        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
        applySidebarMode()
    }

    // MARK: Public display API

    func show(
        index: MusicDetailIndex,
        route: MusicRoute,
        scope: MusicDetailScope = .allTime,
        originScope: MusicDetailScope = .allTime,
        store: DashboardStore? = nil,
        canGoBack: Bool
    ) {
        self.index = index
        self.activeScope = scope
        self.originScope = originScope
        let dates = [index.dashboardEndDateISO, index.songsThroughISO, index.daysThroughISO].compactMap { $0 }
        var scopeText: String
        if scope.isAllTime {
            scopeText = "All Time"
            if let last = dates.max() {
                scopeText += " · Through " + dateText(last)
                if let songDate = index.songsThroughISO, songDate < last {
                    scopeText += " · Song plays through " + dateText(songDate)
                }
            }
        } else {
            scopeText = scope.label
            if !scope.supportsMonthlySongCounts {
                scopeText += " · Observed day detail"
            }
        }
        scopeLabel.stringValue = scopeText
        scopeLabel.toolTip = [scope.label, index.scopeLabel, MusicDetailIndex.scopeNote].joined(separator: " · ")
        scopeLabel.setAccessibilityHelp(scopeLabel.toolTip)
        scopeLabel.isHidden = false
        coverageNoteLabel.isHidden = true
        updateScopeBar(activeScope: scope, originScope: originScope)
        display(page: index.page(for: route, scope: scope, store: store), route: route, canGoBack: canGoBack)
    }

    func updateScopeBar(activeScope: MusicDetailScope, originScope: MusicDetailScope) {
        self.activeScope = activeScope
        self.originScope = originScope
        let showBar = !activeScope.isAllTime
        for (bar, label, button) in [
            (songScopeBar, songScopeLabel, songExploreButton),
            (headerScopeBar, headerScopeLabel, headerExploreButton)
        ] {
            bar.isHidden = !showBar
            button.isHidden = true
            guard showBar else { continue }
            label.stringValue = "Showing \(activeScope.label)"
        }
    }

    private func buildScopeBar(_ bar: NSView, label: NSTextField, button: HomeLinkButton, identifier: String) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        label.font = FontSupport.system(size: 11.5, weight: .medium)
        label.textColor = Theme.textTertiary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.font = FontSupport.system(size: 11.5, weight: .semibold)
        button.contentTintColor = Theme.raspberryDeep
        button.focusRingType = .exterior
        button.target = self
        button.action = #selector(exploreMorePressed)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        bar.addSubview(label)
        bar.addSubview(button)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8),
            button.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
    }

    @objc private func exploreMorePressed() {
        onExploreMore?()
    }

    @objc private func returnToScopePressed() {
        onReturnToScope?()
    }

    /// Immediately renders a lightweight placeholder view when the sidebar opens
    /// before `MusicDetailIndex` finishes loading off the main actor.
    func showOptimisticPreview(route: MusicRoute, scope: MusicDetailScope, covers: CoverLibrary?) {
        self.covers = covers
        self.activeScope = scope
        self.originScope = scope
        resetContent()
        updateScopeBar(activeScope: scope, originScope: scope)

        switch route {
        case .song(let id, let title, let artist):
            heroCard.isHidden = true
            kpiRow.isHidden = true
            notesLabel.isHidden = true
            scopeBox.isHidden = true
            sectionsStack.isHidden = true
            songPageLayout.isHidden = false
            songBackButton.isHidden = isSidebarMode ? !canPop : !canGoBack
            songDetailView.isHidden = true
            songDayOnlyHero.isHidden = false
            let displayTitle = title ?? "Song"
            let displayArtist = artist ?? ""
            songDayOnlyTitle.stringValue = displayTitle
            songDayOnlyArtistButton.isHidden = true
            songDayOnlyArtistLabel.stringValue = displayArtist
            songDayOnlyArtistLabel.isHidden = displayArtist.isEmpty
            songDayOnlyStats.stringValue = "Loading details…"
            songDayOnlyCover.display(using: covers, id: id, title: title, artist: artist)
            songOpenSongsButton.title = "View in Songs"
            songOpenSongsButton.target = self
            songOpenSongsButton.action = #selector(openSongsPreviewPressed)
            pendingPreviewSongsAction = MusicSongsAction(songID: id, query: title)
            appendFullWidth(songOpenSongsButton, to: songInspectorStack)

        case .artist(let name):
            setEyebrow("Artists")
            titleLabel.stringValue = name
            subtitleLabel.stringValue = "Loading details…"
            cover.cornerStyle = .circular
            cover.display(using: covers, artist: name)
            scopeBox.isHidden = true

        case .album(let title, let artist, _):
            setEyebrow("Albums")
            titleLabel.stringValue = title
            subtitleLabel.stringValue = [artist, "Loading details…"].compactMap { $0 }.joined(separator: " · ")
            cover.cornerStyle = .rounded(radius: 10)
            cover.display(using: covers, artist: artist, album: title)
            scopeBox.isHidden = true
        }
        needsLayout = true
    }

    private var pendingPreviewSongsAction: MusicSongsAction?

    @objc private func openSongsPreviewPressed() {
        guard let action = pendingPreviewSongsAction else { return }
        onOpenSongs?(action)
    }

    func show(page: MusicDetailPage, route: MusicRoute? = nil, canGoBack: Bool) {
        display(page: page, route: route, canGoBack: canGoBack)
    }

    func display(page: MusicDetailPage, route: MusicRoute?, canGoBack: Bool) {
        self.currentPage = page
        self.currentRoute = route
        self.canGoBack = canGoBack
        backButton.isHidden = !canGoBack
        resetContent()
        render(page)
        needsLayout = true
    }

    private func buildSongPageLayout() {
        songPageLayout.translatesAutoresizingMaskIntoConstraints = false
        songPageLayout.isHidden = true

        // Minimal top bar: ‹ Back left, Open in Songs right.
        songBackButton.isBordered = false
        songBackButton.font = FontSupport.system(size: 12.5, weight: .medium)
        songBackButton.contentTintColor = Theme.raspberryDeep
        songBackButton.imagePosition = .imageLeading
        songBackButton.imageHugsTitle = true
        songBackButton.focusRingType = .exterior
        if let chevron = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold)) {
            chevron.isTemplate = true
            songBackButton.image = chevron
        }
        songBackButton.target = self
        songBackButton.action = #selector(backPressed)
        songBackButton.identifier = NSUserInterfaceItemIdentifier("music-detail-back-song")
        songBackButton.setAccessibilityLabel("Back")
        songBackButton.translatesAutoresizingMaskIntoConstraints = false

        songOpenSongsButton.isBordered = false
        songOpenSongsButton.wantsLayer = true
        songOpenSongsButton.layer?.cornerRadius = 8
        songOpenSongsButton.layer?.cornerCurve = .continuous
        songOpenSongsButton.setLayerBackground(Theme.raspberryTint)
        songOpenSongsButton.layer?.borderWidth = 0.75
        songOpenSongsButton.setLayerBorder(Theme.raspberryBorder)
        songOpenSongsButton.font = FontSupport.system(size: 12.5, weight: .semibold)
        songOpenSongsButton.contentTintColor = Theme.raspberryDeep
        songOpenSongsButton.focusRingType = .exterior
        songOpenSongsButton.identifier = NSUserInterfaceItemIdentifier("music-detail-open-songs-song")
        songOpenSongsButton.translatesAutoresizingMaskIntoConstraints = false
        songOpenSongsButton.heightAnchor.constraint(equalToConstant: 34).isActive = true

        configureCloseButton(songCloseButton, identifier: "music-detail-close-song")

        let songLeadingActions = NSStackView(views: [songBackButton])
        songLeadingActions.orientation = .horizontal
        songLeadingActions.alignment = .centerY
        songLeadingActions.spacing = 12
        songLeadingActions.detachesHiddenViews = true
        songLeadingActions.translatesAutoresizingMaskIntoConstraints = false

        songTopBar.translatesAutoresizingMaskIntoConstraints = false
        songTopBar.addSubview(songLeadingActions)
        songTopBar.addSubview(songCloseButton)
        NSLayoutConstraint.activate([
            songTopBar.heightAnchor.constraint(equalToConstant: 24),
            songLeadingActions.leadingAnchor.constraint(equalTo: songTopBar.leadingAnchor),
            songLeadingActions.centerYAnchor.constraint(equalTo: songTopBar.centerYAnchor),
            songLeadingActions.trailingAnchor.constraint(lessThanOrEqualTo: songCloseButton.leadingAnchor, constant: -8),
            songCloseButton.trailingAnchor.constraint(equalTo: songTopBar.trailingAnchor),
            songCloseButton.centerYAnchor.constraint(equalTo: songTopBar.centerYAnchor)
        ])

        // Day-only hero header (matches SongDetailView flat editorial geometry).
        songDayOnlyHero.translatesAutoresizingMaskIntoConstraints = false
        songDayOnlyHero.isHidden = true
        songDayOnlyCover.translatesAutoresizingMaskIntoConstraints = false
        songDayOnlyCover.setAccessibilityElement(true)

        songDayOnlyTitle.font = FontSupport.system(size: 24, weight: .bold)
        songDayOnlyTitle.textColor = Theme.textPrimary
        songDayOnlyTitle.maximumNumberOfLines = 3
        songDayOnlyTitle.lineBreakMode = .byWordWrapping
        songDayOnlyTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        songDayOnlyTitle.translatesAutoresizingMaskIntoConstraints = false

        songDayOnlyArtistButton.isBordered = false
        songDayOnlyArtistButton.alignment = .left
        songDayOnlyArtistButton.font = FontSupport.system(size: 14, weight: .medium)
        songDayOnlyArtistButton.contentTintColor = Theme.raspberryDeep
        songDayOnlyArtistButton.focusRingType = .exterior
        songDayOnlyArtistButton.isHidden = true
        songDayOnlyArtistButton.translatesAutoresizingMaskIntoConstraints = false

        songDayOnlyArtistLabel.font = FontSupport.system(size: 14, weight: .medium)
        songDayOnlyArtistLabel.textColor = Theme.textSecondary
        songDayOnlyArtistLabel.lineBreakMode = .byTruncatingTail
        songDayOnlyArtistLabel.translatesAutoresizingMaskIntoConstraints = false

        songDayOnlyStats.font = FontSupport.monospacedDigit(size: 13, weight: .medium)
        songDayOnlyStats.textColor = Theme.textSecondary
        songDayOnlyStats.lineBreakMode = .byTruncatingTail
        songDayOnlyStats.translatesAutoresizingMaskIntoConstraints = false

        let dayOnlyTextStack = NSStackView(views: [songDayOnlyTitle, songDayOnlyArtistButton, songDayOnlyArtistLabel, songDayOnlyStats])
        dayOnlyTextStack.orientation = .vertical
        dayOnlyTextStack.alignment = .leading
        dayOnlyTextStack.spacing = 4
        dayOnlyTextStack.translatesAutoresizingMaskIntoConstraints = false
        songDayOnlyHero.addSubview(songDayOnlyCover)
        songDayOnlyHero.addSubview(dayOnlyTextStack)
        let dayOnlyCoverSize = songDayOnlyCover.widthAnchor.constraint(equalToConstant: 88)
        songDayOnlyCoverSizeConstraint = dayOnlyCoverSize
        NSLayoutConstraint.activate([
            songDayOnlyCover.leadingAnchor.constraint(equalTo: songDayOnlyHero.leadingAnchor),
            songDayOnlyCover.topAnchor.constraint(equalTo: songDayOnlyHero.topAnchor),
            dayOnlyCoverSize,
            songDayOnlyCover.heightAnchor.constraint(equalTo: songDayOnlyCover.widthAnchor),
            songDayOnlyHero.heightAnchor.constraint(greaterThanOrEqualTo: songDayOnlyCover.heightAnchor),

            dayOnlyTextStack.leadingAnchor.constraint(equalTo: songDayOnlyCover.trailingAnchor, constant: 16),
            dayOnlyTextStack.trailingAnchor.constraint(equalTo: songDayOnlyHero.trailingAnchor),
            dayOnlyTextStack.centerYAnchor.constraint(equalTo: songDayOnlyCover.centerYAnchor),
            songDayOnlyTitle.widthAnchor.constraint(equalTo: dayOnlyTextStack.widthAnchor)
        ])

        songNotesLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        songNotesLabel.textColor = Theme.textTertiary
        songNotesLabel.maximumNumberOfLines = 0
        songNotesLabel.lineBreakMode = .byWordWrapping
        songNotesLabel.isHidden = true
        songNotesLabel.translatesAutoresizingMaskIntoConstraints = false

        songMainStack.orientation = .vertical
        songMainStack.alignment = .leading
        songMainStack.spacing = 14
        songMainStack.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(songDetailView, to: songMainStack)
        appendFullWidth(songDayOnlyHero, to: songMainStack)
        appendFullWidth(songNotesLabel, to: songMainStack)

        songInspectorStack.orientation = .vertical
        songInspectorStack.alignment = .leading
        songInspectorStack.spacing = 18
        songInspectorStack.translatesAutoresizingMaskIntoConstraints = false

        songCoverageLabel.font = FontSupport.system(size: 11, weight: .regular)
        songCoverageLabel.textColor = Theme.textTertiary
        songCoverageLabel.maximumNumberOfLines = 0
        songCoverageLabel.lineBreakMode = .byWordWrapping
        songCoverageLabel.translatesAutoresizingMaskIntoConstraints = false

        songColumnsView.configure(main: songMainStack, inspector: songInspectorStack)
        songColumnsView.translatesAutoresizingMaskIntoConstraints = false

        buildScopeBar(songScopeBar, label: songScopeLabel, button: songExploreButton, identifier: "music-detail-explore-more-song")

        songPageLayout.addSubview(songTopBar)
        songPageLayout.addSubview(songScopeBar)
        songPageLayout.addSubview(songColumnsView)
        NSLayoutConstraint.activate([
            songTopBar.leadingAnchor.constraint(equalTo: songPageLayout.leadingAnchor),
            songTopBar.trailingAnchor.constraint(equalTo: songPageLayout.trailingAnchor),
            songTopBar.topAnchor.constraint(equalTo: songPageLayout.topAnchor),

            songScopeBar.leadingAnchor.constraint(equalTo: songPageLayout.leadingAnchor),
            songScopeBar.trailingAnchor.constraint(equalTo: songPageLayout.trailingAnchor),
            songScopeBar.topAnchor.constraint(equalTo: songTopBar.bottomAnchor, constant: 6),

            songColumnsView.leadingAnchor.constraint(equalTo: songPageLayout.leadingAnchor),
            songColumnsView.trailingAnchor.constraint(equalTo: songPageLayout.trailingAnchor),
            songColumnsView.topAnchor.constraint(equalTo: songScopeBar.bottomAnchor, constant: 14),
            songColumnsView.bottomAnchor.constraint(equalTo: songPageLayout.bottomAnchor)
        ])
    }

    func resetContent() {
        for view in actionRow.arrangedSubviews {
            actionRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in sectionsStack.arrangedSubviews {
            sectionsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in heroPillsStack.arrangedSubviews {
            heroPillsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in kpiRow.arrangedSubviews {
            kpiRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in songInspectorStack.arrangedSubviews {
            songInspectorStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        songCalendarView = nil
        songPageLayout.isHidden = true
        songDayOnlyHero.isHidden = true
        songNotesLabel.stringValue = ""
        songNotesLabel.isHidden = true
        heroCard.isHidden = false
        scopeBox.isHidden = false
        sectionsStack.isHidden = false
        actionRow.isHidden = true
        heroPillsStack.isHidden = true
        kpiRow.isHidden = true
        navigationButtons.removeAll()
        candidateButtons.removeAll()
        actionButtons.removeAll()
        identityRow.isHidden = false
        cover.isHidden = false
        cover.cornerStyle = .rounded(radius: 10)
        cover.display(using: nil)
        cover.monogram = ""
        cover.toolTip = nil
        cover.accessibilityText = nil
        songDetailView.isHidden = true
        songDetailView.isFlatEditorial = false
        songDetailView.expandsPatternsByDefault = false
        songDetailView.hidesPatternsSection = false
        songDetailView.hidesSingleMonthSummary = false
        songDetailView.onOpenArtist = nil
        songMonthsHeightConstraint?.constant = 0
        songDetailView.update(song: nil)
        notesLabel.stringValue = ""
        notesLabel.isHidden = true
        titleLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        eyebrowLabel.stringValue = ""
    }

    // MARK: Rendering

    func render(_ page: MusicDetailPage) {
        switch page {
        case .artist(let artist):
            renderArtist(artist)
        case .album(let album):
            renderAlbum(album)
        case .song(let song):
            renderSong(song)
        case .songChoices(let title, let artist, let candidates):
            renderSongChoices(title: title, artist: artist, candidates: candidates)
        case .albumChoices(let title, let candidates):
            renderAlbumChoices(title: title, candidates: candidates)
        case .unavailable(let unavailable):
            renderUnavailable(unavailable)
        }
    }

    func setEyebrow(_ text: String) {
        let attributed = NSMutableAttributedString()
        let parts = text.components(separatedBy: " › ")
        for (idx, part) in parts.enumerated() {
            let isLast = idx == parts.count - 1
            attributed.append(NSAttributedString(string: part, attributes: [
                .font: InsightType.system(12.5, isLast ? .semibold : .medium),
                .foregroundColor: isLast ? InsightPalette.graphite : InsightPalette.violetDeep
            ]))
            if !isLast {
                attributed.append(NSAttributedString(string: "  ›  ", attributes: [
                    .font: InsightType.system(12.5, .regular),
                    .foregroundColor: InsightPalette.tertiary
                ]))
            }
        }
        eyebrowLabel.attributedStringValue = attributed
    }

    func setNotes(_ notes: [String]) {
        let unique = notes.filter { !$0.isEmpty }
        guard !unique.isEmpty else {
            notesLabel.stringValue = ""
            notesLabel.isHidden = true
            return
        }
        notesLabel.stringValue = unique.joined(separator: "\n")
        notesLabel.toolTip = notesLabel.stringValue
        notesLabel.isHidden = false
    }

    func makeNavigationButton(
        title: String,
        accessibilityLabel: String,
        toolTip: String? = nil,
        route: MusicRoute,
        identifier: String? = nil
    ) -> MusicLinkButton {
        let button = MusicLinkButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip ?? title,
            identifier: identifier
        )
        button.route = route
        button.onClick = { [weak self] in
            self?.onNavigate?(route)
        }
        navigationButtons.append(button)
        return button
    }

    func makeActionButton(
        title: String,
        accessibilityLabel: String,
        toolTip: String? = nil,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) -> MusicLinkButton {
        let button = MusicLinkButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip ?? title,
            identifier: identifier,
            color: InsightPalette.violetDeep,
            fontSize: 12.5,
            weight: .semibold
        )
        button.onClick = action
        actionButtons.append(button)
        return button
    }

    // MARK: Components

    func stateLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(12, .regular)
        label.textColor = InsightPalette.secondary
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func stateTitleLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = InsightType.system(13, .medium)
        label.textColor = InsightPalette.secondary
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func metaLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(11, .regular)
        label.textColor = InsightPalette.tertiary
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func metricRow(_ title: String, _ value: String) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(11.5, .regular)
        titleLabel.textColor = InsightPalette.secondary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = InsightType.digits(12, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.toolTip = value
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [titleLabel, valueLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    func linkRow(button: MusicLinkButton, meta: NSTextField) -> NSStackView {
        linkRow(titleView: button, meta: meta)
    }

    func linkRow(titleView: NSView, meta: NSTextField) -> NSStackView {
        let row = NSStackView(views: [titleView, meta])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 2
        row.translatesAutoresizingMaskIntoConstraints = false
        titleView.translatesAutoresizingMaskIntoConstraints = false
        meta.translatesAutoresizingMaskIntoConstraints = false
        titleView.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        meta.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        return row
    }

    func appendFullWidth(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Bento components

    func addPill(_ text: String, emphasized: Bool = false) {
        let badge = makePillBadge(text, emphasized: emphasized)
        heroPillsStack.addArrangedSubview(badge)
        heroPillsStack.isHidden = false
    }

    func makePillBadge(_ text: String, emphasized: Bool = false) -> InsightBadgeLabel {
        let badge = InsightBadgeLabel(
            text: text,
            textColor: emphasized ? InsightPalette.violetDeep : InsightPalette.secondary,
            background: emphasized ? InsightPalette.violetSoft : InsightPalette.surfaceMuted,
            border: emphasized ? InsightPalette.violetBorder : InsightPalette.borderSubtle,
            font: InsightType.system(10.5, .semibold),
            horizontalInset: 9,
            verticalInset: 4
        )
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.refreshAppearance()
        return badge
    }

    func setKPIs(_ cards: [NSView]) {
        for view in kpiRow.arrangedSubviews {
            kpiRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !cards.isEmpty else {
            kpiRow.isHidden = true
            return
        }
        if isSidebarMode && cards.count > 2 {
            kpiRow.orientation = .vertical
            kpiRow.alignment = .leading
            kpiRow.distribution = .fill
            kpiRow.spacing = 10
            var index = 0
            while index < cards.count {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .top
                row.distribution = .fillEqually
                row.spacing = 10
                row.translatesAutoresizingMaskIntoConstraints = false
                for card in cards[index..<min(index + 2, cards.count)] {
                    card.translatesAutoresizingMaskIntoConstraints = false
                    row.addArrangedSubview(card)
                }
                kpiRow.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: kpiRow.widthAnchor).isActive = true
                index += 2
            }
        } else {
            kpiRow.orientation = .horizontal
            kpiRow.alignment = .top
            kpiRow.distribution = .fillEqually
            kpiRow.spacing = 12
            for card in cards {
                card.translatesAutoresizingMaskIntoConstraints = false
                kpiRow.addArrangedSubview(card)
            }
        }
        kpiRow.isHidden = false
    }

    func makeKPICard(title: String, value: String, detail: String, toolTip: String? = nil) -> NSView {
        let surface = InsightSurfaceView()
        surface.cornerRadius = 12
        surface.fillColor = InsightPalette.surface
        surface.borderColor = InsightPalette.borderSubtle
        surface.borderWidth = 1
        surface.shadowOpacity = 0
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel("\(title): \(value). \(detail)")

        let titleLabel = NSTextField(labelWithString: title.uppercased())
        titleLabel.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = InsightType.digits(20, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.maximumNumberOfLines = 1
        valueLabel.setContentCompressionResistancePriority(.init(700), for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = InsightType.system(11, .regular)
        detailLabel.textColor = InsightPalette.tertiary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, valueLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            surface.heightAnchor.constraint(equalToConstant: 92),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: surface.bottomAnchor, constant: -12),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            valueLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        if let toolTip {
            surface.toolTip = toolTip
            titleLabel.toolTip = toolTip
        }
        return surface
    }

    func makeShareBar(fraction: Double, color: NSColor = InsightPalette.violet) -> BentoShareBarView {
        let bar = BentoShareBarView(fraction: fraction, fillColor: color)
        bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return bar
    }

    func makeShareBarLine(
        fraction: Double,
        label: String,
        color: NSColor = InsightPalette.violet,
        toolTip: String? = nil
    ) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let bar = makeShareBar(fraction: fraction, color: color)
        let percent = NSTextField(labelWithString: label)
        percent.font = InsightType.digits(10.5, .semibold)
        percent.textColor = InsightPalette.violetDeep
        percent.alignment = .right
        percent.lineBreakMode = .byTruncatingTail
        percent.setContentHuggingPriority(.required, for: .horizontal)
        percent.setContentCompressionResistancePriority(.required, for: .horizontal)
        percent.translatesAutoresizingMaskIntoConstraints = false
        if let toolTip {
            container.toolTip = toolTip
            bar.toolTip = toolTip
            percent.toolTip = toolTip
        }
        container.addSubview(bar)
        container.addSubview(percent)
        let minBar = bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
        minBar.priority = .init(750)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 18),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            minBar,
            percent.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 8),
            percent.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            percent.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    func makeShareBarMetricRow(
        title: String,
        value: String,
        fraction: Double,
        color: NSColor = InsightPalette.violet
    ) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(metricRow(title, value), to: stack)
        let line = makeShareBarLine(
            fraction: fraction,
            label: FormatSupport.formatWholePercent(fraction),
            color: color,
            toolTip: "\(title): \(FormatSupport.formatWholePercent(fraction)) share"
        )
        appendFullWidth(line, to: stack)
        return stack
    }

    func makeTrackColumnHeader() -> NSView {
        let title = NSTextField(labelWithString: "TRACK")
        title.attributedStringValue = NSAttributedString(string: "TRACK", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        title.translatesAutoresizingMaskIntoConstraints = false
        let rate = NSTextField(labelWithString: "SKIP RATE")
        rate.attributedStringValue = NSAttributedString(string: "SKIP RATE", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        rate.alignment = .right
        rate.setContentHuggingPriority(.required, for: .horizontal)
        rate.setContentCompressionResistancePriority(.required, for: .horizontal)
        rate.translatesAutoresizingMaskIntoConstraints = false
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let row = NSStackView(views: [spacer, title, rate])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        rate.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return row
    }

    func trackSkipRate(plays: MusicCounterCoverage, skips: MusicCounterCoverage) -> String {
        guard plays.state != .unavailable,
              skips.state != .unavailable,
              let playCount = plays.value,
              let skipCount = skips.value,
              playCount > 0 else { return "—" }
        return String(format: "%.1f%%", Double(skipCount) / Double(playCount) * 100)
    }

    func makeRankedRow(
        rank: Int,
        titleView: NSView,
        meta: NSTextField,
        artwork: RankedRowArtwork? = nil,
        shareFraction: Double? = nil,
        shareText: String? = nil,
        color: NSColor = InsightPalette.violet,
        shareToolTip: String? = nil,
        trailingValue: String? = nil,
        trailingWidth: CGFloat = 72
    ) -> NSView {
        let rankLabel = NSTextField(labelWithString: "\(rank)")
        rankLabel.font = InsightType.digits(10.5, .semibold)
        rankLabel.textColor = InsightPalette.tertiary
        rankLabel.alignment = .right
        rankLabel.translatesAutoresizingMaskIntoConstraints = false
        rankLabel.setContentHuggingPriority(.required, for: .horizontal)
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 3
        body.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(titleView, to: body)
        appendFullWidth(meta, to: body)
        if let shareFraction {
            body.setCustomSpacing(5, after: meta)
            let line = makeShareBarLine(
                fraction: shareFraction,
                label: shareText ?? FormatSupport.formatWholePercent(shareFraction),
                color: color,
                toolTip: shareToolTip
            )
            appendFullWidth(line, to: body)
        }

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(rankLabel)
        rankLabel.widthAnchor.constraint(equalToConstant: 22).isActive = true

        var bodyInset: CGFloat = 30
        if let artwork {
            let thumb = AlbumArtView(cornerStyle: .rounded(radius: 5))
            thumb.translatesAutoresizingMaskIntoConstraints = false
            thumb.display(using: covers, id: artwork.id, title: artwork.title, artist: artwork.artist, album: artwork.album)
            if let name = artwork.title ?? artwork.album ?? artwork.artist, !name.isEmpty {
                thumb.toolTip = "Artwork for \(name)"
                thumb.accessibilityText = "Artwork for \(name)"
            }
            NSLayoutConstraint.activate([
                thumb.widthAnchor.constraint(equalToConstant: 28),
                thumb.heightAnchor.constraint(equalToConstant: 28)
            ])
            row.addArrangedSubview(thumb)
            bodyInset += 36
        }
        row.addArrangedSubview(body)

        if let trailingValue {
            let trailingLabel = NSTextField(labelWithString: trailingValue)
            trailingLabel.font = InsightType.digits(11.5, .semibold)
            trailingLabel.textColor = InsightPalette.graphite
            trailingLabel.alignment = .right
            trailingLabel.lineBreakMode = .byTruncatingTail
            trailingLabel.toolTip = "Skip rate · skips ÷ plays"
            trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
            trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            trailingLabel.translatesAutoresizingMaskIntoConstraints = false
            trailingLabel.widthAnchor.constraint(equalToConstant: trailingWidth).isActive = true
            row.addArrangedSubview(trailingLabel)
            bodyInset += trailingWidth + 8
        }
        body.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -bodyInset).isActive = true
        return row
    }

    func makeBentoCard(title: String, source: String? = nil, body: [NSView]) -> NSView {
        let surface = InsightSurfaceView()
        surface.cornerRadius = 14
        surface.fillColor = InsightPalette.surface
        surface.borderColor = InsightPalette.borderSubtle
        surface.borderWidth = 1
        surface.shadowOpacity = 0
        surface.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: title.uppercased())
        caption.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.toolTip = nil
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel(title)
        if let source, !source.isEmpty {
            caption.setAccessibilityHelp("Source: \(source)")
            surface.setAccessibilityHelp("Source: \(source)")
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(caption, to: stack)
        stack.setCustomSpacing(10, after: caption)
        for view in body {
            appendFullWidth(view, to: stack)
        }
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -14)
        ])
        return surface
    }

    // MARK: Formatting helpers

    func dateText(_ iso: String) -> String {
        if let civil = CivilDate.parseISO(iso) {
            return civil.monthDayYear
        }
        return iso
    }

    func counterText(_ coverage: MusicCounterCoverage, noun: String) -> String {
        let value = coverage.value ?? 0
        let label = value == 1 ? noun : noun + "s"
        switch coverage.state {
        case .unavailable:
            return "\(noun)s not covered"
        case .complete:
            return "\(FormatSupport.groupedInteger(value)) \(label)"
        case .partial:
            return "\(FormatSupport.groupedInteger(value)) \(label) (\(coverage.matchedRows) of \(coverage.totalRows) rows matched)"
        }
    }

    func kpiCounter(
        _ coverage: MusicCounterCoverage,
        noun: String
    ) -> (value: String, detail: String, help: String) {
        let help = counterText(coverage, noun: noun)
        switch coverage.state {
        case .unavailable:
            return ("—", "not covered", help)
        case .complete:
            return (FormatSupport.groupedInteger(coverage.value ?? 0), "daily history", help)
        case .partial:
            return (
                FormatSupport.groupedInteger(coverage.value ?? 0),
                "partial · \(coverage.matchedRows) of \(coverage.totalRows) rows",
                help
            )
        }
    }

    // MARK: Appearance and keyboard

    func refreshAppearance() {
        setLayerBackground(Theme.canvas)
        songDetailView.refreshAppearance()
        refreshBentoAppearance(in: contentStack)
        needsDisplay = true
    }

    func refreshBentoAppearance(in view: NSView) {
        if let surface = view as? InsightSurfaceView {
            surface.refreshAppearance()
        }
        if let badge = view as? InsightBadgeLabel {
            badge.refreshAppearance()
        }
        if let bar = view as? BentoShareBarView {
            bar.refreshAppearance()
        }
        if let wash = view as? HeroAmbientWashView {
            wash.refreshAppearance()
        }
        for subview in view.subviews {
            refreshBentoAppearance(in: subview)
        }
    }

    override var acceptsFirstResponder: Bool { true }

    private func configureCloseButton(_ button: HomeLinkButton, identifier: String) {
        button.title = ""
        button.isBordered = false
        button.contentTintColor = Theme.textSecondary
        button.focusRingType = .exterior
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityLabel("Close")
        if let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) {
            image.isTemplate = true
            button.image = image
        }
        button.target = self
        button.action = #selector(closePressed)
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    private func applySidebarMode() {
        let hInset: CGFloat = isSidebarMode ? 18 : 28
        contentTopConstraint?.constant = isSidebarMode ? 14 : 20
        contentBottomConstraint?.constant = isSidebarMode ? -20 : -28
        contentLeadingConstraint?.constant = hInset
        contentTrailingConstraint?.constant = -hInset
        contentFillConstraint?.constant = -(hInset * 2)
        headerCloseButton.isHidden = !isSidebarMode
        songCloseButton.isHidden = !isSidebarMode
        songColumnsView.forceStacked = isSidebarMode
        songDetailView.isCompactEditorial = isSidebarMode
        songDayOnlyCoverSizeConstraint?.constant = isSidebarMode ? 72 : 88
        songDayOnlyTitle.font = FontSupport.system(size: isSidebarMode ? 20 : 24, weight: .bold)
    }

    @objc func closePressed() {
        if let onClose {
            onClose()
        } else {
            _ = performBack()
        }
    }

    @objc func backPressed() {
        _ = performBack()
    }

    @discardableResult
    func performBack() -> Bool {
        guard canGoBack else { return false }
        onBack?()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, performBack() { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.keyCode == 123, performBack() { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "[",
           performBack() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !performBack() {
            super.cancelOperation(sender)
        }
    }
}

/// Responsive two-column editorial container for Song Detail:
/// wide (>= 860 pt) places the flexible main column beside a 292 pt inspector;
/// narrow (< 860 pt) stacks the inspector cleanly below with a horizontal hairline.
final class SongPageColumnsView: NSView {
    private var mainView: NSView?
    private var inspectorView: NSView?
    private let stackDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private var wideConstraints: [NSLayoutConstraint] = []
    private var stackedConstraints: [NSLayoutConstraint] = []
    private var isStacked = false
    var forceStacked = false {
        didSet {
            guard oldValue != forceStacked else { return }
            updateStacking(forWidth: bounds.width)
        }
    }
    static let stackThreshold: CGFloat = 860
    static let inspectorWidth: CGFloat = 292
    static let columnGutter: CGFloat = 32

    func configure(main: NSView, inspector: NSView) {
        self.mainView = main
        self.inspectorView = inspector
        stackDivider.isHidden = true
        addSubview(main)
        addSubview(stackDivider)
        addSubview(inspector)

        wideConstraints = [
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
            main.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            inspector.leadingAnchor.constraint(equalTo: main.trailingAnchor, constant: Self.columnGutter),
            inspector.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspector.topAnchor.constraint(equalTo: topAnchor),
            inspector.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            inspector.widthAnchor.constraint(equalToConstant: Self.inspectorWidth)
        ]

        stackedConstraints = [
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),

            stackDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackDivider.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 20),

            inspector.leadingAnchor.constraint(equalTo: leadingAnchor),
            inspector.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspector.topAnchor.constraint(equalTo: stackDivider.bottomAnchor, constant: 18),
            inspector.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]

        isStacked = forceStacked
        stackDivider.isHidden = !isStacked
        NSLayoutConstraint.activate(isStacked ? stackedConstraints : wideConstraints)
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        updateStacking(forWidth: bounds.width)
    }

    private func updateStacking(forWidth width: CGFloat) {
        let shouldStack = forceStacked || (width > 0 && width < Self.stackThreshold)
        guard shouldStack != isStacked else { return }
        isStacked = shouldStack
        stackDivider.isHidden = !shouldStack
        NSLayoutConstraint.deactivate(shouldStack ? wideConstraints : stackedConstraints)
        NSLayoutConstraint.activate(shouldStack ? stackedConstraints : wideConstraints)
    }
}
