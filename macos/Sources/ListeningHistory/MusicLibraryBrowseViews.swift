import AppKit
import Combine
import SwiftUI

// MARK: - Browse entry models

/// One artist row for `ArtistsBrowseView`; optional fields mean "not covered".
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

/// One observed album row for `AlbumsBrowseView`; title and artist stay distinct.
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

// MARK: - Shared formatting and cache

private enum MusicBrowseFormat {
    static func count(_ value: Int, singular: String, plural: String? = nil) -> String {
        let noun = value == 1 ? singular : (plural ?? singular + "s")
        return "\(FormatSupport.groupedInteger(value)) \(noun)"
    }
    static func normalized(_ value: String) -> String {
        MusicIdentity.normalized(value) ?? value.lowercased()
    }
    static func nameOrder(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalized(lhs), right = normalized(rhs)
        return left != right ? left < right : lhs < rhs
    }
}

private let browsePageSize = 100

/// Caches filtered and sorted rows; recomputes only when inputs change.
@MainActor
final class BrowseStore<Item: Equatable & Identifiable>: ObservableObject {
    @Published private(set) var query = ""
    @Published private(set) var sortIndex = 0
    @Published private(set) var items: [Item] = []
    @Published private(set) var visible: [Item] = []
    @Published private(set) var displayLimit = browsePageSize
    private let matches: @MainActor (Item, String) -> Bool
    private let order: @MainActor (Item, Item, Int) -> Bool
    init(items: [Item] = [], matches: @escaping @MainActor (Item, String) -> Bool, order: @escaping @MainActor (Item, Item, Int) -> Bool) {
        self.items = items
        self.matches = matches
        self.order = order
        recompute()
    }
    func setQuery(_ value: String) {
        guard value != query else { return }
        query = value
        recompute()
    }
    func setSort(_ value: Int) {
        guard value != sortIndex else { return }
        sortIndex = value
        recompute()
    }
    func setItems(_ value: [Item]) {
        guard value != items else { return }
        items = value
        recompute()
    }
    func showMore() {
        let remaining = visible.count - displayLimit
        guard remaining > 0 else { return }
        displayLimit += min(browsePageSize, remaining)
    }
    private func recompute() {
        let needle = MusicIdentity.normalized(query)
        let filtered = needle.map { needle in items.filter { matches($0, needle) } } ?? items
        visible = filtered.sorted { order($0, $1, sortIndex) }
        displayLimit = browsePageSize
    }
}

// MARK: - SwiftUI browse chrome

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
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> String
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> (title: String, message: String)?
}

private func browseFont(_ font: NSFont) -> Font { Font(font as CTFont) }

@MainActor
private struct MusicBrowseRootView<Item: MusicBrowseModel>: View {
    @ObservedObject var store: BrowseStore<Item>
    let index: MusicDetailIndex?
    let covers: CoverLibrary?
    let onOpen: (MusicRoute) -> Void
    private var trimmedQuery: String { store.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var remaining: Int { max(0, store.visible.count - store.displayLimit) }
    private var coverage: String { Item.coverage(index) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !coverage.isEmpty {
                Text(coverage)
                    .font(browseFont(Typography.system(11.5))).foregroundStyle(Color(nsColor: Theme.textTertiary)).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8).padding(.horizontal, 24)
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(store.visible.prefix(store.displayLimit))) { item in
                        let row = Item.row(item, sortIndex: store.sortIndex)
                        MusicBrowseRowView(row: row, covers: covers) { onOpen(row.route) }
                    }
                    if remaining > 0 {
                        let nextBatch = min(browsePageSize, remaining)
                        Button { store.showMore() } label: {
                            Text("Show \(nextBatch) more (\(FormatSupport.groupedInteger(remaining)) remaining)")
                                .font(browseFont(Typography.system(12.5, .medium))).foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Theme.surfaceSubtle)))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: Theme.raspberryBorder), lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                    if let empty = Item.emptyState(displayed: store.visible.count, total: store.items.count, trimmed: trimmedQuery, index: index, inventory: index != nil) {
                        emptyCard(empty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4).padding(.horizontal, 24).padding(.bottom, 20)
            }.padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: Theme.canvas))
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(Item.title)
                    .font(browseFont(Typography.system(24, .semibold))).foregroundStyle(Color(nsColor: Theme.textPrimary)).fixedSize(horizontal: true, vertical: false)
                Text(Item.countText(displayed: store.visible.count, total: store.items.count, trimmed: trimmedQuery, index: index, inventory: index != nil))
                    .font(browseFont(Typography.system(12, .medium))).foregroundStyle(Color(nsColor: Theme.textSecondary)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Text("Sort")
                    .font(browseFont(Typography.system(11.5, .medium))).foregroundStyle(Color(nsColor: Theme.textTertiary)).fixedSize()
                Picker("Sort", selection: Binding(get: { store.sortIndex }, set: { store.setSort($0) })) {
                    ForEach(Array(Item.sortTitles.indices), id: \.self) { index in
                        Text(Item.sortTitles[index]).tag(index)
                    }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.regular)
                .frame(minWidth: 112, alignment: .leading)
                .accessibilityLabel("Sort \(Item.title.lowercased())").accessibilityHint(Item.sortHelp)
                .accessibilityIdentifier("\(Item.title.lowercased())-browse-sort")
            }
            searchField
        }.padding(.top, 22).padding(.horizontal, 24)
    }
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color(nsColor: Theme.textTertiary))
            TextField(Item.searchPlaceholder, text: Binding(get: { store.query }, set: { store.setQuery($0) }))
                .textFieldStyle(.plain).font(browseFont(Typography.system(12.5))).foregroundStyle(Color(nsColor: Theme.textPrimary))
                .accessibilityLabel(Item.searchPlaceholder).accessibilityHint(Item.searchHelp).accessibilityIdentifier("\(Item.title.lowercased())-browse-search")
            if !store.query.isEmpty {
                Button { store.setQuery("") } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color(nsColor: Theme.textTertiary))
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8).frame(height: 28).frame(maxWidth: 280, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: Theme.borderSubtle), lineWidth: 1))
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
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: Theme.borderSubtle), lineWidth: 1))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(state.title). \(state.message)")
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
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: isHovered ? Theme.surfaceHover : Theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: isHovered ? Theme.raspberryBorder : Theme.borderSubtle), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel).accessibilityHint(row.help)
    }
}

// MARK: - Album art bridge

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

// MARK: - Shared hosting NSView

class MusicBrowseHostView<Item: MusicBrowseModel>: NSView {
    let store: BrowseStore<Item>
    private var hostingView: NSHostingView<MusicBrowseRootView<Item>>?
    private var index: MusicDetailIndex?
    var onOpenRoute: ((MusicRoute) -> Void)?
    var covers: CoverLibrary? {
        didSet { if oldValue !== covers { refreshRootView() } }
    }
    override init(frame frameRect: NSRect) {
        store = BrowseStore(matches: { Item.matches($0, $1) }, order: { Item.order($0, $1, sortIndex: $2) })
        super.init(frame: frameRect)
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
        store.setItems(items)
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

// MARK: - Artists browser

/// First-class, searchable and sortable artist browser over `MusicDetailIndex`.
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
    static let sortHelp = "Sort artists by credited playtime, song plays or name"
    static func matches(_ entry: MusicArtistBrowseEntry, _ needle: String) -> Bool { MusicIdentity.normalized(entry.name)?.contains(needle) ?? false }
    static func order(_ lhs: MusicArtistBrowseEntry, _ rhs: MusicArtistBrowseEntry, sortIndex: Int) -> Bool {
        switch ArtistBrowseSort(rawValue: sortIndex) ?? .playtime {
        case .name: return MusicBrowseFormat.nameOrder(lhs.name, rhs.name)
        case .playtime:
            let left = lhs.creditedMilliseconds ?? Int64.min, right = rhs.creditedMilliseconds ?? Int64.min
            if left != right { return left > right }
        case .plays:
            let left = lhs.playCount ?? Int.min, right = rhs.playCount ?? Int.min
            if left != right { return left > right }
            let leftTime = lhs.creditedMilliseconds ?? Int64.min, rightTime = rhs.creditedMilliseconds ?? Int64.min
            if leftTime != rightTime { return leftTime > rightTime }
        }
        let leftName = MusicBrowseFormat.normalized(lhs.name), rightName = MusicBrowseFormat.normalized(rhs.name)
        if leftName != rightName { return leftName < rightName }
        return lhs.name < rhs.name
    }
    static func row(_ entry: MusicArtistBrowseEntry, sortIndex: Int) -> MusicBrowseRowModel {
        let parts: [String?] = [
            entry.creditedMilliseconds.map { "\(FormatSupport.formatDuration(milliseconds: $0)) credited" } ?? "No credited Play Activity time",
            entry.songCount.map { MusicBrowseFormat.count($0, singular: "song") },
            entry.albumCount.map { MusicBrowseFormat.count($0, singular: "album") }
        ]
        let subtitle = parts.compactMap { $0 }.joined(separator: " · ")
        let playsSort = (ArtistBrowseSort(rawValue: sortIndex) ?? .playtime) == .plays
        let metric = playsSort
            ? entry.playCount.map { "\(FormatSupport.groupedInteger($0)) \($0 == 1 ? "play" : "plays")" } ?? "—"
            : entry.creditedMilliseconds.map { FormatSupport.formatDuration(milliseconds: $0) } ?? "—"
        return MusicBrowseRowModel(
            route: entry.route, title: entry.name, subtitle: subtitle, metric: metric,
            coverID: nil, coverTitle: nil, coverArtist: entry.name, coverAlbum: nil,
            coverAccessibility: "Artist cover or placeholder for \(entry.name)",
            cornerStyle: .circular, coverSize: 44, rowHeight: 64,
            accessibilityLabel: "Artist \(entry.name), \(subtitle), \(metric)", help: "Open artist page for \(entry.name)"
        )
    }
    static func coverage(_ index: MusicDetailIndex?) -> String {
        index == nil ? "" : "All-history artists from your recorded listening."
    }
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> String {
        guard index != nil else { return "" }
        if !inventory { return "Artist inventory unavailable" }
        if total == 0 { return "0 artists" }
        if !trimmed.isEmpty {
            return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "artist"))"
        }
        return "\(MusicBrowseFormat.count(total, singular: "artist")) · all-history"
    }
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> (title: String, message: String)? {
        guard index != nil, displayed == 0 else { return nil }
        if !inventory {
            return ("Artist inventory unavailable", "This MusicDetailIndex snapshot does not expose its artist list to the browse view yet, so no artists are listed.")
        }
        if total == 0 {
            let unavailable = index.map { $0.dashboardStatus != .available && $0.songsStatus != .available && $0.daysStatus != .available } ?? false
            return unavailable
                ? ("Artist browsing unavailable", "dashboard.json, songs.json and days.json could not be read, so there are no recorded artists to list.")
                : ("No artists recorded", "No credited artists appear in the available dashboard.json, songs.json or days.json sources.")
        }
        return ("No artists match \"\(trimmed)\"", "Try a different name, or clear the search to see all \(MusicBrowseFormat.count(total, singular: "artist")).")
    }
}

// MARK: - Albums browser

/// First-class, searchable and sortable album browser over `MusicDetailIndex`.
final class AlbumsBrowseView: MusicBrowseHostView<MusicAlbumBrowseEntry> {
    var onOpenAlbum: ((MusicRoute) -> Void)? {
        didSet { onOpenRoute = onOpenAlbum }
    }
    func configure(index: MusicDetailIndex) { super.configure(index: index, items: index.albumBrowseEntries) }
    func configure(index: MusicDetailIndex, albums: [MusicAlbumBrowseEntry]) { super.configure(index: index, items: albums) }
}

extension MusicAlbumBrowseEntry: MusicBrowseModel {
    static let title = "Albums", searchPlaceholder = "Search albums or artists", searchHelp = "Filter observed albums by title or credited artist"
    static let sortTitles = AlbumBrowseSort.allCases.map(\.title)
    static let sortHelp = "Sort observed albums by playtime, track count or title"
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
        var subtitle = "\(entry.creditedArtistText) · \(MusicBrowseFormat.count(entry.trackCount, singular: "track"))"
        if let days = entry.observedDayCount {
            subtitle += " · \(MusicBrowseFormat.count(days, singular: "observed day"))"
        }
        let observed = FormatSupport.formatDuration(milliseconds: entry.observedMilliseconds)
        let trackPhrase = MusicBrowseFormat.count(entry.trackCount, singular: "track")
        let artistPhrase = entry.artist.map { "by \($0)" } ?? "with no credited artist"
        let coverArtistPhrase = entry.artist.map { "by \($0)" } ?? "no credited artist"
        return MusicBrowseRowModel(
            route: entry.route, title: entry.title, subtitle: subtitle, metric: observed,
            coverID: entry.representativeSongID, coverTitle: entry.representativeSongTitle,
            coverArtist: entry.artist, coverAlbum: entry.title,
            coverAccessibility: "Album cover or placeholder for \(entry.title), \(coverArtistPhrase)",
            cornerStyle: .rounded(radius: 8), coverSize: 48, rowHeight: 68,
            accessibilityLabel: "Album \(entry.title) \(artistPhrase), \(observed) observed, \(trackPhrase)",
            help: "Open album page for \(entry.title)"
        )
    }
    static func coverage(_ index: MusicDetailIndex?) -> String {
        guard let index else { return "" }
        return index.daysStatus == .available
            ? "All-history albums grouped by title and credited artist."
            : "Album browsing requires day detail beside dashboard.json."
    }
    static func countText(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> String {
        guard index != nil else { return "" }
        if !inventory { return "Album inventory unavailable" }
        if total == 0 { return "0 observed albums" }
        if !trimmed.isEmpty {
            return "\(FormatSupport.groupedInteger(displayed)) of \(MusicBrowseFormat.count(total, singular: "observed album"))"
        }
        return "\(MusicBrowseFormat.count(total, singular: "observed album")) · days.json"
    }
    static func emptyState(displayed: Int, total: Int, trimmed: String, index: MusicDetailIndex?, inventory: Bool) -> (title: String, message: String)? {
        guard index != nil, displayed == 0 else { return nil }
        if let index, index.daysStatus != .available {
            return ("Observed albums unavailable", "Album browsing is built from observed day-detail rows. \(index.daysStatus.description(for: "days.json"))")
        }
        if !inventory {
            return ("Album inventory unavailable", "This MusicDetailIndex snapshot does not expose its observed album list to the browse view yet, so no albums are listed.")
        }
        if total == 0 {
            return ("No observed albums", "No day-detail rows in days.json include an album title yet. Albums appear only when observed rows carry an album credit.")
        }
        return ("No albums match \"\(trimmed)\"", "Try a different album title or credited artist, or clear the search to see all \(MusicBrowseFormat.count(total, singular: "observed album")).")
    }
}
