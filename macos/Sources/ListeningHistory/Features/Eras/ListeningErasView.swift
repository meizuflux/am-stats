import AppKit
import QuartzCore
import SwiftUI

// MARK: - SwiftUI tokens & layout engines
private func eraFont(_ font: NSFont) -> Font { Font(font as CTFont) }
private extension Color {
    init(era nsColor: NSColor) { self.init(nsColor: nsColor) }
}
private struct EraTextStyle: ViewModifier {
    let font: NSFont
    let color: NSColor
    func body(content: Content) -> some View { content.font(eraFont(font)).foregroundStyle(Color(era: color)) }
}
private extension View {
    func eraText(_ font: NSFont, _ color: NSColor) -> some View { modifier(EraTextStyle(font: font, color: color)) }
}
private struct EraRuleView: View {
    var color: NSColor = EraPalette.hairline
    var body: some View { Rectangle().fill(Color(era: color)).frame(maxWidth: .infinity).frame(height: 1) }
}
/// Wrapping row of quiet inline facts, used in the masthead.
private struct EraFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 22
    var verticalSpacing: CGFloat = 7
    private struct Arrangement { var frames: [CGRect]; var maxX: CGFloat; var height: CGFloat }
    private func arrange(subviews: Subviews, width: CGFloat) -> Arrangement {
        let usable = max(40, width)
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: usable, height: nil))
            let itemWidth = min(max(0, ceil(size.width)), usable)
            let itemHeight = max(16, ceil(size.height))
            if x > 0 && x + itemWidth > usable {
                x = 0; y += rowHeight + verticalSpacing; rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: itemWidth, height: itemHeight))
            x += itemWidth + horizontalSpacing
            maxX = max(maxX, x - horizontalSpacing)
            rowHeight = max(rowHeight, itemHeight)
        }
        return Arrangement(frames: frames, maxX: maxX, height: subviews.isEmpty ? 0 : y + rowHeight)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = proposal.width ?? 600
        let arrangement = arrange(subviews: subviews, width: offered)
        return CGSize(width: proposal.width ?? arrangement.maxX, height: arrangement.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(subviews: subviews, width: bounds.width)
        for (index, frame) in arrangement.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
/// Responsive flat grid for readouts or key/value rows. No boxes, just spacing.
private struct EraGridLayout: Layout {
    let maxColumns: Int
    let minColumnWidth: CGFloat
    var hSpacing: CGFloat = 22
    var vSpacing: CGFloat = 16
    private struct Arrangement { var frames: [CGRect]; var height: CGFloat }
    private func columnCount(for width: CGFloat, count: Int) -> Int {
        let possible = max(1, Int((width + hSpacing) / (minColumnWidth + hSpacing)))
        let cols: Int
        if possible >= maxColumns { cols = maxColumns }
        else if possible >= 2 { cols = possible == 3 && maxColumns >= 4 ? 2 : possible }
        else { cols = 1 }
        return min(cols, max(1, count))
    }
    private func arrange(subviews: Subviews, width: CGFloat) -> Arrangement {
        guard !subviews.isEmpty else { return Arrangement(frames: [], height: 0) }
        let cols = columnCount(for: width, count: subviews.count)
        let colW = max(40, (width - CGFloat(cols - 1) * hSpacing) / CGFloat(cols))
        let rows = (subviews.count + cols - 1) / cols
        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        var y: CGFloat = 0
        for row in 0..<rows {
            var heights: [CGFloat] = []
            var rowH: CGFloat = 20
            for col in 0..<cols {
                let idx = row * cols + col
                guard idx < subviews.count else { break }
                let height = ceil(subviews[idx].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height)
                heights.append(height)
                rowH = max(rowH, height)
            }
            for (col, height) in heights.enumerated() {
                let idx = row * cols + col
                frames[idx] = CGRect(x: CGFloat(col) * (colW + hSpacing), y: y, width: colW, height: max(height, rowH))
            }
            y += rowH + (row < rows - 1 ? vSpacing : 0)
        }
        return Arrangement(frames: frames, height: y)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        return CGSize(width: proposal.width ?? width, height: arrange(subviews: subviews, width: width).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrange(subviews: subviews, width: bounds.width).frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
/// Two columns at wide widths, stacked at narrow widths.
private struct EraColumnsLayout: Layout {
    var threshold: CGFloat = 560
    var gap: CGFloat = 36
    private func arrange(subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        let count = subviews.count
        guard count > 0 else { return ([], CGSize(width: width, height: 0)) }
        if count == 1 {
            let height = max(1, ceil(subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height))
            return ([CGRect(x: 0, y: 0, width: width, height: height)], CGSize(width: width, height: height))
        }
        if width >= threshold {
            let colW = (width - gap) / 2
            let leftH = max(1, ceil(subviews[0].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height))
            let rightH = max(1, ceil(subviews[1].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height))
            return (
                [CGRect(x: 0, y: 0, width: colW, height: leftH), CGRect(x: colW + gap, y: 0, width: colW, height: rightH)],
                CGSize(width: width, height: max(leftH, rightH))
            )
        }
        let leftH = max(1, ceil(subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height))
        let rightH = max(1, ceil(subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height))
        let rightY = leftH + gap * 0.72
        return (
            [CGRect(x: 0, y: 0, width: width, height: leftH), CGRect(x: 0, y: rightY, width: width, height: rightH)],
            CGSize(width: width, height: rightY + rightH)
        )
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews: subviews, width: proposal.width ?? 560).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrange(subviews: subviews, width: bounds.width).frames.enumerated() where index < subviews.count {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

// MARK: - Readouts, meters & charts
private struct EraReadout: View {
    let caption: String
    let value: String
    var note: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).eraText(EraType.figures(19, .semibold), EraPalette.paper).lineLimit(1).truncationMode(.tail)
            Text(caption)
                .eraText(EraType.text(11.5, .regular), EraPalette.ash)
                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: caption)).padding(.top, 3)
            if !note.isEmpty {
                Text(note).eraText(EraType.text(11, .regular), EraPalette.ashDim)
                    .lineLimit(1).truncationMode(.tail).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.isEmpty ? "\(caption): \(value)" : "\(caption): \(value), \(note)")
    }
}
private struct EraProgressBar: View {
    let fraction: Double
    let fillColor: NSColor
    var body: some View {
        let track = Color(era: EraPalette.meterTrack)
        let fill = Color(era: fillColor)
        return GeometryReader { geometry in
            let clamped = min(max(fraction, 0), 1)
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(track)
                if clamped > 0 {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(fill)
                        .frame(width: min(width, max(min(width, 5), width * CGFloat(clamped))))
                }
            }
        }
        .frame(height: 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Share")
        .accessibilityValue(ListeningErasPresentation.percent(min(max(fraction, 0), 1)))
    }
}
/// Diverging share-change bar with a 95% confidence whisker.
private struct EraDriverPlot: View {
    let driver: ListeningErasReport.Driver
    let isRising: Bool
    let maxMagnitude: Double
    private var accessibilityText: String {
        var label = "\(driver.name): \(isRising ? "rose" : "fell") \(String(format: "%.1f", abs(driver.deltaPP))) points"
        if let low = driver.lowPP, let high = driver.highPP {
            label += ", 95% interval \(ListeningErasPresentation.signedNumber(low)) to \(ListeningErasPresentation.signedNumber(high)) points"
        }
        return label
    }
    var body: some View {
        let hairline = Color(era: EraPalette.hairline)
        let mint = Color(era: EraPalette.mint)
        let coral = Color(era: EraPalette.coral)
        let whiskerInk = Color(nsColor: EraPalette.paper.withAlphaComponent(0.72))
        let ash = Color(era: EraPalette.ash)
        return Canvas { context, size in
            let scale = max(maxMagnitude, 0.01)
            let midX = size.width / 2
            let midY = size.height / 2
            let half = max(1, size.width / 2 - 2)
            func x(_ value: Double) -> CGFloat { midX + CGFloat(max(-scale, min(scale, value)) / scale) * half }
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY)); axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(hairline), lineWidth: 1)
            let x0 = x(0), x1 = x(driver.deltaPP)
            let barRect = CGRect(x: min(x0, x1), y: midY - 3, width: abs(x1 - x0), height: 6)
            context.fill(Path(barRect), with: .color(driver.deltaPP >= 0 ? mint : coral))
            if let low = driver.lowPP, let high = driver.highPP {
                let lx = x(low), hx = x(high)
                var whisker = Path()
                whisker.move(to: CGPoint(x: lx, y: midY - 6)); whisker.addLine(to: CGPoint(x: lx, y: midY + 6))
                whisker.move(to: CGPoint(x: hx, y: midY - 6)); whisker.addLine(to: CGPoint(x: hx, y: midY + 6))
                whisker.move(to: CGPoint(x: min(lx, hx), y: midY)); whisker.addLine(to: CGPoint(x: max(lx, hx), y: midY))
                context.stroke(whisker, with: .color(whiskerInk), lineWidth: 1.5)
            }
            context.fill(Path(CGRect(x: midX - 0.5, y: midY - 7, width: 1, height: 14)), with: .color(ash))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(ListeningErasPresentation.signedPoints(driver.deltaPP))
    }
}

// MARK: - Masthead
struct EraMastheadContent: View {
    let report: ListeningErasReport
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Listening eras")
                .eraText(EraType.display(40, .semibold), EraPalette.paper)
                .lineLimit(1).accessibilityAddTraits(.isHeader)
            Text(Self.subtitle(for: report))
                .eraText(EraType.text(15, .regular), EraPalette.ash)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 640, alignment: .leading).padding(.top, 2)
            EraFlowLayout(horizontalSpacing: 22, verticalSpacing: 7) {
                ForEach(Self.facts(for: report), id: \.self) { fact in
                    Text(fact).eraText(EraType.text(13, .medium), EraPalette.ash).lineLimit(1)
                }
            }
            .padding(.top, 18)
            EraRuleView().padding(.top, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Listening eras overview")
    }
    static func subtitle(for report: ListeningErasReport) -> String {
        guard !report.eras.isEmpty else {
            return "A reading of where your artist mix shifted over time, written from the eras report beside your dashboard."
        }
        let eraText = report.eras.count == 1 ? "one era" : "\(report.eras.count) eras"
        if let observed = report.observedWeeks, observed > 0 {
            return "How your listening changed across \(ListeningErasPresentation.weekCount(observed)), cut into \(eraText) where the artist mix shifted."
        }
        return "How your listening changed over time, cut into \(eraText) where the artist mix shifted."
    }
    static func facts(for report: ListeningErasReport) -> [String] {
        var texts: [String] = []
        if !report.eras.isEmpty {
            texts.append(report.eras.count == 1 ? "1 era" : "\(report.eras.count) eras")
        }
        if let observed = report.observedWeeks, let supported = report.supportedWeeks, observed > 0 {
            texts.append("\(supported) of \(observed) weeks supported")
        }
        if !report.eras.isEmpty {
            if report.gaps.isEmpty {
                texts.append("No gaps between eras")
            } else {
                let days = report.gaps.reduce(0) { $0 + $1.dayCount }
                let count = report.gaps.count
                texts.append("\(count) \(count == 1 ? "gap" : "gaps"), \(ListeningErasPresentation.dayCount(days)) unobserved")
            }
        }
        if !report.suppressedBlocks.isEmpty {
            let count = report.suppressedBlocks.count
            texts.append(count == 1 ? "1 sparse block left unmodeled" : "\(count) sparse blocks left unmodeled")
        }
        return texts
    }
}

// MARK: - Detail story
@MainActor final class ListeningErasStore: ObservableObject {
    let report: ListeningErasReport
    @Published var selectedIndex: Int?
    init(report: ListeningErasReport) { self.report = report }
    var selectedEra: ListeningErasReport.Era? {
        guard let selectedIndex, report.eras.indices.contains(selectedIndex) else { return nil }
        return report.eras[selectedIndex]
    }
    var previousTitle: String? {
        guard let selectedIndex, selectedIndex > 0, report.eras.indices.contains(selectedIndex - 1) else { return nil }
        return report.eras[selectedIndex - 1].title
    }
}
private struct EraReadoutSpec { let caption: String; let value: String; var note: String = "" }
private struct EraDriverRow: View {
    let driver: ListeningErasReport.Driver
    let isRising: Bool
    let maxMagnitude: Double
    static func detailText(for driver: ListeningErasReport.Driver) -> String {
        var parts: [String] = []
        if let previous = driver.previousPlays, let current = driver.currentPlays {
            parts.append("Plays \(ListeningErasPresentation.groupedInteger(previous)) → \(ListeningErasPresentation.groupedInteger(current)).")
        }
        if let low = driver.lowPP, let high = driver.highPP {
            parts.append("95% interval \(ListeningErasPresentation.signedNumber(low)) to \(ListeningErasPresentation.signedNumber(high)) points.")
        }
        if let q = driver.qValue { parts.append("q \(ListeningErasPresentation.decimal(q, places: 3)).") }
        if let consistent = driver.chronologicalSignConsistent, !consistent { parts.append("The weekly sign check disagreed with this direction.") }
        return parts.joined(separator: " ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(driver.name)
                    .eraText(EraType.text(13.5, .semibold), EraPalette.paper)
                    .lineLimit(1).truncationMode(.tail).help(Text(verbatim: driver.name))
                Spacer(minLength: 0)
                Text(String(format: "%+.1f points", driver.deltaPP))
                    .eraText(EraType.figures(13, .semibold), isRising ? EraPalette.mint : EraPalette.coral)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            EraDriverPlot(driver: driver, isRising: isRising, maxMagnitude: max(maxMagnitude, 0.01))
                .frame(height: 20).padding(.top, 5)
            let detail = Self.detailText(for: driver)
            if !detail.isEmpty {
                Text(detail).eraText(EraType.text(12, .regular), EraPalette.ash)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct EraDriverColumn: View {
    let title: String
    let category: String
    let era: ListeningErasReport.Era
    let family: ListeningErasReport.DriverFamily?
    private var rows: [ListeningErasReport.Driver] {
        guard era.isDetailed, let family else { return [] }
        return family.rising + family.falling
    }
    private var emptyText: String {
        if !era.isDetailed { return "\(category) changes aren't included in this compact report." }
        if era.isFirstInBlock && family == nil { return "First era in its coverage block, so there's no earlier era to compare." }
        guard family != nil else { return "\(category) changes weren't reported in this file." }
        return era.isFirstInBlock
            ? "First era in its coverage block, so there's no earlier era to compare."
            : "No \(category.lowercased()) changes cleared the materiality threshold."
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).eraText(EraType.text(14, .semibold), EraPalette.paper).lineLimit(1)
            if era.isDetailed, let family {
                Text(ListeningErasPresentation.driverCountSentence(family, category: category))
                    .eraText(EraType.text(12.5, .regular), EraPalette.ash)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                if rows.isEmpty {
                    Text(emptyText).eraText(EraType.text(13, .regular), EraPalette.ash)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(rows.indices, id: \.self) { index in
                            EraDriverRow(
                                driver: rows[index],
                                isRising: index < family.rising.count,
                                maxMagnitude: max(family.maxAbsDeltaPP, 0.01)
                            )
                        }
                    }
                    .padding(.top, 6)
                }
                let footer = ListeningErasPresentation.driverFooter(family, category: category)
                if !footer.isEmpty {
                    Text(footer).eraText(EraType.text(12, .regular), EraPalette.ashDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                }
            } else {
                Text(emptyText).eraText(EraType.text(13, .regular), EraPalette.ash)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct EraShareRow: View {
    let caption: String
    let name: String
    let fraction: Double
    let fillColor: NSColor
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).eraText(EraType.text(11.5, .regular), EraPalette.ash).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(name)
                    .eraText(EraType.text(14, .semibold), EraPalette.paper)
                    .lineLimit(1).truncationMode(.tail).help(Text(verbatim: name))
                Spacer(minLength: 0)
                Text(ListeningErasPresentation.percent(fraction))
                    .eraText(EraType.figures(13, .semibold), EraPalette.paper)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            .padding(.top, 4)
            EraProgressBar(fraction: fraction, fillColor: fillColor).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption): \(name), \(ListeningErasPresentation.percent(fraction))")
    }
}
private struct EraIntervalRow: View {
    let interval: ListeningErasReport.DisplayInterval
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(interval.label).eraText(EraType.text(12.5, .regular), EraPalette.ash)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(ListeningErasPresentation.intervalRange(interval))
                .eraText(EraType.figures(12.5, .semibold), EraPalette.paper)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(interval.label): \(ListeningErasPresentation.intervalRange(interval))")
    }
}
private struct EraTrackRow: View {
    let track: ListeningErasReport.Track
    private var title: String { track.linkedArtist ?? track.reference }
    private var stats: String {
        var parts: [String] = []
        if let plays = track.plays {
            parts.append("\(ListeningErasPresentation.groupedInteger(plays)) \(plays == 1 ? "play" : "plays")")
        }
        if let duration = track.durationMs {
            parts.append(FormatSupport.formatDuration(milliseconds: duration))
        }
        return parts.joined(separator: ", ")
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).eraText(EraType.text(13.5, .medium), EraPalette.paper)
                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: title))
            Spacer(minLength: 0)
            Text(stats).eraText(EraType.figures(12, .regular), EraPalette.ash)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stats.isEmpty ? title : "\(title), \(stats)")
    }
}

struct EraDetailContent: View {
    @ObservedObject var store: ListeningErasStore
    var body: some View {
        Group {
            if let era = store.selectedEra {
                detail(for: era, previousTitle: store.previousTitle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(era: EraPalette.sheet))
    }
    private func detail(for era: ListeningErasReport.Era, previousTitle: String?) -> some View {
        let hideDrivers = era.isFirstInBlock && era.artists == nil && era.genres == nil
        let notes = ListeningErasPresentation.mixNotes(for: era)
        let hasLeft = era.topArtist != nil || era.topGenre != nil
        let hasRightColumn = era.unknownArtistShare != nil || era.unknownGenreShare != nil || !notes.isEmpty
        let hasMix = hasLeft || hasRightColumn
        return VStack(alignment: .leading, spacing: 26) {
            header(era, previousTitle: previousTitle)
            EraRuleView()
            if !hideDrivers {
                driversSection(era)
                if hasMix { EraRuleView() }
            }
            mixSection(era, notes: notes, hasLeft: hasLeft, hasRightColumn: hasRightColumn, hasMix: hasMix)
            if hasMix { EraRuleView() }
            boundarySection(era, previousTitle: previousTitle)
            EraRuleView()
            tracksSection(era)
        }
        .padding(EdgeInsets(top: 30, leading: 30, bottom: 32, trailing: 30))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func header(_ era: ListeningErasReport.Era, previousTitle: String?) -> some View {
        EraColumnsLayout(threshold: 680, gap: 40) {
            VStack(alignment: .leading, spacing: 0) {
                Text(era.title).eraText(EraType.display(32, .semibold), EraPalette.paper)
                    .lineLimit(1).help(Text(verbatim: "\(era.title), \(era.span)"))
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(era.span).eraText(EraType.text(13.5, .regular), EraPalette.ash)
                        .lineLimit(1).help(Text(verbatim: "\(era.span), \(ListeningErasPresentation.dayCount(era.dayCount))"))
                    Text(era.confidenceTitle)
                        .eraText(EraType.text(13.5, .semibold), EraPalette.confidenceInk(for: era.confidence))
                        .lineLimit(1)
                }
                .padding(.top, 4)
                Text(Self.storyLine(for: era, previousTitle: previousTitle))
                    .eraText(EraType.text(14.5, .regular), EraPalette.ash)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            EraGridLayout(maxColumns: 4, minColumnWidth: 92, hSpacing: 20, vSpacing: 12) {
                EraReadout(caption: "Supported weeks", value: ListeningErasPresentation.supportedWeeksText(era),
                           note: era.weekCoverageFraction.map { "\(String(format: "%.0f%%", $0 * 100)) of the span" } ?? "")
                EraReadout(caption: "Time recorded", value: era.durationMs.map { FormatSupport.formatDuration(milliseconds: $0) } ?? "—",
                           note: era.durationMs == nil ? "Not reported" : "")
                EraReadout(caption: "Plays", value: era.plays.map { ListeningErasPresentation.groupedInteger($0) } ?? "—",
                           note: era.plays == nil ? "Not reported" : "")
                EraReadout(caption: "Calendar span", value: ListeningErasPresentation.dayCount(era.dayCount))
            }
        }
    }
    private func driversSection(_ era: ListeningErasReport.Era) -> some View {
        let intro = era.isDetailed
            ? "Artist and genre share compared with the era before this one. Bars point to the change; the thin whisker is the 95% range."
            : "A compact report only carries dates, coverage and confidence."
        return VStack(alignment: .leading, spacing: 0) {
            Text("What changed").eraText(EraType.display(22, .semibold), EraPalette.paper).lineLimit(1)
            Text(intro).eraText(EraType.text(13, .regular), EraPalette.ash)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            EraColumnsLayout(threshold: 540, gap: 44) {
                EraDriverColumn(title: "Artists", category: "Artist", era: era, family: era.artists)
                EraDriverColumn(title: "Genres", category: "Genre", era: era, family: era.genres)
            }
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func mixSection(
        _ era: ListeningErasReport.Era,
        notes: String,
        hasLeft: Bool,
        hasRightColumn: Bool,
        hasMix: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Who you played").eraText(EraType.display(22, .semibold), EraPalette.paper).lineLimit(1)
            if hasMix {
                EraColumnsLayout(threshold: 560, gap: 52) {
                    if hasLeft {
                        VStack(alignment: .leading, spacing: 20) {
                            if let artist = era.topArtist {
                                EraShareRow(caption: "Most played artist", name: artist.name, fraction: artist.fraction, fillColor: EraPalette.iris)
                            }
                            if let genre = era.topGenre {
                                EraShareRow(caption: "Most played genre", name: genre.name, fraction: genre.fraction, fillColor: EraPalette.teal)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if hasRightColumn {
                        VStack(alignment: .leading, spacing: 20) {
                            if let share = era.unknownArtistShare {
                                EraShareRow(caption: "Unknown artist share", name: "Not linked to a known artist", fraction: share, fillColor: EraPalette.ashDim)
                            }
                            if let share = era.unknownGenreShare {
                                EraShareRow(caption: "Unknown genre share", name: "Not linked to a known genre", fraction: share, fillColor: EraPalette.ashDim)
                            }
                            if !notes.isEmpty {
                                Text(notes).eraText(EraType.text(12.5, .regular), EraPalette.ash)
                                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 20)
            } else {
                Text("Artist and genre mix isn't included in this report.")
                    .eraText(EraType.text(13, .regular), EraPalette.ash)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func boundaryReadouts(for era: ListeningErasReport.Era) -> [EraReadoutSpec] {
        guard era.isDetailed, !era.isFirstInBlock, let boundary = era.boundary else { return [] }
        var readouts: [EraReadoutSpec] = []
        if let exact = boundary.recoveryExact {
            readouts.append(EraReadoutSpec(caption: "Break in exact week", value: ListeningErasPresentation.percent(exact)))
        }
        if let near = boundary.recoveryNear {
            readouts.append(EraReadoutSpec(caption: "Within one week", value: ListeningErasPresentation.percent(near)))
        }
        if let artist = boundary.hellingerArtist {
            readouts.append(EraReadoutSpec(caption: "Artist mix distance",
                                           value: ListeningErasPresentation.decimal(artist, places: 4),
                                           note: "0 identical, 1 nothing shared"))
        }
        if let genre = boundary.hellingerGenre {
            readouts.append(EraReadoutSpec(caption: "Genre mix distance", value: ListeningErasPresentation.decimal(genre, places: 4)))
        }
        return readouts
    }
    private func boundarySection(_ era: ListeningErasReport.Era, previousTitle: String?) -> some View {
        let readouts = boundaryReadouts(for: era)
        let intervals = ListeningErasReport.orderedIntervals(for: era)
        let technical = ListeningErasPresentation.technicalBoundaryNote(for: era)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Why the break sits here").eraText(EraType.display(22, .semibold), EraPalette.paper).lineLimit(1)
            VStack(alignment: .leading, spacing: 8) {
                Text(ListeningErasPresentation.confidenceSentence(for: era))
                    .eraText(EraType.text(14, .medium), EraPalette.paper)
                Text(ListeningErasPresentation.boundarySentence(for: era, previousTitle: previousTitle))
                    .eraText(EraType.text(13.5, .regular), EraPalette.ash).lineSpacing(4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            if !readouts.isEmpty {
                EraGridLayout(maxColumns: 4, minColumnWidth: 122, hSpacing: 26, vSpacing: 16) {
                    ForEach(readouts.indices, id: \.self) { index in
                        EraReadout(caption: readouts[index].caption, value: readouts[index].value, note: readouts[index].note)
                    }
                }
                .padding(.top, 20)
            }
            if !intervals.isEmpty {
                Text("95% bootstrap ranges").eraText(EraType.text(12.5, .semibold), EraPalette.ash)
                    .lineLimit(1).padding(.top, 20)
                EraGridLayout(maxColumns: 2, minColumnWidth: 240, hSpacing: 36, vSpacing: 4) {
                    ForEach(intervals.indices, id: \.self) { index in
                        EraIntervalRow(interval: intervals[index])
                    }
                }
                .padding(.top, 10)
            }
            if !technical.isEmpty {
                Text(technical).eraText(EraType.text(11.5, .regular), EraPalette.ashDim)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func tracksSection(_ era: ListeningErasReport.Era) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Artists that anchor this era").eraText(EraType.display(22, .semibold), EraPalette.paper).lineLimit(1)
            if era.tracks.isEmpty {
                Text(era.isDetailed
                    ? "No safely artist-linked tracks were reported for this era."
                    : "Representative tracks aren't included in this compact report.")
                    .eraText(EraType.text(13, .regular), EraPalette.ash)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 16)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(era.tracks.indices, id: \.self) { index in
                        if index > 0 { EraRuleView(color: EraPalette.hairlineSoft) }
                        EraTrackRow(track: era.tracks[index])
                    }
                }
                .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    static func storyLine(for era: ListeningErasReport.Era, previousTitle: String?) -> String {
        let previous = previousTitle ?? "the previous era"
        let rising = (era.artists?.rising ?? []).max(by: { abs($0.deltaPP) < abs($1.deltaPP) })
        let falling = (era.artists?.falling ?? []).max(by: { abs($0.deltaPP) < abs($1.deltaPP) })
        let bigMove: (name: String, delta: Double)? = {
            if let rising, abs(rising.deltaPP) >= abs(falling?.deltaPP ?? 0) { return (rising.name, rising.deltaPP) }
            if let falling { return (falling.name, falling.deltaPP) }
            return nil
        }()
        func signed(_ delta: Double) -> String { String(format: "%.1f", abs(delta)) }
        var sentence = ""
        if let artist = era.topArtist {
            sentence = "\(artist.name) led known exposure at \(ListeningErasPresentation.percent(artist.fraction))"
            if let move = bigMove, move.name == artist.name {
                sentence += ", \(move.delta >= 0 ? "up" : "down") \(signed(move.delta)) points from \(previous)"
            } else if let move = bigMove {
                sentence += ", while \(move.name) \(move.delta >= 0 ? "rose" : "fell") \(signed(move.delta)) points from \(previous)"
            } else if let genre = era.topGenre {
                sentence += ", and \(genre.name) was the most played genre at \(ListeningErasPresentation.percent(genre.fraction))"
            }
            sentence += "."
        } else if let genre = era.topGenre {
            sentence = "\(genre.name) was the most played genre at \(ListeningErasPresentation.percent(genre.fraction))."
        } else if let move = bigMove {
            sentence = "\(move.name) \(move.delta >= 0 ? "rose" : "fell") \(signed(move.delta)) points from \(previous)."
        }
        if !sentence.isEmpty { return sentence }
        if !era.isDetailed { return "This compact report gives the span, coverage and confidence for this era." }
        if era.isFirstInBlock { return "The first modeled era in this coverage block." }
        return "No artist mix details were reported for this era."
    }
}

// MARK: - Coverage footer
struct EraCoverageContent: View {
    let report: ListeningErasReport
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Coverage").eraText(EraType.display(22, .semibold), EraPalette.paper).lineLimit(1)
            Text(ListeningErasPresentation.coverageSentences(for: report).joined(separator: " "))
                .eraText(EraType.text(14, .regular), EraPalette.paper)
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
            if !report.eras.isEmpty {
                Text(ListeningErasPresentation.keyboardHint(hasEras: true))
                    .eraText(EraType.text(12.5, .regular), EraPalette.ash)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Text(ListeningErasPresentation.exploratoryNote)
                .eraText(EraType.text(12.5, .regular), EraPalette.ashDim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 22)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Coverage summary")
    }
}

// MARK: - Empty state
struct EraEmptyContent: View {
    let report: ListeningErasReport
    let siblingUnreadable: Bool
    private var title: String {
        if siblingUnreadable { return "Listening eras unavailable" }
        return report.observedWeeks == nil ? "No eras report yet" : "No modeled listening eras"
    }
    private var detail: String {
        if siblingUnreadable {
            return "eras.json beside dashboard.json could not be read as schema version 1. Rebuild it with a matching recorded-time validation total, then reopen the app. Nothing here is estimated or filled in for you."
        }
        if report.observedWeeks == nil {
            return "This dashboard doesn't have an eras.json beside it yet. Run the local eras analysis to write one, then reopen the window. Nothing here is estimated or filled in for you."
        }
        return "The eras report has no modeled periods yet. Eras appear once the analysis finds a stretch with enough supported weeks and a clear shift in artist mix. Nothing here is filled in by guesswork."
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).eraText(EraType.display(28, .semibold), EraPalette.paper)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail).eraText(EraType.text(14, .regular), EraPalette.ash)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading).padding(.top, 10)
            EraRuleView().padding(.top, 22)
        }
        .padding(.top, 30).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Reports intrinsic height only so wrapping SwiftUI content never inflates the window's minimum width.
final class EraHostingView<Content: View>: NSHostingView<Content> {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}

// MARK: - Page surface
final class ListeningErasView: NSView {
    let report: ListeningErasReport
    let scrollView = NSScrollView()
    let document = FlippedView()
    let timeline: EraTimelineView
    let store: ListeningErasStore
    let mastheadView: EraHostingView<EraMastheadContent>
    let detailView: EraHostingView<EraDetailContent>
    let coverageSection: EraHostingView<EraCoverageContent>
    let emptyStateCard: EraHostingView<EraEmptyContent>
    var onSelectEra: ((ListeningErasReport.Era) -> Void)?
    private(set) var selectedIndex: Int?
    private(set) var lastTransitionAnimated = false
    private var reduceMotionOverride: Bool?
    let siblingUnreadable: Bool
    static let transitionSeconds: TimeInterval = 0.16
    static func transitionDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : transitionSeconds
    }
    var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    init(report: ListeningErasReport, siblingUnreadable: Bool = false) {
        self.report = report
        self.siblingUnreadable = siblingUnreadable
        let store = ListeningErasStore(report: report)
        self.store = store
        self.timeline = EraTimelineView(report: report)
        self.mastheadView = EraHostingView(rootView: EraMastheadContent(report: report))
        self.detailView = EraHostingView(rootView: EraDetailContent(store: store))
        self.coverageSection = EraHostingView(rootView: EraCoverageContent(report: report))
        self.emptyStateCard = EraHostingView(rootView: EraEmptyContent(report: report, siblingUnreadable: siblingUnreadable))
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(EraPalette.night)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening eras")
        configureHost(mastheadView); configureHost(detailView); configureHost(coverageSection); configureHost(emptyStateCard)
        detailView.wantsLayer = true
        detailView.setLayerBackground(EraPalette.sheet)
        build()
        timeline.onSelect = { [weak self] index in
            self?.selectEra(at: index, animated: true, notify: true)
        }
        if !report.eras.isEmpty {
            selectEra(at: report.eras.count - 1, animated: false, notify: false)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func configureHost<V: View>(_ host: NSHostingView<V>) {
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentHuggingPriority(.defaultLow, for: .horizontal)
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.setContentHuggingPriority(.defaultHigh, for: .vertical)
        host.setContentCompressionResistancePriority(.required, for: .vertical)
    }
    private func build() {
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
        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(mastheadView)
        if report.eras.isEmpty {
            contentStack.addArrangedSubview(emptyStateCard)
            contentStack.setCustomSpacing(8, after: mastheadView)
        } else {
            timeline.translatesAutoresizingMaskIntoConstraints = false
            timeline.setAccessibilityHelp("Use the left and right arrow keys to move between eras.")
            contentStack.addArrangedSubview(timeline)
            contentStack.setCustomSpacing(4, after: mastheadView)
            contentStack.addArrangedSubview(detailView)
            contentStack.setCustomSpacing(0, after: timeline)
            contentStack.addArrangedSubview(coverageSection)
            contentStack.setCustomSpacing(36, after: detailView)
        }
        for view in contentStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        if !report.eras.isEmpty {
            timeline.heightAnchor.constraint(equalToConstant: EraTimelineView.preferredHeight).isActive = true
        }
        document.addSubview(contentStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -34),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1020)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = NSLayoutConstraint.Priority(999)
        fill.isActive = true
    }
    func selectEra(at index: Int, animated: Bool = true, notify: Bool = true) {
        guard report.eras.indices.contains(index) else { return }
        let changed = selectedIndex != index
        selectedIndex = index
        timeline.selectedIndex = index
        store.selectedIndex = index
        let era = report.eras[index]
        let shouldAnimate = animated && changed && Self.transitionDuration(reduceMotion: reduceMotion) > 0
        lastTransitionAnimated = shouldAnimate
        detailView.layer?.removeAnimation(forKey: "eraSelectionFade")
        detailView.alphaValue = 1
        if shouldAnimate, window != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.55
            fade.toValue = 1
            fade.duration = Self.transitionSeconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            detailView.layer?.add(fade, forKey: "eraSelectionFade")
        }
        detailView.needsLayout = true
        needsLayout = true
        if changed && notify {
            onSelectEra?(era)
        }
    }
    /// Test hook: production follows the system Reduce Motion setting.
    func setReduceMotionOverride(_ value: Bool?) {
        reduceMotionOverride = value
    }
    @discardableResult
    func stepSelection(by delta: Int) -> Bool {
        guard !report.eras.isEmpty else { return false }
        let current = selectedIndex ?? (delta > 0 ? -1 : report.eras.count)
        let next = min(max(current + delta, 0), report.eras.count - 1)
        guard next != selectedIndex else { return false }
        selectEra(at: next, animated: true, notify: true)
        return true
    }
}

extension ListeningErasView {
    func refreshAppearance() {
        setLayerBackground(EraPalette.night)
        detailView.wantsLayer = true
        detailView.setLayerBackground(EraPalette.sheet)
        mastheadView.needsDisplay = true
        detailView.needsDisplay = true
        coverageSection.needsDisplay = true
        emptyStateCard.needsDisplay = true
        timeline.needsDisplay = true
        needsDisplay = true
    }
}
