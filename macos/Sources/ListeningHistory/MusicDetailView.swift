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
private final class BentoShareBarView: NSView {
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
private final class HeroAmbientWashView: NSView {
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

private struct RankedRowArtwork {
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
    let sectionsStack = NSStackView()
    private let heroCard = InsightSurfaceView()
    private let heroWash = HeroAmbientWashView(cornerRadius: 15)
    private let heroPillsStack = NSStackView()
    private let kpiRow = NSStackView()

    var onBack: (() -> Void)?
    var onNavigate: ((MusicRoute) -> Void)?
    var onOpenSongs: ((MusicSongsAction) -> Void)?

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
    private(set) var candidateButtons: [MusicLinkButton] = []
    private(set) var actionButtons: [MusicLinkButton] = []

    private let sourcePath: String?
    private var behaviorExternallyProvided = false
    private var behaviorWasSet = false
    private var behaviorFileStamp: MusicDetailFileStamp?
    private var behaviorLoadGeneration = 0
    private var behaviorArchive: SongBehaviorArchive?
    private var behaviorLoadState: SongBehaviorLoadResult = .missing
    private var behaviorLoadTask: Task<Void, Never>?
    private var songMonthsHeightConstraint: NSLayoutConstraint?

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
        if case .song(let page) = currentPage, page.record != nil {
            return songDetailView.titleLabel.stringValue
        }
        return titleLabel.stringValue
    }

    // MARK: Build

    private func buildContent() {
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

        let topRow = NSStackView(views: [backButton, eyebrowLabel])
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

        for view in [heroCard, kpiRow, songDetailView, notesLabel, scopeBox, sectionsStack] {
            contentStack.addArrangedSubview(view)
        }
        NSLayoutConstraint.activate([
            heroCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            kpiRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            songDetailView.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            notesLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            scopeBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            sectionsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor)
        ])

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

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -28),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 980)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
    }

    // MARK: Public display API

    func show(index: MusicDetailIndex, route: MusicRoute, canGoBack: Bool) {
        self.index = index
        scopeLabel.stringValue = index.scopeLabel
        scopeLabel.isHidden = false
        coverageNoteLabel.stringValue = MusicDetailIndex.scopeNote
        display(page: index.page(for: route), route: route, canGoBack: canGoBack)
    }

    func show(page: MusicDetailPage, route: MusicRoute? = nil, canGoBack: Bool) {
        display(page: page, route: route, canGoBack: canGoBack)
    }

    private func display(page: MusicDetailPage, route: MusicRoute?, canGoBack: Bool) {
        self.currentPage = page
        self.currentRoute = route
        self.canGoBack = canGoBack
        backButton.isHidden = !canGoBack
        resetContent()
        render(page)
        needsLayout = true
    }

    private func resetContent() {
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
        songMonthsHeightConstraint?.constant = 0
        songDetailView.update(song: nil)
        notesLabel.stringValue = ""
        notesLabel.isHidden = true
        titleLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        eyebrowLabel.stringValue = ""
    }

    // MARK: Rendering

    private func render(_ page: MusicDetailPage) {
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

    private func setEyebrow(_ text: String) {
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

    private func setNotes(_ notes: [String]) {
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

    private func makeNavigationButton(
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

    private func makeActionButton(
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

    // MARK: Artist page

    private func renderArtist(_ page: MusicArtistPage) {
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

    private func renderAlbum(_ page: MusicAlbumPage) {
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

    private func renderSong(_ page: MusicSongPage) {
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

    private func updateSongMonthsHeight(for record: SongRecord) {
        let rows = record.months.count
        guard rows > 0 else {
            songMonthsHeightConstraint?.constant = 0
            return
        }
        let table = songDetailView.monthsTable
        let spacing = table.intercellSpacing.height
        songMonthsHeightConstraint?.constant = CGFloat(rows) * table.rowHeight + CGFloat(max(0, rows - 1)) * spacing
    }

    private func ensureBehaviorLoaded() {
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
    private func showBehaviorLoadingPlaceholder(for record: SongRecord) {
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

    private func applyBehaviorLoadResult(_ result: SongBehaviorLoadResult) {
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

    private func renderSongChoices(title: String, artist: String?, candidates: [MusicSongCandidate]) {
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

    private func renderAlbumChoices(title: String, candidates: [MusicAlbumCandidate]) {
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

    private func renderUnavailable(_ page: MusicUnavailablePage) {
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

    // MARK: Components

    private func stateLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(12, .regular)
        label.textColor = InsightPalette.secondary
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func stateTitleLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = InsightType.system(13, .medium)
        label.textColor = InsightPalette.secondary
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func metaLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(11, .regular)
        label.textColor = InsightPalette.tertiary
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func metricRow(_ title: String, _ value: String) -> NSView {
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

    private func linkRow(button: MusicLinkButton, meta: NSTextField) -> NSStackView {
        linkRow(titleView: button, meta: meta)
    }

    private func linkRow(titleView: NSView, meta: NSTextField) -> NSStackView {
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

    private func appendFullWidth(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: Bento components

    private func addPill(_ text: String, emphasized: Bool = false) {
        let badge = makePillBadge(text, emphasized: emphasized)
        heroPillsStack.addArrangedSubview(badge)
        heroPillsStack.isHidden = false
    }

    private func makePillBadge(_ text: String, emphasized: Bool = false) -> InsightBadgeLabel {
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

    private func setKPIs(_ cards: [NSView]) {
        for view in kpiRow.arrangedSubviews {
            kpiRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for card in cards {
            card.translatesAutoresizingMaskIntoConstraints = false
            kpiRow.addArrangedSubview(card)
        }
        kpiRow.isHidden = cards.isEmpty
    }

    private func makeKPICard(title: String, value: String, detail: String, toolTip: String? = nil) -> NSView {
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

    private func makeShareBar(fraction: Double, color: NSColor = InsightPalette.violet) -> BentoShareBarView {
        let bar = BentoShareBarView(fraction: fraction, fillColor: color)
        bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return bar
    }

    private func makeShareBarLine(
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

    private func makeShareBarMetricRow(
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

    private func makeTrackColumnHeader() -> NSView {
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

    private func trackSkipRate(plays: MusicCounterCoverage, skips: MusicCounterCoverage) -> String {
        guard plays.state != .unavailable,
              skips.state != .unavailable,
              let playCount = plays.value,
              let skipCount = skips.value,
              playCount > 0 else { return "—" }
        return String(format: "%.1f%%", Double(skipCount) / Double(playCount) * 100)
    }

    private func makeRankedRow(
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

    private func makeBentoCard(title: String, source: String? = nil, body: [NSView]) -> NSView {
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

    private func dateText(_ iso: String) -> String {
        if let civil = CivilDate.parseISO(iso) {
            return civil.monthDayYear
        }
        return iso
    }

    private func counterText(_ coverage: MusicCounterCoverage, noun: String) -> String {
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

    private func kpiCounter(
        _ coverage: MusicCounterCoverage,
        noun: String
    ) -> (value: String, detail: String, help: String) {
        let help = counterText(coverage, noun: noun)
        switch coverage.state {
        case .unavailable:
            return ("—", "not covered", help)
        case .complete:
            return (FormatSupport.groupedInteger(coverage.value ?? 0), "days.json", help)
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
        setLayerBackground(InsightPalette.ivory)
        songDetailView.refreshAppearance()
        refreshBentoAppearance(in: contentStack)
        needsDisplay = true
    }

    private func refreshBentoAppearance(in view: NSView) {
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

    @objc private func backPressed() {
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
