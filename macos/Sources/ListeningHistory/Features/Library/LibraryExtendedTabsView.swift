import AppKit
import SwiftUI

// Stay within the parent SwiftUI layout pass. Measuring a nested hosting view
// from sizeThatFits re-enters AttributeGraph during launch and resizing.
struct LibraryHistoryView: View {
    let insights: LibraryExtendedInsights

    var body: some View {
        let growth = insights.growth
        VStack(alignment: .leading, spacing: 16) {
            LibraryCard(title: "When you saved your music",
                        subtitle: "Tracks still in your library, grouped by the month you added them.",
                        trailing: growth.totalHours >= 0.05 ? String(format: "%.1f hours", growth.totalHours) : nil) {
                GrowthChurnChart(points: growth.cumulativeByMonth)
            }
            playlistHistory(insights.playlistEcosystem)
            DisclosureGroup("Genres and biggest changes") { growthDetails(growth) }
            DisclosureGroup("Artists, albums and formats") {
                compositionTab(insights.composition, devices: insights.devices)
            }
            DisclosureGroup("How much of your library you play") { healthTab(insights.health) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func growthDetails(_ g: LibraryExtendedInsights.Growth) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Library growth by genre", subtitle: "Cumulative saved tracks by top genres over time.",
                        trailing: "\(g.cumulativeByMonth.count) months") { GenreStreamgraphChart(stream: g.genreStreamgraph) }
            HStack(alignment: .top, spacing: 14) {
                LibraryCard(title: "Biggest single-day imports", subtitle: "Days with the most saved tracks.") {
                    ForEach(Array(g.peakAddDays.prefix(8).enumerated()), id: \.offset) { _, d in StatRow(label: d.date, value: "+\(d.count) tracks") }
                }
                LibraryCard(title: "Most removals", subtitle: "Months with the most removed tracks.") {
                    ForEach(Array(g.peakPurgeMonths.prefix(8).enumerated()), id: \.offset) { _, p in
                        StatRow(label: p.month, value: "-\(p.purged)", detail: "+\(p.added) (net \(p.net >= 0 ? "+\(p.net)" : "\(p.net)"))")
                    }
                }
            }
        }
    }
    // Playlists
    private func playlistHistory(_ pe: LibraryExtendedInsights.PlaylistEcosystem) -> some View {
        let overlapTitle = "\(Int((pe.overlap.inTwoPlusShare * 100).rounded()))% in 2+ playlists"
        return VStack(alignment: .leading, spacing: 14) {
            LibraryCard(title: "Playlist history",
                        subtitle: "Track counts are reconstructed from playlist edits. Before the first snapshot, only recorded additions are known.") {
                PlaylistGrowthChart(playlists: pe.growth.playlists)
            }
            DisclosureGroup("Track overlap · \(overlapTitle)") {
                LibraryCard(title: "Shared tracks",
                            subtitle: "Hover any playlist arc to inspect shared tracks with other collections.") {
                    PlaylistChordRepresentable(chord: pe.chordMatrix).frame(maxWidth: .infinity).frame(height: 280)
                }
                LibraryCard(title: "Overlap distribution",
                            subtitle: "\(FormatSupport.groupedInteger(pe.overlap.uniqueTracksInPlaylists)) unique tracks across playlists · max \(pe.overlap.maxPlaylistsPerTrack) playlists for one track.") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(pe.overlap.distribution.enumerated()), id: \.offset) { _, b in
                            StatRow(label: b.playlists == "1" ? "1 playlist" : "\(b.playlists) playlists", value: FormatSupport.groupedInteger(b.count))
                        }
                        if pe.collaborations.total > 0 { StatRow(label: "Collaboration events", value: FormatSupport.groupedInteger(pe.collaborations.total)) }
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
