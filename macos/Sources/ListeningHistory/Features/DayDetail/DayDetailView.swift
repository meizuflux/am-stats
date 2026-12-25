import AppKit
import SwiftUI

/// Native inline day drilldown panel rendered inside the Overview detail pane
/// directly below the daily bar chart. Supports full `days.json` detail and
/// honest legacy fallback to `dashboard.json` aggregates.
///
/// The outer shell stays AppKit so controller wiring, layer surface colors, and
/// exported controls keep their exact API. Header, metrics, chips, rows, and
/// the responsive split layout render in a single width-safe SwiftUI host.
final class DayDetailView: NSView {
    var covers: CoverLibrary? {
        didSet { if oldValue !== covers { store.covers = covers } }
    }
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
    private let store = DayDetailContentStore()
    private var hostingView: DayDetailHostingView<DayDetailContentView>!
    private var songExpansionTask: Task<Void, Never>?
    private var songExpansionGeneration = 0
    private var renderedSongShowPlays = false
    private var renderedSongMaxPlays = 1
    private var renderedSongMaxMs: Int64 = 1

    /// Song rows render in SwiftUI, so there are no per-row AppKit NSViews.
    /// This returns the hosting view while rows are realized and is empty
    /// otherwise; use `realizedSongCount` for the rendered row count.
    var realizedSongRows: [NSView] {
        store.songs.isEmpty || hostingView == nil ? [] : [hostingView]
    }
    /// Number of song rows currently handed to SwiftUI (grows in async batches).
    var realizedSongCount: Int { store.songs.count }
    private var layoutMode: DayDetailLayoutMode = .wide
    // Generation increments on every load so late completions for an earlier
    // day or artist filter are discarded.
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
            if isHidden && !oldValue { cancelSongExpansion() }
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
        statusBannerLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        statusBannerLabel.textColor = Theme.textSecondary
        statusBannerLabel.maximumNumberOfLines = 0
        statusBannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureIconButton(previousButton, symbol: "chevron.left", label: "Previous day", tip: "Previous day (←)")
        previousButton.target = self
        previousButton.action = #selector(previousAction)
        configureIconButton(nextButton, symbol: "chevron.right", label: "Next day", tip: "Next day (→)")
        nextButton.target = self
        nextButton.action = #selector(nextAction)
        configureIconButton(closeButton, symbol: "xmark", label: "Close day detail", tip: "Clear selected day (Esc)")
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        showAllSongsButton.activeStyle = true
        showAllSongsButton.target = self
        showAllSongsButton.action = #selector(toggleAllSongsAction)
        showAllSongsButton.isHidden = true
        showAllArtistsButton.activeStyle = true
        showAllArtistsButton.target = self
        showAllArtistsButton.action = #selector(toggleAllArtistsAction)
        showAllArtistsButton.isHidden = true
        let host = DayDetailHostingView(rootView: DayDetailContentView(store: store, owner: self))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentHuggingPriority(.defaultLow, for: .horizontal)
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.setContentHuggingPriority(.required, for: .vertical)
        host.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            host.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            host.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            host.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
        hostingView = host
    }
    private func applySurfaceColors() {
        setLayerBackground(Theme.surface)
        setLayerBorder(Theme.border)
        layer?.shadowOpacity = 0.4
    }
    func refreshAppearance() {
        guard layer != nil else { return }
        applySurfaceColors()
        for button in [previousButton, nextButton, closeButton] {
            button.layer?.backgroundColor = resolvedCGColor(Theme.surfaceSubtle)
            button.contentTintColor = Theme.textSecondary
        }
        for button in [showAllSongsButton, showAllArtistsButton] { button.needsDisplay = true }
        statusBannerLabel.textColor = Theme.textSecondary
        hostingView?.needsDisplay = true
        store.appearanceRevision &+= 1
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
    }
    override func layout() {
        super.layout()
        updateLayoutMode()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
    }
    private func updateLayoutMode() {
        let mode: DayDetailLayoutMode = !store.showsSongs
            ? .sideOnly
            : ((bounds.width > 0 && bounds.width < 690) ? .compact : .wide)
        if mode != layoutMode {
            layoutMode = mode
            store.layoutMode = mode
        }
        let available = max(0, bounds.width - 40 - 41)
        let desired = min(300, max(230, available * 0.375))
        let sideWidth = available > 0 ? min(desired, available) : 260
        if abs(sideWidth - store.wideSideWidth) > 0.5 { store.wideSideWidth = sideWidth }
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
        case .daysFile: eyebrowText = summary.filteredArtistName != nil ? "DAY DETAIL · FILTERED" : "DAY DETAIL"
        case .legacyFallback: eyebrowText = "DAY SUMMARY · LEGACY FALLBACK"
        case .loadingDaysFile: eyebrowText = "DAY SUMMARY · LOADING SONGS"
        }
        store.eyebrow = eyebrowText
        store.date = summary.displayDate
        if let artist = summary.filteredArtistName {
            store.filterArtist = artist
            store.subtitle = "\(FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)) of \(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds)) day total"
        } else {
            store.filterArtist = nil
            if summary.source == .daysFile {
                let rowWord = summary.songs.count == 1 ? "row" : "rows"
                let artistWord = summary.attributedArtistCount == 1 ? "artist" : "artists"
                var parts = ["\(summary.songs.count) grouped \(rowWord)", "\(summary.attributedArtistCount) \(artistWord)"]
                if summary.missingTitleRowCount > 0 {
                    parts.append("\(summary.missingTitleRowCount) missing \(summary.missingTitleRowCount == 1 ? "title" : "titles")")
                }
                store.subtitle = parts.joined(separator: " · ")
            } else {
                let artistWord = summary.attributedArtistCount == 1 ? "artist" : "artists"
                store.subtitle = "\(summary.attributedArtistCount) \(artistWord) from dashboard aggregates"
            }
        }
        store.totalMetric = FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)
        store.artistsMetric = "\(summary.attributedArtistCount)"
        store.songsMetric = summary.source == .daysFile ? "\(summary.songs.count)" : nil
        store.unassignedMetric = summary.hasUnassigned
            ? FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds)
            : nil

        // Status banner for fallback, loading, or total mismatch.
        let statusMessage: String?
        if !summary.totalsMatchDashboard {
            statusMessage = "Note: days.json total (\(FormatSupport.formatDuration(milliseconds: summary.dayTotalMilliseconds))) differs from dashboard.json for this date. Regenerate both with `just dashboard`."
        } else if summary.source == .loadingDaysFile {
            statusMessage = "Loading song-level detail from analysis/local/days.json… Showing dashboard totals in the meantime."
        } else if summary.source == .legacyFallback {
            statusMessage = "Song titles, albums, and unassigned reasons require analysis/local/days.json beside dashboard.json. Run `just dashboard` to generate it. Showing daily totals from dashboard.json."
        } else {
            statusMessage = nil
        }
        store.statusMessage = statusMessage
        if let statusMessage { statusBannerLabel.stringValue = statusMessage }

        // Empty state handling.
        if let emptyMessage = summary.emptyMessage {
            clearSongRows()
            store.emptyMessage = emptyMessage
            store.showsSongs = false
            store.showsReasons = false
            store.showAllSongsVisible = false
            store.showAllArtistsVisible = false
            store.songs = []
            store.artists = []
            store.reasons = []
            displayedSongRows = []
            displayedArtistRows = []
            displayedReasonRows = []
            setAccessibilityLabel("Day detail for \(summary.displayDate). \(emptyMessage)")
            return
        }
        store.emptyMessage = nil

        // Populate songs list (only when days.json is loaded).
        let showSongs = summary.source == .daysFile
        store.showsSongs = showSongs
        updateLayoutMode()
        clearSongRows()
        if showSongs {
            prepareSongMetrics(summary)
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
            store.songs = []
            showAllSongsButton.isHidden = true
            store.showAllSongsVisible = false
            store.songsHeader = ""
        }

        // Populate artists list.
        let maxArtistMs = max(summary.artists.map(\.milliseconds).max() ?? 0, 1)
        let visibleArtists = showAllArtists ? summary.artists : Array(summary.artists.prefix(Self.initialArtistLimit))
        displayedArtistRows = visibleArtists
        store.artists = visibleArtists.enumerated().map { index, item in
            let isFiltered = (summary.filteredArtistName != nil) && (
                (item.isUnassigned && summary.filteredArtistIsUnassigned)
                    || (!item.isUnassigned && !summary.filteredArtistIsUnassigned && item.name == summary.filteredArtistName)
            )
            return DayArtistRowModel(
                id: index,
                item: item,
                ratio: Double(item.milliseconds) / Double(maxArtistMs),
                isSelected: isFiltered
            )
        }
        store.artistsHeader = summary.artists.count > visibleArtists.count
            ? "\(visibleArtists.count) of \(summary.artists.count)"
            : "\(summary.artists.count)"
        if summary.artists.count > Self.initialArtistLimit {
            showAllArtistsButton.isHidden = false
            showAllArtistsButton.title = showAllArtists ? "Show top \(Self.initialArtistLimit)" : "Show all \(summary.artists.count)"
            store.showAllArtistsVisible = true
        } else {
            showAllArtistsButton.isHidden = true
            store.showAllArtistsVisible = false
        }

        // Populate unassigned reasons section.
        let showReasons = !summary.unassignedReasons.isEmpty
        store.showsReasons = showReasons
        displayedReasonRows = summary.unassignedReasons
        if showReasons {
            store.reasonsHeader = FormatSupport.formatDuration(milliseconds: summary.unassignedTotalMilliseconds)
            store.reasons = summary.unassignedReasons.enumerated().map { index, item in
                DayReasonRowModel(id: index, item: item)
            }
        } else {
            store.reasonsHeader = ""
            store.reasons = []
        }
        setAccessibilityLabel(
            "Day detail for \(summary.displayDate), \(FormatSupport.formatDuration(milliseconds: summary.totalMilliseconds)), \(summary.attributedArtistCount) artists"
        )
    }

    // MARK: - Async drill-down loading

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
                isoDay: isoDay, store: store, archive: nil, isArchiveLoading: false, selectedArtistIndex: selectedArtistIndex
            ) else {
                summary = nil
                return nil
            }
            configure(summary: fallback, canStepPrevious: canStepPrevious, canStepNext: canStepNext, resetExpansion: resetExpansion)
            return nil
        }
        if let loading = DayDetailBuilder.build(
            isoDay: isoDay, store: store, archive: nil, isArchiveLoading: true, selectedArtistIndex: selectedArtistIndex
        ) {
            configure(summary: loading, canStepPrevious: canStepPrevious, canStepNext: canStepNext, resetExpansion: resetExpansion)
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
            case .loaded(let loaded, _): archive = loaded
            case .missing, .invalid, .stale: archive = nil
            case .cancelled: return
            }
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay, store: store, archive: archive, isArchiveLoading: false, selectedArtistIndex: selectedArtistIndex
            ) else { return }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            self.configure(summary: summary, canStepPrevious: canStepPrevious, canStepNext: canStepNext)
        }
        activeLoadTask = task
        return task
    }
    @objc private func closeAction() { onClose?() }
    @objc private func previousAction() { onStepDay?(-1) }
    @objc private func nextAction() { onStepDay?(1) }
    fileprivate func openSongDetail(_ item: DayDetailSummary.SongItem) {
        guard let title = item.title,
              let route = MusicRoute.songLink(id: nil, title: title, artist: item.artist) else { return }
        onOpenDetail?(route)
    }
    fileprivate func toggleArtist(_ artistIndex: Int) { onToggleArtist?(artistIndex) }
    private func clearSongRows() {
        cancelSongExpansion()
        store.songs.removeAll()
    }
    private func cancelSongExpansion() {
        songExpansionGeneration &+= 1
        songExpansionTask?.cancel()
        songExpansionTask = nil
    }
    private func prepareSongMetrics(_ summary: DayDetailSummary) {
        renderedSongShowPlays = summary.playCountsAvailable
        renderedSongMaxPlays = max(summary.songs.reduce(0) { max($0, $1.plays ?? 0) }, 1)
        renderedSongMaxMs = max(summary.songs.reduce(Int64(0)) { max($0, $1.milliseconds) }, 1)
    }
    private func appendSongRows(summary: DayDetailSummary, start: Int, end: Int) {
        guard start < end, start >= 0, end <= summary.songs.count else { return }
        var batch: [DaySongRowModel] = []
        batch.reserveCapacity(end - start)
        for idx in start..<end {
            let item = summary.songs[idx]
            let ratio: Double
            if renderedSongShowPlays {
                ratio = item.plays.map { Double($0) / Double(renderedSongMaxPlays) } ?? 0
            } else {
                ratio = Double(item.milliseconds) / Double(renderedSongMaxMs)
            }
            batch.append(DaySongRowModel(
                id: idx, rank: idx + 1, item: item, ratio: ratio, showsPlayCounts: renderedSongShowPlays
            ))
        }
        store.songs.append(contentsOf: batch)
    }
    private func updateSongsHeaderAndButton(summary: DayDetailSummary, displayedCount: Int, fullExpansion: Bool) {
        let baseCount = summary.songs.count > displayedCount
            ? "\(displayedCount) of \(summary.songs.count)"
            : "\(summary.songs.count)"
        let sortNote = renderedSongShowPlays ? "sorted by plays" : "time · play counts not covered"
        store.songsHeader = "\(baseCount) · \(sortNote)"
        if summary.songs.count > Self.initialSongLimit {
            showAllSongsButton.isHidden = false
            let title = showAllSongs ? "Show top \(Self.initialSongLimit)" : "Show all \(summary.songs.count)"
            if showAllSongsButton.title != title { showAllSongsButton.title = title }
            store.showAllSongsVisible = true
        } else {
            showAllSongsButton.isHidden = true
            store.showAllSongsVisible = false
        }
    }
    private func trimSongRows(to target: Int) {
        guard store.songs.count > target else { return }
        store.songs.removeSubrange(target...)
    }
    @objc private func toggleAllSongsAction() {
        guard let summary, summary.source == .daysFile else {
            showAllSongs.toggle()
            return
        }
        showAllSongs.toggle()
        cancelSongExpansion()
        prepareSongMetrics(summary)
        if !showAllSongs {
            let target = min(summary.songs.count, Self.initialSongLimit)
            trimSongRows(to: target)
            let existing = min(store.songs.count, target)
            if existing < target { appendSongRows(summary: summary, start: existing, end: target) }
            displayedSongRows = Array(summary.songs.prefix(target))
            updateSongsHeaderAndButton(summary: summary, displayedCount: target, fullExpansion: false)
            return
        }
        let total = summary.songs.count
        displayedSongRows = summary.songs
        if total <= Self.immediateSongExpansionLimit {
            appendSongRows(summary: summary, start: store.songs.count, end: total)
            updateSongsHeaderAndButton(summary: summary, displayedCount: total, fullExpansion: true)
            return
        }
        let existing = store.songs.count
        let firstTarget = min(total, existing + Self.firstAsyncSongBatch)
        appendSongRows(summary: summary, start: existing, end: firstTarget)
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
// MARK: - Content store and row models

enum DayDetailLayoutMode { case wide, compact, sideOnly }

struct DaySongRowModel: Identifiable {
    let id: Int
    let rank: Int
    let item: DayDetailSummary.SongItem
    let ratio: Double
    let showsPlayCounts: Bool
}

struct DayArtistRowModel: Identifiable {
    let id: Int
    let item: DayDetailSummary.ArtistItem
    let ratio: Double
    let isSelected: Bool
}

struct DayReasonRowModel: Identifiable {
    let id: Int
    let item: DayDetailSummary.ReasonItem
}

@MainActor
final class DayDetailContentStore: ObservableObject {
    @Published var eyebrow = ""
    @Published var date = ""
    @Published var subtitle = ""
    @Published var filterArtist: String?
    @Published var totalMetric = "—"
    @Published var artistsMetric = "—"
    @Published var songsMetric: String?
    @Published var unassignedMetric: String?
    @Published var statusMessage: String?
    @Published var emptyMessage: String?
    @Published var showsSongs = false
    @Published var layoutMode: DayDetailLayoutMode = .wide
    @Published var wideSideWidth: CGFloat = 260
    @Published var songsHeader = ""
    @Published var showAllSongsVisible = false
    @Published var artistsHeader = ""
    @Published var showAllArtistsVisible = false
    @Published var showsReasons = false
    @Published var reasonsHeader = ""
    @Published var songs: [DaySongRowModel] = []
    @Published var artists: [DayArtistRowModel] = []
    @Published var reasons: [DayReasonRowModel] = []
    @Published var covers: CoverLibrary?
    @Published var appearanceRevision = 0
}

/// Reports intrinsic height only so wrapping SwiftUI content never inflates the panel width.
private final class DayDetailHostingView<Content: View>: NSHostingView<Content> {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}
// MARK: - SwiftUI content

@MainActor
private struct DayDetailContentView: View {
    @ObservedObject var store: DayDetailContentStore
    weak var owner: DayDetailView?
    var body: some View {
        if let owner {
            VStack(alignment: .leading, spacing: 12) {
                header(owner)
                metricsRow
                if let message = store.statusMessage {
                    DayDetailWrappingLabel(label: owner.statusBannerLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Theme.surfaceSubtle)))
                        .accessibilityElement(children: .ignore).accessibilityLabel(message)
                }
                Rectangle().fill(Color(nsColor: Theme.borderSubtle)).frame(height: 1).frame(maxWidth: .infinity)
                if let emptyMessage = store.emptyMessage {
                    Text(emptyMessage)
                        .dayText(13, .regular, Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    splitContent(owner)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func header(_ owner: DayDetailView) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(store.eyebrow)
                        .font(.system(size: 9.5, weight: .semibold)).kerning(0.85)
                        .foregroundStyle(Color(nsColor: Theme.raspberryDeep)).lineLimit(1)
                    if let artist = store.filterArtist {
                        Text(artist)
                            .dayText(11, .semibold, Theme.raspberryDeep).daySingleLine()
                            .frame(maxWidth: 224, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 2.5)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: Theme.raspberryTint)))
                    }
                }
                Text(store.date).dayText(17, .semibold, Theme.textPrimary).daySingleLine()
                Text(store.subtitle).dayText(12, .regular, Theme.textSecondary).daySingleLine()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                DayDetailAppKitView(view: owner.previousButton, fillsProposal: true).frame(width: 26, height: 26)
                DayDetailAppKitView(view: owner.nextButton, fillsProposal: true).frame(width: 26, height: 26)
                DayDetailAppKitView(view: owner.closeButton, fillsProposal: true).frame(width: 26, height: 26)
            }.fixedSize().padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var metricsRow: some View {
        HStack(alignment: .top, spacing: 20) {
            DayMetricChipView(title: "RECORDED", value: store.totalMetric)
            DayMetricChipView(title: "ARTISTS", value: store.artistsMetric)
            if let songs = store.songsMetric { DayMetricChipView(title: "SONGS", value: songs) }
            if let unassigned = store.unassignedMetric {
                DayMetricChipView(title: "UNASSIGNED", value: unassigned)
            }
        }
    }
    @ViewBuilder
    private func splitContent(_ owner: DayDetailView) -> some View {
        if !store.showsSongs || store.layoutMode == .sideOnly {
            sideColumn(owner).frame(maxWidth: .infinity, alignment: .topLeading)
        } else if store.layoutMode == .compact {
            VStack(alignment: .leading, spacing: 16) {
                songsSection(owner).frame(maxWidth: .infinity, alignment: .topLeading)
                sideColumn(owner).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            HStack(alignment: .top, spacing: 20) {
                songsSection(owner).frame(maxWidth: .infinity, alignment: .topLeading)
                Divider().overlay(Color(nsColor: Theme.hairline)).frame(width: 1).padding(.vertical, 2)
                sideColumn(owner).frame(width: store.wideSideWidth, alignment: .topLeading)
            }
        }
    }
    @ViewBuilder
    private func sectionHeader<Accessory: View>(
        _ title: String,
        _ count: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).dayText(13, .semibold, Theme.textPrimary)
                Text(count).dayText(11.5, .regular, Theme.textTertiary, digits: true).daySingleLine()
            }
            Spacer(minLength: 0)
            accessory()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func songsSection(_ owner: DayDetailView) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Songs", store.songsHeader) {
                if store.showAllSongsVisible {
                    DayDetailAppKitView(view: owner.showAllSongsButton, fillsProposal: false).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(store.songs) { [weak owner] row in
                    DaySongRowView(
                        row: row,
                        covers: store.covers,
                        canOpen: owner?.onOpenDetail != nil && row.item.title != nil,
                        onOpen: { [weak owner] item in owner?.openSongDetail(item) }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func artistsSection(_ owner: DayDetailView) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Artists", store.artistsHeader) {
                if store.showAllArtistsVisible {
                    DayDetailAppKitView(view: owner.showAllArtistsButton, fillsProposal: false).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(store.artists) { [weak owner] row in
                    DayArtistRowView(row: row) { [weak owner] artistIndex in
                        owner?.toggleArtist(artistIndex)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder
    private var reasonsSection: some View {
        if store.showsReasons {
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader("Unassigned reasons", store.reasonsHeader) { EmptyView() }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.reasons) { row in DayReasonRowView(row: row) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func sideColumn(_ owner: DayDetailView) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            artistsSection(owner)
            reasonsSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
// MARK: - SwiftUI chips and rows

@MainActor
private struct DayMetricChipView: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold)).kerning(0.7)
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
            Text(value).dayText(16, .semibold, Theme.textPrimary, digits: true)
        }
    }
}

@MainActor
private struct DaySongRowView: View {
    let row: DaySongRowModel
    let covers: CoverLibrary?
    let canOpen: Bool
    let onOpen: (DayDetailSummary.SongItem) -> Void
    private var item: DayDetailSummary.SongItem { row.item }
    private var titleText: String { item.title ?? "Missing title" }
    private var metaText: String {
        var parts: [String] = [item.artist ?? UnassignedArtistStat.displayName]
        if let album = item.album { parts.append(album) }
        if let genre = item.genre { parts.append(genre) }
        if item.isUnassignedArtist, let reason = item.reason {
            parts.append(DayDetailReasonPresentation.label(for: reason))
        }
        return parts.joined(separator: " · ")
    }
    private var valueText: String {
        if row.showsPlayCounts {
            return item.plays.map { "\($0) \($0 == 1 ? "play" : "plays")" } ?? "— plays"
        }
        return FormatSupport.formatDuration(milliseconds: item.milliseconds)
    }
    private var valueColor: NSColor {
        if row.showsPlayCounts, item.plays == nil { return Theme.textTertiary }
        return item.isUnassignedArtist ? Theme.textSecondary : Theme.textPrimary
    }
    private var detailText: String {
        guard row.showsPlayCounts else { return "" }
        var secondary = FormatSupport.formatDuration(milliseconds: item.milliseconds)
        if let skips = item.skips, skips > 0 {
            secondary += " · \(skips) \(skips == 1 ? "skip" : "skips")"
        }
        return secondary
    }
    private var accessibilityText: String {
        let secondary = row.showsPlayCounts ? ", \(valueText), \(detailText)" : ", \(valueText)"
        return "\(titleText), \(metaText)\(secondary)"
    }
    private var clampedRatio: CGFloat {
        CGFloat(row.ratio > 0 ? max(0.03, min(1.0, row.ratio)) : 0)
    }
    private var trackLeading: CGFloat { covers != nil ? 72 : 32 }
    private var fillColor: NSColor {
        item.isUnassignedArtist
            ? Theme.unknownGenreColor.withAlphaComponent(0.7)
            : Theme.raspberrySoft.withAlphaComponent(0.8)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("\(row.rank)").dayText(10.5, .medium, Theme.textTertiary, digits: true)
                .frame(width: 24, alignment: .trailing).padding(.top, 7)
            if covers != nil {
                DayDetailAlbumArt(
                    covers: covers, songID: nil, title: item.title, artist: item.artist, album: item.album,
                    cornerStyle: .rounded(radius: 5), tooltip: titleText,
                    accessibilityLabel: "Album artwork for \(titleText)"
                )
                .frame(width: 32, height: 32).padding(.leading, 8).padding(.top, 7)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    titleView
                    Text(metaText)
                        .dayText(11, .regular, item.isUnassignedArtist ? Theme.textTertiary : Theme.textSecondary)
                        .daySingleLine().help(metaText).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(valueText).dayText(12, .semibold, valueColor, digits: true).lineLimit(1)
                    if !detailText.isEmpty {
                        Text(detailText).dayText(10, .regular, Theme.textTertiary, digits: true).lineLimit(1)
                    }
                }.fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 8).padding(.trailing, 2).padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 46, alignment: .top)
        .overlay(alignment: .bottom) { track }
        .overlay(alignment: .bottom) { separator }
        .contentShape(Rectangle())
        .onTapGesture { if canOpen { onOpen(item) } }
        .onHover { hovering in
            guard canOpen else { return }
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAction { if canOpen { onOpen(item) } }
    }
    @ViewBuilder
    private var titleView: some View {
        if item.title != nil {
            Text(titleText).dayText(12.5, .medium, Theme.textPrimary).daySingleLine().help(titleText)
        } else {
            Text(titleText)
                .font(.system(size: 12.5, weight: .regular)).italic()
                .foregroundStyle(Color(nsColor: Theme.textTertiary)).daySingleLine().help(titleText)
        }
    }
    private var track: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: trackLeading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: Theme.surfaceSubtle))
                    if clampedRatio > 0 {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: fillColor))
                            .frame(width: geo.size.width * clampedRatio)
                    }
                }
            }.frame(height: 2).padding(.trailing, 2)
        }.frame(height: 2).padding(.bottom, 4)
    }
    private var separator: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: trackLeading, height: 0.5)
            Rectangle().fill(Color(nsColor: Theme.borderSubtle)).frame(height: 0.5)
        }
        .frame(height: 0.5)
    }
}

@MainActor
private struct DayArtistRowView: View {
    let row: DayArtistRowModel
    let onToggle: (Int) -> Void
    @State private var isHovered = false
    private var item: DayDetailSummary.ArtistItem { row.item }
    private var duration: String { FormatSupport.formatDuration(milliseconds: item.milliseconds) }
    private var accessibilityText: String {
        "\(item.name), \(duration), \(FormatSupport.formatPercent(item.shareOfTotal))"
    }
    private var tooltip: String {
        guard item.artistIndex != nil else { return item.name }
        return row.isSelected
            ? "Click to clear \(item.name) filter"
            : "Filter dashboard and day detail to \(item.name)"
    }
    private var backgroundColor: Color {
        if row.isSelected { return Color(nsColor: Theme.raspberryTint) }
        if isHovered && item.artistIndex != nil { return Color(nsColor: Theme.surfaceHover) }
        return .clear
    }
    private var fillColor: Color {
        if row.isSelected { return Color(nsColor: Theme.raspberry) }
        if item.isUnassigned { return Color(nsColor: Theme.unknownGenreColor).opacity(0.7) }
        return Color(nsColor: Theme.raspberrySoft).opacity(0.78)
    }
    private var dotColor: Color {
        Color(nsColor: item.isUnassigned ? Theme.unknownGenreColor : Theme.genreColor(for: item.genre))
    }
    private var clampedRatio: CGFloat { CGFloat(max(0.04, min(1.0, row.ratio))) }
    var body: some View {
        Button {
            if let artistIndex = item.artistIndex { onToggle(artistIndex) }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                        .padding(.leading, 6).padding(.trailing, 7)
                    Text(item.name)
                        .dayText(12, row.isSelected ? .semibold : .medium,
                                 row.isSelected ? Theme.raspberryDeep : (item.isUnassigned ? Theme.textSecondary : Theme.textPrimary))
                        .daySingleLine().help(item.name).frame(maxWidth: .infinity, alignment: .leading)
                    Text(duration)
                        .dayText(11.5, .semibold, row.isSelected ? Theme.raspberryDeep : Theme.textSecondary, digits: true)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 8).padding(.trailing, 6)
                }.frame(height: 24)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: Theme.surfaceSubtle))
                        RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                            .frame(width: geo.size.width * clampedRatio)
                    }
                }.frame(height: 2).padding(.leading, 19).padding(.trailing, 6).padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(backgroundColor))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(accessibilityText)
    }
}

@MainActor
private struct DayReasonRowView: View {
    let row: DayReasonRowModel
    private var item: DayDetailSummary.ReasonItem { row.item }
    private var rowWord: String { item.rowCount == 1 ? "row" : "rows" }
    private var value: String { FormatSupport.formatDuration(milliseconds: item.milliseconds) }
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).dayText(11.5, .medium, Theme.textPrimary).daySingleLine()
                Text("\(item.rowCount) \(rowWord) · \(FormatSupport.formatPercent(item.shareOfDay)) of day")
                    .dayText(10.5, .regular, Theme.textTertiary).daySingleLine()
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(value).dayText(11.5, .semibold, Theme.textSecondary, digits: true)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Theme.surfaceSubtle).opacity(0.75)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.label), \(item.rowCount) \(rowWord), \(value)")
    }
}

// MARK: - AppKit bridges

@MainActor
private struct DayDetailAppKitView<V: NSView>: NSViewRepresentable {
    let view: V
    let fillsProposal: Bool
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        let width = proposal.width.flatMap { width in
            width.isFinite && width > 0 ? (fillsProposal ? width : min(width, fitting.width)) : nil
        } ?? fitting.width
        let height = proposal.height.flatMap { height in
            height.isFinite && height > 0 ? (fillsProposal ? height : fitting.height) : nil
        } ?? fitting.height
        return CGSize(width: width, height: height)
    }
}

@MainActor
private struct DayDetailWrappingLabel: NSViewRepresentable {
    let label: NSTextField
    func makeNSView(context: Context) -> NSTextField { label }
    func updateNSView(_ nsView: NSTextField, context: Context) { nsView.needsLayout = true }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width.flatMap({ $0.isFinite && $0 > 0 ? $0 : nil }) else {
            let fitting = nsView.fittingSize
            return CGSize(width: fitting.width, height: fitting.height)
        }
        nsView.preferredMaxLayoutWidth = width
        let attrHeight = ceil(nsView.attributedStringValue.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
        let cellHeight = nsView.cell.map {
            ceil($0.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        } ?? 0
        return CGSize(width: width, height: max(attrHeight, cellHeight))
    }
}

@MainActor
private struct DayDetailAlbumArt: NSViewRepresentable {
    final class Coordinator {
        struct Request: Equatable { let id, title, artist, album: String? }
        var lastRequest: Request?
        weak var lastLibrary: CoverLibrary?
    }
    let covers: CoverLibrary?
    let songID: String?
    let title: String?
    let artist: String?
    let album: String?
    let cornerStyle: AlbumArtView.CornerStyle
    let tooltip: String
    let accessibilityLabel: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> AlbumArtView {
        let view = AlbumArtView(cornerStyle: cornerStyle)
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: AlbumArtView, context: Context) {
        let coordinator = context.coordinator
        if view.cornerStyle != cornerStyle { view.cornerStyle = cornerStyle }
        if view.toolTip != tooltip { view.toolTip = tooltip }
        if view.accessibilityText != accessibilityLabel { view.accessibilityText = accessibilityLabel }
        let request = Coordinator.Request(id: songID, title: title, artist: artist, album: album)
        guard coordinator.lastRequest != request || coordinator.lastLibrary !== covers else { return }
        coordinator.lastRequest = request
        coordinator.lastLibrary = covers
        view.display(using: covers, id: songID, title: title, artist: artist, album: album)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AlbumArtView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 32,
            height: proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 32
        )
    }
}

// MARK: - Shared text conveniences

@MainActor
private extension View {
    func dayText(
        _ size: CGFloat,
        _ weight: Font.Weight = .regular,
        _ color: NSColor,
        digits: Bool = false
    ) -> some View {
        let font = digits
            ? Font.system(size: size, weight: weight).monospacedDigit()
            : Font.system(size: size, weight: weight)
        return self.font(font).foregroundStyle(Color(nsColor: color))
    }
    func daySingleLine() -> some View {
        self.lineLimit(1).truncationMode(.tail)
    }
}
