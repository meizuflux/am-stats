import AppKit
import SwiftUI
@MainActor
final class LibraryExtendedStore: ObservableObject {
    @Published var selectedTab: LibraryExtendedTabsView.Tab = .growth {
        didSet { if oldValue != selectedTab { onTabChange?(selectedTab) } }
    }
    @Published var insights: LibraryExtendedInsights?
    var onTabChange: ((LibraryExtendedTabsView.Tab) -> Void)?
}
/// Four-tab extended analytics panel (`Growth · Playlists · Composition · Health`)
/// backed by `library_insights.json` `extended`, hosted via `NSHostingView`.
@MainActor
final class LibraryExtendedTabsView: NSView {
    enum Tab: Int, CaseIterable {
        case growth = 0, playlists = 1, composition = 2, health = 3
        var title: String { ["Growth", "Playlists", "Composition", "Health"][rawValue] }
    }
    let store: LibraryExtendedStore
    private let hostingView: NSHostingView<LibraryExtendedRootView>
    private(set) var selectedTab: Tab = .growth
    private var configured: LibraryExtendedInsights?
    override init(frame frameRect: NSRect) {
        let store = LibraryExtendedStore()
        self.store = store
        self.hostingView = NSHostingView(rootView: LibraryExtendedRootView(store: store))
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.group); setAccessibilityLabel("Extended library analysis")
        store.onTabChange = { [weak self] tab in self?.selectedTab = tab }
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.defaultHigh, for: .vertical)
        hostingView.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor), hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor), hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func selectTab(_ tab: Tab) {
        selectedTab = tab; if store.selectedTab != tab { store.selectedTab = tab }
    }
    func configure(with ext: LibraryExtendedInsights) {
        guard configured != ext else { return }
        configured = ext
        store.insights = ext
    }
}
struct LibraryExtendedRootView: View {
    @ObservedObject var store: LibraryExtendedStore
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LibrarySegmentedTabs(selection: $store.selectedTab)
            if let ext = store.insights {
                switch store.selectedTab {
                case .growth: growthTab(ext.growth)
                case .playlists: playlistsTab(ext.playlistEcosystem)
                case .composition: compositionTab(ext.composition, devices: ext.devices)
                case .health: healthTab(ext.health)
                }
            } else {
                LibraryCard(title: "Library analysis", subtitle: "Extended library insights are unavailable for this snapshot.") { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private struct LibrarySegmentedTabs: View {
        @Binding var selection: LibraryExtendedTabsView.Tab
        var body: some View {
            HStack(spacing: 2) {
                ForEach(LibraryExtendedTabsView.Tab.allCases, id: \.self) { tab in
                    Button { selection = tab } label: {
                        Text(tab.title).font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tab == selection ? Color.white : Color(nsColor: Theme.textSecondary))
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tab == selection ? Color(nsColor: Theme.raspberry) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(tab.title) tab")
                    .accessibilityValue(tab == selection ? "selected" : "not selected")
                    .accessibilityAddTraits(tab == selection ? .isSelected : [])
                }
            }
            .padding(3).frame(minWidth: 360, maxWidth: 480)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: Theme.surfaceSubtle)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color(nsColor: Theme.borderSubtle), lineWidth: 0.75))
            .accessibilityElement(children: .contain).accessibilityLabel("Library analysis sections")
        }
    }
    // Growth
    private func growthTab(_ g: LibraryExtendedInsights.Growth) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Library growth & monthly churn",
                        subtitle: "Cumulative saved tracks with monthly additions (coral) and purges (amber). Hover any month for details.",
                        trailing: String(format: "%.1f hrs saved", g.totalHours)) { GrowthChurnChart(points: g.cumulativeByMonth) }
            LibraryCard(title: "Library growth by genre", subtitle: "Cumulative saved tracks by top genres over time.",
                        trailing: "\(g.cumulativeByMonth.count) months") { GenreStreamgraphChart(stream: g.genreStreamgraph) }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "Biggest single-day imports", subtitle: "Largest track-add bursts.") {
                    ForEach(Array(g.peakAddDays.prefix(8).enumerated()), id: \.offset) { _, d in StatRow(label: d.date, value: "+\(d.count) tracks") }
                }
                LibraryCard(title: "Biggest purge months", subtitle: "Months with the most removed tracks.") {
                    ForEach(Array(g.peakPurgeMonths.prefix(8).enumerated()), id: \.offset) { _, p in
                        StatRow(label: p.month, value: "-\(p.purged)", detail: "+\(p.added) (net \(p.net >= 0 ? "+\(p.net)" : "\(p.net)"))")
                    }
                }
            }
        }
    }
    // Playlists
    private func playlistsTab(_ pe: LibraryExtendedInsights.PlaylistEcosystem) -> some View {
        let overlapTitle = "\(Int((pe.overlap.inTwoPlusShare * 100).rounded()))% in 2+ playlists"
        return VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Playlist growth over time",
                        subtitle: "Reconstructed from updateContainer snapshots and appendContainerItems logs.",
                        trailing: "\(pe.freshness.modifiedIn2026)/\(pe.freshness.totalNonFolder) active in 2026") {
                PlaylistGrowthChart(playlists: pe.growth.playlists)
            }
            LibraryCard(title: "Playlist ecosystem & track overlap",
                        subtitle: "Hover any playlist arc to inspect shared tracks with other collections.", trailing: overlapTitle) {
                PlaylistChordRepresentable(chord: pe.chordMatrix).frame(maxWidth: .infinity).frame(height: 280)
            }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "Overlap distribution",
                            subtitle: "\(FormatSupport.groupedInteger(pe.overlap.uniqueTracksInPlaylists)) unique tracks across playlists · max \(pe.overlap.maxPlaylistsPerTrack) playlists for one track.") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(pe.overlap.distribution.enumerated()), id: \.offset) { _, b in
                            StatRow(label: b.playlists == "1" ? "1 playlist" : "\(b.playlists) playlists", value: FormatSupport.groupedInteger(b.count))
                        }
                        if pe.collaborations.total > 0 { StatRow(label: "Collaboration events", value: FormatSupport.groupedInteger(pe.collaborations.total)) }
                    }
                }
                LibraryCard(title: "Playlist growth & freshness",
                            subtitle: "\(pe.growth.totalTrackedPlaylists) tracked · \(pe.freshness.dormantBefore2025) untouched since <2025.") {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(pe.growth.playlists.prefix(8).enumerated()), id: \.offset) { idx, pl in
                            HStack(spacing: 8) {
                                Circle().fill(Color(nsColor: pl.isActive2026 ? Theme.successText : Theme.textTertiary)).frame(width: 7, height: 7)
                                Text(pl.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(nsColor: Theme.textPrimary)).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 8)
                                Text("\(FormatSupport.groupedInteger(pl.currentCount)) · \(pl.editCount) edits")
                                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color(nsColor: Theme.textSecondary)).lineLimit(1)
                                PlaylistSparkline(values: pl.monthlyPoints.map(\.count), color: LibraryChartPalette.swiftColor(at: idx))
                            }
                            .padding(.vertical, 3).accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }
    // Composition
    private func compositionTab(_ c: LibraryExtendedInsights.Composition, devices: LibraryExtendedInsights.Devices) -> some View {
        let decades = c.releaseDecades.filter { $0.decade != "Unknown" }.sorted { $0.decade < $1.decade }
        let maxCount = decades.map(\.count).max() ?? 0
        let bars = decades.map { LibraryColumnChart.Bar(label: $0.decade, value: $0.count, highlight: $0.count == maxCount) }
        return VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Release decades & digging depth",
                        subtitle: "Median age when saved: \(c.musicAge.medianAgeYears ?? 0)y · \(FormatSupport.formatPercent(c.musicAge.sameYearShare)) same release year · \(FormatSupport.formatPercent(c.musicAge.tenPlusYearsShare)) 10+ yrs old.",
                        trailing: "\(FormatSupport.formatPercent(c.musicAge.tenPlusYearsShare)) back-catalog") {
                LibraryColumnChart(bars: bars, height: 160)
            }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "Saved genres", subtitle: "Share of all saved tracks.") {
                    ForEach(Array(c.genres.prefix(10).enumerated()), id: \.offset) { idx, g in
                        StatRow(label: g.genre, value: FormatSupport.formatPercent(g.share), detail: FormatSupport.groupedInteger(g.count),
                                color: idx < 6 ? LibraryChartPalette.swiftColor(at: idx) : nil)
                    }
                }
                LibraryCard(title: "Top saved artists & breadth",
                            subtitle: "\(c.artistBreadth.oneTrackArtists) of \(c.artistBreadth.totalArtists) artists (\(FormatSupport.formatPercent(c.artistBreadth.oneTrackShare))) have just 1 saved track.") {
                    ForEach(Array(c.topSavedArtists.prefix(10).enumerated()), id: \.offset) { _, a in
                        StatRow(label: a.artist, value: "\(FormatSupport.groupedInteger(a.trackCount)) tracks", detail: "\(a.albumCount) alb")
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "File formats", subtitle: "Extension metadata in your saved library.") {
                    ForEach(Array(c.formats.prefix(6).enumerated()), id: \.offset) { _, f in
                        StatRow(label: f.extensionName, value: FormatSupport.groupedInteger(f.count), detail: FormatSupport.formatPercent(f.share))
                    }
                }
                LibraryCard(title: "Curation devices", subtitle: "\(devices.totalTransactions) activity transactions.") {
                    ForEach(Array(devices.byModel.prefix(6).enumerated()), id: \.offset) { _, d in
                        StatRow(label: d.model, value: "\(FormatSupport.groupedInteger(d.count)) tx", detail: FormatSupport.formatPercent(d.share))
                    }
                }
            }
        }
    }
    // Health
    private func healthTab(_ h: LibraryExtendedInsights.Health) -> some View {
        let eng = h.playActivityEngagement
        let colors = LibraryChartPalette.healthBucketColors.map { Color(nsColor: $0) }
        let segments = eng.playBuckets.enumerated().map { idx, b in StackedStripView.Segment(label: b.label, fraction: b.share, color: colors[idx % colors.count]) }
        let recent = Array(h.favoritesCumulativeByMonth.suffix(12))
        let favBars = recent.map { item in
            LibraryColumnChart.Bar(label: libraryMonthName(item.month) ?? String(item.month.suffix(2)), value: item.cumulative, highlight: item.month == recent.last?.month)
        }
        return VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Library engagement & dust",
                        subtitle: "Cross-checked against Play Activity (Apple's Library Track Play Count reports \(h.libraryMetadataPlayCounts.buckets.first?.count ?? 0) unplayed — stale).",
                        trailing: "\(FormatSupport.formatPercent(eng.playedShare)) played") {
                VStack(alignment: .leading, spacing: 4) {
                    StackedStripView(segments: segments).frame(height: 24).padding(.bottom, 4)
                    ForEach(Array(eng.playBuckets.enumerated()), id: \.offset) { idx, b in
                        StatRow(label: b.label, value: "\(FormatSupport.groupedInteger(b.count)) tracks",
                                detail: FormatSupport.formatPercent(b.share), color: colors[idx % colors.count])
                    }
                    StatRow(label: "Played, untouched 180+ days / 365+ days",
                            value: "\(eng.playedNotTouched180Days) / \(eng.playedNotTouched365Days)").padding(.top, 2)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "Saved vs listened genres",
                            subtitle: "Ratio > 1.0× means you listen more than you save; < 1.0× means you save more than you play.") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(h.genreListeningVsLibrary.prefix(10).enumerated()), id: \.offset) { _, row in
                            let ratioText = row.listenToSaveRatio.map { String(format: "%.2f×", $0) } ?? "—"
                            StatRow(label: row.genre, value: ratioText,
                                    detail: "saved \(FormatSupport.formatPercent(row.libraryShare)) · played \(FormatSupport.formatPercent(row.listeningShare))")
                        }
                    }
                }
                LibraryCard(title: "Favorites momentum", subtitle: "Cumulative favorite songs over time.",
                            trailing: "\(FormatSupport.groupedInteger(h.favoritesCumulativeByMonth.last?.cumulative ?? 0)) total") {
                    LibraryColumnChart(bars: favBars, height: 150, accent: LibraryChartPalette.swiftColor(at: 3))
                }
            }
        }
    }
}
