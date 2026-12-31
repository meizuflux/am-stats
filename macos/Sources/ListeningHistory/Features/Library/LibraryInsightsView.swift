import AppKit
import Combine
import SwiftUI
private typealias P = LibraryInsightsPresentation

@MainActor
final class LibraryInsightsStore: ObservableObject {
    @Published var insights: LibraryInsights?
    @Published var growthMetric: LibraryGrowthMetric
    @Published var growthRange: LibraryGrowthRange
    @Published var activityChartRange: LibraryGrowthRange
    init(insights: LibraryInsights? = nil, growthMetric: LibraryGrowthMetric = .tracks,
         growthRange: LibraryGrowthRange = .year, activityChartRange: LibraryGrowthRange = .year) {
        self.insights = insights
        self.growthMetric = growthMetric
        self.growthRange = growthRange
        self.activityChartRange = activityChartRange
    }
    func setGrowthMetric(_ metric: LibraryGrowthMetric) { if growthMetric != metric { growthMetric = metric } }
    func setGrowthRange(_ range: LibraryGrowthRange) { if growthRange != range { growthRange = range } }
    func setActivityChartRange(_ range: LibraryGrowthRange) { if activityChartRange != range { activityChartRange = range } }
}

/// Reports intrinsic height only so wrapping SwiftUI content never inflates the document width.
final class LibraryHostingView<Content: View>: NSHostingView<Content> {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}
@MainActor
private struct LibraryInsightsPage: View {
    @ObservedObject var store: LibraryInsightsStore
    let onOpenArtistDetail: (String) -> Void
    var body: some View {
        if let insights = store.insights {
            VStack(alignment: .leading, spacing: 16) {
                header(insights)
                metricCard(insights)
                playlistsCard(insights)
                if let extended = insights.extended {
                    LibraryHistoryView(insights: extended)
                } else {
                    growthCard(insights)
                }
                listeningCard(insights)
                if insights.extended == nil {
                    favoritesCard(insights); activityCard(insights)
                } else {
                    DisclosureGroup("Favorites and activity") {
                        VStack(alignment: .leading, spacing: 14) {
                            favoritesCard(insights); activityCard(insights)
                        }
                        .padding(.top, 8)
                    }
                }
                DisclosureGroup("About this export") { footnote(insights) }
            }
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
    private func panel<Content: View>(
        _ title: String, _ subtitle: String, spacing: CGFloat = 10, @ViewBuilder content: () -> Content
    ) -> some View {
        LibraryPanelCard(spacing: spacing) {
            LibraryPanelHeader(title: title, subtitle: subtitle); content()
        }
    }
    private func block(_ text: String, _ font: NSFont, _ color: NSColor = Theme.textSecondary) -> some View {
        Text(text).libraryText(font, color).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func byTypeBlock(_ items: [LibraryTypeCount]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LibraryCaption(text: "BY TYPE")
            block(P.byTypeSummary(items), Typography.system(12, .regular))
        }
    }
    private func header(_ insights: LibraryInsights) -> some View {
        let through = insights.throughDate.map { P.formatDate($0) } ?? "date not reported"
        let throughText = "Through \(through)"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                Text("Playlists").font(libraryFont(Typography.system(28, .bold)))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Text(throughText).libraryText(Typography.digits(11.5, .medium), Theme.textTertiary)
            }
        }
    }
    private func metricCard(_ insights: LibraryInsights) -> some View {
        let s = insights.summary
        let metrics = [("Tracks", s.tracks), ("Artists", s.artists), ("Albums", s.albums), ("Playlists", s.playlists)]
        return HStack(spacing: 12) {
            ForEach(metrics, id: \.0) { name, count in
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).libraryText(Typography.system(12, .medium), Theme.textSecondary)
                    Text(P.formatInteger(count)).libraryText(Typography.digits(22, .semibold), Theme.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
    private func growthCard(_ insights: LibraryInsights) -> some View {
        let metric = store.growthMetric, range = store.growthRange
        let points = P.growthPoints(for: insights, metric: metric, range: range)
        let maxCount = points.map(\.count).max() ?? 0
        let metricBinding = Binding<Int>(get: { store.growthMetric.rawValue },
            set: { store.setGrowthMetric(LibraryGrowthMetric(rawValue: max(0, $0)) ?? .tracks) })
        let rangeBinding = Binding<Int>(get: { store.growthRange.rawValue },
            set: { store.setGrowthRange(LibraryGrowthRange(rawValue: max(0, $0)) ?? .year) })
        return panel("Growth timeline",
                     "What entered the library, read as tracks, albums, artists, playlists and favorites over time.",
                     spacing: 9) {
            LibraryPillSelector(titles: LibraryGrowthMetric.allCases.map(\.title), selection: metricBinding,
                accessibilityLabel: "Growth metric",
                tooltip: "Choose whether the timeline counts tracks, albums, artists, playlists or favorites")
            LibraryPillSelector(titles: LibraryGrowthRange.allCases.map(\.title), selection: rangeBinding,
                accessibilityLabel: "Growth range", tooltip: "Choose yearly or monthly additions")
            if points.isEmpty {
                LibraryEmptyText(text: P.growthEmptyMessage(metric: metric, range: range))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(points, id: \.key) { point in
                        LibraryBarRow(label: point.label, count: point.count, maxCount: maxCount,
                            accessibilityLabel: P.growthAccessibilityLabel(metric: metric, range: range, point: point))
                    }
                }
            }
            LibraryHairline()
            block(P.growthFootnote(for: insights), Typography.system(11.5, .regular), Theme.textTertiary)
        }
    }
    private func listeningCard(_ insights: LibraryInsights) -> some View {
        let listening = insights.listening
        let total = listening.inLibraryMs + listening.notInLibraryMs
        let artists = P.sortedTopArtists(listening.topArtists)
        let maxMilliseconds = artists.map(\.listenedMs).max() ?? 0
        return panel("Listening overlap",
                     "How recorded listening time divides between saved library tracks and everything else.") {
            if total <= 0 {
                LibraryEmptyText(text: "No recorded listening to compare with the saved library yet.")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    LibraryOverlapBar(inLibraryFraction: listening.inLibraryShare)
                    HStack(alignment: .top, spacing: 16) {
                        overlapLegend(caption: "IN LIBRARY",
                            value: "\(P.formatDuration(milliseconds: listening.inLibraryMs)) · \(P.formatShare(listening.inLibraryShare))",
                            color: Theme.raspberryDeep, tooltipPrefix: "In library")
                        overlapLegend(caption: "NOT IN LIBRARY",
                            value: "\(P.formatDuration(milliseconds: listening.notInLibraryMs)) · \(P.formatShare(1 - listening.inLibraryShare))",
                            color: Theme.textSecondary, tooltipPrefix: "Not in library")
                    }
                }
            }
            if artists.isEmpty {
                LibraryEmptyText(text: "No library artists with recorded listening in this snapshot.")
            } else {
                LibraryCaption(text: "TOP LIBRARY ARTISTS BY LISTENING TIME",
                               tooltip: "Top library artists by listening time")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                        LibraryArtistRow(rank: index + 1, name: artist.name, milliseconds: artist.listenedMs,
                            maxMilliseconds: maxMilliseconds, onOpen: { onOpenArtistDetail(artist.name) })
                    }
                }
            }
            listeningNoteBox.padding(.top, 4)
        }
    }
    private func overlapLegend(caption: String, value: String, color: NSColor, tooltipPrefix: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LibraryCaption(text: caption)
            Text(value).libraryText(Typography.digits(14, .semibold), color)
                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: "\(tooltipPrefix): \(value)"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var listeningNoteBox: some View {
        let caveat = P.caveat
        return VStack(alignment: .leading, spacing: 4) {
            LibraryCaption(text: "ABOUT THIS MEASURE")
            block(caveat, Typography.system(11.5, .regular), Theme.textPrimary)
                .accessibilityLabel("About listening overlap: \(caveat)")
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.55))))
    }
    private func playlistsCard(_ insights: LibraryInsights) -> some View {
        let playlists = insights.playlists
        let isEmpty = playlists.total == 0 && playlists.withItems == 0
            && playlists.totalItems == 0 && playlists.averageItems == 0
            && playlists.byType.isEmpty && playlists.largest.isEmpty && playlists.recentlyAdded.isEmpty
        return panel("Playlists", "Saved playlists, what they contain, and which ones arrived most recently.") {
            if isEmpty {
                LibraryEmptyText(text: "No playlists saved in this library.")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    block(P.playlistSummary(playlists), Typography.digits(12.5, .medium), Theme.textPrimary)
                    byTypeBlock(playlists.byType)
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            LibraryCaption(text: "LARGEST PLAYLISTS")
                            if playlists.largest.isEmpty {
                                LibraryEmptyText(text: "No largest playlists reported in this snapshot.", fontSize: 12)
                            } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(playlists.largest.enumerated()), id: \.offset) { _, playlist in
                                        let badges = P.playlistBadges(playlist), meta = P.playlistLargestMeta(playlist)
                                        let badgeText = badges.isEmpty ? "" : ", \(badges.joined(separator: ", "))"
                                        LibraryPlaylistRow(title: playlist.title, meta: meta, badges: badges,
                                            accessibilityLabel: "\(playlist.title), \(meta)\(badgeText)")
                                    }
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            LibraryCaption(text: "RECENTLY ADDED")
                            if playlists.recentlyAdded.isEmpty {
                                LibraryEmptyText(text: "No recent playlist additions reported in this snapshot.", fontSize: 12)
                            } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(playlists.recentlyAdded.enumerated()), id: \.offset) { _, playlist in
                                        let meta = P.playlistRecentMeta(playlist)
                                        LibraryPlaylistRow(title: playlist.title, meta: meta, badges: [],
                                            accessibilityLabel: "\(playlist.title), \(meta)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    private func favoritesCard(_ insights: LibraryInsights) -> some View {
        let favorites = insights.favorites
        let isEmpty = favorites.total == 0 && favorites.byType.isEmpty
            && favorites.byYear.isEmpty && favorites.byMonth.isEmpty
        let years = P.sortedYearCounts(favorites.byYear)
        let maxCount = years.map(\.count).max() ?? 0
        return panel("Favorites", "Favorites saved across tracks, albums, artists and playlists.") {
            if isEmpty {
                LibraryEmptyText(text: "No favorites saved in this library.")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(P.formatCount(favorites.total, singular: "favorite"))
                        .libraryText(Typography.digits(13, .semibold), Theme.textPrimary)
                        .lineLimit(1).truncationMode(.tail)
                    byTypeBlock(favorites.byType)
                    LibraryCaption(text: "FAVORITES BY YEAR ADDED")
                    if years.isEmpty {
                        LibraryEmptyText(text: "No favorite additions by year reported in this snapshot.", fontSize: 12)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(years.enumerated()), id: \.offset) { _, item in
                                LibraryBarRow(label: item.year, count: item.count, maxCount: maxCount,
                                    accessibilityLabel: "\(P.formatInteger(item.count)) favorites in \(item.year)")
                            }
                        }
                    }
                }
            }
        }
    }
    private func activityCard(_ insights: LibraryInsights) -> some View {
        let activity = insights.activity
        let isEmpty = activity.byYear.isEmpty && activity.byMonth.isEmpty && activity.transactionTypes.isEmpty
            && activity.firstDate == nil && activity.lastDate == nil
            && activity.addedTracks == 0 && activity.removedTracks == 0
            && activity.addedPlaylists == 0 && activity.removedPlaylists == 0
        let range = store.activityChartRange
        let points = P.activityChartPoints(for: insights, range: range)
        let maxTracks = points.map { max($0.addedTracks, $0.removedTracks) }.max() ?? 0
        let maxPlaylists = points.map { max($0.addedPlaylists, $0.removedPlaylists) }.max() ?? 0
        let years = P.sortedActivity(activity.byYear), types = P.sortedTypes(activity.transactionTypes)
        let rangeBinding = Binding<Int>(get: { store.activityChartRange.rawValue },
            set: { store.setActivityChartRange(LibraryGrowthRange(rawValue: max(0, $0)) ?? .year) })
        return panel("Activity", "Library additions and removals recorded in this snapshot.") {
            if isEmpty {
                LibraryEmptyText(text: "No library change activity recorded in this snapshot.")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    block(P.activitySummary(activity), Typography.digits(12, .medium))
                    LibraryCaption(text: "ACTIVITY OVER TIME",
                                   tooltip: "Added versus removed tracks and playlists over time")
                    LibraryPillSelector(titles: LibraryGrowthRange.allCases.map(\.title), selection: rangeBinding,
                        accessibilityLabel: "Activity chart range", tooltip: "Choose yearly or monthly activity")
                    if points.isEmpty {
                        LibraryEmptyText(text: P.activityChartEmptyMessage(range: range), fontSize: 12)
                    } else {
                        LibraryActivityChartLegend()
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                                LibraryActivityChartRow(point: point, maxTracks: maxTracks, maxPlaylists: maxPlaylists)
                            }
                        }
                    }
                    if years.isEmpty {
                        LibraryEmptyText(text: "No yearly activity breakdown reported in this snapshot.", fontSize: 12)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(years.enumerated()), id: \.offset) { _, year in
                                LibraryActivityYearRow(year: year)
                            }
                        }
                    }
                    if !types.isEmpty {
                        LibraryCaption(text: "TRANSACTION TYPES",
                                       tooltip: "Transaction types recorded in library activity")
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(types.enumerated()), id: \.offset) { _, item in
                                let title = P.typeLabel(item.type), value = P.formatInteger(item.count)
                                LibraryKeyValueRow(title: title, value: value, accessibilityLabel: "\(title): \(value)")
                            }
                        }
                    }
                }
            }
        }
    }
    private func footnote(_ insights: LibraryInsights) -> some View {
        let through = insights.throughDate.map { P.formatDate($0) } ?? "unknown date"
        let sourceTooltip = P.sourceSummary(throughDate: insights.throughDate)
        return VStack(alignment: .leading, spacing: 6) {
            let summary = insights.summary
            Text("\(P.formatInteger(summary.importedTracks)) imported tracks · \(P.formatInteger(summary.playlistOnlyTracks)) only in playlists")
                .libraryText(Typography.system(12, .regular), Theme.textSecondary)
            if insights.limitations.isEmpty {
                LibraryEmptyText(text: "No limitations reported for this snapshot.", fontSize: 11.5,
                                 color: Theme.textTertiary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(insights.limitations.enumerated()), id: \.offset) { _, limitation in
                        block("• \(limitation)", Typography.system(11.5, .regular), Theme.textTertiary)
                    }
                }
            }
            LibraryHairline().padding(.top, 4)
            Text("Through \(through)").libraryText(Typography.digits(11, .medium), Theme.textTertiary)
                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: sourceTooltip))
                .accessibilityLabel("Library insights source: \(sourceTooltip)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel("Library limitations and source")
    }
}

@MainActor
final class LibraryInsightsView: NSView {
    let sourcePath: String?
    private(set) var insights: LibraryInsights?
    private(set) var missingStateView: LibraryMissingStateView?
    var onOpenArtistDetail: ((String) -> Void)?
    let scrollView = NSScrollView()
    let document = FlippedView()
    let store: LibraryInsightsStore
    private var hostingView: LibraryHostingView<LibraryInsightsPage>?
    private var loadingView: ObsidianLoadingWellView?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0
    var growthMetric: LibraryGrowthMetric { store.growthMetric }
    var growthRange: LibraryGrowthRange { store.growthRange }
    var activityChartRange: LibraryGrowthRange { store.activityChartRange }
    init(snapshotPath: String?) {
        self.sourcePath = snapshotPath
        self.insights = nil
        self.missingStateView = nil
        self.store = LibraryInsightsStore(insights: nil)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.group)
        applyRootAppearance()
        let well = ObsidianLoadingWellView(
            pattern: .rankingRows(count: 5, artworkCircular: false),
            accessibilityLabel: "Loading library insights")
        well.translatesAutoresizingMaskIntoConstraints = false
        addSubview(well)
        loadingView = well
        well.setLoading(true)
        NSLayoutConstraint.activate([
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            well.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            well.topAnchor.constraint(equalTo: topAnchor, constant: 18)
        ])
        startLoad()
    }
    deinit {
        loadTask?.cancel()
    }
    private func startLoad() {
        loadGeneration &+= 1
        let token = loadGeneration
        let snapshotPath = sourcePath
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                LibraryInsights.loadResult(beside: snapshotPath)
            }.value
            guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
            self.loadTask = nil
            self.finishLoad(result)
        }
    }
    private func finishLoad(_ result: LibraryInsightsLoadResult) {
        loadingView?.setLoading(false)
        loadingView?.removeFromSuperview()
        loadingView = nil
        switch result {
        case .loaded(let loaded):
            insights = loaded
            store.insights = loaded
            setAccessibilityLabel("Saved library")
            buildContent()
        case .missing, .unreadable:
            let unreadable = result == .unreadable
            let state = LibraryMissingStateView(
                title: unreadable ? "Library insights unavailable" : "Library insights not found",
                message: unreadable
                    ? "Library data could not be read from listening.duckdb schema version 2. Rebuild the snapshot with complete summary, additions, playlists, favorites, activity and listening fields, then reopen this section. Run this from the repository root:"
                    : "Import a snapshot with library data in listening.duckdb, then reopen this section. It must include complete summary, additions, playlists, favorites, activity and listening fields. Run this from the repository root:"
            )
            missingStateView = state
            setAccessibilityLabel("Library unavailable")
            state.translatesAutoresizingMaskIntoConstraints = false
            addSubview(state)
            NSLayoutConstraint.activate([
                state.leadingAnchor.constraint(equalTo: leadingAnchor), state.trailingAnchor.constraint(equalTo: trailingAnchor),
                state.topAnchor.constraint(equalTo: topAnchor), state.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func applyRootAppearance() {
        layer?.backgroundColor = Theme.canvas.cgColor
        needsDisplay = true
    }
    func refreshAppearance() {
        applyRootAppearance()
        hostingView?.needsDisplay = true
    }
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
        let host = LibraryHostingView(rootView: LibraryInsightsPage(
            store: store, onOpenArtistDetail: { [weak self] name in self?.onOpenArtistDetail?(name) }))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentHuggingPriority(.defaultLow, for: .horizontal)
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.setContentHuggingPriority(.required, for: .vertical)
        host.setContentCompressionResistancePriority(.required, for: .vertical)
        document.addSubview(host)
        hostingView = host
        let bottomPin = host.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor)
        let bottomMatch = host.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        bottomMatch.priority = .defaultHigh
        let heightMatch = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        heightMatch.priority = .defaultLow
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor), scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor), scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor), heightMatch,
            host.leadingAnchor.constraint(equalTo: document.leadingAnchor), host.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            host.topAnchor.constraint(equalTo: document.topAnchor), bottomPin, bottomMatch
        ])
    }
}
