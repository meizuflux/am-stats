import AppKit


final class SongExplorerBodyView: NSView {
    let listContainer: NSView
    let detailView: SongDetailView
    private(set) var isCompact = false
    private var heightConstraint: NSLayoutConstraint?
    private var compactDetailConstraint: NSLayoutConstraint?
    private var patternsHeight: CGFloat = 0
    private var horizontalConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []

    let browser: Bool

    init(listContainer: NSView, detailView: SongDetailView, browser: Bool) {
        self.browser = browser
        self.listContainer = listContainer
        self.detailView = detailView
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        detailView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(listContainer)
        if browser {
            NSLayoutConstraint.activate([
                listContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                listContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                listContainer.topAnchor.constraint(equalTo: topAnchor),
                listContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }
        addSubview(detailView)

        horizontalConstraints = [
            listContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            listContainer.topAnchor.constraint(equalTo: topAnchor),
            listContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            listContainer.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.41, constant: -Self.gap * 0.41),

            detailView.leadingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: Self.gap),
            detailView.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailView.topAnchor.constraint(equalTo: topAnchor),
            detailView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        let detailHeight = detailView.heightAnchor.constraint(equalToConstant: Self.compactDetailHeight)
        compactDetailConstraint = detailHeight
        compactConstraints = [
            listContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            listContainer.topAnchor.constraint(equalTo: topAnchor),
            listContainer.heightAnchor.constraint(equalToConstant: Self.compactListHeight),

            detailView.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailView.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailView.topAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: Self.gap),
            detailHeight
        ]

        // Use .defaultHigh so fixed-height test hosts never trigger constraint conflicts.
        let height = heightAnchor.constraint(equalToConstant: Self.horizontalHeight)
        height.priority = .defaultHigh
        heightConstraint = height
        height.isActive = true
        NSLayoutConstraint.activate(horizontalConstraints)
        let minimumTable = detailView.monthsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90)
        minimumTable.priority = .init(751)
        minimumTable.isActive = true
        detailView.onPatternsHeightChange = { [weak self] height in
            guard let self, patternsHeight != height else { return }
            patternsHeight = height
            compactDetailConstraint?.constant = Self.compactDetailHeight + height
            updateBodyHeight()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static let compactThreshold: CGFloat = 840
    static let horizontalHeight: CGFloat = 456
    static let compactListHeight: CGFloat = 230
    static let compactDetailHeight: CGFloat = 420
    static let gap: CGFloat = 14
    static let compactHeight = compactListHeight + gap + compactDetailHeight

    override func layout() {
        super.layout()
        guard !browser else { return }
        let compact = bounds.width < Self.compactThreshold
        if compact != isCompact {
            isCompact = compact
            if compact {
                NSLayoutConstraint.deactivate(horizontalConstraints)
                NSLayoutConstraint.activate(compactConstraints)
            } else {
                NSLayoutConstraint.deactivate(compactConstraints)
                NSLayoutConstraint.activate(horizontalConstraints)
            }
        }
        updateBodyHeight()
    }

    private func updateBodyHeight() {
        let targetHeight = (isCompact ? Self.compactHeight : Self.horizontalHeight) + patternsHeight
        if heightConstraint?.constant != targetHeight {
            heightConstraint?.constant = targetHeight
        }
    }
}

final class SongExplorerTableView: NSTableView {
    var onActivate: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if let onActivate, event.keyCode == 36 || event.keyCode == 76 {
            onActivate()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate, selectedRow >= 0 else { return super.accessibilityPerformPress() }
        onActivate()
        return true
    }

    var onAlreadySelectedRowClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let wasAlreadySelected = clickedRow >= 0 && clickedRow == selectedRow
        super.mouseDown(with: event)
        if wasAlreadySelected {
            onAlreadySelectedRowClick?(clickedRow)
        }
    }
}


final class ScopedFilterBannerView: NSView {
    private let detailLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let clearButton = InsightActionButton(title: "Clear", style: .quiet)
    private let allTimeButton = InsightActionButton(title: "All Time", style: .quiet)
    var onClear: (() -> Void)?
    var onAllTime: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Radius.r10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Theme.surfaceSubtle.cgColor
        detailLabel.font = Typography.system(12, .semibold)
        detailLabel.textColor = Theme.textPrimary
        detailLabel.lineBreakMode = .byTruncatingTail
        messageLabel.font = Typography.system(11.5, .regular)
        messageLabel.textColor = Theme.secondaryInk
        messageLabel.maximumNumberOfLines = 2
        messageLabel.isHidden = true
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        clearButton.setAccessibilityLabel("Clear scoped filter")
        allTimeButton.target = self
        allTimeButton.action = #selector(allTimePressed)
        allTimeButton.setAccessibilityLabel("All Time")
        allTimeButton.isHidden = true
        let textStack = NSStackView(views: [detailLabel, messageLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [clearButton, allTimeButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textStack)
        addSubview(buttons)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        layer?.backgroundColor = Theme.surfaceSubtle.cgColor
        detailLabel.textColor = Theme.textPrimary
        messageLabel.textColor = Theme.secondaryInk
    }

    func configure(detail: String, message: String?, loading: Bool, showsAllTime: Bool) {
        let detailText = loading ? "\(detail) · Loading…" : detail
        detailLabel.stringValue = detailText
        messageLabel.stringValue = message ?? ""
        messageLabel.isHidden = (message ?? "").isEmpty
        allTimeButton.isHidden = !showsAllTime
        clearButton.isHidden = false
        setAccessibilityLabel(message.map { "Scoped filter: \(detailText). \($0)" } ?? "Scoped filter: \(detailText)")
    }

    @objc private func clearPressed() { onClear?() }
    @objc private func allTimePressed() { onAllTime?() }
}

final class SongExplorerView: AppSurfaceView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var archive: SongsArchive?
    let sourcePath: String?
    private lazy var covers = CoverLibrary(sourcePath: sourcePath)
    private(set) var index: SongExplorerIndex?
    private var prepared: SongExplorerPreparedData?
    private(set) var query: String = ""
    private(set) var sort: SongSort = .plays
    private(set) var displayedSongs: [SongRecord] = []
    private(set) var selectedSongID: String?
    private(set) var isLoading = false
    private(set) var scopedSelection: HomeSelection?
    private var scopedRecords: [SongRecord]?
    private var scopedLoading = false
    private var scopedMessage: String?
    private var scopedShowsAllTime = false
    private var savedOrdinaryState: (query: String, sort: SongSort, selectedSongID: String?)?
    private let scopedBanner = ScopedFilterBannerView()
    private var hasBuiltScopedBanner = false
    var onClearScopedFilter: (() -> Void)?
    var onAllTime: (() -> Void)?
    var scopedLoadingForTesting: Bool { scopedLoading }
    var scopedMessageForTesting: String? { scopedMessage }
    var scopedShowsAllTimeForTesting: Bool { scopedShowsAllTime }
    let outliersMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    private var searchDebounceTask: Task<Void, Never>?
    private var searchGeneration: Int = 0
    /// Typing debounce for the search field. 150ms matches the house artwork
    /// scroll debounce scale (0.18s in AlbumArtView), slightly shorter for
    /// direct text feedback.
    static let searchDebounceIntervalNanoseconds: UInt64 = 150_000_000
    var onArchiveUpdated: ((SongsArchive?) -> Void)?
    var onOpenSongHistory: ((SongRecord) -> Void)?
    var onMetadataChanged: (() -> Void)?

    let countLabel = NSTextField(labelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    let searchField = NSSearchField()
    private let clearSearchButton = InsightActionButton(title: "Clear", style: .quiet)
    let sortControl = UtilityRangeControl(
        labels: SongSort.allCases.map(\.title),
        accessibilityLabels: SongSort.allCases.map { "Sort by \($0.title.lowercased())" },
        segmentWidths: [CGFloat](repeating: 56, count: SongSort.allCases.count),
        height: UtilityRangeControl.controlHeight
    )
    let listTable = SongExplorerTableView()
    let listScroll = NSScrollView()
    let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private let listEmptyContainer = NSView()
    private let listEmptyClearButton = InsightActionButton(title: "Show all songs", style: .quiet)
    let detailView = SongDetailView()
    let bodyView: SongExplorerBodyView
    let emptyStateTitleLabel = NSTextField(labelWithString: "")
    let emptyStateMessageLabel = NSTextField(wrappingLabelWithString: "")

    let listContainer = NSView()
    private let emptyStateView = NSView()
    private let loadingStateView = NSView()
    private let loadingSpinner = NSProgressIndicator()
    private let controlsRow = NSStackView()
    private let sortRow = NSStackView()
    private let contentStack = NSStackView()
    private let emptyIconWell = NSView()
    private var isProgrammaticSelection = false
    private var hasBuiltContent = false
    private var hasBuiltEmptyState = false
    private var hasBuiltLoadingState = false
    /// Test seam matching the app's Reduce Motion setting.
    var reduceMotionOverride: Bool?

    init(archive: SongsArchive?, sourcePath: String?, browser: Bool = false) {
        let normalized = archive.flatMap { SongsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let body = SongExplorerBodyView(listContainer: listContainer, detailView: detailView, browser: browser)
        self.bodyView = body
        super.init(frame: .zero)
        cornerRadius = Radius.r16
        fillColor = Theme.surface
        borderColor = Theme.divider
        borderWidth = 0.5
        shadowOpacity = 0.032
        setAccessibilityLabel("Song explorer")

        if let normalized {
            index = SongExplorerIndex(normalized.songs)
            buildContent()
            refreshResults(selectFirst: true)
        } else {
            let missing = archive == nil && !SongsArchive.hasSource(beside: sourcePath)
            configureEmptyMessage(missing: missing)
            buildEmptyState()
        }
    }

    init(prepared: SongExplorerPreparedData?, sourcePath: String?, loadAsync: Bool = false, browser: Bool = false) {
        self.sourcePath = sourcePath
        self.prepared = prepared
        self.archive = prepared?.archive
        self.index = prepared?.index
        let body = SongExplorerBodyView(listContainer: listContainer, detailView: detailView, browser: browser)
        self.bodyView = body
        super.init(frame: .zero)
        cornerRadius = Radius.r16
        fillColor = Theme.surface
        borderColor = Theme.divider
        borderWidth = 0.5
        shadowOpacity = 0.032
        setAccessibilityLabel("Song explorer")

        if prepared != nil {
            buildContent()
            refreshResults(selectFirst: true)
        } else if loadAsync, SongsArchive.hasSource(beside: sourcePath) {
            buildLoadingState()
            startAsyncLoad()
        } else {
            showEmptyState(missing: true)
        }
    }

    deinit {
        loadTask?.cancel()
        searchDebounceTask?.cancel()
    }

    required init?(coder: NSCoder) { fatalError() }

    func cancelLoading() {
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingStateView.removeFromSuperview()
    }

    /// Starts (or restarts) loading `songs.json` off the main thread with caching.
    func startAsyncLoad() {
        cancelLoading()
        guard let sourcePath, SongsArchive.hasSource(beside: sourcePath) else {
            clearLoadedData()
            showEmptyState(missing: true)
            onArchiveUpdated?(nil)
            return
        }
        let generation = loadGeneration
        isLoading = true
        emptyStateView.removeFromSuperview()
        if hasBuiltContent {
            contentStack.isHidden = true
        }
        buildLoadingState()
        loadingSpinner.startAnimation(nil)
        loadTask = Task { [weak self] in
            let result = await SongsArchive.loadPrepared(beside: sourcePath)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == generation else { return }
                self.loadTask = nil
                self.isLoading = false
                self.loadingSpinner.stopAnimation(nil)
                self.loadingStateView.removeFromSuperview()
                switch result {
                case let .loaded(data):
                    self.applyPrepared(data)
                case .missing:
                    self.clearLoadedData()
                    self.showEmptyState(missing: true)
                    self.onArchiveUpdated?(nil)
                case .invalid:
                    self.clearLoadedData()
                    self.showEmptyState(missing: false)
                    self.onArchiveUpdated?(nil)
                case .cancelled:
                    if !self.hasBuiltContent && self.archive == nil {
                        self.showEmptyState(missing: true)
                        self.onArchiveUpdated?(nil)
                    }
                }
            }
        }
    }

    private func clearLoadedData() {
        prepared = nil
        archive = nil
        index = nil
        if scopedSelection != nil {
            if hasBuiltContent {
                updateSourceLabel()
                refreshResults(selectFirst: false)
            }
            onMetadataChanged?()
            return
        }
        displayedSongs = []
        selectedSongID = nil
        if hasBuiltContent {
            contentStack.isHidden = true
            countLabel.stringValue = ""
            sourceLabel.stringValue = ""
            onMetadataChanged?()
            detailView.update(song: nil)
            listTable.reloadData()
        }
    }

    func applyPrepared(_ data: SongExplorerPreparedData) {
        cancelLoading()
        loadingStateView.removeFromSuperview()
        emptyStateView.removeFromSuperview()
        self.prepared = data
        self.archive = data.archive
        self.index = data.index
        if !hasBuiltContent {
            buildContent()
        } else {
            fillColor = .clear
            borderWidth = 0
            shadowOpacity = 0
            contentStack.isHidden = false
            updateSourceLabel()
        }
        refreshResults(selectFirst: selectedSongID == nil)
        Motion.pulse(contentStack, from: 0.86, duration: Motion.quick, curve: .enter, key: "motion.explorerLoaded")
        onArchiveUpdated?(data.archive)
    }

    private func showEmptyState(missing: Bool) {
        if scopedSelection != nil { return }
        fillColor = Theme.surface
        borderWidth = 0.5
        shadowOpacity = 0.032
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingStateView.removeFromSuperview()
        if hasBuiltContent {
            contentStack.isHidden = true
        }
        configureEmptyMessage(missing: missing)
        if !hasBuiltEmptyState {
            buildEmptyState()
        } else if emptyStateView.superview == nil {
            addSubview(emptyStateView)
            NSLayoutConstraint.activate([
                emptyStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
                emptyStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
                emptyStateView.topAnchor.constraint(equalTo: topAnchor),
                emptyStateView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
        emptyStateView.isHidden = false
        Motion.pulse(emptyStateView, from: 0.86, duration: Motion.quick, curve: .enter, key: "motion.explorerEmpty")
    }

    private func buildLoadingState() {
        if !hasBuiltLoadingState {
            hasBuiltLoadingState = true
            loadingStateView.translatesAutoresizingMaskIntoConstraints = false

            loadingSpinner.style = .spinning
            loadingSpinner.controlSize = .small
            loadingSpinner.isDisplayedWhenStopped = false
            loadingSpinner.translatesAutoresizingMaskIntoConstraints = false

            let heading = NSTextField(labelWithString: "Song explorer")
            heading.font = Typography.system(16.5, .semibold)
            heading.textColor = Theme.textPrimary
            heading.translatesAutoresizingMaskIntoConstraints = false

            let caption = NSTextField(labelWithString: "Loading song history…")
            caption.font = Typography.system(12.5, .regular)
            caption.textColor = Theme.secondaryInk
            caption.translatesAutoresizingMaskIntoConstraints = false

            let row = NSStackView(views: [loadingSpinner, caption])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false

            loadingStateView.addSubview(heading)
            loadingStateView.addSubview(row)
            let minHeight = loadingStateView.heightAnchor.constraint(greaterThanOrEqualToConstant: 260)
            minHeight.priority = .defaultHigh
            let preferredHeight = loadingStateView.heightAnchor.constraint(equalToConstant: 260)
            preferredHeight.priority = .defaultHigh
            NSLayoutConstraint.activate([
                minHeight,
                preferredHeight,
                heading.leadingAnchor.constraint(equalTo: loadingStateView.leadingAnchor, constant: 20),
                heading.topAnchor.constraint(equalTo: loadingStateView.topAnchor, constant: 18),
                row.centerXAnchor.constraint(equalTo: loadingStateView.centerXAnchor),
                row.centerYAnchor.constraint(equalTo: loadingStateView.centerYAnchor)
            ])
        }
        if loadingStateView.superview == nil {
            addSubview(loadingStateView)
            NSLayoutConstraint.activate([
                loadingStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
                loadingStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
                loadingStateView.topAnchor.constraint(equalTo: topAnchor),
                loadingStateView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
        loadingSpinner.startAnimation(nil)
    }


    private func configureHeader() {
        countLabel.font = Typography.system(bodyView.browser ? 12 : 11.5, .medium)
        countLabel.textColor = bodyView.browser ? Theme.secondaryInk : Theme.mutedInk
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sourceLabel.font = Typography.system(bodyView.browser ? 12 : 11, .regular)
        sourceLabel.textColor = bodyView.browser ? Theme.mutedInk : Theme.secondaryInk
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.setAccessibilityLabel("Song explorer source")
        updateSourceLabel()
    }

    func beginScopedFilter(_ selection: HomeSelection) {
        if scopedSelection == nil {
            savedOrdinaryState = (query: query, sort: sort, selectedSongID: selectedSongID)
        }
        scopedSelection = selection
        scopedRecords = []
        scopedLoading = true
        scopedMessage = nil
        scopedShowsAllTime = false
        query = ""
        searchField.stringValue = ""
        clearSearchButton.isHidden = true
        sort = selection.measure == .plays ? .plays : .time
        sortControl.selectedSegment = sort.rawValue
        selectedSongID = nil
        if !hasBuiltContent {
            emptyStateView.removeFromSuperview()
            loadingStateView.removeFromSuperview()
            buildContent()
        }
        if hasBuiltContent {
            contentStack.isHidden = false
            updateSourceLabel()
            updateScopedBanner()
            refreshResults(selectFirst: false)
        }
    }

    func applyScopedSongs(selection: HomeSelection, records: [SongRecord], message: String? = nil) {
        guard scopedSelection == selection else { return }
        scopedRecords = records
        scopedLoading = false
        scopedMessage = message
        scopedShowsAllTime = false
        if !hasBuiltContent {
            emptyStateView.removeFromSuperview()
            loadingStateView.removeFromSuperview()
            buildContent()
        }
        if hasBuiltContent {
            contentStack.isHidden = false
            updateSourceLabel()
            updateScopedBanner()
            refreshResults(selectFirst: false)
        }
    }

    func applyScopedUnavailable(selection: HomeSelection, message: String) {
        guard scopedSelection == selection else { return }
        scopedRecords = []
        scopedLoading = false
        scopedMessage = message
        scopedShowsAllTime = true
        if !hasBuiltContent {
            emptyStateView.removeFromSuperview()
            loadingStateView.removeFromSuperview()
            buildContent()
        }
        if hasBuiltContent {
            contentStack.isHidden = false
            updateSourceLabel()
            updateScopedBanner()
            refreshResults(selectFirst: false)
        }
    }

    func clearScopedFilter() {
        guard scopedSelection != nil else { return }
        let saved = savedOrdinaryState
        scopedSelection = nil
        scopedRecords = nil
        scopedLoading = false
        scopedMessage = nil
        scopedShowsAllTime = false
        savedOrdinaryState = nil
        if let saved {
            query = saved.query
            searchField.stringValue = saved.query
            sort = saved.sort
            sortControl.selectedSegment = saved.sort.rawValue
            selectedSongID = saved.selectedSongID
            clearSearchButton.isHidden = saved.query.isEmpty
        }
        updateScopedBanner()
        if hasBuiltContent {
            updateSourceLabel()
            refreshResults(selectFirst: false)
        }
    }

    private func updateScopedBanner() {
        guard hasBuiltScopedBanner else { return }
        guard let selection = scopedSelection else {
            scopedBanner.isHidden = true
            return
        }
        scopedBanner.isHidden = false
        scopedBanner.configure(
            detail: selection.filterSummary,
            message: scopedMessage,
            loading: scopedLoading,
            showsAllTime: scopedShowsAllTime
        )
    }

    func selectSong(id: String) {
        guard hasBuiltContent else { return }
        flushPendingSearchDebounce()
        let targetID: String
        if scopedSelection != nil {
            guard let target = scopedRecords?.first(where: { $0.id == id || $0.memberIDs.contains(id) }) else { return }
            targetID = target.id
        } else {
            guard let index, let target = index.song(matchingID: id) else { return }
            targetID = target.id
        }
        if !displayedSongs.contains(where: { $0.id == targetID }) {
            if !query.isEmpty {
                query = ""
                searchField.stringValue = ""
                clearSearchButton.isHidden = true
                displayedSongs = results(matching: "", sort: sort)
                let total = scopedSelection != nil ? (scopedRecords?.count ?? 0) : (index?.songs.count ?? 0)
                countLabel.stringValue = "\(total) \(total == 1 ? "song" : "songs")"
                listTable.reloadData()
                listEmptyLabel.isHidden = true
                listEmptyContainer.isHidden = true
            }
        }
        guard let row = displayedSongs.firstIndex(where: { $0.id == targetID }) else { return }
        if listTable.selectedRow != row {
            isProgrammaticSelection = true
            listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            listTable.scrollRowToVisible(row)
            isProgrammaticSelection = false
        }
        let song = displayedSongs[row]
        selectedSongID = song.id
        if !bodyView.browser, detailView.song != song {
            detailView.update(song: song)
        }
        updateExplorerAccessibility(selectionTitle: song.title)
        revealSelectedDetailIfNeeded(animated: true)
    }

    /// Navigates by exact song identity when it exists in the archive, clearing
    /// a query that would hide it. A nil or absent ID never forces a wrong
    /// selection; a supplied query instead prefills the explorer search.
    func select(songID: String? = nil, query requestedQuery: String? = nil) {
        guard hasBuiltContent else { return }
        flushPendingSearchDebounce()
        func lookup(_ raw: String) -> SongRecord? {
            if scopedSelection != nil {
                return scopedRecords?.first { $0.id == raw || $0.memberIDs.contains(raw) }
            }
            return index?.song(matchingID: raw)
        }
        let targetID: String?
        if let songID, let target = lookup(songID) {
            targetID = target.id
        } else if let trimmed = songID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  let target = lookup(trimmed) {
            targetID = target.id
        } else {
            targetID = nil
        }
        let normalizedQuery = requestedQuery?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let targetID {
            if let normalizedQuery {
                let queryKeepsTarget = results(matching: normalizedQuery, sort: sort).contains { $0.id == targetID }
                if queryKeepsTarget {
                    setSearchQuery(normalizedQuery)
                } else if !query.isEmpty {
                    setSearchQuery("")
                }
            }
            selectSong(id: targetID)
        } else if let normalizedQuery {
            setSearchQuery(normalizedQuery)
        }
    }

    private func results(matching query: String, sort: SongSort) -> [SongRecord] {
        if let scopedRecords {
            let tokens = SongExplorerIndex.tokens(for: query)
            let filtered: [SongRecord]
            if tokens.isEmpty {
                filtered = scopedRecords
            } else {
                filtered = scopedRecords.filter { song in
                    let title = FormatSupport.fold(song.title)
                    let artist = song.displayArtist.map(FormatSupport.fold) ?? ""
                    return tokens.allSatisfy { title.contains($0) || artist.contains($0) }
                }
            }
            return filtered.sorted { lhs, rhs in
                switch sort {
                case .plays:
                    if lhs.hasUnknownPlayCounts != rhs.hasUnknownPlayCounts {
                        return !lhs.hasUnknownPlayCounts
                    }
                    if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                    if lhs.totalMilliseconds != rhs.totalMilliseconds {
                        return lhs.totalMilliseconds > rhs.totalMilliseconds
                    }
                case .time:
                    if lhs.totalMilliseconds != rhs.totalMilliseconds {
                        return lhs.totalMilliseconds > rhs.totalMilliseconds
                    }
                    if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                case .skips:
                    if lhs.hasUnknownPlayCounts != rhs.hasUnknownPlayCounts {
                        return !lhs.hasUnknownPlayCounts
                    }
                    if lhs.totalSkips != rhs.totalSkips { return lhs.totalSkips > rhs.totalSkips }
                    if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                    if lhs.totalMilliseconds != rhs.totalMilliseconds {
                        return lhs.totalMilliseconds > rhs.totalMilliseconds
                    }
                }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                let la = lhs.displayArtist ?? "", ra = rhs.displayArtist ?? ""
                if la != ra { return la < ra }
                return lhs.id < rhs.id
            }
        }
        if let prepared {
            return prepared.results(query: query, sort: sort)
        }
        guard let index else { return [] }
        return index.results(query: query, sort: sort)
    }

    private func updateSourceLabel() {
        if let selection = scopedSelection {
            sourceLabel.stringValue = "Scoped · \(selection.filterSummary)"
            sourceLabel.setAccessibilityLabel("Scoped song source: \(selection.filterSummary)")
            sourceLabel.toolTip = "Showing the temporary Overview filter. Clear it to return to your ordinary Songs view."
            onMetadataChanged?()
            return
        }
        guard let archive else { return }
        let display: String
        if let through = archive.through {
            let throughText = CivilDate.parseISO(through)?.monthDayYear ?? through
            display = "Through \(throughText)"
        } else {
            display = "Activity only"
        }
        let provenance = SongsPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: archive.through,
            songCount: index?.songs.count ?? archive.songs.count
        )
        sourceLabel.stringValue = display
        sourceLabel.setAccessibilityLabel("Song explorer source: \(provenance)")
        sourceLabel.toolTip = sourcePath.map {
            "\(provenance)\n\($0)\n\(ListeningDatabaseLocation.fileName) · all songs with monthly plays, skips and time"
        } ?? provenance
        onMetadataChanged?()
    }

    private func configureSearchAndSort() {
        searchField.placeholderString = "Search all songs & artists"
        searchField.controlSize = .regular
        searchField.font = Typography.system(12.5, .regular)
        // Per-keystroke action sends are off so the debounced delegate path is
        // the sole typing entry point; explicit submission (Return/search
        // button) still sends searchChanged synchronously.
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.toolTip = "Search every song title and artist in listening.duckdb, beyond the top 100"
        searchField.setAccessibilityLabel("Search all songs and artists")
        searchField.setAccessibilityHelp("Filters every song in listening.duckdb by title and artist. Press Escape or use the clear button to restore all songs.")
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearch)
        clearSearchButton.isHidden = true
        clearSearchButton.toolTip = "Restore all songs (Esc)"
        clearSearchButton.setAccessibilityLabel("Clear song explorer search")

        sortControl.target = self
        sortControl.action = #selector(sortChanged(_:))
        sortControl.selectedSegment = sort.rawValue
        sortControl.setAccessibilityLabel("Sort all songs")
        sortControl.setAccessibilityHelp("Sort matching songs by plays, time, skips, or title.")
        for (index, option) in SongSort.allCases.enumerated() {
            sortControl.setToolTip("Sort all matching songs by \(option.title.lowercased())", forSegment: index)
        }
        sortControl.setContentHuggingPriority(.required, for: .horizontal)
        sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 10
        controlsRow.addArrangedSubview(searchField)
        if !bodyView.browser {
            controlsRow.addArrangedSubview(clearSearchButton)
            controlsRow.addArrangedSubview(sortControl)
        } else {
            clearSearchButton.isHidden = true
            sortRow.orientation = .horizontal
            sortRow.alignment = .centerY
            sortRow.spacing = 12
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            sortRow.addArrangedSubview(outliersMenu)
            sortRow.addArrangedSubview(spacer)
            sortRow.addArrangedSubview(sortControl)
        }
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        listContainer.setLayerBackground(bodyView.browser ? .clear : Theme.sidebar)
        listContainer.setLayerBorder(Theme.divider.withAlphaComponent(0.6))
        emptyIconWell.setLayerBackground(Theme.raspberryTint)
        sortControl.refreshAppearance()
    }

    @objc private func clickedSong(_ table: NSTableView) {
        guard table.clickedRow >= 0, table.clickedRow == table.selectedRow else { return }
        listTable.onActivate?()
    }

    private func configureList() {
        if bodyView.browser {
            listTable.target = self
            listTable.action = #selector(clickedSong(_:))
            listTable.onActivate = { [weak self] in
                guard let self, displayedSongs.indices.contains(listTable.selectedRow) else { return }
                onOpenSongHistory?(displayedSongs[listTable.selectedRow])
            }
        }
        // Calm tonal surface without a heavy double border inside the card.
        listContainer.wantsLayer = true
        listContainer.layer?.cornerRadius = Radius.r12
        listContainer.layer?.cornerCurve = .continuous
        listContainer.setLayerBackground(bodyView.browser ? .clear : Theme.sidebar)
        listContainer.setLayerBorder(Theme.divider.withAlphaComponent(0.6))
        listContainer.layer?.borderWidth = bodyView.browser ? 0 : 0.5

        listTable.backgroundColor = .clear
        listTable.rowHeight = 54
        listTable.intercellSpacing = NSSize(width: 0, height: 0)
        listTable.selectionHighlightStyle = .regular
        listTable.allowsMultipleSelection = false
        listTable.allowsEmptySelection = true
        listTable.headerView = nil
        listTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        listTable.setAccessibilityLabel("Songs")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("song"))
        column.title = "Song"
        column.width = 360
        column.minWidth = 180
        column.resizingMask = .autoresizingMask
        listTable.addTableColumn(column)
        listTable.dataSource = self
        listTable.delegate = self
        listTable.onAlreadySelectedRowClick = { [weak self] _ in
            self?.revealSelectedDetailIfNeeded(animated: true)
        }

        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder
        listScroll.hasVerticalScroller = true
        listScroll.hasHorizontalScroller = false
        listScroll.autohidesScrollers = true
        listScroll.documentView = listTable
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(listScroll)

        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        emptyIcon.contentTintColor = Theme.mutedInk
        emptyIcon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false

        listEmptyLabel.font = Typography.system(12.5, .regular)
        listEmptyLabel.textColor = Theme.secondaryInk
        listEmptyLabel.alignment = .center
        listEmptyLabel.maximumNumberOfLines = 0
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        listEmptyClearButton.target = self
        listEmptyClearButton.action = #selector(clearSearch)
        listEmptyClearButton.setAccessibilityLabel("Show all songs")
        listEmptyClearButton.translatesAutoresizingMaskIntoConstraints = false

        let emptyStack = NSStackView(views: [emptyIcon, listEmptyLabel, listEmptyClearButton])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 6
        emptyStack.translatesAutoresizingMaskIntoConstraints = false

        listEmptyContainer.translatesAutoresizingMaskIntoConstraints = false
        listEmptyContainer.addSubview(emptyStack)
        listContainer.addSubview(listEmptyContainer)

        NSLayoutConstraint.activate([
            listScroll.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
            listScroll.topAnchor.constraint(equalTo: listContainer.topAnchor, constant: 4),
            listScroll.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: -4),

            listEmptyContainer.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor, constant: 18),
            listEmptyContainer.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: -18),
            listEmptyContainer.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
            emptyStack.leadingAnchor.constraint(equalTo: listEmptyContainer.leadingAnchor),
            emptyStack.trailingAnchor.constraint(equalTo: listEmptyContainer.trailingAnchor),
            emptyStack.topAnchor.constraint(equalTo: listEmptyContainer.topAnchor),
            emptyStack.bottomAnchor.constraint(equalTo: listEmptyContainer.bottomAnchor),
            listEmptyLabel.widthAnchor.constraint(equalTo: emptyStack.widthAnchor)
        ])
    }

    private func buildContent() {
        detailView.covers = covers
        hasBuiltContent = true
        configureHeader()
        configureSearchAndSort()
        configureList()

        fillColor = .clear
        borderWidth = 0
        shadowOpacity = 0
        refreshAppearance()
        outliersMenu.controlSize = .small
        outliersMenu.setAccessibilityLabel("Song highlights")
        let outliersWidth = outliersMenu.widthAnchor.constraint(equalToConstant: 130)
        outliersWidth.priority = .init(999)
        outliersWidth.isActive = true
        let headerRow = NSStackView(views: bodyView.browser ? [] : [countLabel, sourceLabel, NSView(), outliersMenu])
        headerRow.alignment = .centerY
        headerRow.spacing = 12
        detailView.onOpenHistory = { [weak self] song in
            self?.onOpenSongHistory?(song)
        }
        if !hasBuiltScopedBanner {
            hasBuiltScopedBanner = true
            scopedBanner.onClear = { [weak self] in self?.onClearScopedFilter?() }
            scopedBanner.onAllTime = { [weak self] in self?.onAllTime?() }
            contentStack.addArrangedSubview(scopedBanner)
        }
        contentStack.addArrangedSubview(controlsRow)
        if bodyView.browser {
            contentStack.addArrangedSubview(sortRow)
        } else {
            contentStack.addArrangedSubview(headerRow)
        }
        contentStack.addArrangedSubview(bodyView)
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 9
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.isHidden = false
        for fixed in (bodyView.browser ? [controlsRow, sortRow] : [headerRow, controlsRow]) {
            fixed.setContentHuggingPriority(.required, for: .vertical)
            fixed.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        addSubview(contentStack)

        let searchMin = searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180)
        searchMin.priority = NSLayoutConstraint.Priority(499)

        var constraints: [NSLayoutConstraint] = [
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: topAnchor),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            controlsRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            scopedBanner.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            bodyView.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            searchMin,
            searchField.heightAnchor.constraint(equalToConstant: 28)
        ]
        if bodyView.browser {
            constraints.append(sortRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor))
            constraints.append(searchField.widthAnchor.constraint(equalTo: controlsRow.widthAnchor))
        } else {
            constraints.append(headerRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        // Prefer the card's natural content height inside scroll containers
        // without preventing a fixed-size host from giving it extra room.
        let fitBottom = contentStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        fitBottom.priority = bodyView.browser ? .required : .init(749)
        fitBottom.isActive = true
    }

    private func configureEmptyMessage(missing: Bool) {
        emptyStateTitleLabel.stringValue = missing ? "Song history not found" : "Song history unavailable"
        emptyStateMessageLabel.stringValue = missing
            ? "Import your listening history to see month-by-month plays and skips."
            : "Your song history could not be read. Import your listening history again."
        emptyStateMessageLabel.toolTip = missing
            ? "Expected songs data in listening.duckdb."
            : "Check listening.duckdb for schema version 2, song views, a valid through date (when Daily Tracks is available), unique songs and valid monthly counts."
    }

    private func buildEmptyState() {
        hasBuiltEmptyState = true
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyStateView)

        let iconWell = emptyIconWell
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(Theme.raspberryTint)
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        let icon = StateSymbolView(image: NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!)
        icon.contentTintColor = Theme.raspberryDeep
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyStateTitleLabel.font = Typography.system(21, .bold)
        emptyStateTitleLabel.textColor = Theme.textPrimary
        emptyStateTitleLabel.lineBreakMode = .byWordWrapping
        emptyStateTitleLabel.maximumNumberOfLines = 0
        emptyStateTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyStateMessageLabel.font = Typography.system(13, .regular)
        emptyStateMessageLabel.textColor = Theme.textSecondary
        emptyStateMessageLabel.maximumNumberOfLines = 0
        emptyStateMessageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [emptyStateTitleLabel, emptyStateMessageLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let messageRow = NSStackView(views: [iconWell, textStack])
        messageRow.orientation = .horizontal
        messageRow.alignment = .top
        messageRow.spacing = 14
        messageRow.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.addSubview(messageRow)

        let minHeight = emptyStateView.heightAnchor.constraint(greaterThanOrEqualToConstant: 112)
        minHeight.priority = .defaultHigh
        let preferredHeight = emptyStateView.heightAnchor.constraint(equalToConstant: 128)
        preferredHeight.priority = .defaultHigh
        emptyStateView.setContentHuggingPriority(.defaultHigh, for: .vertical)
        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: bottomAnchor),
            minHeight,
            preferredHeight,

            iconWell.widthAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            iconWell.heightAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            messageRow.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 20),
            messageRow.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -20),
            messageRow.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            messageRow.topAnchor.constraint(greaterThanOrEqualTo: emptyStateView.topAnchor, constant: 20),
            textStack.trailingAnchor.constraint(equalTo: messageRow.trailingAnchor),
            emptyStateTitleLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            emptyStateMessageLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }


    func setSearchQuery(_ value: String) {
        cancelPendingSearchDebounce()
        if searchField.stringValue != value {
            searchField.stringValue = value
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != trimmed else { return }
        query = trimmed
        refreshResults(selectFirst: false)
    }

    @objc func clearSearch() {
        setSearchQuery("")
    }

    func setSort(_ newSort: SongSort) {
        guard sort != newSort || sortControl.selectedSegment != newSort.rawValue else { return }
        sort = newSort
        sortControl.selectedSegment = newSort.rawValue
        refreshResults(selectFirst: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        scheduleSearchDebounce()
    }

    /// Coalesces keystrokes: each new keystroke cancels the pending refresh
    /// and bumps the generation, so only the final text refreshes results.
    private func scheduleSearchDebounce() {
        searchDebounceTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        searchDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: SongExplorerView.searchDebounceIntervalNanoseconds)
            } catch {
                return
            }
            await MainActor.run {
                guard let self, self.searchGeneration == generation else { return }
                self.searchDebounceTask = nil
                self.setSearchQuery(self.searchField.stringValue)
            }
        }
    }

    private func cancelPendingSearchDebounce() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        searchGeneration &+= 1
    }

    /// Applies a pending debounced keystroke synchronously so immediate
    /// (non-keystroke) refreshes see the latest typed query.
    private func flushPendingSearchDebounce() {
        guard searchDebounceTask != nil else { return }
        cancelPendingSearchDebounce()
        setSearchQuery(searchField.stringValue)
    }

    /// Query-only consume used at the top of refreshResults: the refresh that
    /// follows applies the latest typed text exactly once.
    private func consumePendingSearchDebounceForRefresh() {
        guard searchDebounceTask != nil else { return }
        cancelPendingSearchDebounce()
        query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField, commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        let hadText = !query.isEmpty || !searchField.stringValue.isEmpty
        if hadText {
            clearSearch()
            window?.makeFirstResponder(nil)
            return true
        }
        window?.makeFirstResponder(nil)
        return false
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        setSearchQuery(sender.stringValue)
    }

    @objc private func sortChanged(_ sender: NSSegmentedControl) {
        guard let option = SongSort(rawValue: sender.selectedSegment) else { return }
        setSort(option)
    }

    private func refreshResults(selectFirst: Bool) {
        guard hasBuiltContent else { return }
        consumePendingSearchDebounceForRefresh()
        if scopedSelection != nil {
            displayedSongs = results(matching: query, sort: sort)
            let total = scopedRecords?.count ?? 0
            let hideControls = total == 0 && query.isEmpty
            controlsRow.isHidden = hideControls
            sortRow.isHidden = hideControls
            clearSearchButton.isHidden = true
            let countText = query.isEmpty
                ? "\(total) \(total == 1 ? "song" : "songs")"
                : "\(displayedSongs.count) of \(total) \(total == 1 ? "song" : "songs")"
            if countLabel.stringValue != countText { countLabel.stringValue = countText }
            onMetadataChanged?()
            listTable.reloadData()
            if displayedSongs.isEmpty {
                let message: String
                if scopedLoading {
                    message = "Loading scoped songs…"
                } else if let scopedMessage, !scopedMessage.isEmpty {
                    message = scopedMessage
                } else if total == 0 {
                    message = "No songs recorded in this selection."
                } else {
                    message = "No songs match \"\(query)\" in this selection."
                }
                if listEmptyLabel.stringValue != message { listEmptyLabel.stringValue = message }
                listEmptyClearButton.isHidden = true
                listEmptyLabel.isHidden = false
                listEmptyContainer.isHidden = false
                selectedSongID = nil
                if detailView.song != nil { detailView.update(song: nil) }
                updateExplorerAccessibility(selectionTitle: nil)
                return
            }
            listEmptyLabel.isHidden = true
            listEmptyContainer.isHidden = true
            if let selectedSongID,
               let row = displayedSongs.firstIndex(where: { $0.id == selectedSongID }) {
                if listTable.selectedRow != row {
                    isProgrammaticSelection = true
                    listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    isProgrammaticSelection = false
                }
                let song = displayedSongs[row]
                if detailView.song != song { detailView.update(song: song) }
                updateExplorerAccessibility(selectionTitle: song.title)
            } else {
                selectedSongID = nil
                if listTable.selectedRow != -1 { listTable.deselectAll(nil) }
                updateExplorerAccessibility(selectionTitle: nil)
            }
            return
        }
        guard let index else { return }
        if let prepared {
            displayedSongs = prepared.results(query: query, sort: sort)
        } else {
            displayedSongs = index.results(query: query, sort: sort)
        }
        let total = index.songs.count
        if bodyView.browser {
            let hideControls = total == 0 && query.isEmpty
            controlsRow.isHidden = hideControls
            sortRow.isHidden = hideControls
            clearSearchButton.isHidden = true
        } else if clearSearchButton.isHidden != query.isEmpty {
            clearSearchButton.isHidden = query.isEmpty
        }

        let countText = query.isEmpty
            ? "\(total) \(total == 1 ? "song" : "songs")"
            : "\(displayedSongs.count) of \(total) \(total == 1 ? "song" : "songs")"
        if countLabel.stringValue != countText { countLabel.stringValue = countText }
        onMetadataChanged?()

        listTable.reloadData()
        if displayedSongs.isEmpty {
            if total == 0 {
                if listEmptyLabel.stringValue != "No songs recorded yet." {
                    listEmptyLabel.stringValue = "No songs recorded yet."
                }
                listEmptyClearButton.isHidden = true
            } else {
                let message = "No songs match \"\(query)\". Search titles and artists across all \(total) songs."
                if listEmptyLabel.stringValue != message {
                    listEmptyLabel.stringValue = message
                }
                listEmptyClearButton.isHidden = query.isEmpty
            }
            listEmptyLabel.isHidden = false
            listEmptyContainer.isHidden = false
            selectedSongID = nil
            if detailView.song != nil {
                detailView.update(song: nil)
            }
            updateExplorerAccessibility(selectionTitle: nil)
            return
        }
        listEmptyLabel.isHidden = true
        listEmptyContainer.isHidden = true

        if bodyView.browser && (selectFirst || query.isEmpty && selectedSongID == nil) {
            listTable.deselectAll(nil)
            selectedSongID = nil
            updateExplorerAccessibility()
            return
        }
        let row: Int
        if !selectFirst, let selectedSongID,
           let existing = displayedSongs.firstIndex(where: { $0.id == selectedSongID }) {
            row = existing
        } else {
            row = 0
        }
        if listTable.selectedRow != row {
            isProgrammaticSelection = true
            listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            listTable.scrollRowToVisible(row)
            isProgrammaticSelection = false
        }
        let song = displayedSongs[row]
        selectedSongID = song.id
        if !bodyView.browser, detailView.song != song {
            detailView.update(song: song)
        }
        Motion.pulse(listScroll, from: 0.92, duration: Motion.micro, curve: .enter, key: "motion.explorerResults")
        updateExplorerAccessibility(selectionTitle: song.title)
    }

    private func updateExplorerAccessibility(selectionTitle: String? = nil) {
        let title: String?
        if let selectionTitle {
            title = selectionTitle
        } else {
            title = displayedSongs.first(where: { $0.id == selectedSongID })?.title
        }
        let selectionText = title.map { "Selected \($0)." } ?? "No song selected."
        let label = "Song explorer. \(countLabel.stringValue). \(selectionText)"
        if accessibilityLabel() != label {
            setAccessibilityLabel(label)
        }
    }


    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === listTable { return displayedSongs.count }
        return detailView.displayedMonths.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === listTable, displayedSongs.indices.contains(row) else { return nil }
        let cell: SongListCellView
        if let reused = tableView.makeView(withIdentifier: SongListCellView.identifier, owner: self) as? SongListCellView {
            cell = reused
        } else {
            cell = SongListCellView()
            cell.identifier = SongListCellView.identifier
        }
        cell.configure(song: displayedSongs[row], sort: sort, isLast: row == displayedSongs.count - 1, covers: covers,
                       rank: bodyView.browser ? row + 1 : nil, leader: displayedSongs.first)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableView === listTable else { return nil }
        if let reused = tableView.makeView(withIdentifier: SongTableRowView.identifier, owner: self) as? SongTableRowView {
            return reused
        }
        let rowView = SongTableRowView()
        rowView.identifier = SongTableRowView.identifier
        return rowView
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let table = notification.object as? NSTableView, table === listTable else { return }
        let row = listTable.selectedRow
        guard displayedSongs.indices.contains(row) else {
            selectedSongID = nil
            if detailView.song != nil {
                detailView.update(song: nil)
            }
            updateExplorerAccessibility(selectionTitle: nil)
            return
        }
        let song = displayedSongs[row]
        selectedSongID = song.id
        if !bodyView.browser, detailView.song != song {
            detailView.update(song: song)
        }
        updateExplorerAccessibility(selectionTitle: song.title)
        revealSelectedDetailIfNeeded(animated: true)
    }

    func revealSelectedDetailIfNeeded(animated: Bool = true) {
        guard bodyView.isCompact, detailView.song != nil else { return }
        layoutSubtreeIfNeeded()
        bodyView.layoutSubtreeIfNeeded()
        guard let scrollView = detailView.enclosingScrollView,
              let document = scrollView.documentView else { return }
        scrollView.layoutSubtreeIfNeeded()
        document.layoutSubtreeIfNeeded()
        let detailRect = detailView.convert(detailView.bounds, to: document)
        guard detailRect.width > 0, detailRect.height > 0 else { return }
        let clip = scrollView.contentView
        let visible = scrollView.documentVisibleRect
        let margin: CGFloat = 14
        if detailRect.minY >= visible.minY + margin && detailRect.maxY <= visible.maxY - margin {
            return
        }
        let documentHeight = max(document.bounds.height, document.frame.height)
        let maxY = max(0, documentHeight - clip.bounds.height)
        var targetY: CGFloat
        if detailRect.height + margin * 2 <= clip.bounds.height {
            targetY = detailRect.minY - margin
            if detailRect.maxY > targetY + clip.bounds.height - margin {
                targetY = detailRect.maxY - clip.bounds.height + margin
            }
        } else {
            targetY = detailRect.minY - margin
        }
        targetY = min(max(targetY, 0), maxY)
        let target = NSPoint(x: clip.bounds.origin.x, y: targetY)
        guard abs(clip.bounds.origin.y - targetY) > 0.5 else { return }
        let reduced = Motion.reducedMotion(reduceMotionOverride) || !animated || window?.isVisible != true
        if reduced {
            clip.setBoundsOrigin(target)
            scrollView.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.standard
                context.timingFunction = Motion.timingFunction(.standard)
                context.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            }
            scrollView.reflectScrolledClipView(clip)
        }
    }


    private var lastTableFitWidth: CGFloat = -1

    override func layout() {
        super.layout()
        guard hasBuiltContent else { return }
        let width = listScroll.bounds.width
        if abs(width - lastTableFitWidth) > 0.5 {
            lastTableFitWidth = width
            listTable.sizeLastColumnToFit()
        }
    }
}
