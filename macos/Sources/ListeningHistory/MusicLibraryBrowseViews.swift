import AppKit

// MARK: - Browse entry models

/// One artist row for `ArtistsBrowseView`. Values come from `MusicDetailIndex`
/// sources without being added together: credited playtime from Play Activity,
/// play/song counts from `songs.json` and observed album count from `days.json`.
/// Optional fields mean "not covered by the available source", never zero.
struct MusicArtistBrowseEntry: Equatable, Sendable {
    let name: String
    let creditedMilliseconds: Int64?
    let playCount: Int?
    let songCount: Int?
    let albumCount: Int?

    init(
        name: String,
        creditedMilliseconds: Int64? = nil,
        playCount: Int? = nil,
        songCount: Int? = nil,
        albumCount: Int? = nil
    ) {
        self.name = name
        self.creditedMilliseconds = creditedMilliseconds
        self.playCount = playCount
        self.songCount = songCount
        self.albumCount = albumCount
    }

    var route: MusicRoute { .artist(name: name) }
}

/// One observed album row for `AlbumsBrowseView`. Albums stay grouped by album
/// title and credited artist exactly as observed in `days.json`; editions and
/// uncredited albums are never merged.
struct MusicAlbumBrowseEntry: Equatable, Sendable {
    let title: String
    let artist: String?
    let observedMilliseconds: Int64
    let trackCount: Int
    let observedDayCount: Int?
    let representativeSongID: String?
    let representativeSongTitle: String?

    init(
        title: String,
        artist: String?,
        observedMilliseconds: Int64,
        trackCount: Int,
        observedDayCount: Int? = nil,
        representativeSongID: String? = nil,
        representativeSongTitle: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.observedMilliseconds = observedMilliseconds
        self.trackCount = trackCount
        self.observedDayCount = observedDayCount
        self.representativeSongID = representativeSongID
        self.representativeSongTitle = representativeSongTitle
    }

    var route: MusicRoute {
        MusicRoute.creditedAlbum(title: title, artist: artist)
            ?? .album(title: title, artist: artist, artistIsKnown: true)
    }

    var creditedArtistText: String {
        artist ?? "Artist not credited"
    }
}

enum ArtistBrowseSort: Int, CaseIterable, Sendable {
    case playtime
    case plays
    case name

    var title: String {
        switch self {
        case .playtime: return "Playtime"
        case .plays: return "Plays"
        case .name: return "Name"
        }
    }
}

enum AlbumBrowseSort: Int, CaseIterable, Sendable {
    case playtime
    case tracks
    case title

    var title: String {
        switch self {
        case .playtime: return "Playtime"
        case .tracks: return "Tracks"
        case .title: return "Title"
        }
    }
}

// MARK: - Shared formatting

private enum MusicBrowseFormat {
    static func count(_ value: Int, singular: String, plural: String? = nil) -> String {
        let noun = value == 1 ? singular : (plural ?? singular + "s")
        return "\(FormatSupport.groupedInteger(value)) \(noun)"
    }

    static func normalized(_ value: String) -> String {
        MusicIdentity.normalized(value) ?? value.lowercased()
    }

    static func nameOrder(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalized(lhs)
        let right = normalized(rhs)
        if left != right { return left < right }
        return lhs < rhs
    }
}

// MARK: - Browse header (title, count, search, sort)

private final class MusicBrowseHeaderView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let searchField = NSSearchField()
    let sortPopUp = NSPopUpButton(frame: .zero, pullsDown: false)

    var onSearchChange: ((String) -> Void)?
    var onSortChange: ((Int) -> Void)?

    init(
        title: String,
        searchPlaceholder: String,
        searchAccessibilityLabel: String,
        searchToolTip: String,
        sortTitles: [String],
        sortAccessibilityLabel: String,
        sortToolTip: String
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let slug = title.lowercased()

        titleLabel.stringValue = title
        titleLabel.font = InsightType.system(24, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        countLabel.font = InsightType.system(12, .medium)
        countLabel.textColor = InsightPalette.secondary
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.maximumNumberOfLines = 1
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.init(700), for: .horizontal)

        searchField.placeholderString = searchPlaceholder
        searchField.controlSize = .regular
        searchField.font = InsightType.system(12.5, .regular)
        searchField.textColor = InsightPalette.graphite
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.toolTip = searchToolTip
        searchField.setAccessibilityLabel(searchAccessibilityLabel)
        searchField.setAccessibilityHelp(searchToolTip)
        searchField.identifier = NSUserInterfaceItemIdentifier("\(slug)-browse-search")
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let sortCaption = NSTextField(labelWithString: "Sort")
        sortCaption.font = InsightType.system(11.5, .medium)
        sortCaption.textColor = InsightPalette.tertiary
        sortCaption.setContentHuggingPriority(.required, for: .horizontal)
        sortCaption.setContentCompressionResistancePriority(.required, for: .horizontal)

        sortPopUp.addItems(withTitles: sortTitles)
        sortPopUp.controlSize = .regular
        sortPopUp.font = InsightType.system(12.5, .medium)
        sortPopUp.target = self
        sortPopUp.action = #selector(sortChanged(_:))
        sortPopUp.toolTip = sortToolTip
        sortPopUp.setAccessibilityLabel(sortAccessibilityLabel)
        sortPopUp.setAccessibilityHelp(sortToolTip)
        sortPopUp.identifier = NSUserInterfaceItemIdentifier("\(slug)-browse-sort")
        sortPopUp.setContentHuggingPriority(.required, for: .horizontal)
        sortPopUp.translatesAutoresizingMaskIntoConstraints = false
        sortPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let topRow = NSStackView(views: [titleLabel, countLabel, spacer, sortCaption, sortPopUp])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8
        topRow.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topRow)
        addSubview(searchField)

        let preferredSearchWidth = searchField.widthAnchor.constraint(equalToConstant: 280)
        preferredSearchWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: topAnchor),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor),

            searchField.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 28),
            searchField.bottomAnchor.constraint(equalTo: bottomAnchor),
            preferredSearchWidth
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCountText(_ text: String, toolTip: String? = nil) {
        countLabel.stringValue = text
        countLabel.toolTip = nil
    }

    func refreshAppearance() {
        titleLabel.textColor = InsightPalette.graphite
        countLabel.textColor = InsightPalette.secondary
        searchField.textColor = InsightPalette.graphite
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        onSearchChange?(sender.stringValue)
    }

    @objc private func sortChanged(_ sender: NSPopUpButton) {
        onSortChange?(sender.indexOfSelectedItem)
    }
}

// MARK: - Shared row card

private final class MusicBrowseRowView: NSView {
    private let cover: AlbumArtView
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let metricLabel = NSTextField(labelWithString: "")
    private let onClick: () -> Void
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        cornerStyle: AlbumArtView.CornerStyle,
        coverSize: CGFloat,
        rowHeight: CGFloat,
        onClick: @escaping () -> Void
    ) {
        cover = AlbumArtView(cornerStyle: cornerStyle)
        self.onClick = onClick
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.masksToBounds = false
        focusRingType = .exterior

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens the detail page")

        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(false)

        titleLabel.font = InsightType.system(13.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setAccessibilityElement(false)

        subtitleLabel.font = InsightType.system(11.5, .regular)
        subtitleLabel.textColor = InsightPalette.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.setAccessibilityElement(false)

        metricLabel.font = InsightType.digits(12.5, .medium)
        metricLabel.textColor = InsightPalette.violetDeep
        metricLabel.alignment = .right
        metricLabel.lineBreakMode = .byTruncatingTail
        metricLabel.maximumNumberOfLines = 1
        metricLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricLabel.setContentHuggingPriority(.required, for: .horizontal)
        metricLabel.translatesAutoresizingMaskIntoConstraints = false
        metricLabel.setAccessibilityElement(false)

        for view in [cover, titleLabel, subtitleLabel, metricLabel] as [NSView] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: rowHeight),

            cover.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.widthAnchor.constraint(equalToConstant: coverSize),
            cover.heightAnchor.constraint(equalToConstant: coverSize),

            titleLabel.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricLabel.leadingAnchor, constant: -12),
            titleLabel.bottomAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricLabel.leadingAnchor, constant: -12),
            subtitleLabel.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),

            metricLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            metricLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            metricLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])

        applySurface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        covers: CoverLibrary?,
        coverID: String? = nil,
        coverTitle: String?,
        coverArtist: String?,
        coverAlbum: String?,
        coverAccessibility: String,
        title: String,
        subtitle: String,
        metric: String,
        accessibilityLabel: String,
        help: String
    ) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        metricLabel.stringValue = metric
        cover.accessibilityText = coverAccessibility
        cover.display(
            using: covers,
            id: coverID,
            title: coverTitle,
            artist: coverArtist,
            album: coverAlbum
        )
        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityHelp(help)
        toolTip = nil
    }

    func refreshAppearance() {
        titleLabel.textColor = InsightPalette.graphite
        subtitleLabel.textColor = InsightPalette.secondary
        metricLabel.textColor = InsightPalette.violetDeep
        applySurface()
    }

    private func applySurface() {
        let fill = isHovered ? InsightPalette.surfaceHover : InsightPalette.surface
        let border = isHovered ? InsightPalette.violetBorder : InsightPalette.borderSubtle
        layer?.backgroundColor = resolvedCGColor(fill)
        layer?.borderColor = resolvedCGColor(border)
    }

    private func activate() {
        onClick()
    }

    override func mouseDown(with event: NSEvent) {
        _ = window?.makeFirstResponder(self)
        activate()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76:
            activate()
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        activate()
        return true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applySurface()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applySurface()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Artists browser

/// First-class, searchable and sortable artist browser over `MusicDetailIndex`.
///
/// `configure(index:)` reads the index's `artistBrowseEntries` inventory without
/// this view guessing at private fields or merging source totals.
final class ArtistsBrowseView: NSView {
    var onOpenArtist: ((MusicRoute) -> Void)?
    var covers: CoverLibrary? {
        didSet {
            guard oldValue !== covers else { return }
            rebuildRows()
        }
    }

    private(set) var index: MusicDetailIndex?
    private(set) var inventorySupplied = false
    private(set) var allArtists: [MusicArtistBrowseEntry] = []
    private(set) var displayedArtists: [MusicArtistBrowseEntry] = []
    private(set) var searchQuery = ""
    private(set) var sort: ArtistBrowseSort = .playtime
    private(set) var emptyStateTitle: String?
    private(set) var emptyStateMessage: String?

    private let header: MusicBrowseHeaderView
    private let coverageLabel = NSTextField(wrappingLabelWithString: "")
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private let contentStack = NSStackView()
    private let rowsStack = NSStackView()
    private let emptyCard = InsightSurfaceView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptyMessageLabel = NSTextField(wrappingLabelWithString: "")
    private let showMoreButton = InsightActionButton(title: "Show more", style: .quiet)
    private var rowViews: [MusicBrowseRowView] = []
    private static let pageSize = 100
    private var displayLimit = ArtistsBrowseView.pageSize

    override init(frame frameRect: NSRect) {
        header = MusicBrowseHeaderView(
            title: "Artists",
            searchPlaceholder: "Search artists",
            searchAccessibilityLabel: "Search artists",
            searchToolTip: "Filter artists by name",
            sortTitles: ArtistBrowseSort.allCases.map(\.title),
            sortAccessibilityLabel: "Sort artists",
            sortToolTip: "Sort artists by credited playtime, song plays or name"
        )
        super.init(frame: frameRect)
        buildContent()
        header.onSearchChange = { [weak self] query in
            self?.setSearchQuery(query)
        }
        header.onSortChange = { [weak self] itemIndex in
            guard let selected = ArtistBrowseSort(rawValue: itemIndex) else { return }
            self?.setSort(selected)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Public API

    func configure(index: MusicDetailIndex) {
        configure(index: index, artists: index.artistBrowseEntries, inventorySupplied: true)
    }

    func configure(index: MusicDetailIndex, artists: [MusicArtistBrowseEntry]) {
        configure(index: index, artists: artists, inventorySupplied: true)
    }

    func setSearchQuery(_ query: String) {
        if header.searchField.stringValue != query {
            header.searchField.stringValue = query
        }
        guard query != searchQuery else { return }
        searchQuery = query
        displayLimit = Self.pageSize
        applyFilterAndSort()
    }

    func setSort(_ sort: ArtistBrowseSort) {
        if header.sortPopUp.indexOfSelectedItem != sort.rawValue {
            header.sortPopUp.selectItem(at: sort.rawValue)
        }
        guard sort != self.sort else { return }
        self.sort = sort
        displayLimit = Self.pageSize
        applyFilterAndSort()
    }

    func refreshAppearance() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        header.refreshAppearance()
        coverageLabel.textColor = InsightPalette.tertiary
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyMessageLabel.textColor = InsightPalette.secondary
        emptyCard.refreshAppearance()
        for row in rowViews {
            row.refreshAppearance()
        }
    }

    // MARK: Build

    private func buildContent() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        identifier = NSUserInterfaceItemIdentifier("music-artists-browse")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Artists browser")

        coverageLabel.font = InsightType.system(11.5, .regular)
        coverageLabel.textColor = InsightPalette.tertiary
        coverageLabel.maximumNumberOfLines = 0
        coverageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageLabel.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.isHidden = true

        configureEmptyCard()

        contentStack.addArrangedSubview(rowsStack)
        contentStack.addArrangedSubview(showMoreButton)
        contentStack.addArrangedSubview(emptyCard)
        rowsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        emptyCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        showMoreButton.isHidden = true
        showMoreButton.target = self
        showMoreButton.action = #selector(showMoreClicked)

        addSubview(header)
        addSubview(coverageLabel)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            coverageLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            coverageLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            coverageLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: coverageLabel.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -20)
        ])

        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
    }

    private func configureEmptyCard() {
        emptyCard.isHidden = true
        emptyCard.cornerRadius = 14
        emptyCard.fillColor = InsightPalette.surface
        emptyCard.borderColor = InsightPalette.borderSubtle
        emptyCard.borderWidth = 1
        emptyCard.shadowOpacity = 0
        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.setAccessibilityRole(.group)

        emptyTitleLabel.font = InsightType.system(14, .semibold)
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyTitleLabel.lineBreakMode = .byTruncatingTail
        emptyTitleLabel.maximumNumberOfLines = 1
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyMessageLabel.font = InsightType.system(12.5, .regular)
        emptyMessageLabel.textColor = InsightPalette.secondary
        emptyMessageLabel.maximumNumberOfLines = 0
        emptyMessageLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyCard.addSubview(emptyTitleLabel)
        emptyCard.addSubview(emptyMessageLabel)
        NSLayoutConstraint.activate([
            emptyTitleLabel.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 16),
            emptyTitleLabel.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 18),
            emptyTitleLabel.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -18),

            emptyMessageLabel.topAnchor.constraint(equalTo: emptyTitleLabel.bottomAnchor, constant: 4),
            emptyMessageLabel.leadingAnchor.constraint(equalTo: emptyTitleLabel.leadingAnchor),
            emptyMessageLabel.trailingAnchor.constraint(equalTo: emptyTitleLabel.trailingAnchor),
            emptyMessageLabel.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -16)
        ])
    }

    // MARK: Configuration and filtering

    private func configure(
        index: MusicDetailIndex,
        artists: [MusicArtistBrowseEntry],
        inventorySupplied: Bool
    ) {
        self.index = index
        self.inventorySupplied = inventorySupplied
        self.allArtists = artists
        updateCoverage()
        applyFilterAndSort()
    }

    private func updateCoverage() {
        guard index != nil else {
            coverageLabel.stringValue = ""
            coverageLabel.toolTip = nil
            return
        }
        coverageLabel.stringValue = "All-history artists from your recorded listening."
        coverageLabel.toolTip = nil
    }

    private func applyFilterAndSort() {
        let normalizedQuery = MusicIdentity.normalized(searchQuery)
        if let normalizedQuery, !normalizedQuery.isEmpty {
            displayedArtists = allArtists.filter { entry in
                guard let name = MusicIdentity.normalized(entry.name) else { return false }
                return name.contains(normalizedQuery)
            }
        } else {
            displayedArtists = allArtists
        }
        displayedArtists.sort(by: artistOrder)
        rebuildRows()
        updateHeaderCount()
        updateEmptyState()
    }

    private func artistOrder(_ lhs: MusicArtistBrowseEntry, _ rhs: MusicArtistBrowseEntry) -> Bool {
        switch sort {
        case .name:
            return MusicBrowseFormat.nameOrder(lhs.name, rhs.name)
        case .playtime:
            let left = lhs.creditedMilliseconds ?? Int64.min
            let right = rhs.creditedMilliseconds ?? Int64.min
            if left != right { return left > right }
        case .plays:
            let left = lhs.playCount ?? Int.min
            let right = rhs.playCount ?? Int.min
            if left != right { return left > right }
            let leftTime = lhs.creditedMilliseconds ?? Int64.min
            let rightTime = rhs.creditedMilliseconds ?? Int64.min
            if leftTime != rightTime { return leftTime > rightTime }
        }
        let leftName = MusicBrowseFormat.normalized(lhs.name)
        let rightName = MusicBrowseFormat.normalized(rhs.name)
        if leftName != rightName { return leftName < rightName }
        return lhs.name < rhs.name
    }

    private func rebuildRows() {
        for row in rowViews {
            rowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rowViews.removeAll()

        for entry in displayedArtists.prefix(displayLimit) {
            let row = MusicBrowseRowView(cornerStyle: .circular, coverSize: 44, rowHeight: 64) { [weak self] in
                self?.onOpenArtist?(entry.route)
            }
            let subtitle = Self.subtitle(for: entry)
            let metric = Self.metricText(for: entry, sort: sort)
            row.configure(
                covers: covers,
                coverTitle: nil,
                coverArtist: entry.name,
                coverAlbum: nil,
                coverAccessibility: "Artist cover or placeholder for \(entry.name)",
                title: entry.name,
                subtitle: subtitle,
                metric: metric,
                accessibilityLabel: "Artist \(entry.name), \(subtitle), \(metric)",
                help: "Open artist page for \(entry.name)"
            )
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            rowViews.append(row)
        }
        rowsStack.isHidden = displayedArtists.isEmpty
        let remaining = displayedArtists.count - rowViews.count
        if remaining > 0 {
            let nextBatch = min(Self.pageSize, remaining)
            showMoreButton.title = "Show \(nextBatch) more (\(FormatSupport.groupedInteger(remaining)) remaining)"
            showMoreButton.isHidden = false
        } else {
            showMoreButton.isHidden = true
        }
    }

    @objc private func showMoreClicked() {
        displayLimit += Self.pageSize
        rebuildRows()
    }

    private func updateHeaderCount() {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inventorySupplied {
            header.setCountText(
                "Artist inventory unavailable",
                toolTip: "MusicDetailIndex does not expose its artist inventory yet, so no artists can be listed."
            )
        } else if allArtists.isEmpty {
            header.setCountText("0 artists", toolTip: index?.scopeLabel ?? "")
        } else if !trimmedQuery.isEmpty {
            header.setCountText(
                "\(FormatSupport.groupedInteger(displayedArtists.count)) of \(MusicBrowseFormat.count(allArtists.count, singular: "artist"))",
                toolTip: "Artists matching \"\(trimmedQuery)\""
            )
        } else {
            header.setCountText(
                "\(MusicBrowseFormat.count(allArtists.count, singular: "artist")) · all-history",
                toolTip: index?.scopeLabel ?? ""
            )
        }
    }

    private func updateEmptyState() {
        guard displayedArtists.isEmpty else {
            emptyStateTitle = nil
            emptyStateMessage = nil
            emptyCard.isHidden = true
            return
        }

        let title: String
        let message: String
        if !inventorySupplied {
            title = "Artist inventory unavailable"
            message = "This MusicDetailIndex snapshot does not expose its artist list to the browse view yet, so no artists are listed."
        } else if allArtists.isEmpty {
            if let index,
               index.dashboardStatus != .available,
               index.songsStatus != .available,
               index.daysStatus != .available {
                title = "Artist browsing unavailable"
                message = "dashboard.json, songs.json and days.json could not be read, so there are no recorded artists to list."
            } else {
                title = "No artists recorded"
                message = "No credited artists appear in the available dashboard.json, songs.json or days.json sources."
            }
        } else {
            let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            title = "No artists match \"\(query)\""
            message = "Try a different name, or clear the search to see all \(MusicBrowseFormat.count(allArtists.count, singular: "artist"))."
        }

        emptyStateTitle = title
        emptyStateMessage = message
        emptyTitleLabel.stringValue = title
        emptyMessageLabel.stringValue = message
        emptyCard.setAccessibilityLabel("\(title). \(message)")
        emptyCard.isHidden = false
    }

    // MARK: Row text

    private static func subtitle(for entry: MusicArtistBrowseEntry) -> String {
        var parts: [String] = []
        if let milliseconds = entry.creditedMilliseconds {
            parts.append("\(FormatSupport.formatDuration(milliseconds: milliseconds)) credited")
        } else {
            parts.append("No credited Play Activity time")
        }
        if let songCount = entry.songCount {
            parts.append(MusicBrowseFormat.count(songCount, singular: "song"))
        }
        if let albumCount = entry.albumCount {
            parts.append(MusicBrowseFormat.count(albumCount, singular: "album"))
        }
        return parts.joined(separator: " · ")
    }

    private static func metricText(for entry: MusicArtistBrowseEntry, sort: ArtistBrowseSort) -> String {
        switch sort {
        case .plays:
            guard let plays = entry.playCount else { return "—" }
            return "\(FormatSupport.groupedInteger(plays)) \(plays == 1 ? "play" : "plays")"
        case .playtime, .name:
            guard let milliseconds = entry.creditedMilliseconds else { return "—" }
            return FormatSupport.formatDuration(milliseconds: milliseconds)
        }
    }
}

// MARK: - Albums browser

/// First-class, searchable and sortable album browser over `MusicDetailIndex`.
///
/// `configure(index:)` reads the index's `albumBrowseEntries` inventory. Albums
/// are always rendered as distinct observed title + credited artist groups;
/// nothing is merged.
final class AlbumsBrowseView: NSView {
    var onOpenAlbum: ((MusicRoute) -> Void)?
    var covers: CoverLibrary? {
        didSet {
            guard oldValue !== covers else { return }
            rebuildRows()
        }
    }

    private(set) var index: MusicDetailIndex?
    private(set) var inventorySupplied = false
    private(set) var allAlbums: [MusicAlbumBrowseEntry] = []
    private(set) var displayedAlbums: [MusicAlbumBrowseEntry] = []
    private(set) var searchQuery = ""
    private(set) var sort: AlbumBrowseSort = .playtime
    private(set) var emptyStateTitle: String?
    private(set) var emptyStateMessage: String?

    private let header: MusicBrowseHeaderView
    private let coverageLabel = NSTextField(wrappingLabelWithString: "")
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private let contentStack = NSStackView()
    private let rowsStack = NSStackView()
    private let emptyCard = InsightSurfaceView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptyMessageLabel = NSTextField(wrappingLabelWithString: "")
    private let showMoreButton = InsightActionButton(title: "Show more", style: .quiet)
    private var rowViews: [MusicBrowseRowView] = []
    private static let pageSize = 100
    private var displayLimit = AlbumsBrowseView.pageSize

    override init(frame frameRect: NSRect) {
        header = MusicBrowseHeaderView(
            title: "Albums",
            searchPlaceholder: "Search albums or artists",
            searchAccessibilityLabel: "Search albums or artists",
            searchToolTip: "Filter observed albums by title or credited artist",
            sortTitles: AlbumBrowseSort.allCases.map(\.title),
            sortAccessibilityLabel: "Sort albums",
            sortToolTip: "Sort observed albums by playtime, track count or title"
        )
        super.init(frame: frameRect)
        buildContent()
        header.onSearchChange = { [weak self] query in
            self?.setSearchQuery(query)
        }
        header.onSortChange = { [weak self] itemIndex in
            guard let selected = AlbumBrowseSort(rawValue: itemIndex) else { return }
            self?.setSort(selected)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Public API

    func configure(index: MusicDetailIndex) {
        configure(index: index, albums: index.albumBrowseEntries, inventorySupplied: true)
    }

    func configure(index: MusicDetailIndex, albums: [MusicAlbumBrowseEntry]) {
        configure(index: index, albums: albums, inventorySupplied: true)
    }

    func setSearchQuery(_ query: String) {
        if header.searchField.stringValue != query {
            header.searchField.stringValue = query
        }
        guard query != searchQuery else { return }
        searchQuery = query
        displayLimit = Self.pageSize
        applyFilterAndSort()
    }

    func setSort(_ sort: AlbumBrowseSort) {
        if header.sortPopUp.indexOfSelectedItem != sort.rawValue {
            header.sortPopUp.selectItem(at: sort.rawValue)
        }
        guard sort != self.sort else { return }
        self.sort = sort
        displayLimit = Self.pageSize
        applyFilterAndSort()
    }

    func refreshAppearance() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        header.refreshAppearance()
        coverageLabel.textColor = InsightPalette.tertiary
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyMessageLabel.textColor = InsightPalette.secondary
        emptyCard.refreshAppearance()
        for row in rowViews {
            row.refreshAppearance()
        }
    }

    // MARK: Build

    private func buildContent() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        identifier = NSUserInterfaceItemIdentifier("music-albums-browse")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Albums browser")

        coverageLabel.font = InsightType.system(11.5, .regular)
        coverageLabel.textColor = InsightPalette.tertiary
        coverageLabel.maximumNumberOfLines = 0
        coverageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageLabel.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.isHidden = true

        configureEmptyCard()

        contentStack.addArrangedSubview(rowsStack)
        contentStack.addArrangedSubview(showMoreButton)
        contentStack.addArrangedSubview(emptyCard)
        rowsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        emptyCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        showMoreButton.isHidden = true
        showMoreButton.target = self
        showMoreButton.action = #selector(showMoreClicked)

        addSubview(header)
        addSubview(coverageLabel)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            coverageLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            coverageLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            coverageLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: coverageLabel.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -20)
        ])

        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
    }

    private func configureEmptyCard() {
        emptyCard.isHidden = true
        emptyCard.cornerRadius = 14
        emptyCard.fillColor = InsightPalette.surface
        emptyCard.borderColor = InsightPalette.borderSubtle
        emptyCard.borderWidth = 1
        emptyCard.shadowOpacity = 0
        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.setAccessibilityRole(.group)

        emptyTitleLabel.font = InsightType.system(14, .semibold)
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyTitleLabel.lineBreakMode = .byTruncatingTail
        emptyTitleLabel.maximumNumberOfLines = 1
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyMessageLabel.font = InsightType.system(12.5, .regular)
        emptyMessageLabel.textColor = InsightPalette.secondary
        emptyMessageLabel.maximumNumberOfLines = 0
        emptyMessageLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyCard.addSubview(emptyTitleLabel)
        emptyCard.addSubview(emptyMessageLabel)
        NSLayoutConstraint.activate([
            emptyTitleLabel.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 16),
            emptyTitleLabel.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 18),
            emptyTitleLabel.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -18),

            emptyMessageLabel.topAnchor.constraint(equalTo: emptyTitleLabel.bottomAnchor, constant: 4),
            emptyMessageLabel.leadingAnchor.constraint(equalTo: emptyTitleLabel.leadingAnchor),
            emptyMessageLabel.trailingAnchor.constraint(equalTo: emptyTitleLabel.trailingAnchor),
            emptyMessageLabel.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -16)
        ])
    }

    // MARK: Configuration and filtering

    private func configure(
        index: MusicDetailIndex,
        albums: [MusicAlbumBrowseEntry],
        inventorySupplied: Bool
    ) {
        self.index = index
        self.inventorySupplied = inventorySupplied
        self.allAlbums = albums
        updateCoverage()
        applyFilterAndSort()
    }

    private func updateCoverage() {
        guard let index else {
            coverageLabel.stringValue = ""
            coverageLabel.toolTip = nil
            return
        }
        if index.daysStatus == .available {
            coverageLabel.stringValue = "All-history albums grouped by title and credited artist."
        } else {
            coverageLabel.stringValue = "Album browsing requires day detail beside dashboard.json."
        }
        coverageLabel.toolTip = nil
    }

    private func applyFilterAndSort() {
        let normalizedQuery = MusicIdentity.normalized(searchQuery)
        if let normalizedQuery, !normalizedQuery.isEmpty {
            displayedAlbums = allAlbums.filter { entry in
                if let title = MusicIdentity.normalized(entry.title), title.contains(normalizedQuery) {
                    return true
                }
                if let artist = MusicIdentity.normalized(entry.artist), artist.contains(normalizedQuery) {
                    return true
                }
                return false
            }
        } else {
            displayedAlbums = allAlbums
        }
        displayedAlbums.sort(by: albumOrder)
        rebuildRows()
        updateHeaderCount()
        updateEmptyState()
    }

    private func albumOrder(_ lhs: MusicAlbumBrowseEntry, _ rhs: MusicAlbumBrowseEntry) -> Bool {
        switch sort {
        case .playtime:
            if lhs.observedMilliseconds != rhs.observedMilliseconds {
                return lhs.observedMilliseconds > rhs.observedMilliseconds
            }
            return albumTieBreak(lhs, rhs)
        case .tracks:
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
            if lhs.observedMilliseconds != rhs.observedMilliseconds {
                return lhs.observedMilliseconds > rhs.observedMilliseconds
            }
            return albumTieBreak(lhs, rhs)
        case .title:
            return albumTieBreak(lhs, rhs)
        }
    }

    private func albumTieBreak(_ lhs: MusicAlbumBrowseEntry, _ rhs: MusicAlbumBrowseEntry) -> Bool {
        let leftTitle = MusicBrowseFormat.normalized(lhs.title)
        let rightTitle = MusicBrowseFormat.normalized(rhs.title)
        if leftTitle != rightTitle { return leftTitle < rightTitle }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        let leftArtist = MusicBrowseFormat.normalized(lhs.artist ?? "")
        let rightArtist = MusicBrowseFormat.normalized(rhs.artist ?? "")
        if leftArtist != rightArtist { return leftArtist < rightArtist }
        return (lhs.artist ?? "") < (rhs.artist ?? "")
    }

    private func rebuildRows() {
        for row in rowViews {
            rowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rowViews.removeAll()

        for entry in displayedAlbums.prefix(displayLimit) {
            let row = MusicBrowseRowView(cornerStyle: .rounded(radius: 8), coverSize: 48, rowHeight: 68) { [weak self] in
                self?.onOpenAlbum?(entry.route)
            }
            let subtitle = Self.subtitle(for: entry)
            let metric = Self.durationText(for: entry)
            let observed = Self.durationText(for: entry)
            let trackPhrase = MusicBrowseFormat.count(entry.trackCount, singular: "track")
            let artistPhrase = entry.artist.map { "by \($0)" } ?? "with no credited artist"
            row.configure(
                covers: covers,
                coverID: entry.representativeSongID,
                coverTitle: entry.representativeSongTitle,
                coverArtist: entry.artist,
                coverAlbum: entry.title,
                coverAccessibility: "Album cover or placeholder for \(entry.title), \(entry.artist.map { "by \($0)" } ?? "no credited artist")",
                title: entry.title,
                subtitle: subtitle,
                metric: metric,
                accessibilityLabel: "Album \(entry.title) \(artistPhrase), \(observed) observed, \(trackPhrase)",
                help: "Open album page for \(entry.title)"
            )
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            rowViews.append(row)
        }
        rowsStack.isHidden = displayedAlbums.isEmpty
        let remaining = displayedAlbums.count - rowViews.count
        if remaining > 0 {
            let nextBatch = min(Self.pageSize, remaining)
            showMoreButton.title = "Show \(nextBatch) more (\(FormatSupport.groupedInteger(remaining)) remaining)"
            showMoreButton.isHidden = false
        } else {
            showMoreButton.isHidden = true
        }
    }

    @objc private func showMoreClicked() {
        displayLimit += Self.pageSize
        rebuildRows()
    }

    private func updateHeaderCount() {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inventorySupplied {
            header.setCountText(
                "Album inventory unavailable",
                toolTip: "MusicDetailIndex does not expose its observed album inventory yet, so no albums can be listed."
            )
        } else if allAlbums.isEmpty {
            header.setCountText("0 observed albums", toolTip: index?.scopeLabel ?? "")
        } else if !trimmedQuery.isEmpty {
            header.setCountText(
                "\(FormatSupport.groupedInteger(displayedAlbums.count)) of \(MusicBrowseFormat.count(allAlbums.count, singular: "observed album"))",
                toolTip: "Observed albums matching \"\(trimmedQuery)\""
            )
        } else {
            header.setCountText(
                "\(MusicBrowseFormat.count(allAlbums.count, singular: "observed album")) · days.json",
                toolTip: index?.scopeLabel ?? ""
            )
        }
    }

    private func updateEmptyState() {
        guard displayedAlbums.isEmpty else {
            emptyStateTitle = nil
            emptyStateMessage = nil
            emptyCard.isHidden = true
            return
        }

        let title: String
        let message: String
        if let index, index.daysStatus != .available {
            title = "Observed albums unavailable"
            message = "Album browsing is built from observed day-detail rows. \(index.daysStatus.description(for: "days.json"))"
        } else if !inventorySupplied {
            title = "Album inventory unavailable"
            message = "This MusicDetailIndex snapshot does not expose its observed album list to the browse view yet, so no albums are listed."
        } else if allAlbums.isEmpty {
            title = "No observed albums"
            message = "No day-detail rows in days.json include an album title yet. Albums appear only when observed rows carry an album credit."
        } else {
            let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            title = "No albums match \"\(query)\""
            message = "Try a different album title or credited artist, or clear the search to see all \(MusicBrowseFormat.count(allAlbums.count, singular: "observed album"))."
        }

        emptyStateTitle = title
        emptyStateMessage = message
        emptyTitleLabel.stringValue = title
        emptyMessageLabel.stringValue = message
        emptyCard.setAccessibilityLabel("\(title). \(message)")
        emptyCard.isHidden = false
    }

    // MARK: Row text

    private static func durationText(for entry: MusicAlbumBrowseEntry) -> String {
        FormatSupport.formatDuration(milliseconds: entry.observedMilliseconds)
    }

    private static func subtitle(for entry: MusicAlbumBrowseEntry) -> String {
        var parts: [String] = [entry.creditedArtistText]
        parts.append(MusicBrowseFormat.count(entry.trackCount, singular: "track"))
        if let observedDayCount = entry.observedDayCount {
            parts.append(MusicBrowseFormat.count(observedDayCount, singular: "observed day"))
        }
        return parts.joined(separator: " · ")
    }
}
