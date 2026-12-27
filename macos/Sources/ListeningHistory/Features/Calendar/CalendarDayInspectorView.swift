import AppKit

/// Top-edge draggable resize bar for the bottom-docked Day Inspector drawer.
/// Holds the vertical resize cursor cleanly across the entire drag and reports
/// absolute window coordinates so the drawer edge stays pixel-locked to the pointer.
@MainActor
private final class InspectorResizeHandleView: NSView {
    var onDragBegan: ((CGFloat) -> Void)?
    var onDragMovedToWindowPoint: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private let pill = NSView()
    private var isDragging = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 1.5
        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 12),
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.widthAnchor.constraint(equalToConstant: 36),
            pill.heightAnchor.constraint(equalToConstant: 3)
        ])
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isDragging {
            isDragging = false
            NSCursor.pop()
            onDragEnded?()
        }
    }

    func refreshAppearance() {
        let color = (isHovered || isDragging) ? Theme.borderStrong : Theme.borderSubtle
        pill.layer?.backgroundColor = color.cgColor
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        isDragging = true
        NSCursor.resizeUpDown.push()
        refreshAppearance()
        onDragBegan?(local.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        onDragMovedToWindowPoint?(event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        NSCursor.pop()
        refreshAppearance()
        onDragEnded?()
    }
}

/// Docked bottom Day Inspector drawer for `CalendarJournalView`.
/// Displays a draggable resize handle, an interactive 24-hour listening timeline
/// and detected session clusters (with exact Daily Tracks plays/skips from sibling
/// `listening.duckdb` when covered), a quiet-day empty state with active-day jumps,
/// and side-by-side Artists and Tracks lists scoped to the whole day or a clicked hour/session.
@MainActor
final class CalendarDayInspectorView: NSView {
    static let defaultHeight: CGFloat = 304
    static let minHeight: CGFloat = 200
    static let timelineBandHeight: CGFloat = 106

    enum TrackSortMode: Int, Sendable, Equatable {
        case mostPlayed = 0
        case byTime = 1
    }

    var onClose: (() -> Void)?
    var onStepDay: ((Int) -> Void)?
    var onJumpToDay: ((String) -> Void)?
    var onToggleArtist: ((Int) -> Void)?
    var onOpenDetail: ((MusicRoute) -> Void)?
    var onDragResizeBegan: ((CGFloat) -> Void)?
    var onDragResizeWindowPoint: ((NSPoint) -> Void)?
    var onDragResizeEnded: (() -> Void)?

    /// Optional async seam for custom day detail providers.
    var externalProvider: ((String) async -> DayDetailSummary?)?

    private(set) var summary: DayDetailSummary?
    private(set) var selectedDayISO: String?
    private(set) var timeline: CalendarDayTimeline?
    private(set) var timelineSelection: DayHourlyTimelineView.Selection = .allDay
    private(set) var trackSortMode: TrackSortMode = .mostPlayed
    private(set) var previousActiveDayISO: String?
    private(set) var nextActiveDayISO: String?
    var loadCache: DayDetailLoadCache = .shared

    private var loadTask: Task<Void, Never>?
    private var timelineTask: Task<Void, Never>?
    private var loadGeneration = 0
    struct ArtistLookup {
        private let names: [String]
        private let indices: [String: [Int]]

        init(_ names: [String]) {
            self.names = names
            indices = Dictionary(grouping: names.indices) {
                ListeningDatabase.canonicalArtistKey(names[$0])
            }
        }

        subscript(name: String) -> Int? {
            guard let matches = indices[ListeningDatabase.canonicalArtistKey(name)] else { return nil }
            return matches.first { names[$0] == name } ?? matches.first
        }
    }

    private var artistLookup = ArtistLookup([])

    private let topDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let resizeHandle = InspectorResizeHandleView()
    private let headerDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let timelineDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let columnDivider = HairlineView(axis: .vertical, color: Theme.hairline)

    // Header
    private let dateLabel = NSTextField(labelWithString: "Select a day")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let totalLabel = NSTextField(labelWithString: "—")
    private let sessionSummaryLabel = NSTextField(labelWithString: "")
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()

    // Timeline + Listening Clusters section (auto-hidden when hourly DuckDB data is absent)
    private let timelineSection = NSView()
    private let timelineHeaderLabel = NSTextField(labelWithString: "LISTENING TIMELINE")
    private let timelineHoverLabel = NSTextField(labelWithString: "")
    let hourlyTimelineView = DayHourlyTimelineView()
    private let clusterScrollView = NSScrollView()
    private let clusterStack = NSStackView()
    private var timelineHeightConstraint: NSLayoutConstraint?

    // Lower 2-column body (Artists | Tracks) + Quiet-day empty state overlay
    private let bodyContainer = NSView()
    private let columnsContainer = NSView()
    private let emptyStateContainer = NSView()
    private let emptyTitleLabel = NSTextField(labelWithString: "No listening recorded on this day")
    private let emptyPrevActiveButton = NSButton()
    private let emptyNextActiveButton = NSButton()

    private let statusBanner = NSTextField(wrappingLabelWithString: "")
    private let artistsHeader = NSTextField(labelWithString: "ARTISTS")
    private let artistsScrollView = NSScrollView()
    private let artistsStack = NSStackView()
    private let songsHeader = NSTextField(labelWithString: "TRACKS")
    private let trackSortControl = NSSegmentedControl(labels: ["Top", "By Time"], trackingMode: .selectOne, target: nil, action: nil)
    private let songsScrollView = NSScrollView()
    private let songsStack = NSStackView()
    private let unassignedLabel = NSTextField(wrappingLabelWithString: "")
    private let showAllButton = AccentButton(title: "Show all")

    private var showingAllSongs = false
    private let initialSongCap = 18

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
        timelineTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        setLayerBackground(Theme.sidebar)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Day inspector drawer")

        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.onDragBegan = { [weak self] grabOffsetY in
            self?.onDragResizeBegan?(grabOffsetY)
        }
        resizeHandle.onDragMovedToWindowPoint = { [weak self] windowPoint in
            self?.onDragResizeWindowPoint?(windowPoint)
        }
        resizeHandle.onDragEnded = { [weak self] in
            self?.onDragResizeEnded?()
        }

        // Header controls (all explicitly Auto Layout managed so labels never clip).
        dateLabel.font = FontSupport.system(size: 15, weight: .semibold)
        dateLabel.textColor = Theme.textPrimary
        dateLabel.lineBreakMode = .byTruncatingTail
        dateLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = FontSupport.system(size: 12, weight: .medium)
        subtitleLabel.textColor = Theme.textTertiary
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        totalLabel.font = FontSupport.monospacedDigit(size: 15, weight: .bold)
        totalLabel.textColor = Theme.raspberryDeep
        totalLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        totalLabel.translatesAutoresizingMaskIntoConstraints = false

        sessionSummaryLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        sessionSummaryLabel.textColor = Theme.textSecondary
        sessionSummaryLabel.lineBreakMode = .byTruncatingTail
        sessionSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sessionSummaryLabel.translatesAutoresizingMaskIntoConstraints = false

        for (btn, symbol, label, tooltip, action) in [
            (prevButton, "chevron.left", "Previous day", "Previous day (⌥-click for previous active day)", #selector(prevPressed)),
            (nextButton, "chevron.right", "Next day", "Next day (⌥-click for next active day)", #selector(nextPressed)),
            (closeButton, "xmark", "Close day inspector", "Close day inspector (Esc)", #selector(closePressed))
        ] {
            btn.isBordered = false
            btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            btn.symbolConfiguration = .init(pointSize: 11.5, weight: .semibold)
            btn.contentTintColor = Theme.textSecondary
            btn.toolTip = tooltip
            btn.setAccessibilityLabel(label)
            btn.target = self
            btn.action = action
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 24),
                btn.heightAnchor.constraint(equalToConstant: 24)
            ])
        }

        let headerLeft = NSStackView(views: [dateLabel, subtitleLabel, totalLabel, sessionSummaryLabel])
        headerLeft.orientation = .horizontal
        headerLeft.alignment = .firstBaseline
        headerLeft.spacing = 10
        headerLeft.translatesAutoresizingMaskIntoConstraints = false

        let navStack = NSStackView(views: [prevButton, nextButton, closeButton])
        navStack.orientation = .horizontal
        navStack.alignment = .centerY
        navStack.spacing = 2
        navStack.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerLeft)
        header.addSubview(navStack)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 36),
            headerLeft.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 18),
            headerLeft.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerLeft.trailingAnchor.constraint(lessThanOrEqualTo: navStack.leadingAnchor, constant: -12),
            navStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            navStack.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        // Timeline + cluster chips band.
        timelineSection.translatesAutoresizingMaskIntoConstraints = false
        timelineSection.isHidden = true

        timelineHeaderLabel.font = FontSupport.system(size: 10, weight: .semibold)
        timelineHeaderLabel.textColor = Theme.textTertiary
        timelineHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        timelineHoverLabel.font = FontSupport.monospacedDigit(size: 11, weight: .medium)
        timelineHoverLabel.textColor = Theme.textSecondary
        timelineHoverLabel.alignment = .right
        timelineHoverLabel.lineBreakMode = .byTruncatingTail
        timelineHoverLabel.translatesAutoresizingMaskIntoConstraints = false

        hourlyTimelineView.translatesAutoresizingMaskIntoConstraints = false
        hourlyTimelineView.onSelect = { [weak self] selection in
            self?.selectTimelineScope(selection)
        }
        hourlyTimelineView.onHoverHour = { [weak self] bucket in
            self?.updateTimelineHoverReadout(bucket)
        }

        clusterStack.orientation = .horizontal
        clusterStack.alignment = .centerY
        clusterStack.spacing = 6
        clusterStack.translatesAutoresizingMaskIntoConstraints = false

        let clusterDoc = NSView()
        clusterDoc.translatesAutoresizingMaskIntoConstraints = false
        clusterDoc.addSubview(clusterStack)
        NSLayoutConstraint.activate([
            clusterStack.leadingAnchor.constraint(equalTo: clusterDoc.leadingAnchor),
            clusterStack.trailingAnchor.constraint(equalTo: clusterDoc.trailingAnchor),
            clusterStack.topAnchor.constraint(equalTo: clusterDoc.topAnchor),
            clusterStack.bottomAnchor.constraint(equalTo: clusterDoc.bottomAnchor)
        ])

        clusterScrollView.hasHorizontalScroller = false
        clusterScrollView.hasVerticalScroller = false
        clusterScrollView.drawsBackground = false
        clusterScrollView.borderType = .noBorder
        clusterScrollView.documentView = clusterDoc
        clusterScrollView.translatesAutoresizingMaskIntoConstraints = false

        timelineDivider.translatesAutoresizingMaskIntoConstraints = false
        timelineSection.addSubview(timelineHeaderLabel)
        timelineSection.addSubview(timelineHoverLabel)
        timelineSection.addSubview(hourlyTimelineView)
        timelineSection.addSubview(clusterScrollView)
        timelineSection.addSubview(timelineDivider)

        let tlHeight = timelineSection.heightAnchor.constraint(equalToConstant: 0)
        self.timelineHeightConstraint = tlHeight

        NSLayoutConstraint.activate([
            clusterDoc.heightAnchor.constraint(equalTo: clusterScrollView.heightAnchor),
            tlHeight,
            timelineHeaderLabel.leadingAnchor.constraint(equalTo: timelineSection.leadingAnchor, constant: 18),
            timelineHeaderLabel.topAnchor.constraint(equalTo: timelineSection.topAnchor, constant: 6),

            timelineHoverLabel.trailingAnchor.constraint(equalTo: timelineSection.trailingAnchor, constant: -18),
            timelineHoverLabel.firstBaselineAnchor.constraint(equalTo: timelineHeaderLabel.firstBaselineAnchor),
            timelineHoverLabel.leadingAnchor.constraint(greaterThanOrEqualTo: timelineHeaderLabel.trailingAnchor, constant: 12),

            hourlyTimelineView.leadingAnchor.constraint(equalTo: timelineSection.leadingAnchor, constant: 14),
            hourlyTimelineView.trailingAnchor.constraint(equalTo: timelineSection.trailingAnchor, constant: -14),
            hourlyTimelineView.topAnchor.constraint(equalTo: timelineHeaderLabel.bottomAnchor, constant: 3),
            hourlyTimelineView.heightAnchor.constraint(equalToConstant: 54),

            clusterScrollView.leadingAnchor.constraint(equalTo: timelineSection.leadingAnchor, constant: 18),
            clusterScrollView.trailingAnchor.constraint(equalTo: timelineSection.trailingAnchor, constant: -18),
            clusterScrollView.topAnchor.constraint(equalTo: hourlyTimelineView.bottomAnchor, constant: 3),
            clusterScrollView.heightAnchor.constraint(equalToConstant: 24),

            timelineDivider.leadingAnchor.constraint(equalTo: timelineSection.leadingAnchor),
            timelineDivider.trailingAnchor.constraint(equalTo: timelineSection.trailingAnchor),
            timelineDivider.bottomAnchor.constraint(equalTo: timelineSection.bottomAnchor)
        ])

        // Lower 2-column detail area: Artists (left) | Tracks (right).
        statusBanner.font = FontSupport.system(size: 11, weight: .regular)
        statusBanner.textColor = Theme.textTertiary
        statusBanner.maximumNumberOfLines = 1
        statusBanner.lineBreakMode = .byTruncatingTail
        statusBanner.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusBanner.isHidden = true
        statusBanner.translatesAutoresizingMaskIntoConstraints = false

        for hdr in [artistsHeader, songsHeader] {
            hdr.font = FontSupport.system(size: 10, weight: .semibold)
            hdr.textColor = Theme.textTertiary
            hdr.translatesAutoresizingMaskIntoConstraints = false
        }

        trackSortControl.selectedSegment = TrackSortMode.mostPlayed.rawValue
        trackSortControl.segmentStyle = .rounded
        trackSortControl.controlSize = .mini
        trackSortControl.target = self
        trackSortControl.action = #selector(trackSortChanged(_:))
        trackSortControl.setAccessibilityLabel("Sort tracks")
        trackSortControl.setWidth(40, forSegment: 0)
        trackSortControl.setWidth(56, forSegment: 1)
        trackSortControl.isHidden = true
        trackSortControl.translatesAutoresizingMaskIntoConstraints = false

        artistsStack.orientation = .vertical
        artistsStack.alignment = .width
        artistsStack.spacing = 4
        artistsStack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 10, right: 0)
        artistsStack.translatesAutoresizingMaskIntoConstraints = false
        let artistsDoc = FlippedView()
        artistsDoc.translatesAutoresizingMaskIntoConstraints = false
        artistsDoc.addSubview(artistsStack)
        NSLayoutConstraint.activate([
            artistsStack.leadingAnchor.constraint(equalTo: artistsDoc.leadingAnchor),
            artistsStack.trailingAnchor.constraint(equalTo: artistsDoc.trailingAnchor),
            artistsStack.topAnchor.constraint(equalTo: artistsDoc.topAnchor),
            artistsStack.bottomAnchor.constraint(equalTo: artistsDoc.bottomAnchor)
        ])
        artistsScrollView.hasVerticalScroller = true
        artistsScrollView.autohidesScrollers = true
        artistsScrollView.drawsBackground = false
        artistsScrollView.borderType = .noBorder
        artistsScrollView.documentView = artistsDoc
        artistsScrollView.translatesAutoresizingMaskIntoConstraints = false

        unassignedLabel.font = FontSupport.system(size: 11, weight: .regular)
        unassignedLabel.textColor = Theme.textTertiary
        unassignedLabel.maximumNumberOfLines = 0
        unassignedLabel.isHidden = true

        showAllButton.target = self
        showAllButton.action = #selector(toggleShowAll)
        showAllButton.isHidden = true

        songsStack.orientation = .vertical
        songsStack.alignment = .width
        songsStack.spacing = 3
        songsStack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 10, right: 0)
        songsStack.translatesAutoresizingMaskIntoConstraints = false
        let songsDoc = FlippedView()
        songsDoc.translatesAutoresizingMaskIntoConstraints = false
        songsDoc.addSubview(songsStack)
        NSLayoutConstraint.activate([
            songsStack.leadingAnchor.constraint(equalTo: songsDoc.leadingAnchor),
            songsStack.trailingAnchor.constraint(equalTo: songsDoc.trailingAnchor),
            songsStack.topAnchor.constraint(equalTo: songsDoc.topAnchor),
            songsStack.bottomAnchor.constraint(equalTo: songsDoc.bottomAnchor)
        ])
        songsScrollView.hasVerticalScroller = true
        songsScrollView.autohidesScrollers = true
        songsScrollView.drawsBackground = false
        songsScrollView.borderType = .noBorder
        songsScrollView.documentView = songsDoc
        songsScrollView.translatesAutoresizingMaskIntoConstraints = false

        let artistsPane = NSView()
        artistsPane.translatesAutoresizingMaskIntoConstraints = false
        artistsPane.addSubview(artistsHeader)
        artistsPane.addSubview(artistsScrollView)
        NSLayoutConstraint.activate([
            artistsHeader.leadingAnchor.constraint(equalTo: artistsPane.leadingAnchor, constant: 20),
            artistsHeader.topAnchor.constraint(equalTo: artistsPane.topAnchor, constant: 8),
            artistsScrollView.leadingAnchor.constraint(equalTo: artistsPane.leadingAnchor, constant: 14),
            artistsScrollView.trailingAnchor.constraint(equalTo: artistsPane.trailingAnchor, constant: -10),
            artistsScrollView.topAnchor.constraint(equalTo: artistsHeader.bottomAnchor, constant: 2),
            artistsScrollView.bottomAnchor.constraint(equalTo: artistsPane.bottomAnchor),
            artistsDoc.widthAnchor.constraint(equalTo: artistsScrollView.contentView.widthAnchor)
        ])

        let songsPane = NSView()
        songsPane.translatesAutoresizingMaskIntoConstraints = false
        songsPane.addSubview(songsHeader)
        songsPane.addSubview(statusBanner)
        songsPane.addSubview(trackSortControl)
        songsPane.addSubview(songsScrollView)
        NSLayoutConstraint.activate([
            songsHeader.leadingAnchor.constraint(equalTo: songsPane.leadingAnchor, constant: 16),
            songsHeader.topAnchor.constraint(equalTo: songsPane.topAnchor, constant: 8),

            trackSortControl.trailingAnchor.constraint(equalTo: songsPane.trailingAnchor, constant: -18),
            trackSortControl.centerYAnchor.constraint(equalTo: songsHeader.centerYAnchor),

            statusBanner.leadingAnchor.constraint(greaterThanOrEqualTo: songsHeader.trailingAnchor, constant: 10),
            statusBanner.trailingAnchor.constraint(lessThanOrEqualTo: trackSortControl.leadingAnchor, constant: -10),
            statusBanner.firstBaselineAnchor.constraint(equalTo: songsHeader.firstBaselineAnchor),

            songsScrollView.leadingAnchor.constraint(equalTo: songsPane.leadingAnchor, constant: 10),
            songsScrollView.trailingAnchor.constraint(equalTo: songsPane.trailingAnchor, constant: -14),
            songsScrollView.topAnchor.constraint(equalTo: songsHeader.bottomAnchor, constant: 2),
            songsScrollView.bottomAnchor.constraint(equalTo: songsPane.bottomAnchor),
            songsDoc.widthAnchor.constraint(equalTo: songsScrollView.contentView.widthAnchor)
        ])

        columnsContainer.translatesAutoresizingMaskIntoConstraints = false
        columnDivider.translatesAutoresizingMaskIntoConstraints = false
        columnsContainer.addSubview(artistsPane)
        columnsContainer.addSubview(columnDivider)
        columnsContainer.addSubview(songsPane)

        NSLayoutConstraint.activate([
            artistsPane.leadingAnchor.constraint(equalTo: columnsContainer.leadingAnchor),
            artistsPane.topAnchor.constraint(equalTo: columnsContainer.topAnchor),
            artistsPane.bottomAnchor.constraint(equalTo: columnsContainer.bottomAnchor),
            artistsPane.widthAnchor.constraint(equalTo: columnsContainer.widthAnchor, multiplier: 0.34),

            columnDivider.leadingAnchor.constraint(equalTo: artistsPane.trailingAnchor),
            columnDivider.topAnchor.constraint(equalTo: columnsContainer.topAnchor, constant: 6),
            columnDivider.bottomAnchor.constraint(equalTo: columnsContainer.bottomAnchor, constant: -6),

            songsPane.leadingAnchor.constraint(equalTo: columnDivider.trailingAnchor),
            songsPane.trailingAnchor.constraint(equalTo: columnsContainer.trailingAnchor),
            songsPane.topAnchor.constraint(equalTo: columnsContainer.topAnchor),
            songsPane.bottomAnchor.constraint(equalTo: columnsContainer.bottomAnchor)
        ])

        // Quiet-day empty state with quick jump buttons to adjacent active days.
        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.isHidden = true
        emptyTitleLabel.font = FontSupport.system(size: 13, weight: .medium)
        emptyTitleLabel.textColor = Theme.textSecondary
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        configureJumpButton(emptyPrevActiveButton, title: "← Previous active day", action: #selector(jumpPreviousActivePressed))
        configureJumpButton(emptyNextActiveButton, title: "Next active day →", action: #selector(jumpNextActivePressed))

        let emptyButtons = NSStackView(views: [emptyPrevActiveButton, emptyNextActiveButton])
        emptyButtons.orientation = .horizontal
        emptyButtons.alignment = .centerY
        emptyButtons.spacing = 10
        emptyButtons.translatesAutoresizingMaskIntoConstraints = false

        let emptyStack = NSStackView(views: [emptyTitleLabel, emptyButtons])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 10
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor)
        ])

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(columnsContainer)
        bodyContainer.addSubview(emptyStateContainer)
        NSLayoutConstraint.activate([
            columnsContainer.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            columnsContainer.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            columnsContainer.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            columnsContainer.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

            emptyStateContainer.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            emptyStateContainer.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor)
        ])

        topDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topDivider)
        addSubview(resizeHandle)
        addSubview(header)
        addSubview(headerDivider)
        addSubview(timelineSection)
        addSubview(bodyContainer)

        NSLayoutConstraint.activate([
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: topAnchor),

            resizeHandle.leadingAnchor.constraint(equalTo: leadingAnchor),
            resizeHandle.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeHandle.topAnchor.constraint(equalTo: topDivider.bottomAnchor),

            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: resizeHandle.bottomAnchor),

            headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),

            timelineSection.leadingAnchor.constraint(equalTo: leadingAnchor),
            timelineSection.trailingAnchor.constraint(equalTo: trailingAnchor),
            timelineSection.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),

            bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyContainer.topAnchor.constraint(equalTo: timelineSection.bottomAnchor),
            bodyContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func configureJumpButton(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.isBordered = false
        button.font = FontSupport.system(size: 11.5, weight: .semibold)
        button.contentTintColor = Theme.textPrimary
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.backgroundColor = Theme.surface.cgColor
        button.layer?.borderWidth = 0.75
        button.layer?.borderColor = Theme.borderSubtle.cgColor
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 26),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 146)
        ])
    }

    func refreshAppearance() {
        setLayerBackground(Theme.sidebar)
        resizeHandle.refreshAppearance()
        dateLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textTertiary
        totalLabel.textColor = (summary?.totalMilliseconds ?? 0) > 0 ? Theme.raspberryDeep : Theme.textTertiary
        sessionSummaryLabel.textColor = Theme.textSecondary
        timelineHeaderLabel.textColor = Theme.textTertiary
        timelineHoverLabel.textColor = Theme.textSecondary
        statusBanner.textColor = Theme.textTertiary
        artistsHeader.textColor = Theme.textTertiary
        songsHeader.textColor = Theme.textTertiary
        unassignedLabel.textColor = Theme.textTertiary
        emptyTitleLabel.textColor = Theme.textSecondary
        for button in [prevButton, nextButton, closeButton] {
            button.contentTintColor = Theme.textSecondary
        }
        for button in [emptyPrevActiveButton, emptyNextActiveButton] {
            button.contentTintColor = Theme.textPrimary
            button.layer?.backgroundColor = Theme.surface.cgColor
            button.layer?.borderColor = Theme.borderSubtle.cgColor
        }
        hourlyTimelineView.needsDisplay = true
        rebuildClusterChips()
        if summary != nil || timeline != nil {
            renderScopedLists()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func updateActiveDayNeighbors(previousISO: String?, nextISO: String?) {
        previousActiveDayISO = previousISO
        nextActiveDayISO = nextISO
        emptyPrevActiveButton.isEnabled = (previousISO != nil)
        emptyNextActiveButton.isEnabled = (nextISO != nil)
        emptyPrevActiveButton.alphaValue = previousISO == nil ? 0.4 : 1.0
        emptyNextActiveButton.alphaValue = nextISO == nil ? 0.4 : 1.0
    }

    func setTrackSortMode(_ mode: TrackSortMode) {
        guard trackSortMode != mode else { return }
        trackSortMode = mode
        trackSortControl.selectedSegment = mode.rawValue
        renderScopedLists()
    }

    func clear() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        timelineTask?.cancel()
        timelineTask = nil
        selectedDayISO = nil
        summary = nil
        timeline = nil
        timelineSelection = .allDay
        showingAllSongs = false
        dateLabel.stringValue = "Select a day"
        subtitleLabel.stringValue = ""
        totalLabel.stringValue = "—"
        sessionSummaryLabel.stringValue = ""
        timelineHoverLabel.stringValue = ""
        statusBanner.isHidden = true
        trackSortControl.isHidden = true
        artistsHeader.isHidden = true
        songsHeader.isHidden = true
        emptyStateContainer.isHidden = true
        columnsContainer.isHidden = false
        setTimelineVisible(false)
        clearStack(clusterStack)
        clearStack(artistsStack)
        clearStack(songsStack)
    }

    /// Loads selected-day detail from `listening.duckdb` (or aggregate fallback)
    /// AND asynchronous hourly DuckDB timeline, clusters, and plays/skips.
    func load(
        isoDay: String,
        store: DashboardStore,
        selectedArtistIndex: Int?,
        canStepPrevious: Bool,
        canStepNext: Bool
    ) {
        selectedDayISO = isoDay
        showingAllSongs = false
        timelineSelection = .allDay
        prevButton.isEnabled = canStepPrevious
        nextButton.isEnabled = canStepNext

        artistLookup = ArtistLookup(store.artistNames)
        let selectedArtistName = selectedArtistIndex.flatMap {
            store.artistNames.indices.contains($0) ? store.artistNames[$0] : nil
        }

        loadGeneration &+= 1
        let gen = loadGeneration
        loadTask?.cancel()
        loadTask = nil
        timelineTask?.cancel()
        timelineTask = nil
        timeline = nil

        // Reserve timeline band height synchronously when DuckDB is available for an active day
        // so the 24-hour graph loads in place with zero layout shift of Artists/Tracks below.
        let sourcePath = store.sourcePath
        let hasDatabase = ListeningDatabaseLocation.url(beside: sourcePath) != nil
        let dayHasListening: Bool = {
            guard let dayNum = CivilDate.parseISO(isoDay)?.dayNumber else { return false }
            let totals = store.dailyTotals(in: dayNum...dayNum, artistIndex: selectedArtistIndex)
            return (totals[dayNum] ?? 0) > 0
        }()
        let shouldReserveTimeline = hasDatabase && dayHasListening
        setTimelineVisible(shouldReserveTimeline)
        hourlyTimelineView.configure(timeline: nil, selection: .allDay)
        clearStack(clusterStack)
        if shouldReserveTimeline {
            timelineHoverLabel.stringValue = "Loading timeline…"
            trackSortControl.isHidden = false
            // Keep chip strip populated with a steady "All Day" anchor while sessions load.
            let allBtn = ClusterChipButton(title: "All Day", isSelected: true) { [weak self] in
                self?.selectTimelineScope(.allDay)
            }
            clusterStack.addArrangedSubview(allBtn)
        } else {
            timelineHoverLabel.stringValue = ""
            trackSortControl.isHidden = true
        }

        // Launch DuckDB hourly timeline + session cluster + Daily Tracks plays/skips query concurrently.
        if shouldReserveTimeline {
            timelineTask = Task { [weak self] in
                let loadedTimeline = await CalendarDayTimelineCache.shared.load(
                    isoDay: isoDay,
                    beside: sourcePath,
                    artistName: selectedArtistName
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == gen else { return }
                    self.apply(timeline: loadedTimeline)
                }
            }
        }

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

        guard let databaseURL = ListeningDatabaseLocation.url(beside: sourcePath) else {
            if let fallback = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                day: nil,
                isLoading: false,
                selectedArtistIndex: selectedArtistIndex
            ) {
                apply(summary: fallback)
            }
            return
        }

        if let loading = DayDetailBuilder.build(
            isoDay: isoDay,
            store: store,
            day: nil,
            isLoading: true,
            selectedArtistIndex: selectedArtistIndex
        ) {
            apply(summary: loading)
        }

        let cache = loadCache
        loadTask = Task { [weak self] in
            let result = await cache.load(isoDay: isoDay, at: databaseURL)
            guard !Task.isCancelled else { return }
            let day: DayDetailDatabaseDay?
            if case .loaded(let loaded, _) = result {
                day = loaded
            } else {
                day = nil
            }
            await MainActor.run {
                guard let self, self.loadGeneration == gen else { return }
                if let resolved = DayDetailBuilder.build(
                    isoDay: isoDay,
                    store: store,
                    day: day,
                    isLoading: false,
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
        totalLabel.stringValue = summary.totalMilliseconds > 0
            ? FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)
            : "No listening"
        totalLabel.textColor = summary.totalMilliseconds > 0 ? Theme.raspberryDeep : Theme.textTertiary
        updateHeaderSummary()

        updateStatusBanner()
        renderScopedLists()
    }

    func apply(timeline: CalendarDayTimeline?) {
        self.timeline = timeline
        self.timelineSelection = .allDay
        let hasHourlyData = (timeline?.activeHourCount ?? 0) > 0
        setTimelineVisible(hasHourlyData)
        trackSortControl.isHidden = !hasHourlyData
        hourlyTimelineView.configure(timeline: timeline, selection: .allDay)
        rebuildClusterChips()
        updateHeaderSummary()
        updateStatusBanner()
        updateTimelineHoverReadout(nil)
        renderScopedLists()
    }

    private func updateStatusBanner() {
        guard let summary else {
            statusBanner.isHidden = true
            return
        }
        let hasHourlyData = (timeline?.activeHourCount ?? 0) > 0
        switch summary.source {
        case .loadingDaysFile:
            statusBanner.stringValue = "Loading track breakdown…"
            statusBanner.isHidden = false
        case .legacyFallback:
            if hasHourlyData {
                statusBanner.isHidden = true
            } else {
                statusBanner.stringValue = "Aggregate totals only"
                statusBanner.isHidden = false
            }
        case .daysFile:
            if let filter = summary.filteredArtistName {
                statusBanner.stringValue = "Filtered: \(filter) (day total \(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds)))"
                statusBanner.isHidden = false
            } else {
                statusBanner.isHidden = true
            }
        }
    }

    func selectTimelineScope(_ selection: DayHourlyTimelineView.Selection) {
        timelineSelection = selection
        showingAllSongs = false
        hourlyTimelineView.configure(timeline: timeline, selection: selection)
        rebuildClusterChips()
        renderScopedLists()
    }

    private func setTimelineVisible(_ visible: Bool) {
        timelineSection.isHidden = !visible
        timelineHeightConstraint?.constant = visible ? Self.timelineBandHeight : 0
    }

    private func updateHeaderSummary() {
        var parts: [String] = []
        if let timeline {
            if let plays = timeline.plays, plays > 0 {
                parts.append("\(plays.formatted()) \(plays == 1 ? "play" : "plays")")
            }
            if let skips = timeline.skips, skips > 0 {
                parts.append("\(skips.formatted()) \(skips == 1 ? "skip" : "skips")")
            }
            if timeline.activeHourCount > 0 {
                let sessionWord = timeline.clusters.count == 1 ? "session" : "sessions"
                parts.append("\(timeline.clusters.count.formatted()) \(sessionWord)")
                if let peak = timeline.peakHour {
                    parts.append("peak \(CalendarDayTimeline.formatHourFull(peak))")
                }
            }
        } else if let summary, summary.totalMilliseconds > 0 {
            let artists = summary.artists.filter { !$0.isUnassigned }.count
            let tracks = summary.songs.count
            if tracks > 0 {
                parts.append("\(artists.formatted()) \(artists == 1 ? "artist" : "artists")")
                parts.append("\(tracks.formatted()) \(tracks == 1 ? "track" : "tracks")")
            }
        }
        sessionSummaryLabel.stringValue = parts.isEmpty ? "" : "· " + parts.joined(separator: " · ")
    }

    private func updateTimelineHoverReadout(_ bucket: CalendarHourBucket?) {
        guard let bucket else {
            timelineHoverLabel.stringValue = ""
            return
        }
        let hourText = CalendarDayTimeline.formatHourFull(bucket.hour)
        if bucket.milliseconds <= 0 {
            timelineHoverLabel.stringValue = "\(hourText) · Quiet"
            return
        }
        let dur = FormatSupport.formatDuration(milliseconds: bucket.milliseconds)
        if let top = bucket.topTrack {
            let artistSuffix = bucket.topArtist.map { " · \($0)" } ?? ""
            timelineHoverLabel.stringValue = "\(hourText) · \(dur) · \(top)\(artistSuffix)"
        } else {
            timelineHoverLabel.stringValue = "\(hourText) · \(dur)"
        }
    }

    private func rebuildClusterChips() {
        clearStack(clusterStack)
        guard let timeline, !timeline.clusters.isEmpty else { return }

        let allBtn = ClusterChipButton(
            title: "All Day",
            isSelected: timelineSelection == .allDay
        ) { [weak self] in
            self?.selectTimelineScope(.allDay)
        }
        clusterStack.addArrangedSubview(allBtn)

        for cluster in timeline.clusters {
            let dur = FormatSupport.formatDuration(milliseconds: cluster.totalMilliseconds)
            let label = "\(cluster.timeOfDayName) \(cluster.shortRangeLabel) · \(dur)"
            let isSelected: Bool
            if case .cluster(let cid) = timelineSelection {
                isSelected = (cid == cluster.id)
            } else {
                isSelected = false
            }
            let chip = ClusterChipButton(title: label, isSelected: isSelected) { [weak self] in
                guard let self else { return }
                let next: DayHourlyTimelineView.Selection = isSelected ? .allDay : .cluster(cluster.id)
                self.selectTimelineScope(next)
            }
            clusterStack.addArrangedSubview(chip)
        }
    }

    private func renderScopedLists() {
        let isLoading = (summary?.source == .loadingDaysFile)
        let hasListening = (summary?.totalMilliseconds ?? 0) > 0 || (timeline?.totalMilliseconds ?? 0) > 0
        if !isLoading && !hasListening && (summary != nil || timeline != nil) {
            columnsContainer.isHidden = true
            emptyStateContainer.isHidden = false
            return
        }
        columnsContainer.isHidden = false
        emptyStateContainer.isHidden = true

        switch timelineSelection {
        case .allDay:
            if let summary, (!summary.songs.isEmpty || (timeline?.activeHourCount ?? 0) == 0) {
                artistsHeader.stringValue = "ARTISTS"
                songsHeader.stringValue = "TRACKS"
                rebuildArtists(summary.artists)
                rebuildSongs(summary.songs, peakHoursByKey: buildPeakHourLookup())
            } else if let timeline {
                artistsHeader.stringValue = "ARTISTS"
                songsHeader.stringValue = "TRACKS"
                let mergedTracks = mergedAllDayTracks(from: timeline)
                if let summary, !summary.artists.isEmpty {
                    rebuildArtists(summary.artists)
                } else {
                    rebuildArtists(artistsFromHourlyTracks(mergedTracks))
                }
                rebuildHourlyTracks(mergedTracks)
            }
        case .cluster(let clusterID):
            if let cluster = timeline?.clusters.first(where: { $0.id == clusterID }) {
                artistsHeader.stringValue = "ARTISTS · \(cluster.shortRangeLabel.uppercased())"
                songsHeader.stringValue = "TRACKS · \(cluster.timeOfDayName.uppercased()) (\(cluster.shortRangeLabel.uppercased()))"
                rebuildArtists(artistsFromPairs(cluster.artists))
                rebuildHourlyTracks(cluster.tracks)
            }
        case .hour(let hour):
            if let bucket = timeline?.hours.first(where: { $0.hour == hour }) {
                let label = CalendarDayTimeline.formatHourFull(hour).uppercased()
                artistsHeader.stringValue = "ARTISTS · \(label)"
                songsHeader.stringValue = "TRACKS · \(label)"
                rebuildArtists(artistsFromHourlyTracks(bucket.tracks))
                rebuildHourlyTracks(bucket.tracks)
            }
        }
    }

    private func mergedAllDayTracks(from timeline: CalendarDayTimeline) -> [CalendarHourTrack] {
        struct Agg {
            var title: String?
            var artist: String?
            var artistKey: String?
            var songKey: String?
            var totalMs: Int64
            var peakHour: Int
            var peakHourMs: Int64
        }
        var byKey: [String: Agg] = [:]
        for bucket in timeline.hours {
            for t in bucket.tracks {
                let key = CalendarDayTimeline.trackLookupKey(for: t)
                if var existing = byKey[key] {
                    existing.totalMs = SafeMath.saturatingAdd(existing.totalMs, t.milliseconds)
                    if t.milliseconds > existing.peakHourMs {
                        existing.peakHourMs = t.milliseconds
                        existing.peakHour = bucket.hour
                    }
                    byKey[key] = existing
                } else {
                    byKey[key] = Agg(
                        title: t.title,
                        artist: t.artist,
                        artistKey: t.artistKey,
                        songKey: t.songKey,
                        totalMs: t.milliseconds,
                        peakHour: bucket.hour,
                        peakHourMs: t.milliseconds
                    )
                }
            }
        }
        return byKey.values
            .sorted {
                if $0.totalMs != $1.totalMs { return $0.totalMs > $1.totalMs }
                if $0.peakHour != $1.peakHour { return $0.peakHour < $1.peakHour }
                let lt = $0.title ?? ""
                let rt = $1.title ?? ""
                if lt != rt { return lt < rt }
                return ($0.artist ?? "") < ($1.artist ?? "")
            }
            .map {
                CalendarHourTrack(
                    hour: $0.peakHour,
                    title: $0.title,
                    artist: $0.artist,
                    milliseconds: $0.totalMs,
                    artistKey: $0.artistKey,
                    songKey: $0.songKey
                )
            }
    }

    private func buildPeakHourLookup() -> [String: Int] {
        guard let timeline else { return [:] }
        var best: [String: (hour: Int, ms: Int64)] = [:]
        for bucket in timeline.hours {
            for t in bucket.tracks {
                let key = CalendarDayTimeline.trackLookupKey(artist: t.artist, title: t.title)
                if let prev = best[key] {
                    if t.milliseconds > prev.ms { best[key] = (bucket.hour, t.milliseconds) }
                } else {
                    best[key] = (bucket.hour, t.milliseconds)
                }
            }
        }
        return best.mapValues(\.hour)
    }

    private func artistsFromHourlyTracks(_ tracks: [CalendarHourTrack]) -> [DayDetailSummary.ArtistItem] {
        var totals: [String: Int64] = [:]
        for t in tracks {
            let name = t.artist ?? "Unknown artist"
            totals[name] = SafeMath.saturatingAdd(totals[name] ?? 0, t.milliseconds)
        }
        let sorted = totals.map { (name: $0.key, milliseconds: $0.value) }.sorted {
            if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
            return $0.name < $1.name
        }
        return artistsFromPairs(sorted)
    }

    private func artistsFromPairs(_ pairs: [(name: String, milliseconds: Int64)]) -> [DayDetailSummary.ArtistItem] {
        let total = max(Int64(1), pairs.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) })
        return pairs.map { pair in
            let idx = artistLookup[pair.name]
            return DayDetailSummary.ArtistItem(
                name: pair.name,
                artistIndex: idx,
                genre: summary?.artists.first { $0.name == pair.name }?.genre ?? "Unknown genre",
                milliseconds: pair.milliseconds,
                shareOfTotal: Double(pair.milliseconds) / Double(total),
                isUnassigned: pair.name == "Unknown artist"
            )
        }
    }

    private func rebuildArtists(_ artists: [DayDetailSummary.ArtistItem]) {
        clearStack(artistsStack)
        artistsHeader.isHidden = artists.isEmpty
        let maxMs = max(1, artists.map(\.milliseconds).max() ?? 1)
        for artist in artists.prefix(14) {
            let row = InspectorArtistRow(artist: artist, ratio: CGFloat(artist.milliseconds) / CGFloat(maxMs)) { [weak self] idx in
                if let idx { self?.onToggleArtist?(idx) }
            }
            artistsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: artistsStack.widthAnchor).isActive = true
        }
    }

    private func rebuildSongs(_ songs: [DayDetailSummary.SongItem], peakHoursByKey: [String: Int]) {
        clearStack(songsStack)
        songsHeader.isHidden = songs.isEmpty

        let ordered: [DayDetailSummary.SongItem]
        if trackSortMode == .byTime && !peakHoursByKey.isEmpty {
            ordered = songs.sorted { lhs, rhs in
                let lh = peakHoursByKey[CalendarDayTimeline.trackLookupKey(artist: lhs.artist, title: lhs.title)] ?? 99
                let rh = peakHoursByKey[CalendarDayTimeline.trackLookupKey(artist: rhs.artist, title: rhs.title)] ?? 99
                if lh != rh { return lh < rh }
                return lhs.milliseconds > rhs.milliseconds
            }
        } else {
            ordered = songs
        }

        let visible = showingAllSongs ? ordered : Array(ordered.prefix(initialSongCap))
        for song in visible {
            let lookupKey = CalendarDayTimeline.trackLookupKey(artist: song.artist, title: song.title)
            let hourBadge = peakHoursByKey[lookupKey].map { CalendarDayTimeline.formatHourShort($0) }
            let exactPlays = timeline?.playStats(artist: song.artist, title: song.title)?.plays ?? song.plays.map(Int64.init)
            let playBadge = exactPlays.flatMap { $0 > 0 ? "\($0.formatted())×" : nil }
            let row = InspectorSongRow(
                title: song.title,
                artist: song.artist,
                milliseconds: song.milliseconds,
                hourBadge: hourBadge,
                playBadge: playBadge
            ) { [weak self] in
                guard let title = song.title, !title.isEmpty else { return }
                self?.onOpenDetail?(.song(id: nil, title: title, artist: song.artist))
            }
            songsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: songsStack.widthAnchor).isActive = true
        }
        if ordered.count > initialSongCap {
            showAllButton.isHidden = false
            showAllButton.title = showingAllSongs ? "Show fewer" : "Show all \(ordered.count.formatted())"
            songsStack.addArrangedSubview(showAllButton)
        } else {
            showAllButton.isHidden = true
        }
        if let summary, summary.unassignedTotalMilliseconds > 0, timelineSelection == .allDay {
            unassignedLabel.stringValue = "Unassigned: \(FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds))"
            unassignedLabel.isHidden = false
            songsStack.addArrangedSubview(unassignedLabel)
        } else {
            unassignedLabel.isHidden = true
        }
    }

    private func rebuildHourlyTracks(_ tracks: [CalendarHourTrack]) {
        clearStack(songsStack)
        songsHeader.isHidden = tracks.isEmpty

        let ordered: [CalendarHourTrack]
        switch trackSortMode {
        case .byTime:
            ordered = tracks.sorted {
                if $0.hour != $1.hour { return $0.hour < $1.hour }
                return $0.milliseconds > $1.milliseconds
            }
        case .mostPlayed:
            ordered = tracks.sorted {
                if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                return $0.hour < $1.hour
            }
        }

        let visible = showingAllSongs ? ordered : Array(ordered.prefix(initialSongCap))
        for track in visible {
            let exactPlays = timeline?.playStats(for: track)?.plays
            let playBadge = exactPlays.flatMap { $0 > 0 ? "\($0.formatted())×" : nil }
            let row = InspectorSongRow(
                title: track.title,
                artist: track.artist,
                milliseconds: track.milliseconds,
                hourBadge: CalendarDayTimeline.formatHourShort(track.hour),
                playBadge: playBadge
            ) { [weak self] in
                guard let title = track.title, !title.isEmpty else { return }
                self?.onOpenDetail?(.song(id: nil, title: title, artist: track.artist))
            }
            songsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: songsStack.widthAnchor).isActive = true
        }
        if ordered.count > initialSongCap {
            showAllButton.isHidden = false
            showAllButton.title = showingAllSongs ? "Show fewer" : "Show all \(ordered.count.formatted())"
            songsStack.addArrangedSubview(showAllButton)
        } else {
            showAllButton.isHidden = true
        }
    }

    private func clearStack(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    @objc private func prevPressed() {
        if NSEvent.modifierFlags.contains(.option), let prevActive = previousActiveDayISO {
            onJumpToDay?(prevActive)
            return
        }
        onStepDay?(-1)
    }

    @objc private func nextPressed() {
        if NSEvent.modifierFlags.contains(.option), let nextActive = nextActiveDayISO {
            onJumpToDay?(nextActive)
            return
        }
        onStepDay?(1)
    }

    @objc private func jumpPreviousActivePressed() {
        if let prevActive = previousActiveDayISO {
            onJumpToDay?(prevActive)
        }
    }

    @objc private func jumpNextActivePressed() {
        if let nextActive = nextActiveDayISO {
            onJumpToDay?(nextActive)
        }
    }

    @objc private func closePressed() { onClose?() }

    @objc private func trackSortChanged(_ sender: NSSegmentedControl) {
        guard let mode = TrackSortMode(rawValue: sender.selectedSegment) else { return }
        setTrackSortMode(mode)
    }

    @objc private func toggleShowAll() {
        showingAllSongs.toggle()
        renderScopedLists()
    }
}

// MARK: - Cluster Filter Chip

private final class ClusterChipButton: NSControl {
    private let onClick: () -> Void
    private let isSelectedChip: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, isSelected: Bool, onClick: @escaping () -> Void) {
        self.isSelectedChip = isSelected
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: title)
        label.font = FontSupport.monospacedDigit(size: 10.5, weight: isSelected ? .semibold : .medium)
        label.textColor = isSelected ? Theme.textPrimary : Theme.textSecondary
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyStyle()
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    private func applyStyle() {
        if isSelectedChip {
            layer?.backgroundColor = Theme.sidebarActive.cgColor
            layer?.borderColor = Theme.raspberryBorder.cgColor
        } else if isHovered {
            layer?.backgroundColor = Theme.surfaceHover.cgColor
            layer?.borderColor = Theme.borderStrong.cgColor
        } else {
            layer?.backgroundColor = Theme.surface.cgColor
            layer?.borderColor = Theme.borderSubtle.cgColor
        }
    }
}

// MARK: - Compact Drawer Rows

private final class InspectorArtistRow: NSControl {
    private let artistIndex: Int?
    private let onClick: (Int?) -> Void
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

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
        fill.layer?.backgroundColor = (artist.isUnassigned ? Theme.mutedBar : Theme.raspberrySoft).withAlphaComponent(0.78).cgColor
        fill.layer?.cornerRadius = 1.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        addSubview(name)
        addSubview(dur)
        addSubview(track)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            name.trailingAnchor.constraint(lessThanOrEqualTo: dur.leadingAnchor, constant: -8),

            dur.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            dur.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),

            track.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 3),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.03, min(1.0, ratio)))
        ])

        setAccessibilityRole(artistIndex != nil ? .button : .group)
        setAccessibilityLabel("\(artist.name), \(dur.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        if artistIndex != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard artistIndex != nil else { return }
        isHovered = true
        layer?.backgroundColor = Theme.surfaceHover.withAlphaComponent(0.7).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        guard artistIndex != nil else { return }
        onClick(artistIndex)
    }
}

private final class InspectorSongRow: NSControl {
    private let onClick: () -> Void
    private let isClickable: Bool
    private let hoverLayer = CAGradientLayer()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var hoverPeakFraction: CGFloat = 0.5

    init(
        title: String?,
        artist: String?,
        milliseconds: Int64,
        hourBadge: String?,
        playBadge: String?,
        onClick: @escaping () -> Void
    ) {
        self.onClick = onClick
        self.isClickable = (title != nil && !(title?.isEmpty ?? true))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        hoverLayer.type = .axial
        hoverLayer.startPoint = CGPoint(x: 0, y: 0.5)
        hoverLayer.endPoint = CGPoint(x: 1, y: 0.5)
        hoverLayer.cornerRadius = 6
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        layer?.insertSublayer(hoverLayer, at: 0)
        translatesAutoresizingMaskIntoConstraints = false

        let titleField = NSTextField(labelWithString: title ?? "Untitled / missing metadata")
        titleField.font = FontSupport.system(size: 12, weight: .medium)
        titleField.textColor = title == nil ? Theme.textTertiary : Theme.textPrimary
        titleField.lineBreakMode = .byTruncatingTail
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let artistField = NSTextField(labelWithString: artist ?? "Unknown artist")
        artistField.font = FontSupport.system(size: 10.5, weight: .regular)
        artistField.textColor = Theme.textTertiary
        artistField.lineBreakMode = .byTruncatingTail
        artistField.translatesAutoresizingMaskIntoConstraints = false

        let durField = NSTextField(labelWithString: FormatSupport.formatDuration(milliseconds: milliseconds))
        durField.font = FontSupport.monospacedDigit(size: 11, weight: .medium)
        durField.textColor = Theme.textSecondary
        durField.setContentCompressionResistancePriority(.required, for: .horizontal)
        durField.translatesAutoresizingMaskIntoConstraints = false

        addSubview(durField)

        var trailingAnchorForText: NSLayoutXAxisAnchor = durField.leadingAnchor

        func makeBadgePill(text: String, textColor: NSColor, backgroundColor: NSColor, weight: NSFont.Weight, minWidth: CGFloat) -> NSView {
            let pill = NSView()
            pill.wantsLayer = true
            pill.layer?.backgroundColor = backgroundColor.cgColor
            pill.layer?.cornerRadius = 4
            pill.translatesAutoresizingMaskIntoConstraints = false

            let label = NSTextField(labelWithString: text)
            label.font = FontSupport.monospacedDigit(size: 10, weight: weight)
            label.textColor = textColor
            label.alignment = .center
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false

            pill.addSubview(label)
            NSLayoutConstraint.activate([
                pill.heightAnchor.constraint(equalToConstant: 18),
                pill.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth),
                label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
            ])
            return pill
        }

        if let playBadge, !playBadge.isEmpty {
            let pPill = makeBadgePill(
                text: playBadge,
                textColor: Theme.raspberryDeep,
                backgroundColor: Theme.raspberryTint.withAlphaComponent(0.75),
                weight: .semibold,
                minWidth: 26
            )
            addSubview(pPill)
            NSLayoutConstraint.activate([
                pPill.trailingAnchor.constraint(equalTo: trailingAnchorForText, constant: -6),
                pPill.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            trailingAnchorForText = pPill.leadingAnchor
        }

        if let hourBadge, !hourBadge.isEmpty {
            let hPill = makeBadgePill(
                text: hourBadge,
                textColor: Theme.textTertiary,
                backgroundColor: Theme.surfaceSubtle,
                weight: .medium,
                minWidth: 30
            )
            addSubview(hPill)
            NSLayoutConstraint.activate([
                hPill.trailingAnchor.constraint(equalTo: trailingAnchorForText, constant: -6),
                hPill.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            trailingAnchorForText = hPill.leadingAnchor
        }

        let labelsStack = NSStackView(views: [titleField, artistField])
        labelsStack.orientation = .vertical
        labelsStack.alignment = .leading
        labelsStack.spacing = 1
        labelsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labelsStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),

            labelsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            labelsStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelsStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchorForText, constant: -8),

            durField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            durField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityRole(isClickable ? .button : .group)
        setAccessibilityLabel("\(titleField.stringValue) by \(artistField.stringValue), \(durField.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        CATransaction.commit()
    }

    override func resetCursorRects() {
        if isClickable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private func applyHover() {
        let env = HomeInteractionEnvironment.current
        let active = isClickable && isHovered
        if env.reduceTransparency {
            let opaque = resolvedCGColor(Theme.sidebarHover)
            hoverLayer.colors = [opaque, opaque, opaque]
            hoverLayer.locations = [0, 0.5, 1]
        } else {
            let peak = env.reduceMotion ? 0.5 : hoverPeakFraction
            let clear = resolvedCGColor(NSColor.white.withAlphaComponent(0))
            hoverLayer.colors = [
                clear,
                resolvedCGColor(NSColor.white.withAlphaComponent(HomeInteractionMetrics.sidebarHoverPeakOpacity)),
                clear
            ]
            hoverLayer.locations = [0, NSNumber(value: Double(peak)), 1]
        }
        HomeInteraction.setOpacity(
            hoverLayer,
            to: active ? 1 : 0,
            inDuration: HomeInteractionMetrics.sidebarHoverIn,
            outDuration: HomeInteractionMetrics.sidebarHoverOut,
            curve: active ? .enter : .exit,
            key: "inspector.songHover",
            environment: env,
            windowVisible: window?.isVisible == true
        )
    }

    private func updateHoverPeak(with event: NSEvent) {
        let env = HomeInteractionEnvironment.current
        guard !env.reduceMotion, !env.reduceTransparency, bounds.width > 0 else {
            hoverPeakFraction = 0.5
            return
        }
        let fraction = min(0.98, max(0.02, (convert(event.locationInWindow, from: nil).x - bounds.minX) / bounds.width))
        hoverPeakFraction = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.locations = [0, NSNumber(value: Double(fraction)), 1]
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isClickable else { return }
        isHovered = true
        updateHoverPeak(with: event)
        applyHover()
    }

    override func mouseMoved(with event: NSEvent) {
        guard isClickable, isHovered else { return }
        updateHoverPeak(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyHover()
    }

    override func mouseDown(with event: NSEvent) {
        if isClickable { onClick() }
    }
}
