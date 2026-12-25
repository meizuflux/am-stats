import AppKit
import SwiftUI

private typealias P = LibraryInsightsPresentation

// MARK: - Missing / invalid state
@MainActor
final class LibraryMissingStateView: MissingStateHostView {
    nonisolated static let libraryCommand = LibraryInsightsPresentation.missingCommand
    init(title: String, message: String) {
        super.init(
            title: title,
            message: message,
            symbolName: "books.vertical",
            commandText: Self.libraryCommand,
            copyAccessibilityLabel: "Copy library insights command",
            accessibilityLabel: "Library unavailable",
            accessibilityHelp: "\(title). \(message)"
        )
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Shared SwiftUI primitives
func libraryFont(_ font: NSFont) -> Font { Font(font as CTFont) }
extension View {
    func libraryText(_ font: NSFont, _ color: NSColor) -> some View {
        self.font(libraryFont(font)).foregroundStyle(Color(nsColor: color))
    }
}
struct LibraryPanelCard<Content: View>: View {
    let spacing: CGFloat; let content: Content
    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: InsightPalette.surface))
                .shadow(color: Color(nsColor: Theme.cardShadowColor).opacity(0.032), radius: 10, x: 0, y: 2))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(nsColor: Theme.hairline), lineWidth: 0.5))
    }
}
struct LibraryPanelHeader: View {
    let title: String; let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).libraryText(InsightType.system(16.5, .semibold), InsightPalette.graphite)
                .lineLimit(1).truncationMode(.tail)
            Text(subtitle).libraryText(InsightType.system(12.5, .regular), InsightPalette.secondary)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LibraryCaption: View {
    let text: String; var tooltip: String? = nil
    var body: some View {
        Text(text).libraryText(InsightType.system(9.5, .semibold), InsightPalette.tertiary)
            .kerning(0.7).lineLimit(1).truncationMode(.tail).help(Text(verbatim: tooltip ?? text))
    }
}
struct LibraryEmptyText: View {
    let text: String; var fontSize: CGFloat = 12.5; var color: NSColor = InsightPalette.secondary
    var body: some View {
        Text(text).libraryText(InsightType.system(fontSize, .regular), color)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LibraryTag: View {
    let text: String; var textColor: NSColor = InsightPalette.violetDeep; var background: NSColor = InsightPalette.violetSoft
    var fontSize: CGFloat = 9; var horizontalInset: CGFloat = 6; var verticalInset: CGFloat = 2
    var body: some View {
        Text(text).libraryText(InsightType.system(fontSize, .semibold), textColor)
            .lineLimit(1).padding(.horizontal, horizontalInset).padding(.vertical, verticalInset)
            .background(Capsule().fill(Color(nsColor: background))).fixedSize()
    }
}
struct LibraryHairline: View {
    var body: some View {
        Rectangle().fill(Color(nsColor: Theme.hairline)).frame(maxWidth: .infinity).frame(height: 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Metric grid
enum LibraryMetricGrid {
    static func columnCount(for width: CGFloat) -> Int {
        if width >= 760 { return 6 }
        if width >= 520 { return 3 }
        return 2
    }
}
struct LibraryMetricTileData: Identifiable {
    let caption, value, detail: String
    var id: String { caption }
}
struct LibraryMetricGridLayout: Layout {
    var gap: CGFloat = 10; var tileHeight: CGFloat = 86
    private func arrangement(width: CGFloat, count: Int) -> (frames: [CGRect], height: CGFloat) {
        guard count > 0, width >= 120 else { return ([], 0) }
        let columns = LibraryMetricGrid.columnCount(for: width)
        let rows = Int(ceil(Double(count) / Double(columns)))
        let tileWidth = max(1, (width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        let frames = (0..<count).map { index -> CGRect in
            CGRect(x: CGFloat(index % columns) * (tileWidth + gap),
                   y: CGFloat(index / columns) * (tileHeight + gap),
                   width: tileWidth, height: tileHeight)
        }
        return (frames, CGFloat(rows) * tileHeight + CGFloat(max(0, rows - 1)) * gap)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        return CGSize(width: proposal.width ?? width, height: arrangement(width: width, count: subviews.count).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrangement(width: bounds.width, count: subviews.count).frames.enumerated() where index < subviews.count {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }
}
struct LibraryMetricTileView: View {
    let caption: String; let value: String; let detail: String
    var body: some View {
        let summary = "\(caption): \(value), \(detail)"
        VStack(alignment: .leading, spacing: 3) {
            Text(caption.uppercased()).libraryText(InsightType.system(9.5, .semibold), InsightPalette.tertiary)
                .kerning(0.65).lineLimit(1).truncationMode(.tail).help(Text(verbatim: caption))
            Text(value).libraryText(InsightType.digits(20, .semibold), InsightPalette.graphite)
                .lineLimit(1).truncationMode(.tail)
            Text(detail).libraryText(InsightType.system(10.5, .regular), InsightPalette.secondary)
                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: detail))
        }
        .padding(.top, 11).padding(.leading, 12).padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: InsightPalette.surfaceMuted.withAlphaComponent(0.72))))
        .accessibilityElement(children: .ignore).accessibilityLabel(summary).help(Text(verbatim: summary))
    }
}

// MARK: - Pill selector
struct LibraryPillSelector: View {
    let titles: [String]; let selection: Binding<Int>; let accessibilityLabel: String; let tooltip: String
    var body: some View {
        HStack(spacing: 2) {
            ForEach(titles.indices, id: \.self) { index in
                let selected = index == selection.wrappedValue
                Button { selection.wrappedValue = index } label: {
                    Text(titles[index])
                        .libraryText(InsightType.system(11.5, .semibold), selected ? InsightPalette.violetDeep : InsightPalette.secondary)
                        .lineLimit(1).frame(maxWidth: .infinity).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? Color(nsColor: InsightPalette.violetSoft) : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(titles[index])
                .accessibilityValue(selected ? "selected" : "not selected")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .help(Text(verbatim: "\(titles[index]) — \(tooltip)"))
            }
        }
        .padding(3).frame(maxWidth: .infinity).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: InsightPalette.surfaceMuted)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color(nsColor: Theme.hairline), lineWidth: 0.5))
        .accessibilityElement(children: .contain).accessibilityLabel(accessibilityLabel).help(Text(verbatim: tooltip))
    }
}

// MARK: - Bars and charts
struct LibraryBar: View {
    let fraction: Double; var color: NSColor = InsightPalette.violet
    var body: some View {
        let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
        let track = Color(nsColor: InsightPalette.surfaceMuted)
        let fill = Color(nsColor: color)
        Canvas { context, size in
            let radius = size.height / 2
            context.fill(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .path(in: CGRect(origin: .zero, size: size)), with: .color(track))
            guard clamped > 0, size.width > 0, size.height > 0 else { return }
            let width = min(size.width, max(size.height, size.width * CGFloat(clamped)))
            context.fill(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .path(in: CGRect(x: 0, y: 0, width: width, height: size.height)), with: .color(fill))
        }
        .frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}
struct LibraryBarRow: View {
    let label: String; let count: Int; let maxCount: Int; let accessibilityLabel: String
    var color: NSColor = InsightPalette.violet
    var body: some View {
        let fraction = maxCount > 0 ? Double(min(max(count, 0), maxCount)) / Double(maxCount) : 0
        HStack(spacing: 10) {
            Text(label).libraryText(InsightType.digits(11.5, .medium), InsightPalette.secondary)
                .lineLimit(1).truncationMode(.tail).frame(width: 96, alignment: .leading)
                .help(Text(verbatim: label)).accessibilityHidden(true)
            LibraryBar(fraction: fraction, color: color).frame(height: 8)
            Text(LibraryInsightsPresentation.formatInteger(count))
                .libraryText(InsightType.digits(11.5, .semibold), InsightPalette.graphite)
                .lineLimit(1).frame(width: 66, alignment: .trailing)
                .help(Text(verbatim: accessibilityLabel)).accessibilityHidden(true)
        }
        .frame(height: 22).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityLabel)
        .help(Text(verbatim: accessibilityLabel))
    }
}
struct LibraryOverlapBar: View {
    let inLibraryFraction: Double
    var body: some View {
        let clamped = min(1, max(0, inLibraryFraction.isFinite ? inLibraryFraction : 0))
        let track = Color(nsColor: InsightPalette.surfaceMuted)
        let fill = Color(nsColor: InsightPalette.violet)
        let rest = Color(nsColor: Theme.axisBaseline)
        Canvas { context, size in
            let radius = size.height / 2
            let trackPath = RoundedRectangle(cornerRadius: radius, style: .continuous)
                .path(in: CGRect(origin: .zero, size: size))
            context.fill(trackPath, with: .color(track))
            var clipped = context
            clipped.clip(to: trackPath)
            let split = size.width * CGFloat(clamped)
            if split > 0 { clipped.fill(Path(CGRect(x: 0, y: 0, width: split, height: size.height)), with: .color(fill)) }
            if split < size.width {
                clipped.fill(Path(CGRect(x: split, y: 0, width: size.width - split, height: size.height)), with: .color(rest))
            }
        }
        .frame(maxWidth: .infinity).frame(height: 14).accessibilityHidden(true)
    }
}
struct LibraryDivergingBar: View {
    let positiveFraction: Double; let negativeFraction: Double
    var positiveColor: NSColor = InsightPalette.violet; var negativeColor: NSColor = InsightPalette.coral
    var body: some View {
        let positive = min(1, max(0, positiveFraction.isFinite ? positiveFraction : 0))
        let negative = min(1, max(0, negativeFraction.isFinite ? negativeFraction : 0))
        let track = Color(nsColor: InsightPalette.surfaceMuted)
        let axis = Color(nsColor: InsightPalette.border)
        let positiveFill = Color(nsColor: positiveColor)
        let negativeFill = Color(nsColor: negativeColor)
        Canvas { context, size in
            let radius = size.height / 2
            context.fill(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .path(in: CGRect(origin: .zero, size: size)), with: .color(track))
            let centerX = size.width / 2
            let halfWidth = max(0, size.width / 2 - 1)
            context.fill(Path(CGRect(x: centerX - 0.5, y: 0, width: 1, height: size.height)), with: .color(axis))
            if positive > 0, halfWidth > 0 {
                let width = min(halfWidth, max(size.height, halfWidth * CGFloat(positive)))
                let rect = CGRect(x: centerX, y: 0, width: width, height: size.height)
                context.fill(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect), with: .color(positiveFill))
            }
            if negative > 0, halfWidth > 0 {
                let width = min(halfWidth, max(size.height, halfWidth * CGFloat(negative)))
                let rect = CGRect(x: centerX - width, y: 0, width: width, height: size.height)
                context.fill(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect), with: .color(negativeFill))
            }
        }
        .frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}
struct LibraryActivityChartLegend: View {
    private let items: [(String, NSColor)] = [
        ("Added tracks", InsightPalette.violet), ("Removed tracks", InsightPalette.coral),
        ("Added playlists", InsightPalette.apricot), ("Removed playlists", InsightPalette.coral.withAlphaComponent(0.55))
    ]
    var body: some View {
        HStack(spacing: 12) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color(nsColor: item.1)).frame(width: 8, height: 8)
                    Text(item.0).libraryText(InsightType.system(10.5, .regular), InsightPalette.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LibraryActivityChartRow: View {
    let point: LibraryActivityChartPoint; let maxTracks: Int; let maxPlaylists: Int
    private func valueText(added: Int, removed: Int) -> String {
        "+\(P.formatInteger(added)) / −\(P.formatInteger(removed))"
    }
    private func activityLine(
        caption: String, added: Int, removed: Int,
        positive: NSColor, negative: NSColor, maxValue: Int
    ) -> some View {
        let scale = max(1, maxValue)
        return HStack(spacing: 6) {
            Text(caption).libraryText(InsightType.system(10.5, .regular), InsightPalette.tertiary)
                .lineLimit(1).truncationMode(.tail).frame(width: 48, alignment: .leading).accessibilityHidden(true)
            LibraryDivergingBar(positiveFraction: Double(added) / Double(scale),
                negativeFraction: Double(removed) / Double(scale), positiveColor: positive, negativeColor: negative)
                .frame(height: 6)
            Text(valueText(added: added, removed: removed))
                .libraryText(InsightType.digits(10.5, .medium), InsightPalette.secondary)
                .lineLimit(1).truncationMode(.tail).frame(width: 108, alignment: .trailing).accessibilityHidden(true)
        }
    }
    var body: some View {
        let summary = P.activityChartAccessibilityLabel(point)
        HStack(alignment: .center, spacing: 0) {
            Text(point.label).libraryText(InsightType.digits(11.5, .semibold), InsightPalette.graphite)
                .lineLimit(1).truncationMode(.tail).frame(width: 82, alignment: .leading)
                .help(Text(verbatim: point.label)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                activityLine(caption: "Tracks", added: point.addedTracks, removed: point.removedTracks,
                             positive: InsightPalette.violet, negative: InsightPalette.coral, maxValue: maxTracks)
                activityLine(caption: "Playlists", added: point.addedPlaylists, removed: point.removedPlaylists,
                             positive: InsightPalette.apricot, negative: InsightPalette.coral.withAlphaComponent(0.55),
                             maxValue: maxPlaylists)
            }
            .padding(.leading, 6).frame(maxWidth: .infinity)
        }
        .frame(height: 40).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(summary).help(Text(verbatim: summary))
    }
}
// MARK: - Rows
struct LibraryArtistRow: View {
    let rank: Int; let name: String; let milliseconds: Int; let maxMilliseconds: Int
    let onOpen: () -> Void
    var body: some View {
        let duration = P.formatDuration(milliseconds: milliseconds)
        let fraction = maxMilliseconds > 0 ? Double(min(max(milliseconds, 0), maxMilliseconds)) / Double(maxMilliseconds) : 0
        let summary = "Top library artist \(rank), \(name), \(duration) listened"
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(rank)").libraryText(InsightType.digits(11, .semibold), InsightPalette.tertiary)
                        .frame(width: 18, alignment: .center).accessibilityHidden(true)
                    Text(name).libraryText(InsightType.system(12.5, .medium), InsightPalette.graphite)
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                        .help(Text(verbatim: name)).accessibilityHidden(true)
                    Text(duration).libraryText(InsightType.digits(11.5, .semibold), InsightPalette.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false).accessibilityHidden(true)
                }
                LibraryBar(fraction: fraction).frame(height: 4).padding(.leading, 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).frame(height: 38)
        .accessibilityLabel(summary).accessibilityHint("Opens artist detail page").help(Text(verbatim: summary))
    }
}
struct LibraryPlaylistRow: View {
    let title: String; let meta: String; let badges: [String]; let accessibilityLabel: String
    var body: some View {
        let tooltip = "\(title)\n\(meta)"
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).libraryText(InsightType.system(12.5, .semibold), InsightPalette.graphite)
                    .lineLimit(1).truncationMode(.tail).help(Text(verbatim: tooltip))
                Text(meta).libraryText(InsightType.system(11, .regular), InsightPalette.secondary)
                    .lineLimit(1).truncationMode(.tail).help(Text(verbatim: tooltip))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !badges.isEmpty {
                HStack(spacing: 5) {
                    ForEach(badges.indices, id: \.self) { index in
                        let favorite = badges[index] == "Favorite"
                        LibraryTag(text: badges[index].uppercased(),
                                   textColor: favorite ? InsightPalette.violetDeep : InsightPalette.secondary,
                                   background: favorite ? InsightPalette.violetSoft : InsightPalette.surfaceMuted)
                    }
                }
                .fixedSize(horizontal: true, vertical: false).padding(.top, 1)
            }
        }
        .padding(.top, 5).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityLabel).help(Text(verbatim: tooltip))
    }
}
struct LibraryActivityYearRow: View {
    let year: LibraryActivityYear
    var body: some View {
        let events = "\(P.formatInteger(year.activityEvents)) \(year.activityEvents == 1 ? "change" : "changes")"
        let detail = P.activityDetail(year)
        let summary = "\(year.year): \(events). \(detail)"
        HStack(alignment: .top, spacing: 0) {
            Text(year.year).libraryText(InsightType.digits(11.5, .semibold), InsightPalette.graphite)
                .frame(width: 44, alignment: .leading).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(events).libraryText(InsightType.system(11.5, .semibold), InsightPalette.secondary)
                    .lineLimit(1).truncationMode(.tail).help(Text(verbatim: summary)).accessibilityHidden(true)
                Text(detail).libraryText(InsightType.system(11, .regular), InsightPalette.tertiary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 3).padding(.bottom, 5).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(summary).help(Text(verbatim: summary))
    }
}
struct LibraryKeyValueRow: View {
    let title: String; let value: String; let accessibilityLabel: String
    var body: some View {
        HStack(spacing: 10) {
            Text(title).libraryText(InsightType.system(11.5, .regular), InsightPalette.secondary)
                .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(verbatim: title)).accessibilityHidden(true)
            Text(value).libraryText(InsightType.digits(11.5, .semibold), InsightPalette.graphite)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false).accessibilityHidden(true)
        }
        .frame(height: 21).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityLabel)
        .help(Text(verbatim: accessibilityLabel))
    }
}
