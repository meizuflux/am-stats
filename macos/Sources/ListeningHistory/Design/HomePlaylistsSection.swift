import AppKit
import SwiftUI

@MainActor
final class HomePlaylistsView: NSStackView {
    var onSeeAll: (() -> Void)? {
        didSet {
            model.onSeeAll = onSeeAll
            updateSeeAllVisibility()
        }
    }

    /// Opens one playlist from its row. Rows without a stable playlist key fall back to `onSeeAll`.
    var onOpenPlaylist: ((HomePlaylist) -> Void)? {
        didSet { model.onOpenPlaylist = onOpenPlaylist }
    }
    private var hasLibraryPlaylists = false
    private var hasDatabasePlaylists = false
    private func updateSeeAllVisibility() {
        model.showsSeeAll = onSeeAll != nil && (hasLibraryPlaylists || hasDatabasePlaylists)
    }
    private var covers: CoverLibrary?
    private let model = HomePlaylistsModel()
    private let hostingView: NSHostingView<HomePlaylistsRootView>

    override init(frame frameRect: NSRect) {
        hostingView = NSHostingView(rootView: HomePlaylistsRootView(model: model))
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.group)
        setAccessibilityLabel("Top playlists")

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        model.loadingView.setLoading(true)
        addFullWidth(hostingView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func clearHover() {
        model.hoverResetToken &+= 1
    }

    var emptyTextForTesting: String { model.emptyText ?? "" }
    var subtitleForTesting: String { model.subtitle }
    var playlistTitlesForTesting: [String] { model.rows.map(\.title) }
    var playlistRowIDsForTesting: [String] { model.rows.map(\.id) }
    var playlistDisambiguationsForTesting: [String?] { model.rows.map(\.detail) }
    func pressRowForTesting(at index: Int) { model.press(model.rows[index]) }
    var seeAllTitleForTesting: String { model.seeAllTitle }

    func update(insights: LibraryInsights?, covers: CoverLibrary? = nil, resolved: Bool) {
        if let covers { self.covers = covers; model.covers = covers }
        // The independent library callback controls only the library link.
        hasLibraryPlaylists = resolved && (insights?.playlists.total ?? 0) > 0
        updateSeeAllVisibility()
    }

    func apply(_ state: HomeDatabaseState?, loading: Bool, covers: CoverLibrary?) {
        self.covers = covers
        model.covers = covers
        model.hoverResetToken &+= 1

        model.isLoading = loading && state?.playlists == nil
        model.loadingView.isHidden = !model.isLoading
        model.loadingView.setLoading(model.isLoading)
        guard let state, let items = state.playlists else {
            hasDatabasePlaylists = false
            updateSeeAllVisibility()
            let playlistsFailed = !loading && state?.failedStages.contains(.playlists) == true
            model.subtitle = loading ? "" : (playlistsFailed ? "Playlists unavailable" : "Playlist activity unavailable")
            model.subtitleHelp = "Only plays with an explicit playlist ID in Play Activity are counted."
            model.rows = []
            model.emptyText = loading ? nil : (playlistsFailed
                ? "Playlist activity could not be read."
                : (state == nil
                    ? "No playlist data available for this selection."
                    : "Reimport your export to include dated playlist activity."))
            return
        }
        model.subtitle = "Playlist listening time"
        model.subtitleHelp = state.current.activityCoverage == .partial
            ? "Only plays with an explicit playlist ID in Play Activity are counted. Partial coverage."
            : "Only plays with an explicit playlist ID in Play Activity are counted."
        hasDatabasePlaylists = !items.isEmpty
        updateSeeAllVisibility()
        guard let leader = items.first else {
            model.rows = []
            model.emptyText = state.current.activityCoverage == .none
                ? "No Play Activity coverage for this period."
                : "No plays with playlist IDs in this selection."
            return
        }
        model.emptyText = nil
        let maxMs = Double(max(1, leader.listenedMs))
        let duplicateTitles = Dictionary(grouping: items, by: \.title).filter { $0.value.count > 1 }.keys
        model.rows = items.enumerated().map { index, item in
            HomePlaylistRow(
                rank: index + 1,
                playlist: item,
                duration: FormatSupport.formatDuration(milliseconds: item.listenedMs),
                shareRatio: Double(item.listenedMs) / maxMs,
                isLeader: index == 0,
                detail: duplicateTitles.contains(item.title) ? Self.disambiguation(for: item) : nil
            )
        }
    }
}

extension HomePlaylistsView {
    /// Secondary text shown only for same-titled playlists: track count and creation date.
    static func disambiguation(for item: HomePlaylist) -> String {
        var parts: [String] = []
        if let count = item.trackCount { parts.append("\(count) \(count == 1 ? "song" : "songs")") }
        if let iso = item.createdISO, let civil = CivilDate.parseISO(iso) { parts.append("added \(civil.monthDayYear)") }
        return parts.isEmpty ? "another playlist" : parts.joined(separator: " · ")
    }
}

@MainActor
@Observable
private final class HomePlaylistsModel {
    @ObservationIgnored let loadingView = ObsidianLoadingWellView(
        pattern: .playlistRows(count: 5), accessibilityLabel: "Loading playlist activity"
    )
    var isLoading = true
    var subtitle = ""
    var subtitleHelp = "Only plays with an explicit playlist ID in Play Activity are counted."
    var rows: [HomePlaylistRow] = []
    var emptyText: String?
    var showsSeeAll = false
    var seeAllTitle = "See all playlists"
    var hoverResetToken = 0
    @ObservationIgnored var covers: CoverLibrary?
    @ObservationIgnored var onSeeAll: (() -> Void)?
    @ObservationIgnored var onOpenPlaylist: ((HomePlaylist) -> Void)?

    var isRowInteractive: Bool { onOpenPlaylist != nil || onSeeAll != nil }

    func press(_ row: HomePlaylistRow) {
        if row.playlist.key != nil, let onOpenPlaylist {
            onOpenPlaylist(row.playlist)
        } else {
            onSeeAll?()
        }
    }
}

private struct HomePlaylistRow: Identifiable {
    let rank: Int
    let playlist: HomePlaylist
    let duration: String
    let shareRatio: Double
    let isLeader: Bool
    /// Only set for playlists that share a title with another row.
    let detail: String?
    var title: String { playlist.title }
    /// Stable identity (playlist key), never rank + title: two playlists can share a title.
    var id: String { playlist.key ?? "rank-\(rank)" }
}

private struct HomePlaylistsRootView: View {
    var model: HomePlaylistsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Top playlists")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                Spacer(minLength: 0)
                if model.showsSeeAll && !model.isLoading {
                    Button(model.seeAllTitle) { model.onSeeAll?() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                        .accessibilityLabel(model.seeAllTitle)
                }
            }
            if model.isLoading {
                AppKitViewBridge(view: model.loadingView)
                    .frame(height: model.loadingView.intrinsicContentSize.height)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                        .lineLimit(1)
                        .help(model.subtitleHelp)
                        .accessibilityHint(model.subtitleHelp)
                    if !model.rows.isEmpty {
                        VStack(spacing: 2) {
                            ForEach(model.rows) { row in
                                HomePlaylistRowView(
                                    row: row,
                                    covers: model.covers,
                                    isInteractive: model.isRowInteractive,
                                    resetToken: model.hoverResetToken,
                                    onPress: { model.press(row) }
                                )
                            }
                        }
                    } else if let emptyText = model.emptyText {
                        Text(emptyText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(nsColor: Theme.textTertiary))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomePlaylistRowView: View {
    let row: HomePlaylistRow
    let covers: CoverLibrary?
    let isInteractive: Bool
    let resetToken: Int
    let onPress: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hoverColor: Color {
        reduceTransparency
            ? Color(nsColor: Theme.surfaceHover)
            : Color.white.opacity(InteractionMetrics.rowHoverWhite)
    }

    private var isHoveredAlpha: CGFloat {
        isHovered
            ? min(1.0, (row.isLeader ? 0.72 : 0.36) + 0.16)
            : (row.isLeader ? 0.72 : 0.36)
    }

    @ViewBuilder private var rowContent: some View {
        HStack(spacing: 0) {
            Text(String(row.rank))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                .frame(width: 16, alignment: .trailing)
                .padding(.leading, 4)
            HomeArtworkView(spec: .playlist(title: row.title), covers: covers)
                .frame(width: 32, height: 32)
                .scaleEffect(isHovered && !reduceMotion ? 1.012 : 1)
                .padding(.leading, 8)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(row.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(nsColor: Theme.textTertiary))
                            .lineLimit(1)
                            .layoutPriority(-1)
                    }
                    Spacer(minLength: 0)
                    Text(row.duration)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                        .lineLimit(1)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color(nsColor: Theme.surfaceSubtle))
                        Rectangle()
                            .fill(Color(nsColor: Theme.raspberry).opacity(isHoveredAlpha))
                            .frame(width: row.shareRatio > 0.01 ? max(4, proxy.size.width * row.shareRatio) : 0)
                    }
                }
                .frame(height: 2)
                .padding(.bottom, 2)
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
        }
        .frame(height: 42)
        .contentShape(Rectangle())
    }

    var body: some View {
        Group {
            if isInteractive {
                Button(action: onPress) { rowContent }
                    .buttonStyle(.plain)
            } else {
                rowContent
            }
        }
        .onHover { inside in isHovered = isInteractive && inside }
        .onChange(of: resetToken) { _, _ in isHovered = false }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? hoverColor : Color.clear)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.rank), \(row.title)\(row.detail.map { ", " + $0 } ?? ""), \(row.duration)")
        .accessibilityAddTraits(isInteractive ? .isButton : [])
    }
}
