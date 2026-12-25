import AppKit
import QuartzCore

// MARK: - Adaptive body

final class SongExplorerBodyView: NSView {
    let listContainer: NSView
    let detailView: SongDetailView
    private(set) var isCompact = false
    private var heightConstraint: NSLayoutConstraint?
    private var horizontalConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []

    init(listContainer: NSView, detailView: SongDetailView) {
        self.listContainer = listContainer
        self.detailView = detailView
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        detailView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(listContainer)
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
        compactConstraints = [
            listContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            listContainer.topAnchor.constraint(equalTo: topAnchor),
            listContainer.heightAnchor.constraint(equalToConstant: Self.compactListHeight),

            detailView.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailView.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailView.topAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: Self.gap),
            detailView.heightAnchor.constraint(equalToConstant: Self.compactDetailHeight)
        ]

        // Use .defaultHigh so fixed-height test hosts never trigger constraint conflicts.
        let height = heightAnchor.constraint(equalToConstant: Self.horizontalHeight)
        height.priority = .defaultHigh
        heightConstraint = height
        height.isActive = true
        NSLayoutConstraint.activate(horizontalConstraints)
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
        let targetHeight = compact ? Self.compactHeight : Self.horizontalHeight
        if heightConstraint?.constant != targetHeight {
            heightConstraint?.constant = targetHeight
        }
    }
}

/// Table subclass that also reports clicks on an already-selected row so the
/// compact Song Explorer can reveal its detail card without waiting for a
/// selection change.
final class SongExplorerTableView: NSTableView {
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

// MARK: - Song explorer

final class SongExplorerView: InsightSurfaceView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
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
    private(set) var behaviorArchive: SongBehaviorArchive?
    private(set) var behaviorLoadState: SongBehaviorLoadResult = .missing
    let outliersStrip = SongBehaviorOutliersStrip()
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    var onArchiveUpdated: ((SongsArchive?) -> Void)?
    var onOpenSongHistory: ((SongRecord) -> Void)?

    let titleLabel = NSTextField(labelWithString: "Song explorer")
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
    private let emptyHeaderTitleLabel = NSTextField(labelWithString: "Song explorer")
    let listContainer = NSView()
    private let emptyStateView = NSView()
    private let loadingStateView = NSView()
    private let loadingSpinner = NSProgressIndicator()
    private let controlsRow = NSStackView()
    private let contentStack = NSStackView()
    private let emptyIconWell = NSView()
    private let emptyPathBox = NSView()
    private var isProgrammaticSelection = false
    private var hasBuiltContent = false
    private var hasBuiltEmptyState = false
    private var hasBuiltLoadingState = false
    /// Test seam matching the app's Reduce Motion setting.
    var reduceMotionOverride: Bool?

    init(archive: SongsArchive?, sourcePath: String?) {
        let normalized = archive.flatMap { SongsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let body = SongExplorerBodyView(listContainer: listContainer, detailView: detailView)
        self.bodyView = body
        super.init(frame: .zero)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = ExplorerTone.hairline
        borderWidth = 0.5
        shadowOpacity = 0.032
        setAccessibilityLabel("Song explorer")

        if let normalized {
            index = SongExplorerIndex(normalized.songs)
            buildContent()
            refreshBehaviorArchive()
            refreshResults(selectFirst: true)
        } else {
            let missing = archive == nil && !HandoffContract.siblingExists(SongsArchive.fileName, beside: sourcePath)
            emptyStateTitleLabel.stringValue = missing ? "Song history not found" : "Song history unavailable"
            emptyStateMessageLabel.stringValue = missing
                ? "Place the private songs.json (schema version 1) beside dashboard.json to search every song and see month-by-month plays, skips and time."
                : "songs.json could not be read as schema version 1. Rebuild it with a valid through date, unique songs and valid monthly counts."
            buildEmptyState()
        }
    }

    /// Preferred non-blocking initializer: displays a calm loading state while
    /// `songs.json` is read, validated, indexed, and pre-sorted off the main actor.
    init(prepared: SongExplorerPreparedData?, sourcePath: String?, loadAsync: Bool = false) {
        self.sourcePath = sourcePath
        self.prepared = prepared
        self.archive = prepared?.archive
        self.index = prepared?.index
        let body = SongExplorerBodyView(listContainer: listContainer, detailView: detailView)
        self.bodyView = body
        super.init(frame: .zero)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = ExplorerTone.hairline
        borderWidth = 0.5
        shadowOpacity = 0.032
        setAccessibilityLabel("Song explorer")

        if prepared != nil {
            buildContent()
            refreshBehaviorArchive()
            refreshResults(selectFirst: true)
        } else if loadAsync, let siblingURL = SongsArchive.siblingURL(beside: sourcePath) {
            if FileManager.default.fileExists(atPath: siblingURL.path) {
                buildLoadingState()
                startAsyncLoad()
            } else {
                showEmptyState(missing: true)
            }
        } else {
            showEmptyState(missing: true)
        }
    }

    deinit {
        loadTask?.cancel()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Cancels any in-flight background load (for example when switching sections).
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
        guard let sourcePath, let siblingURL = SongsArchive.siblingURL(beside: sourcePath) else {
            clearLoadedData()
            showEmptyState(missing: true)
            onArchiveUpdated?(nil)
            return
        }
        guard FileManager.default.fileExists(atPath: siblingURL.path) else {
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
        displayedSongs = []
        selectedSongID = nil
        behaviorArchive = nil
        behaviorLoadState = .missing
        if hasBuiltContent {
            contentStack.isHidden = true
            detailView.update(song: nil)
            detailView.updateBehavior(archive: nil, loadState: .missing)
            outliersStrip.update(archive: nil, loadState: .missing, songsByID: [:])
            listTable.reloadData()
        }
    }

    /// Applies an already-prepared song explorer bundle instantaneously on main.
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
            contentStack.isHidden = false
            updateSourceLabel()
        }
        refreshBehaviorArchive()
        refreshResults(selectFirst: selectedSongID == nil)
        Motion.pulse(contentStack, from: 0.86, duration: Motion.quick, curve: .enter, key: "motion.explorerLoaded")
        onArchiveUpdated?(data.archive)
    }

    private func showEmptyState(missing: Bool) {
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingStateView.removeFromSuperview()
        if hasBuiltContent {
            contentStack.isHidden = true
        }
        emptyStateTitleLabel.stringValue = missing ? "Song history not found" : "Song history unavailable"
        emptyStateMessageLabel.stringValue = missing
            ? "Place the private songs.json (schema version 1) beside dashboard.json to search every song and see month-by-month plays, skips and time."
            : "songs.json could not be read as schema version 1. Rebuild it with a valid through date, unique songs and valid monthly counts."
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
            heading.font = InsightType.system(16.5, .semibold)
            heading.textColor = InsightPalette.graphite
            heading.translatesAutoresizingMaskIntoConstraints = false

            let caption = NSTextField(labelWithString: "Loading song history…")
            caption.font = InsightType.system(12.5, .regular)
            caption.textColor = ExplorerTone.secondaryInk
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

    // MARK: Construction

    private func configureHeader() {
        titleLabel.font = InsightType.system(16.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = InsightType.system(11.5, .medium)
        countLabel.textColor = ExplorerTone.mutedInk
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sourceLabel.font = InsightType.system(11, .regular)
        sourceLabel.textColor = ExplorerTone.secondaryInk
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.setAccessibilityLabel("Song explorer source")
        updateSourceLabel()
    }

    private func refreshBehaviorArchive() {
        let result = SongBehaviorArchive.load(beside: sourcePath)
        behaviorLoadState = result
        switch result {
        case .loaded(let archive): behaviorArchive = archive
        case .missing, .invalid: behaviorArchive = nil
        }
        if hasBuiltContent {
            detailView.updateBehavior(archive: behaviorArchive, loadState: behaviorLoadState)
            refreshOutliersStrip()
        }
    }

    private func refreshOutliersStrip() {
        var byID: [String: SongRecord] = [:]
        if let archive {
            byID.reserveCapacity(archive.songs.count)
            for song in archive.songs { byID[song.id] = song }
        }
        outliersStrip.update(archive: behaviorArchive, loadState: behaviorLoadState, songsByID: byID)
    }

    /// Selects a song by id from the active search results (clearing a search
    /// that hides it), scrolls it into view, and updates the detail pane.
    func selectSong(id: String) {
        guard hasBuiltContent, let index,
              index.songs.contains(where: { $0.id == id }) else { return }
        if !displayedSongs.contains(where: { $0.id == id }) {
            if !query.isEmpty {
                query = ""
                searchField.stringValue = ""
                clearSearchButton.isHidden = true
                displayedSongs = results(matching: "", sort: sort)
                let total = index.songs.count
                countLabel.stringValue = "\(total) \(total == 1 ? "song" : "songs") · all songs, beyond top 100"
                listTable.reloadData()
                listEmptyLabel.isHidden = true
                listEmptyContainer.isHidden = true
            }
        }
        guard let row = displayedSongs.firstIndex(where: { $0.id == id }) else { return }
        if listTable.selectedRow != row {
            isProgrammaticSelection = true
            listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            listTable.scrollRowToVisible(row)
            isProgrammaticSelection = false
        }
        let song = displayedSongs[row]
        selectedSongID = song.id
        if detailView.song != song {
            detailView.update(song: song)
        }
        updateExplorerAccessibility(selectionTitle: song.title)
        revealSelectedDetailIfNeeded(animated: true)
    }

    /// Navigates by exact song identity when it exists in the archive, clearing
    /// a query that would hide it. A nil or absent ID never forces a wrong
    /// selection; a supplied query instead prefills the explorer search.
    func select(songID: String? = nil, query requestedQuery: String? = nil) {
        guard hasBuiltContent, let index else { return }
        let targetID: String?
        if let songID, index.songs.contains(where: { $0.id == songID }) {
            targetID = songID
        } else if let trimmed = songID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  index.songs.contains(where: { $0.id == trimmed }) {
            targetID = trimmed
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
        if let prepared {
            return prepared.results(query: query, sort: sort)
        }
        guard let index else { return [] }
        return index.results(query: query, sort: sort)
    }

    private func updateSourceLabel() {
        guard let archive else { return }
        let throughText = CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through
        let songLabel = "\(archive.songs.count) \(archive.songs.count == 1 ? "song" : "songs")"
        let display = "Through \(throughText) · \(songLabel)"
        let provenance = SongsPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: archive.through,
            songCount: archive.songs.count
        )
        sourceLabel.stringValue = display
        sourceLabel.setAccessibilityLabel("Song explorer source: \(provenance)")
        sourceLabel.toolTip = sourcePath.map {
            "\(provenance)\n\($0)\n\(SongsArchive.fileName) in the same folder · all songs with monthly plays, skips and time"
        } ?? provenance
    }

    private func configureSearchAndSort() {
        searchField.placeholderString = "Search all songs & artists"
        searchField.controlSize = .regular
        searchField.font = InsightType.system(12.5, .regular)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.toolTip = "Search every song title and artist in songs.json, beyond the top 100"
        searchField.setAccessibilityLabel("Search all songs and artists")
        searchField.setAccessibilityHelp("Filters every song in songs.json by title and artist. Press Escape or use the clear button to restore all songs.")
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
        controlsRow.addArrangedSubview(clearSearchButton)
        controlsRow.addArrangedSubview(sortControl)
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        listContainer.setLayerBackground(ExplorerTone.listSurface)
        listContainer.setLayerBorder(ExplorerTone.hairline.withAlphaComponent(0.6))
        emptyIconWell.setLayerBackground(InsightPalette.violetSoft)
        emptyPathBox.setLayerBackground(InsightPalette.violetSoft)
        emptyPathBox.setLayerBorder(InsightPalette.violetBorder)
        sortControl.refreshAppearance()
    }

    private func configureList() {
        // Calm tonal surface without a heavy double border inside the card.
        listContainer.wantsLayer = true
        listContainer.layer?.cornerRadius = 12
        listContainer.layer?.cornerCurve = .continuous
        listContainer.setLayerBackground(ExplorerTone.listSurface)
        listContainer.setLayerBorder(ExplorerTone.hairline.withAlphaComponent(0.6))
        listContainer.layer?.borderWidth = 0.5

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
        emptyIcon.contentTintColor = ExplorerTone.mutedInk
        emptyIcon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false

        listEmptyLabel.font = InsightType.system(12.5, .regular)
        listEmptyLabel.textColor = ExplorerTone.secondaryInk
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

        let headerLeft = NSStackView(views: [titleLabel, countLabel])
        headerLeft.orientation = .vertical
        headerLeft.alignment = .leading
        headerLeft.spacing = 2
        headerLeft.translatesAutoresizingMaskIntoConstraints = false

        let historyBadge = InsightBadgeLabel(
            text: "ALL SONGS",
            textColor: ExplorerTone.secondaryInk,
            background: ExplorerTone.detailSurface,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3
        )
        historyBadge.translatesAutoresizingMaskIntoConstraints = false
        historyBadge.setContentHuggingPriority(.required, for: .horizontal)
        historyBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(headerLeft)
        headerRow.addSubview(historyBadge)
        NSLayoutConstraint.activate([
            headerLeft.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            headerLeft.topAnchor.constraint(equalTo: headerRow.topAnchor),
            headerLeft.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            headerLeft.trailingAnchor.constraint(lessThanOrEqualTo: historyBadge.leadingAnchor, constant: -10),
            historyBadge.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            historyBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor)
        ])

        outliersStrip.onSelectSong = { [weak self] id in
            self?.selectSong(id: id)
        }
        detailView.onOpenHistory = { [weak self] song in
            self?.onOpenSongHistory?(song)
        }
        contentStack.addArrangedSubview(headerRow)
        contentStack.addArrangedSubview(controlsRow)
        contentStack.addArrangedSubview(sourceLabel)
        contentStack.addArrangedSubview(outliersStrip)
        contentStack.addArrangedSubview(bodyView)
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 9
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.isHidden = false
        sourceLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for fixed in [headerRow, controlsRow, sourceLabel, outliersStrip] as [NSView] {
            fixed.setContentHuggingPriority(.required, for: .vertical)
            fixed.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        addSubview(contentStack)
        contentStack.setCustomSpacing(8, after: sourceLabel)

        let searchMin = searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180)
        searchMin.priority = NSLayoutConstraint.Priority(499)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -18),

            headerRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            controlsRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            outliersStrip.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            outliersStrip.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            bodyView.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            searchMin,
            searchField.heightAnchor.constraint(equalToConstant: 28)
        ])
        // Prefer the card's natural content height inside scroll containers
        // without preventing a fixed-size host from giving it extra room.
        let fitBottom = contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        fitBottom.priority = .init(749)
        fitBottom.isActive = true
    }

    private func buildEmptyState() {
        hasBuiltEmptyState = true
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyStateView)

        emptyHeaderTitleLabel.font = InsightType.system(16.5, .semibold)
        emptyHeaderTitleLabel.textColor = InsightPalette.graphite
        emptyHeaderTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let privacyBadge = InsightBadgeLabel(
            text: "LOCAL · PRIVATE",
            textColor: ExplorerTone.secondaryInk,
            background: ExplorerTone.detailSurface,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3
        )
        privacyBadge.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(emptyHeaderTitleLabel)
        topRow.addSubview(privacyBadge)
        emptyStateView.addSubview(topRow)

        let iconWell = emptyIconWell
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(InsightPalette.violetSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        let icon = StateSymbolView(image: NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violetDeep
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyStateTitleLabel.font = InsightType.system(21, .bold)
        emptyStateTitleLabel.textColor = InsightPalette.graphite
        emptyStateTitleLabel.lineBreakMode = .byWordWrapping
        emptyStateTitleLabel.maximumNumberOfLines = 0
        emptyStateTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyStateMessageLabel.font = InsightType.system(13, .regular)
        emptyStateMessageLabel.textColor = InsightPalette.secondary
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

        let pathBox = emptyPathBox
        pathBox.wantsLayer = true
        pathBox.layer?.cornerRadius = StatePresentation.commandRadius
        pathBox.layer?.cornerCurve = .continuous
        pathBox.layer?.borderWidth = 0.75
        pathBox.setLayerBackground(InsightPalette.violetSoft)
        pathBox.setLayerBorder(InsightPalette.violetBorder)
        pathBox.translatesAutoresizingMaskIntoConstraints = false

        let pathCaption = NSTextField(labelWithString: StatePresentation.pathCaption)
        pathCaption.attributedStringValue = NSAttributedString(string: StatePresentation.pathCaption, attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])
        pathCaption.translatesAutoresizingMaskIntoConstraints = false

        let pathLabel = NSTextField(labelWithString: "analysis/local/songs.json")
        pathLabel.font = InsightType.digits(13, .semibold)
        pathLabel.textColor = InsightPalette.graphite
        pathLabel.isSelectable = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setAccessibilityLabel("Expected path \(pathLabel.stringValue)")
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyButton = StateCopyButton(
            title: "Copy",
            textToCopy: pathLabel.stringValue,
            accessibilityLabel: "Copy expected song history path"
        )
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        pathBox.addSubview(pathCaption)
        pathBox.addSubview(pathLabel)
        pathBox.addSubview(copyButton)

        let stack = NSStackView(views: [messageRow, pathBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)

        let minHeight = emptyStateView.heightAnchor.constraint(greaterThanOrEqualToConstant: 240)
        minHeight.priority = .defaultHigh
        let preferredHeight = emptyStateView.heightAnchor.constraint(equalToConstant: 248)
        preferredHeight.priority = .defaultHigh
        emptyStateView.setContentHuggingPriority(.defaultHigh, for: .vertical)
        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: bottomAnchor),
            minHeight,
            preferredHeight,

            topRow.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 20),
            topRow.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -20),
            topRow.topAnchor.constraint(equalTo: emptyStateView.topAnchor, constant: 18),
            emptyHeaderTitleLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            emptyHeaderTitleLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            emptyHeaderTitleLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            privacyBadge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            privacyBadge.centerYAnchor.constraint(equalTo: emptyHeaderTitleLabel.centerYAnchor),

            iconWell.widthAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            iconWell.heightAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            stack.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: emptyStateView.bottomAnchor, constant: -20),
            messageRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            textStack.trailingAnchor.constraint(equalTo: messageRow.trailingAnchor),
            emptyStateTitleLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),
            emptyStateMessageLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor),

            pathCaption.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 13),
            pathCaption.topAnchor.constraint(equalTo: pathBox.topAnchor, constant: 9),
            pathLabel.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 13),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -10),
            pathLabel.topAnchor.constraint(equalTo: pathCaption.bottomAnchor, constant: 3),
            pathLabel.bottomAnchor.constraint(equalTo: pathBox.bottomAnchor, constant: -10),
            copyButton.trailingAnchor.constraint(equalTo: pathBox.trailingAnchor, constant: -12),
            copyButton.centerYAnchor.constraint(equalTo: pathBox.centerYAnchor)
        ])
    }

    // MARK: Filtering and selection

    func setSearchQuery(_ value: String) {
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
        setSearchQuery(field.stringValue)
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
        guard hasBuiltContent, let index else { return }
        if let prepared {
            displayedSongs = prepared.results(query: query, sort: sort)
        } else {
            displayedSongs = index.results(query: query, sort: sort)
        }
        let total = index.songs.count
        if clearSearchButton.isHidden != query.isEmpty { clearSearchButton.isHidden = query.isEmpty }

        let countText = query.isEmpty
            ? "\(total) \(total == 1 ? "song" : "songs") · all songs, beyond top 100"
            : "\(displayedSongs.count) of \(total) \(total == 1 ? "song" : "songs")"
        if countLabel.stringValue != countText { countLabel.stringValue = countText }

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
        if detailView.song != song {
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

    // MARK: NSTableView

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
        cell.configure(song: displayedSongs[row], sort: sort, isLast: row == displayedSongs.count - 1, covers: covers)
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
        if detailView.song != song {
            detailView.update(song: song)
        }
        updateExplorerAccessibility(selectionTitle: song.title)
        revealSelectedDetailIfNeeded(animated: true)
    }

    /// When the responsive body is in stacked compact mode, selecting a song
    /// reveals its detail card by scrolling the enclosing Statistics scroll
    /// view just enough to bring the card into view. No-op in wide split mode
    /// and when the card is already fully visible.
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

    // MARK: Adaptivity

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
