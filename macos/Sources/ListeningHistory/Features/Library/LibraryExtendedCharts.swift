import AppKit
import Charts
import SwiftUI
/// Shared harmonious dark-mode palette for extended Library charts.
enum LibraryChartPalette {
    static let series: [NSColor] = [
        NSColor(srgbRed: 0.96, green: 0.31, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1),
        NSColor(srgbRed: 0.62, green: 0.48, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.36, green: 0.64, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.56, green: 0.84, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.52, green: 0.55, blue: 0.64, alpha: 1),
    ] // coral-rose, teal, iris violet, amber, pink, sky blue, lime, slate (Other)
    static let healthBucketColors: [NSColor] = [
        NSColor(srgbRed: 0.30, green: 0.32, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.96, green: 0.45, blue: 0.56, alpha: 1),
        NSColor(srgbRed: 0.96, green: 0.55, blue: 0.36, alpha: 1), NSColor(srgbRed: 0.96, green: 0.69, blue: 0.28, alpha: 1),
        NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.62, green: 0.48, blue: 0.98, alpha: 1),
    ]
    static func color(at index: Int) -> NSColor { series[abs(index) % series.count] }
    static func swiftColor(at index: Int) -> Color { Color(nsColor: color(at: index)) }
}
func libraryMonthParts(_ iso: String) -> (year: Substring, month: Int)? {
    let parts = iso.split(separator: "-")
    guard parts.count >= 2, let m = Int(parts[1]), (1...12).contains(m) else { return nil }
    return (parts[0], m)
}
func libraryShortMonth(_ iso: String) -> String {
    guard let p = libraryMonthParts(iso) else { return iso }
    return "\(CivilDate.monthNames[p.month - 1]) '\(p.year.suffix(2))"
}
func libraryMonthName(_ iso: String) -> String? { libraryMonthParts(iso).map { CivilDate.monthNames[$0.month - 1] } }
func libraryYearTicks(_ months: [String]) -> [Int] {
    var last = "", ticks: [Int] = []
    for (i, m) in months.enumerated() where String(m.prefix(4)) != last { last = String(m.prefix(4)); ticks.append(i) }
    return ticks
}
@AxisContentBuilder func libraryYearXAxis(_ months: [String]) -> some AxisContent {
    AxisMarks(values: libraryYearTicks(months).map { Double($0) }) { value in
        AxisValueLabel {
            if let v = value.as(Double.self), months.indices.contains(Int(v.rounded())) {
                Text(String(months[Int(v.rounded())].prefix(4))).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color(nsColor: Theme.textTertiary))
            }
        }
    }
}
@AxisContentBuilder func libraryValueYAxis(_ format: @escaping (Double) -> String) -> some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75)).foregroundStyle(Color(nsColor: Theme.hairline).opacity(0.6))
        AxisValueLabel {
            if let v = value.as(Double.self) { Text(format(v)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color(nsColor: Theme.textTertiary)) }
        }
    }
}
struct LibraryCard<Content: View>: View {
    let title: String; let subtitle: String?; let trailing: String?; let content: Content
    init(title: String, subtitle: String? = nil, trailing: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Color(nsColor: Theme.textPrimary)).lineLimit(1)
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing).font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(Color(nsColor: Theme.textSecondary))
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color(nsColor: Theme.textSecondary).opacity(0.12)))
                }
            }
            if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).fixedSize(horizontal: false, vertical: true) }
            content
        }
        .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(nsColor: Theme.borderSubtle), lineWidth: 0.75))
    }
}
struct StatRow: View {
    let label: String; let value: String; var detail: String? = nil; var color: Color? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(color ?? Color(nsColor: Theme.textPrimary)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Text(detail.map { "\(value) · \($0)" } ?? value).font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(nsColor: Theme.textSecondary)).lineLimit(1)
        }
        .padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}
struct GrowthChurnChart: View {
    let points: [LibraryExtendedInsights.Growth.MonthPoint]
    @State private var hovered: Int?
    private var maxCum: Double { Double(max(points.map(\.cumulativeTracks).max() ?? 1, 1)) }
    private var maxDelta: Double { Double(max(points.map { max($0.added, $0.purged) }.max() ?? 1, 1)) }
    private var months: [String] { points.map(\.month) }
    private var accent: Color { LibraryChartPalette.swiftColor(at: 0) }
    var body: some View {
        let base = maxCum * 0.16, up = maxCum * 0.24, down = maxCum * 0.14
        VStack(alignment: .leading, spacing: 6) {
            Text(readout).font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color(nsColor: hovered == nil ? Theme.textTertiary : Theme.textSecondary)).lineLimit(1).frame(height: 15, alignment: .leading)
            if points.isEmpty {
                Text("No monthly growth data.").font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).frame(maxWidth: .infinity, minHeight: 186)
            } else {
                Chart {
                    ForEach(points.indices, id: \.self) { i in
                        AreaMark(x: .value("Month", Double(i)), yStart: .value("Tracks", 0), yEnd: .value("Tracks", Double(points[i].cumulativeTracks)))
                            .foregroundStyle(LinearGradient(colors: [accent.opacity(0.28), accent.opacity(0)], startPoint: .top, endPoint: .bottom)).interpolationMethod(.monotone)
                    }
                    ForEach(points.indices, id: \.self) { i in
                        let p = points[i]
                        if p.added > 0 {
                            BarMark(x: .value("Month", Double(i)), yStart: .value("Tracks", base), yEnd: .value("Tracks", base + Double(p.added) / maxDelta * up), width: .fixed(6)).foregroundStyle(accent.opacity(0.45))
                        }
                        if p.purged > 0 {
                            BarMark(x: .value("Month", Double(i)), yStart: .value("Tracks", max(0, base - Double(p.purged) / maxDelta * down)), yEnd: .value("Tracks", base), width: .fixed(6)).foregroundStyle(LibraryChartPalette.swiftColor(at: 3).opacity(0.55))
                        }
                    }
                    ForEach(points.indices, id: \.self) { i in
                        LineMark(x: .value("Month", Double(i)), y: .value("Tracks", Double(points[i].cumulativeTracks))).foregroundStyle(accent)
                            .interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    }
                    if let last = points.indices.last {
                        PointMark(x: .value("Month", Double(last)), y: .value("Tracks", Double(points[last].cumulativeTracks))).foregroundStyle(accent).symbolSize(55)
                    }
                    if let hovered, points.indices.contains(hovered) {
                        RuleMark(x: .value("Month", Double(hovered))).foregroundStyle(Color(nsColor: Theme.textPrimary).opacity(0.32)).lineStyle(StrokeStyle(lineWidth: 1))
                        PointMark(x: .value("Month", Double(hovered)), y: .value("Tracks", Double(points[hovered].cumulativeTracks))).foregroundStyle(Color(nsColor: Theme.textPrimary)).symbolSize(55)
                    }
                }
                .chartXScale(domain: 0...Double(max(points.count - 1, 1))).chartYScale(domain: 0...maxCum)
                .chartXAxis { libraryYearXAxis(months) }.chartYAxis { libraryValueYAxis(axisLabel) }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard let plot = proxy.plotFrame else { return }
                                let frame = geo[plot]; guard frame.width > 0 else { return }
                                let ratio = min(max((loc.x - frame.minX) / frame.width, 0), 1)
                                hovered = min(points.count - 1, max(0, Int((ratio * CGFloat(max(points.count - 1, 1))).rounded())))
                            case .ended: hovered = nil
                            }
                        }
                    }
                }
                .frame(height: 190).accessibilityElement(children: .ignore)
                .accessibilityLabel("Library growth and monthly churn chart").accessibilityValue(accessibilitySummary)
            }
        }
    }
    private var readout: String {
        guard let hovered, points.indices.contains(hovered) else { return "Cumulative saved tracks · coral additions · amber purges" }
        let p = points[hovered]
        return "\(libraryShortMonth(p.month)): \(FormatSupport.groupedInteger(p.cumulativeTracks)) total · +\(p.added) added · -\(p.purged) purged"
    }
    private var accessibilitySummary: String {
        guard let last = points.last else { return "No data" }
        return "\(points.count) months, ending \(libraryShortMonth(last.month)) at \(last.cumulativeTracks) saved tracks, \(FormatSupport.formatDuration(milliseconds: Int64(last.cumulativeDurationMs))) saved"
    }
    private func axisLabel(_ value: Double) -> String { let v = Int(value.rounded()); return v >= 1000 ? String(format: "%.1fk", Double(v) / 1000) : "\(v)" }
}
struct GenreStreamgraphChart: View {
    let stream: LibraryExtendedInsights.Growth.Streamgraph
    private struct Band: Identifiable { let id: Int; let series: String; let x, low, high: Double }
    private var months: [String] { stream.months.map(\.month) }
    private var bands: [Band] {
        guard !stream.months.isEmpty, !stream.series.isEmpty else { return [] }
        let totals = stream.months.map { m in stream.series.reduce(0) { $0 + (m.counts[$1] ?? 0) } }
        guard totals.contains(where: { $0 > 0 }) else { return [] }
        var lower = totals.map { -Double($0) / 2.0 }, result: [Band] = [], id = 0
        for name in stream.series {
            var upper = [Double](repeating: 0, count: months.count)
            for i in months.indices { upper[i] = lower[i] + Double(stream.months[i].counts[name] ?? 0) }
            for i in months.indices { result.append(Band(id: id, series: name, x: Double(i), low: lower[i], high: upper[i])); id += 1 }
            lower = upper
        }
        return result
    }
    var body: some View {
        let data = bands
        if data.isEmpty {
            Text("No genre growth data.").font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).frame(maxWidth: .infinity, minHeight: 200)
        } else {
            Chart(data) { band in
                AreaMark(x: .value("Month", band.x), yStart: .value("Tracks", band.low), yEnd: .value("Tracks", band.high))
                    .foregroundStyle(by: .value("Genre", band.series)).interpolationMethod(.linear)
            }
            .chartForegroundStyleScale(domain: stream.series, mapping: { name in
                Color(nsColor: name == "Other" ? LibraryChartPalette.series.last! : LibraryChartPalette.color(at: stream.series.firstIndex(of: name) ?? 0))
            })
            .chartXScale(domain: 0...Double(max(months.count - 1, 1))).chartXAxis { libraryYearXAxis(months) }.chartYAxis(.hidden)
            .chartLegend(position: .bottom, alignment: .leading, spacing: 6).frame(height: 210)
            .accessibilityElement(children: .ignore).accessibilityLabel("Library growth by genre streamgraph")
            .accessibilityValue("\(months.count) months across \(stream.series.count) genres")
        }
    }
}
struct PlaylistGrowthChart: View {
    let playlists: [LibraryExtendedInsights.PlaylistEcosystem.PlaylistCurve]
    private struct PlotPoint: Identifiable { let id: Int; let x, y: Double; let series: String }
    private var shown: [LibraryExtendedInsights.PlaylistEcosystem.PlaylistCurve] { Array(playlists.filter { $0.monthlyPoints.count >= 2 || $0.currentCount > 0 }.prefix(6)) }
    private var months: [String] { Array(Set(shown.flatMap { $0.monthlyPoints.map(\.month) })).sorted() }
    private var plotPoints: [PlotPoint] {
        let index = Dictionary(uniqueKeysWithValues: months.enumerated().map { ($0.element, $0.offset) })
        var result: [PlotPoint] = [], id = 0
        for playlist in shown {
            for point in playlist.monthlyPoints {
                guard let x = index[point.month] else { continue }
                result.append(PlotPoint(id: id, x: Double(x), y: Double(point.count), series: playlist.title)); id += 1
            }
        }
        return result
    }
    var body: some View {
        let data = plotPoints, items = shown
        if data.isEmpty || months.count < 2 {
            Text("No playlist growth history available.").font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).frame(maxWidth: .infinity, minHeight: 200)
        } else {
            Chart(data) { point in
                LineMark(x: .value("Month", point.x), y: .value("Tracks", point.y)).foregroundStyle(by: .value("Playlist", point.series))
                    .interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .chartForegroundStyleScale(domain: items.map(\.title), mapping: { title in LibraryChartPalette.swiftColor(at: items.firstIndex(where: { $0.title == title }) ?? 0) })
            .chartXScale(domain: 0...Double(max(months.count - 1, 1))).chartXAxis { libraryYearXAxis(months) }
            .chartYAxis { libraryValueYAxis { String(Int($0.rounded())) } }
            .chartLegend(position: .bottom, alignment: .leading, spacing: 6).frame(height: 220)
            .accessibilityElement(children: .ignore).accessibilityLabel("Playlist growth over time chart")
            .accessibilityValue("\(items.count) playlists across \(months.count) months")
        }
    }
}
struct LibraryColumnChart: View {
    struct Bar { let label: String; let value: Int; let highlight: Bool }
    let bars: [Bar]
    var height: CGFloat = 160
    var accent: Color? = nil
    var body: some View {
        let total = max(1, bars.reduce(0) { $0 + $1.value }), maxValue = max(bars.map(\.value).max() ?? 1, 1)
        let fillAccent = accent ?? LibraryChartPalette.swiftColor(at: 0)
        if bars.isEmpty {
            Text("No data.").font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).frame(maxWidth: .infinity, minHeight: height)
        } else {
            Chart {
                ForEach(bars.indices, id: \.self) { i in
                    let bar = bars[i]
                    BarMark(x: .value("Label", bar.label), y: .value("Value", Double(bar.value)))
                        .foregroundStyle(bar.highlight ? fillAccent : Color(nsColor: Theme.textTertiary).opacity(0.55)).cornerRadius(4)
                        .annotation(position: .top, spacing: 2) {
                            Text(String(format: "%.0f%%", Double(bar.value) / Double(total) * 100))
                                .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Color(nsColor: bar.highlight ? Theme.textPrimary : Theme.textSecondary))
                        }
                }
            }
            .chartYScale(domain: 0...(Double(maxValue) * 1.18)).chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: bars.map(\.label)) { value in
                    AxisValueLabel { if let label = value.as(String.self) { Text(label).font(.system(size: 10.5)).foregroundStyle(Color(nsColor: Theme.textTertiary)) } }
                }
            }
            .frame(height: height).accessibilityElement(children: .ignore).accessibilityLabel("Column chart")
            .accessibilityValue(bars.map { "\($0.label): \($0.value)" }.joined(separator: ", "))
        }
    }
}
struct PlaylistSparkline: View {
    let values: [Int]
    let color: Color
    var body: some View {
        if values.count >= 2 {
            Chart {
                ForEach(values.indices, id: \.self) { idx in
                    LineMark(x: .value("Month", Double(idx)), y: .value("Tracks", Double(values[idx]))).foregroundStyle(color)
                        .interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
            .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 56, height: 18).accessibilityHidden(true)
        } else {
            Capsule().fill(color.opacity(values.isEmpty ? 0.25 : 0.7)).frame(width: 56, height: 18).accessibilityHidden(true)
        }
    }
}
struct StackedStripView: View {
    struct Segment { let label: String; let fraction: Double; let color: Color }
    let segments: [Segment]
    var body: some View {
        let visible = segments.filter { $0.fraction > 0 }, total = max(visible.reduce(0) { $0 + $1.fraction }, 0.000_1)
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(visible.indices, id: \.self) { idx in
                    Rectangle().fill(visible[idx].color).frame(width: geo.size.width * CGFloat(visible[idx].fraction / total))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(height: 24).accessibilityElement(children: .ignore).accessibilityLabel("Play activity distribution")
        .accessibilityValue(visible.map { "\($0.label) \(FormatSupport.formatPercent($0.fraction))" }.joined(separator: ", "))
    }
}
final class PlaylistChordDiagramView: NSView {
    private var chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix?
    private var lastArcs: [(start: CGFloat, end: CGFloat, mid: CGFloat)] = []
    private var hoveredIndex: Int?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { false }
    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix) {
        guard self.chord != chord else { return }
        self.chord = chord; hoveredIndex = nil; toolTip = nil; needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
        guard let chord, !chord.playlists.isEmpty else { return }
        let local = convert(event.locationInWindow, from: nil)
        let dx = local.x - bounds.midX, dy = local.y - bounds.midY
        guard hypot(dx, dy) <= min(bounds.width, bounds.height) * 0.34 + 36 else {
            if hoveredIndex != nil { hoveredIndex = nil; toolTip = nil; needsDisplay = true }
            return
        }
        var angle = atan2(dy, dx); if angle < 0 { angle += 2 * .pi }
        let count = min(chord.playlists.count, lastArcs.count)
        guard count > 0 else { return }
        let idx = (0..<count).first { angle >= lastArcs[$0].start && angle <= lastArcs[$0].end }
        guard idx != hoveredIndex else { return }
        hoveredIndex = idx
        if let idx {
            let pl = chord.playlists[idx]
            let shared = (0..<min(chord.matrix.count, count)).filter { $0 != idx && chord.matrix[idx][$0] > 0 }
                .map { "\(chord.playlists[$0].title): \(chord.matrix[idx][$0])" }.joined(separator: ", ")
            toolTip = shared.isEmpty ? "\(pl.title) (\(pl.count) tracks)" : "\(pl.title) (\(pl.count) tracks) · Shared — \(shared)"
        } else { toolTip = nil }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { hoveredIndex = nil; toolTip = nil; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard let chord, chord.playlists.count >= 2, bounds.width > 160, bounds.height > 160 else { return }
        let count = min(chord.playlists.count, 8)
        let total = max(1, (0..<count).reduce(0) { $0 + max(1, chord.playlists[$1].count) })
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let outerR = min(bounds.width, bounds.height) * 0.34, innerR = outerR - 11
        let gap: CGFloat = 0.05, avail = 2 * .pi - gap * CGFloat(count)
        var arcs: [(start: CGFloat, end: CGFloat, mid: CGFloat)] = [], cursor: CGFloat = 0
        for i in 0..<count {
            let span = avail * CGFloat(max(1, chord.playlists[i].count)) / CGFloat(total)
            arcs.append((cursor, cursor + span, cursor + span / 2)); cursor += span + gap
        }
        lastArcs = arcs
        let maxShared = max(1, (0..<count).flatMap { i in ((i + 1)..<count).map { chord.matrix[i][$0] } }.max() ?? 1)
        for i in 0..<count {
            for j in (i + 1)..<count {
                let shared = chord.matrix[i][j]; guard shared > 0 else { continue }
                let highlighted = hoveredIndex == nil || hoveredIndex == i || hoveredIndex == j
                let alpha: CGFloat = highlighted ? min(0.75, max(0.18, CGFloat(shared) / CGFloat(maxShared) * 0.72 + 0.14)) : 0.05
                let ribbon = NSBezierPath()
                ribbon.move(to: NSPoint(x: center.x + cos(arcs[i].mid) * innerR, y: center.y + sin(arcs[i].mid) * innerR))
                ribbon.curve(to: NSPoint(x: center.x + cos(arcs[j].mid) * innerR, y: center.y + sin(arcs[j].mid) * innerR), controlPoint1: center, controlPoint2: center)
                LibraryChartPalette.color(at: i).withAlphaComponent(alpha).setStroke()
                ribbon.lineWidth = max(1.5, min(18, CGFloat(shared) / CGFloat(maxShared) * 18)); ribbon.lineCapStyle = .round; ribbon.stroke()
            }
        }
        for i in 0..<count {
            let arc = arcs[i], color = LibraryChartPalette.color(at: i), dimmed = hoveredIndex != nil && hoveredIndex != i
            let seg = NSBezierPath()
            seg.appendArc(withCenter: center, radius: (innerR + outerR) / 2, startAngle: arc.start * 180 / .pi, endAngle: arc.end * 180 / .pi)
            color.withAlphaComponent(dimmed ? 0.35 : 1.0).setStroke(); seg.lineWidth = 10; seg.lineCapStyle = .butt; seg.stroke()
            let lx = center.x + cos(arc.mid) * (outerR + 14), ly = center.y + sin(arc.mid) * (outerR + 14)
            let pl = chord.playlists[i], name = pl.title.count > 13 ? String(pl.title.prefix(12)) + "…" : pl.title
            let text = "\(name) (\(pl.count))", attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 10.5, weight: hoveredIndex == i ? .semibold : .medium),
                .foregroundColor: dimmed ? InsightPalette.tertiary : InsightPalette.graphite
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: cos(arc.mid) >= 0 ? lx : lx - size.width, y: ly - size.height / 2), withAttributes: attrs)
        }
    }
}
struct PlaylistChordRepresentable: NSViewRepresentable {
    let chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix
    func makeNSView(context: Context) -> PlaylistChordDiagramView {
        let view = PlaylistChordDiagramView(); view.configure(chord); return view
    }
    func updateNSView(_ nsView: PlaylistChordDiagramView, context: Context) { nsView.configure(chord) }
}
