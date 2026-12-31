import AppKit
import SwiftUI


struct MusicArtistBrowseEntry: Equatable, Sendable {
    let name: String
    let searchKey: String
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
        searchKey = MusicIdentity.normalized(name) ?? name.lowercased()
        self.creditedMilliseconds = creditedMilliseconds
        self.playCount = playCount
        self.songCount = songCount
        self.albumCount = albumCount
    }
    var route: MusicRoute { .artist(id: nil, name: name) }
}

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
            ?? .album(id: nil, title: title, artist: artist, artistIsKnown: true)
    }
    var creditedArtistText: String {
        artist ?? "Artist not credited"
    }
}

extension MusicArtistBrowseEntry: Identifiable { var id: String { name } }
extension MusicAlbumBrowseEntry: Identifiable { var id: String { "\(title)\u{1F}\(artist ?? "")" } }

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


private enum MusicBrowseFormat {
    static func count(_ value: Int, singular: String, plural: String? = nil) -> String {
        let noun = value == 1 ? singular : (plural ?? singular + "s")
        return "\(FormatSupport.groupedInteger(value)) \(noun)"
    }
    static func normalized(_ value: String) -> String {
        MusicIdentity.normalized(value) ?? value.lowercased()
    }
}

struct ScopedFilterBanner: Equatable, Sendable {
    let detail: String
    let message: String?
    let loading: Bool
    let showsAllTime: Bool

    var detailText: String {
        loading ? "\(detail) · Loading…" : detail
    }
}

private let browsePageSize = 100
/// Delay before a typed browse query recomputes results. Slightly under the
/// 180ms artwork scroll debounce (`CoverLibrary.scrollDebounce`) so typing
/// still feels responsive while coalescing per-keystroke filter+sorts.
private let browseQueryDebounce: Duration = .milliseconds(150)

@MainActor
@Observable
final class BrowseStore<Item: Equatable & Identifiable> {
    var previewOnly = false
    var loadFailed = false
    private(set) var query = ""
    private(set) var sortIndex = 0
    private(set) var items: [Item] = []
    private(set) var visible: [Item] = []
    private(set) var displayLimit: Int
    var scopedBanner: ScopedFilterBanner?
    @ObservationIgnored var onClearScopedFilter: (() -> Void)?
    @ObservationIgnored var onAllTime: (() -> Void)?
    @ObservationIgnored let pageSize: Int
    @ObservationIgnored private let matches: @MainActor (Item, String) -> Bool
    @ObservationIgnored private let order: @MainActor (Item, Item, Int) -> Bool
    @ObservationIgnored private var pendingQueryTask: Task<Void, Never>?
    @ObservationIgnored private var queryGeneration: UInt64 = 0
    init(items: [Item] = [], pageSize: Int = browsePageSize, matches: @escaping @MainActor (Item, String) -> Bool, order: @escaping @MainActor (Item, Item, Int) -> Bool) {
        self.pageSize = pageSize
        self.displayLimit = pageSize
        self.items = items
        self.matches = matches
        self.order = order
        recompute()
    }
    deinit {
        pendingQueryTask?.cancel()
    }
    /// Invalidates any debounced typed-query recompute so a later task wakeup
    /// cannot apply results superseded by a synchronous refresh.
    private func cancelPendingQueryRecompute() {
        queryGeneration += 1
        pendingQueryTask?.cancel()
        pendingQueryTask = nil
    }
    func setQuery(_ value: String) {
        guard value != query || pendingQueryTask != nil else { return }
        cancelPendingQueryRecompute()
        query = value
        recompute()
    }
    /// Typed-search entry point used by the SwiftUI text field: the query text
    /// updates immediately (so the field shows the keystroke), but the
    /// filter+sort recompute is deferred until typing pauses. Synchronous
    /// `setQuery` remains the path for host/scope/data refreshes and tests.
    func setQueryDebounced(_ value: String) {
        guard value != query else { return }
        query = value
        queryGeneration += 1
        let generation = queryGeneration
        pendingQueryTask?.cancel()
        pendingQueryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: browseQueryDebounce)
            } catch {
                return
            }
            guard !Task.isCancelled, let self,
                  queryGeneration == generation, query == value else { return }
            pendingQueryTask = nil
            recompute()
        }
    }
    func setSort(_ value: Int) {
        guard value != sortIndex || pendingQueryTask != nil else { return }
        cancelPendingQueryRecompute()
        sortIndex = value
        recompute()
    }
    func setItems(_ value: [Item]) {
        guard value != items || pendingQueryTask != nil else { return }
        // A pending typed query flushed here must land exactly where its
        // deferred recompute would have: at the reset page-size limit.
        let previousLimit = pendingQueryTask != nil ? pageSize : displayLimit
        cancelPendingQueryRecompute()
        if value == items {
            recompute()
            return
        }
        items = value
        recompute()
        displayLimit = max(pageSize, min(previousLimit, visible.count))
    }
    func showMore() {
        let remaining = visible.count - displayLimit
        guard remaining > 0 else { return }
        displayLimit += min(pageSize, remaining)
    }
    private func recompute() {
        let needle = MusicIdentity.normalized(query)
        let filtered = needle.map { needle in items.filter { matches($0, needle) } } ?? items
        visible = filtered.sorted { order($0, $1, sortIndex) }
        displayLimit = pageSize
    }
}


struct MusicBrowseRowModel {
    let route: MusicRoute
    let title, subtitle, metric: String
    let coverID, coverTitle, coverArtist, coverAlbum: String?
    let coverAccessibility: String
    let cornerStyle: AlbumArtView.CornerStyle
    let coverSize, rowHeight: CGFloat
    let accessibilityLabel, help: String
}

protocol MusicBrowseModel: Equatable, Identifiable {
    static var title: String { get }
    static var searchPlaceholder: String { get }
    static var searchHelp: String { get }
    static var sortTitles: [String] { get }
    static var sortHelp: String { get }
    static func matches(_ item: Self, _ needle: String) -> Bool
    static func order(_ lhs: Self, _ rhs: Self, sortIndex: Int) -> Bool
    static func row(_ item: Self, sortIndex: Int) -> MusicBrowseRowModel
    static func coverage(_ index: MusicDetailIndex?) -> String
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, scoped: Bool) -> String
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, loadFailed: Bool) -> (title: String, message: String)?
}

extension MusicBrowseModel {
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> String {
        countText(displayed: displayed, total: total, trimmed: trimmed, index: index, inventory: inventory, scoped: false)
    }
}

private func browseFont(_ font: NSFont) -> Font { Font(font as CTFont) }

@MainActor
private struct BrowseSortControl: NSViewRepresentable {
    let titles: [String]
    let accessibilityLabel: String
    let accessibilityHint: String
    let accessibilityIdentifier: String
    @Binding var selection: Int

    final class Coordinator: NSObject {
        var onChange: (Int) -> Void
        init(onChange: @escaping (Int) -> Void) { self.onChange = onChange }
        @MainActor @objc func changed(_ sender: NSSegmentedControl) {
            onChange(sender.selectedSegment)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator { index in
            if selection != index { selection = index }
        }
    }

    func makeNSView(context: Context) -> UtilityRangeControl {
        let widths = titles.map { max(56, ceil(CGFloat($0.count) * 7.2 + 20)) }
        let control = UtilityRangeControl(
            labels: titles,
            accessibilityLabels: titles.map { "Sort by \($0.lowercased())" },
            segmentWidths: widths,
            height: UtilityRangeControl.controlHeight
        )
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.selectedSegment = selection
        control.setAccessibilityLabel(accessibilityLabel)
        control.setAccessibilityHelp(accessibilityHint)
        control.setAccessibilityIdentifier(accessibilityIdentifier)
        for (idx, title) in titles.enumerated() {
            control.setToolTip("Sort by \(title.lowercased())", forSegment: idx)
        }
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: UtilityRangeControl, context: Context) {
        context.coordinator.onChange = { index in
            if selection != index { selection = index }
        }
        if control.selectedSegment != selection {
            control.selectedSegment = selection
        }
    }
}

@MainActor
private struct MusicBrowseRootView<Item: MusicBrowseModel>: View {
    var store: BrowseStore<Item>
    let index: MusicDetailIndex?
    let covers: CoverLibrary?
    let onOpen: (MusicRoute) -> Void
    @FocusState private var isSearchFocused: Bool
    private var trimmedQuery: String { store.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var remaining: Int { max(0, store.visible.count - store.displayLimit) }
    private var coverage: String { Item.coverage(index) }
    private var showsControls: Bool {
        if !store.items.isEmpty || !trimmedQuery.isEmpty { return true }
        return Item.self == MusicArtistBrowseEntry.self && index == nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let banner = store.scopedBanner {
                scopedBannerView(banner)
            }
            header
            if !coverage.isEmpty {
                Text(coverage)
                    .font(browseFont(Typography.system(11.5))).foregroundStyle(Color(nsColor: Theme.textTertiary)).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8).padding(.horizontal, 28)
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if Item.self == MusicArtistBrowseEntry.self {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 16) {
                            ForEach(Array(store.visible.prefix(store.displayLimit))) { item in
                                let row = Item.row(item, sortIndex: store.sortIndex)
                                ArtistTile(row: row, covers: covers) { onOpen(row.route) }
                            }
                        }
                    } else if Item.self == MusicAlbumBrowseEntry.self {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 16) {
                            ForEach(Array(store.visible.prefix(store.displayLimit))) { item in
                                let row = Item.row(item, sortIndex: store.sortIndex)
                                AlbumTile(row: row, covers: covers) { onOpen(row.route) }
                            }
                        }
                    } else {
                        ForEach(Array(store.visible.prefix(store.displayLimit))) { item in
                            let row = Item.row(item, sortIndex: store.sortIndex)
                            MusicBrowseRowView(row: row, covers: covers) { onOpen(row.route) }
                        }
                    }
                    if remaining > 0 {
                        let nextBatch = min(store.pageSize, remaining)
                        Button { store.showMore() } label: {
                            Text("Show \(FormatSupport.groupedInteger(nextBatch)) more")
                                .font(browseFont(Typography.system(12.5, .medium)))
                                .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                                .padding(.horizontal, 6).padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show \(FormatSupport.groupedInteger(nextBatch)) more \(Item.title.lowercased())")
                    }
                    if let empty = Item.emptyState(displayed: store.visible.count, total: store.items.count, trimmed: trimmedQuery, index: index, inventory: index != nil, loadFailed: store.loadFailed && store.scopedBanner == nil) {
                        emptyCard(empty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4).padding(.horizontal, 28).padding(.bottom, 20)
            }.padding(.top, showsControls ? 8 : 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: Theme.canvas))
    }
    private func scopedBannerView(_ banner: ScopedFilterBanner) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(banner.detailText)
                    .font(browseFont(Typography.system(12, .semibold)))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Button("Clear") { store.onClearScopedFilter?() }
                    .buttonStyle(.plain)
                    .font(browseFont(Typography.system(12, .medium)))
                    .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                    .accessibilityLabel("Clear scoped filter")
                if banner.showsAllTime {
                    Button("All Time") { store.onAllTime?() }
                        .buttonStyle(.plain)
                        .font(browseFont(Typography.system(12, .medium)))
                        .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                        .accessibilityLabel("All Time")
                }
            }
            if let message = banner.message, !message.isEmpty {
                Text(message)
                    .font(browseFont(Typography.system(11.5)))
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: Radius.r10, style: .continuous).fill(Color(nsColor: Theme.surfaceSubtle)))
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(banner.message.map { "Scoped filter: \(banner.detailText). \($0)" } ?? "Scoped filter: \(banner.detailText)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Item.title)
                    .font(browseFont(Typography.system(28, .bold)))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    .fixedSize(horizontal: true, vertical: false)
                if Item.self == MusicArtistBrowseEntry.self && index == nil && store.scopedBanner == nil {
                    if store.previewOnly {
                        Text("Listening time only")
                            .font(browseFont(Typography.system(12, .medium)))
                            .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    } else {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(store.items.isEmpty ? "Loading artists…" : "Loading details…")
                            .font(browseFont(Typography.system(12, .medium)))
                            .foregroundStyle(Color(nsColor: Theme.textSecondary))
                            .lineLimit(1)
                    }
                }
                if Item.self == MusicAlbumBrowseEntry.self && index == nil && store.scopedBanner == nil && store.loadFailed {
                    Text("Unavailable")
                        .font(browseFont(Typography.system(12, .medium)))
                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                }
                let count = Item.countText(
                    displayed: store.visible.count,
                    total: store.items.count,
                    trimmed: trimmedQuery,
                    index: index,
                    inventory: index != nil,
                    scoped: store.scopedBanner != nil
                )
                if !count.isEmpty {
                    Text(count)
                        .font(browseFont(Typography.system(12, .medium)))
                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            if showsControls {
                VStack(alignment: .leading, spacing: 9) {
                    searchField
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        BrowseSortControl(
                            titles: Item.sortTitles,
                            accessibilityLabel: "Sort \(Item.title.lowercased())",
                            accessibilityHint: Item.sortHelp,
                            accessibilityIdentifier: "\(Item.title.lowercased())-browse-sort",
                            selection: Binding(get: { store.sortIndex }, set: { store.setSort($0) })
                        )
                        .fixedSize()
                    }
                }
            }
        }.padding(.top, 18).padding(.horizontal, 28)
    }
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(AppFont.system(12, .medium)).foregroundStyle(Color(nsColor: Theme.textTertiary))
            TextField(Item.searchPlaceholder, text: Binding(get: { store.query }, set: { store.setQueryDebounced($0) }))
                .textFieldStyle(.plain).font(browseFont(Typography.system(12.5))).foregroundStyle(Color(nsColor: Theme.textPrimary))
                .focused($isSearchFocused)
                .accessibilityLabel(Item.searchPlaceholder).accessibilityHint(Item.searchHelp).accessibilityIdentifier("\(Item.title.lowercased())-browse-search")
            if !store.query.isEmpty {
                Button { store.setQuery("") } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color(nsColor: Theme.textTertiary))
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9).frame(height: 28).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.r7, style: .continuous).fill(Color(nsColor: Theme.surface)))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.r7, style: .continuous)
                .strokeBorder(Color(nsColor: isSearchFocused ? Theme.raspberry : Theme.borderSubtle), lineWidth: isSearchFocused ? 1.5 : 1)
        )
    }
    private func emptyCard(_ state: (title: String, message: String)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.title)
                .font(browseFont(Typography.system(14, .semibold))).foregroundStyle(Color(nsColor: Theme.textPrimary)).lineLimit(1).truncationMode(.tail)
            Text(state.message)
                .font(browseFont(Typography.system(12.5))).foregroundStyle(Color(nsColor: Theme.textSecondary)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: Radius.r14, style: .continuous).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: Radius.r14, style: .continuous).strokeBorder(Color(nsColor: Theme.borderSubtle), lineWidth: 1))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(state.title). \(state.message)")
    }
}

@MainActor
private struct AlbumTile: View {
    let row: MusicBrowseRowModel
    let covers: CoverLibrary?
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                BrowseCoverView(
                    covers: covers,
                    id: row.coverID,
                    title: row.coverTitle,
                    artist: row.coverArtist,
                    album: row.coverAlbum,
                    accessibilityText: row.coverAccessibility,
                    cornerStyle: .rounded(radius: Radius.r10)
                )
                .frame(width: 112, height: 112)
                .padding(.bottom, 5)
                Text(row.title)
                    .font(browseFont(Typography.system(13.5, .semibold)))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(row.subtitle)
                    .font(browseFont(Typography.system(12)))
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(row.metric)
                    .font(browseFont(Typography.digits(12, .medium)))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Radius.r12).fill(isHovered ? Color(nsColor: Theme.surfaceHover) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(row.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.help)
    }
}

@MainActor
private struct ArtistTile: View {
    let row: MusicBrowseRowModel
    let covers: CoverLibrary?
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 5) {
                BrowseCoverView(covers: covers, id: nil, title: nil, artist: row.title, album: nil,
                                accessibilityText: row.coverAccessibility, cornerStyle: .circular)
                    .frame(width: 112, height: 112)
                    .padding(.bottom, 5)
                Text(row.title)
                    .font(browseFont(Typography.system(13.5, .semibold)))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    .lineLimit(1)
                Text(row.metric)
                    .font(browseFont(Typography.digits(12, .medium)))
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Radius.r12).fill(isHovered ? Color(nsColor: Theme.surfaceHover) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(row.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.help)
    }
}

@MainActor
private struct MusicBrowseRowView: View {
    let row: MusicBrowseRowModel
    let covers: CoverLibrary?
    let onTap: () -> Void
    @State private var isHovered = false
    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                BrowseCoverView(covers: covers, id: row.coverID, title: row.coverTitle, artist: row.coverArtist, album: row.coverAlbum, accessibilityText: row.coverAccessibility, cornerStyle: row.cornerStyle)
                    .frame(width: row.coverSize, height: row.coverSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(browseFont(Typography.system(13.5, .semibold))).foregroundStyle(Color(nsColor: Theme.textPrimary))
                        .lineLimit(1).truncationMode(.tail)
                    Text(row.subtitle)
                        .font(browseFont(Typography.system(11.5))).foregroundStyle(Color(nsColor: Theme.textSecondary))
                        .lineLimit(1).truncationMode(.tail)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(row.metric)
                    .font(browseFont(Typography.digits(12.5, .medium))).foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                    .lineLimit(1).truncationMode(.tail).frame(minWidth: 72, alignment: .trailing)
            }
            .padding(.leading, 12).padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: row.rowHeight, maxHeight: row.rowHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.r12, style: .continuous).fill(Color(nsColor: isHovered ? Theme.surfaceHover : Theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: Radius.r12, style: .continuous).strokeBorder(Color(nsColor: isHovered ? Theme.raspberryBorder : Theme.borderSubtle), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.r12, style: .continuous))
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel).accessibilityHint(row.help)
    }
}


@MainActor
private struct BrowseCoverView: NSViewRepresentable {
    final class Coordinator {
        struct Request: Equatable { let id, title, artist, album: String? }
        var lastRequest: Request?
        weak var lastLibrary: CoverLibrary?
    }
    let covers: CoverLibrary?
    let id, title, artist, album: String?
    let accessibilityText: String
    let cornerStyle: AlbumArtView.CornerStyle
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> AlbumArtView {
        let view = AlbumArtView(cornerStyle: cornerStyle)
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: AlbumArtView, context: Context) {
        let coordinator = context.coordinator
        if view.cornerStyle != cornerStyle { view.cornerStyle = cornerStyle }
        if view.accessibilityText != accessibilityText { view.accessibilityText = accessibilityText }
        let request = Coordinator.Request(id: id, title: title, artist: artist, album: album)
        guard coordinator.lastRequest != request || coordinator.lastLibrary !== covers else { return }
        coordinator.lastRequest = request
        coordinator.lastLibrary = covers
        view.display(using: covers, id: id, title: title, artist: artist, album: album)
    }
}


class MusicBrowseHostView<Item: MusicBrowseModel>: NSView {
    let store: BrowseStore<Item>
    private var hostingView: NSHostingView<MusicBrowseRootView<Item>>?
    private var index: MusicDetailIndex?
    private(set) var scopedSelection: HomeSelection?
    private var savedOrdinaryState: (items: [Item], query: String, sort: Int, previewOnly: Bool, loadFailed: Bool)?
    var onClearScopedFilter: (() -> Void)?
    var onAllTime: (() -> Void)?
    var scopedItemsForTesting: [Item] { store.items }
    var scopedBannerForTesting: ScopedFilterBanner? { store.scopedBanner }
    var onOpenRoute: ((MusicRoute) -> Void)?
    var covers: CoverLibrary? {
        didSet { if oldValue !== covers { refreshRootView() } }
    }
    override init(frame frameRect: NSRect) {
        let initialPageSize = (Item.self == MusicArtistBrowseEntry.self || Item.self == MusicAlbumBrowseEntry.self) ? 12 : browsePageSize
        store = BrowseStore(pageSize: initialPageSize,
                            matches: { Item.matches($0, $1) }, order: { Item.order($0, $1, sortIndex: $2) })
        super.init(frame: frameRect)
        store.onClearScopedFilter = { [weak self] in self?.onClearScopedFilter?() }
        store.onAllTime = { [weak self] in self?.onAllTime?() }
        wantsLayer = true
        setLayerBackground(Theme.canvas)
        identifier = NSUserInterfaceItemIdentifier("music-\(Item.title.lowercased())-browse")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(Item.title) browser")
        let host = NSHostingView(rootView: makeRootView())
        host.pin(to: self)
        hostingView = host
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(index: MusicDetailIndex, items: [Item]) {
        self.index = index
        if scopedSelection != nil {
            if savedOrdinaryState != nil {
                savedOrdinaryState?.items = items
                savedOrdinaryState?.previewOnly = false
                savedOrdinaryState?.loadFailed = false
            }
            refreshRootView()
            return
        }
        store.previewOnly = false
        store.loadFailed = false
        store.setItems(items)
        refreshRootView()
    }

    func applyOrdinaryPreview(_ items: [Item], previewOnly: Bool = false) {
        if scopedSelection != nil {
            if savedOrdinaryState != nil {
                savedOrdinaryState?.items = items
                savedOrdinaryState?.previewOnly = previewOnly
                savedOrdinaryState?.loadFailed = false
            }
            return
        }
        store.previewOnly = previewOnly
        store.loadFailed = false
        store.setItems(items)
    }

    func markOrdinaryPreviewOnly() {
        if scopedSelection != nil {
            savedOrdinaryState?.previewOnly = true
            return
        }
        store.previewOnly = true
    }

    func markOrdinaryLoadFailed() {
        if scopedSelection != nil {
            savedOrdinaryState?.loadFailed = true
            return
        }
        store.loadFailed = true
    }

    func beginScopedFilter(_ selection: HomeSelection, banner: ScopedFilterBanner) {
        if scopedSelection == nil {
            savedOrdinaryState = (
                items: store.items,
                query: store.query,
                sort: store.sortIndex,
                previewOnly: store.previewOnly,
                loadFailed: store.loadFailed
            )
        }
        scopedSelection = selection
        store.setQuery("")
        store.setSort(0)
        store.scopedBanner = banner
        refreshRootView()
    }

    func applyScopedItems(_ items: [Item], selection: HomeSelection, banner: ScopedFilterBanner) {
        guard scopedSelection == selection else { return }
        store.setItems(items)
        store.previewOnly = false
        store.scopedBanner = banner
        refreshRootView()
    }

    func applyScopedUnavailable(selection: HomeSelection, banner: ScopedFilterBanner) {
        guard scopedSelection == selection else { return }
        store.setItems([])
        store.scopedBanner = banner
        refreshRootView()
    }

    func clearScopedFilter() {
        guard scopedSelection != nil else { return }
        let saved = savedOrdinaryState
        scopedSelection = nil
        savedOrdinaryState = nil
        store.scopedBanner = nil
        if let saved {
            store.previewOnly = saved.previewOnly
            store.loadFailed = saved.loadFailed
            store.setItems(saved.items)
            store.setQuery(saved.query)
            store.setSort(saved.sort)
        }
        refreshRootView()
    }
    func refreshAppearance() {
        wantsLayer = true
        setLayerBackground(Theme.canvas)
        hostingView?.needsDisplay = true
    }
    private func refreshRootView() { hostingView?.rootView = makeRootView() }
    private func makeRootView() -> MusicBrowseRootView<Item> {
        MusicBrowseRootView(store: store, index: index, covers: covers) { [weak self] route in self?.onOpenRoute?(route) }
    }
}


final class ArtistsBrowseView: MusicBrowseHostView<MusicArtistBrowseEntry> {
    var onOpenArtist: ((MusicRoute) -> Void)? {
        didSet { onOpenRoute = onOpenArtist }
    }
    func configure(index: MusicDetailIndex) { super.configure(index: index, items: index.artistBrowseEntries) }
    func configure(index: MusicDetailIndex, artists: [MusicArtistBrowseEntry]) { super.configure(index: index, items: artists) }
}

extension MusicArtistBrowseEntry: MusicBrowseModel {
    static let title = "Artists", searchPlaceholder = "Search artists", searchHelp = "Filter artists by name"
    static let sortTitles = ArtistBrowseSort.allCases.map(\.title)
    static let sortHelp = "Sort artists by listening time, plays, or name"
    static func matches(_ entry: MusicArtistBrowseEntry, _ needle: String) -> Bool { entry.searchKey.contains(needle) }
    static func order(_ lhs: MusicArtistBrowseEntry, _ rhs: MusicArtistBrowseEntry, sortIndex: Int) -> Bool {
        switch ArtistBrowseSort(rawValue: sortIndex) ?? .playtime {
        case .name: break
        case .playtime:
            let left = lhs.creditedMilliseconds ?? Int64.min, right = rhs.creditedMilliseconds ?? Int64.min
            if left != right { return left > right }
            let leftPlays = lhs.playCount ?? Int.min, rightPlays = rhs.playCount ?? Int.min
            if leftPlays != rightPlays { return leftPlays > rightPlays }
        case .plays:
            let left = lhs.playCount ?? Int.min, right = rhs.playCount ?? Int.min
            if left != right { return left > right }
            let leftTime = lhs.creditedMilliseconds ?? Int64.min, rightTime = rhs.creditedMilliseconds ?? Int64.min
            if leftTime != rightTime { return leftTime > rightTime }
        }
        let leftName = lhs.searchKey, rightName = rhs.searchKey
        if leftName != rightName { return leftName < rightName }
        return lhs.name < rhs.name
    }
    static func row(_ entry: MusicArtistBrowseEntry, sortIndex: Int) -> MusicBrowseRowModel {
        let playsSort = (ArtistBrowseSort(rawValue: sortIndex) ?? .playtime) == .plays
        let metric = playsSort
            ? entry.playCount.map { "\(FormatSupport.groupedInteger($0)) \($0 == 1 ? "play" : "plays")" } ?? "—"
            : entry.creditedMilliseconds.map { FormatSupport.formatDuration(milliseconds: $0) } ?? "—"
        return MusicBrowseRowModel(
            route: entry.route, title: entry.name, subtitle: "", metric: metric,
            coverID: nil, coverTitle: nil, coverArtist: entry.name, coverAlbum: nil,
            coverAccessibility: "Artist cover or placeholder for \(entry.name)",
            cornerStyle: .circular, coverSize: 44, rowHeight: 64,
            accessibilityLabel: "Artist \(entry.name), \(metric)", help: "Open artist page for \(entry.name)"
        )
    }
    static func coverage(_ index: MusicDetailIndex?) -> String {
        ""
    }
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, scoped: Bool) -> String {
        if scoped {
            if total == 0 { return "0 artists" }
            if !trimmed.isEmpty {
                return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "artist"))"
            }
            return MusicBrowseFormat.count(total, singular: "artist")
        }
        guard index != nil else { return "" }
        if !inventory { return "Unavailable" }
        if total == 0 { return "0 artists" }
        if !trimmed.isEmpty {
            return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "artist"))"
        }
        return "\(MusicBrowseFormat.count(total, singular: "artist")) · All Time"
    }
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, loadFailed: Bool) -> (title: String, message: String)? {
        guard index != nil, displayed == 0 else { return nil }
        if !inventory {
            return ("Artists unavailable", "Artist browsing isn't available for this export yet.")
        }
        if total == 0 {
            let unavailable = index.map { $0.dashboardStatus != .available && $0.songsStatus != .available && $0.daysStatus != .available } ?? false
            return unavailable
                ? ("Artists unavailable", "Import your listening history to browse artists.")
                : ("No artists yet", "No artists appear in your imported listening history yet.")
        }
        return ("No artists match \"\(trimmed)\"", "Try a different name, or clear the search to see all \(MusicBrowseFormat.count(total, singular: "artist")).")
    }
}


final class AlbumsBrowseView: MusicBrowseHostView<MusicAlbumBrowseEntry> {
    var onOpenAlbum: ((MusicRoute) -> Void)? {
        didSet { onOpenRoute = onOpenAlbum }
    }
    func configure(index: MusicDetailIndex) { super.configure(index: index, items: index.albumBrowseEntries) }
    func configure(index: MusicDetailIndex, albums: [MusicAlbumBrowseEntry]) { super.configure(index: index, items: albums) }
}

extension MusicAlbumBrowseEntry: MusicBrowseModel {
    static let title = "Albums", searchPlaceholder = "Search albums or artists", searchHelp = "Filter albums by title or artist"
    static let sortTitles = AlbumBrowseSort.allCases.map(\.title)
    static let sortHelp = "Sort albums by playtime, track count, or title"
    static func matches(_ entry: MusicAlbumBrowseEntry, _ needle: String) -> Bool {
        MusicIdentity.normalized(entry.title)?.contains(needle) == true
            || MusicIdentity.normalized(entry.artist)?.contains(needle) == true
    }
    static func order(_ lhs: MusicAlbumBrowseEntry, _ rhs: MusicAlbumBrowseEntry, sortIndex: Int) -> Bool {
        switch AlbumBrowseSort(rawValue: sortIndex) ?? .playtime {
        case .playtime:
            if lhs.observedMilliseconds != rhs.observedMilliseconds { return lhs.observedMilliseconds > rhs.observedMilliseconds }
            return tieBreak(lhs, rhs)
        case .tracks:
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
            if lhs.observedMilliseconds != rhs.observedMilliseconds { return lhs.observedMilliseconds > rhs.observedMilliseconds }
            return tieBreak(lhs, rhs)
        case .title: return tieBreak(lhs, rhs)
        }
    }
    private static func tieBreak(_ lhs: MusicAlbumBrowseEntry, _ rhs: MusicAlbumBrowseEntry) -> Bool {
        let leftTitle = MusicBrowseFormat.normalized(lhs.title), rightTitle = MusicBrowseFormat.normalized(rhs.title)
        if leftTitle != rightTitle { return leftTitle < rightTitle }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        let leftArtist = MusicBrowseFormat.normalized(lhs.artist ?? ""), rightArtist = MusicBrowseFormat.normalized(rhs.artist ?? "")
        if leftArtist != rightArtist { return leftArtist < rightArtist }
        return (lhs.artist ?? "") < (rhs.artist ?? "")
    }
    static func row(_ entry: MusicAlbumBrowseEntry, sortIndex: Int) -> MusicBrowseRowModel {
        let sort = AlbumBrowseSort(rawValue: sortIndex) ?? .playtime
        let trackPhrase = MusicBrowseFormat.count(entry.trackCount, singular: "track")
        let playtime = FormatSupport.formatDuration(milliseconds: entry.observedMilliseconds)
        let metric = sort == .tracks ? trackPhrase : playtime
        let artistPhrase = entry.artist.map { "by \($0)" } ?? "with no credited artist"
        let coverArtistPhrase = entry.artist.map { "by \($0)" } ?? "no credited artist"
        let detailSummary = sort == .tracks ? "\(trackPhrase), \(playtime)" : "\(playtime), \(trackPhrase)"
        return MusicBrowseRowModel(
            route: entry.route, title: entry.title, subtitle: entry.creditedArtistText, metric: metric,
            coverID: entry.representativeSongID, coverTitle: entry.representativeSongTitle,
            coverArtist: entry.artist, coverAlbum: entry.title,
            coverAccessibility: "Album cover for \(entry.title), \(coverArtistPhrase)",
            cornerStyle: .rounded(radius: Radius.r10), coverSize: 112, rowHeight: 68,
            accessibilityLabel: "Album \(entry.title) \(artistPhrase), \(detailSummary)",
            help: "Open album page for \(entry.title)"
        )
    }
    static func coverage(_ index: MusicDetailIndex?) -> String {
        ""
    }
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, scoped: Bool) -> String {
        if scoped {
            if total == 0 { return "0 albums" }
            if !trimmed.isEmpty {
                return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "album"))"
            }
            return MusicBrowseFormat.count(total, singular: "album")
        }
        guard let index else { return "" }
        if !inventory || (total == 0 && index.daysStatus != .available) { return "" }
        if total == 0 { return "0 albums" }
        if !trimmed.isEmpty {
            return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "album"))"
        }
        return "\(MusicBrowseFormat.count(total, singular: "album")) · All Time"
    }
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool, loadFailed: Bool) -> (title: String, message: String)? {
        if loadFailed, displayed == 0 {
            return ("Albums unavailable", "Album browsing couldn't be loaded because listening.duckdb could not be read.")
        }
        guard let index, displayed == 0 else { return nil }
        if index.daysStatus != .available {
            return ("No album history", "Re-import your Apple Music export with daily listening history to browse albums.")
        }
        if !inventory {
            return ("No album history", "Album browsing isn't available for this export yet.")
        }
        if total == 0 {
            return ("No album history", "No album titles were included in your imported daily listening history.")
        }
        return ("No albums match \"\(trimmed)\"", "Try a different album title or artist, or clear the search to see all \(MusicBrowseFormat.count(total, singular: "album")).")
    }
}
