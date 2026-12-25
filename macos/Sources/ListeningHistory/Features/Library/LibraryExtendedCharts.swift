import AppKit
import Charts
import SwiftUI
/// Shared harmonious dark-mode palette for extended Library charts.
enum LibraryChartPalette {
    static let series: [NSColor] = [
        NSColor(srgbRed: 0.96, green: 0.31, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1),
        NSColor(srgbRed: 0.36, green: 0.70, blue: 0.50, alpha: 1), NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.36, green: 0.64, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.56, green: 0.84, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.52, green: 0.55, blue: 0.64, alpha: 1),
    ] // coral-rose, teal, forest green, amber, pink, sky blue, lime, slate (Other)
    static let healthBucketColors: [NSColor] = [
        NSColor(srgbRed: 0.30, green: 0.32, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.96, green: 0.45, blue: 0.56, alpha: 1),
        NSColor(srgbRed: 0.96, green: 0.55, blue: 0.36, alpha: 1), NSColor(srgbRed: 0.96, green: 0.69, blue: 0.28, alpha: 1),
        NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.42, green: 0.62, blue: 0.96, alpha: 1),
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
func libraryMonthID(_ iso: String) -> Int? {
    let parts = iso.split(separator: "-")
    guard parts.count == 2, parts[0].count == 4,
          let year = Int(parts[0]), let month = Int(parts[1]),
          (1...12).contains(month) else { return nil }
    return year * 12 + month - 1
}
func libraryMonthISO(fromID id: Int) -> String {
    String(format: "%04d-%02d", id / 12, id % 12 + 1)
}
func libraryIntegerTicks(maxValue: Int) -> [Double] {
    let cap = max(1, maxValue)
    if cap <= 4 {
        return (0...cap).map(Double.init)
    }
    let rawStep = Double(cap) / 4.0
    let magnitude = pow(10.0, floor(log10(rawStep)))
    let normalized = rawStep / magnitude
    let multiplier: Double
    if normalized <= 1 { multiplier = 1 }
    else if normalized <= 2 { multiplier = 2 }
    else if normalized <= 5 { multiplier = 5 }
    else { multiplier = 10 }
    let step = max(1, Int((multiplier * magnitude).rounded()))
    let top = ((cap + step - 1) / step) * step
    return Array(stride(from: 0, through: top, by: step)).map(Double.init)
}
@AxisContentBuilder func libraryMonthOrYearXAxis(minID: Int, maxID: Int) -> some AxisContent {
    let span = max(0, maxID - minID)
    if span <= 14 {
        let step = span <= 5 ? 1 : (span <= 10 ? 2 : 3)
        let ticks = Array(stride(from: minID, through: maxID, by: step))
        AxisMarks(values: ticks.map(Double.init)) { value in
            AxisValueLabel {
                if let v = value.as(Double.self) {
                    Text(libraryShortMonth(libraryMonthISO(fromID: Int(v.rounded()))))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                }
            }
        }
    } else {
        let startYear = minID / 12
        let endYear = maxID / 12
        let rawStep = max(1, Int(ceil(Double(max(1, endYear - startYear)) / 6.0)))
        let years = Array(stride(from: startYear, through: endYear, by: rawStep))
        let ticks = years.compactMap { year -> Double? in
            let id = year * 12
            if id < minID { return year == startYear ? Double(minID) : nil }
            return id <= maxID ? Double(id) : nil
        }
        AxisMarks(values: ticks) { value in
            AxisValueLabel {
                if let v = value.as(Double.self) {
                    let id = Int(v.rounded())
                    Text(String(id / 12))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                }
            }
        }
    }
}
@AxisContentBuilder func libraryIntegerCountYAxis(maxValue: Int) -> some AxisContent {
    let ticks = libraryIntegerTicks(maxValue: maxValue)
    AxisMarks(position: .leading, values: ticks) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75)).foregroundStyle(Color(nsColor: Theme.hairline).opacity(0.6))
        AxisValueLabel {
            if let v = value.as(Double.self) {
                let n = Int(v.rounded())
                Text(n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
            }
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
    struct Entry: Identifiable {
        let id: Int
        let point: LibraryExtendedInsights.Growth.MonthPoint
    }
    let points: [LibraryExtendedInsights.Growth.MonthPoint]
    @State private var hoveredID: Int?
    private var entries: [Entry] {
        var result: [Entry] = []
        for point in points.sorted(by: { $0.month < $1.month }) {
            guard let id = libraryMonthID(point.month) else { continue }
            if result.last?.id != id {
                result.append(Entry(id: id, point: point))
            }
        }
        return result
    }
    private var accent: Color { Color(nsColor: InsightPalette.violet) }
    var body: some View {
        let data = entries
        let maxCount = max(data.map(\.point.cumulativeTracks).max() ?? 1, 1)
        let minID = data.first?.id ?? 0
        let maxID = data.last?.id ?? 1
        let selected = data.first(where: { $0.id == hoveredID }) ?? data.last
        VStack(alignment: .leading, spacing: 6) {
            Text(readout(selected)).font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color(nsColor: hoveredID == nil ? Theme.textTertiary : Theme.textSecondary)).lineLimit(1).frame(height: 15, alignment: .leading)
            if data.isEmpty {
                Text("No monthly growth data.").font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.textSecondary)).frame(maxWidth: .infinity, minHeight: 186)
            } else {
                let yMax = libraryIntegerTicks(maxValue: maxCount).last ?? Double(maxCount)
                Chart {
                    ForEach(data) { entry in
                        AreaMark(x: .value("Month", Double(entry.id)), yStart: .value("Tracks", 0), yEnd: .value("Tracks", Double(entry.point.cumulativeTracks)))
                            .foregroundStyle(LinearGradient(colors: [accent.opacity(0.28), accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.linear)
                    }
                    ForEach(data) { entry in
                        LineMark(x: .value("Month", Double(entry.id)), y: .value("Tracks", Double(entry.point.cumulativeTracks)))
                            .foregroundStyle(accent)
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    }
                    if data.count == 1, let only = data.first {
                        PointMark(x: .value("Month", Double(only.id)), y: .value("Tracks", Double(only.point.cumulativeTracks)))
                            .foregroundStyle(accent).symbolSize(55)
                    } else if let last = data.last {
                        PointMark(x: .value("Month", Double(last.id)), y: .value("Tracks", Double(last.point.cumulativeTracks)))
                            .foregroundStyle(accent).symbolSize(55)
                    }
                    if let hoveredID, let match = data.first(where: { $0.id == hoveredID }) {
                        RuleMark(x: .value("Month", Double(match.id)))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary).opacity(0.32))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        PointMark(x: .value("Month", Double(match.id)), y: .value("Tracks", Double(match.point.cumulativeTracks)))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary)).symbolSize(55)
                    }
                }
                .chartXScale(domain: Double(minID)...(Double(max(minID + 1, maxID)) + 0.15))
                .chartYScale(domain: 0...yMax)
                .chartXAxis { libraryMonthOrYearXAxis(minID: minID, maxID: maxID) }
                .chartYAxis { libraryIntegerCountYAxis(maxValue: maxCount) }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard let plot = proxy.plotFrame else { return }
                                let frame = geo[plot]
                                guard frame.contains(loc),
                                      let x = proxy.value(atX: loc.x - frame.minX, as: Double.self) else { return }
                                hoveredID = data.min { abs(Double($0.id) - x) < abs(Double($1.id) - x) }?.id
                            case .ended: hoveredID = nil
                            }
                        }
                    }
                }
                .frame(height: 190).accessibilityElement(children: .ignore)
                .accessibilityLabel("Library growth by month").accessibilityValue(readout(selected))
                .focusable()
                .onMoveCommand { direction in
                    guard let current = selected,
                          let index = data.firstIndex(where: { $0.id == current.id }) else { return }
                    if direction == .left && index > 0 { hoveredID = data[index - 1].id }
                    if direction == .right && index + 1 < data.count { hoveredID = data[index + 1].id }
                }
            }
        }
    }
    private func readout(_ entry: Entry?) -> String {
        guard let p = entry?.point else { return "" }
        return "\(libraryShortMonth(p.month)) · \(FormatSupport.groupedInteger(p.cumulativeTracks)) total · \(p.added) saved this month"
    }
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
    typealias Curve = LibraryExtendedInsights.PlaylistEcosystem.PlaylistCurve
    let playlists: [Curve]
    @State private var selectedID: String?

    private func displayLabels(for list: [Curve]) -> [String: String] {
        var countsByTitle: [String: Int] = [:]
        for item in list {
            let base = item.title.isEmpty ? "Untitled playlist" : item.title
            countsByTitle[base, default: 0] += 1
        }
        var seenIndex: [String: Int] = [:]
        var result: [String: String] = [:]
        for item in list {
            let base = item.title.isEmpty ? "Untitled playlist" : item.title
            guard (countsByTitle[base] ?? 0) > 1 else {
                result[item.id] = base
                continue
            }
            let firstMonth = item.monthlyPoints.first(where: { $0.edits > 0 }).map { libraryShortMonth($0.month) }
            let countLabel = "\(FormatSupport.groupedInteger(item.currentCount)) \(item.currentCount == 1 ? "track" : "tracks")"
            let ordinal = (seenIndex[base] ?? 0) + 1
            seenIndex[base] = ordinal
            let suffix = firstMonth.map { "\(countLabel), \($0)" } ?? "\(countLabel), #\(ordinal)"
            result[item.id] = "\(base) (\(suffix))"
        }
        // Guarantee uniqueness even when duplicates share both count and start month.
        var labelOccurrences: [String: Int] = [:]
        for value in result.values { labelOccurrences[value, default: 0] += 1 }
        var disambigOrdinal: [String: Int] = [:]
        for item in list {
            guard let current = result[item.id], (labelOccurrences[current] ?? 0) > 1 else { continue }
            let n = (disambigOrdinal[current] ?? 0) + 1
            disambigOrdinal[current] = n
            result[item.id] = "\(current) · #\(n)"
        }
        return result
    }

    var body: some View {
        if let playlist = playlists.first(where: { $0.id == selectedID })
            ?? playlists.first(where: { $0.monthlyPoints.contains { $0.edits > 0 } })
            ?? playlists.first {
            let labels = displayLabels(for: playlists)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("Playlist", selection: Binding(get: { playlist.id }, set: { selectedID = $0 })) {
                        ForEach(playlists, id: \.id) { item in
                            Text(labels[item.id] ?? (item.title.isEmpty ? "Untitled playlist" : item.title)).tag(item.id)
                        }
                    }
                    Spacer()
                    Text("Current tracks  \(FormatSupport.groupedInteger(playlist.currentCount))").monospacedDigit()
                }
                PlaylistTimeline(curve: playlist).id(playlist.id)
            }
        } else {
            Text("No playlists in this import.").foregroundStyle(.secondary)
        }
    }
}

struct PlaylistTimeline: View {
    typealias Curve = PlaylistGrowthChart.Curve
    struct Observation: Identifiable {
        let id: Int
        let point: Curve.Point
        let segment: Int
    }
    let observations: [Observation]
    @State private var selectedMonth: Int?

    init(curve: Curve) {
        var result: [Observation] = []
        // Older exports inserted a zero-edit point using the playlist creation date.
        for point in curve.monthlyPoints.sorted(by: { $0.month < $1.month }) where point.edits > 0 && point.count >= 0 {
            guard let id = libraryMonthID(point.month) else { continue }
            guard result.last?.id != id else { continue }
            let segment: Int
            if let last = result.last, last.id + 1 == id, last.point.hasSnapshot == point.hasSnapshot {
                segment = last.segment
            } else {
                segment = id
            }
            result.append(Observation(id: id, point: point, segment: segment))
        }
        observations = result
    }

    var body: some View {
        let reconstructed = observations.filter { $0.point.hasSnapshot != false }
        let additionsOnly = observations.filter { $0.point.hasSnapshot == false }
        if !observations.isEmpty {
            let index = observations.firstIndex { $0.id == selectedMonth } ?? observations.count - 1
            let selected = observations[index]
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Month", selection: Binding(get: { selected.id }, set: { selectedMonth = $0 })) {
                        ForEach(observations) { observation in
                            Text(libraryShortMonth(observation.point.month)).tag(observation.id)
                        }
                    }
                    .fixedSize()
                    Text(summary(index)).monospacedDigit()
                }
                if !reconstructed.isEmpty {
                    seriesBlock(
                        title: "Reconstructed size",
                        series: reconstructed,
                        color: LibraryChartPalette.swiftColor(at: 1),
                        selection: selected.id
                    )
                }
                if !additionsOnly.isEmpty {
                    seriesBlock(
                        title: "Recorded additions (before first snapshot)",
                        series: additionsOnly,
                        color: LibraryChartPalette.swiftColor(at: 3),
                        selection: selected.id
                    )
                }
                Text("Hover or use the arrow keys to inspect recorded months. Gaps indicate missing observations.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text("No dated edits for this playlist.").foregroundStyle(.secondary)
        }
    }

    private func seriesBlock(title: String, series: [Observation], color: Color, selection: Int) -> some View {
        let start = series.first!.id
        let end = series.last!.id
        let maxCount = max(series.map(\.point.count).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.textSecondary))
            plot(series, start: start, end: end, maxCount: maxCount, color: color, selection: selection)
        }
    }

    private func summary(_ index: Int) -> String {
        let point = observations[index].point
        let count = FormatSupport.groupedInteger(point.count)
        let value: String
        switch point.hasSnapshot {
        case .some(true): value = "\(count) tracks"
        case .some(false): value = "\(count) additions recorded"
        case nil: value = "Estimated \(count) tracks"
        }
        let edits = point.edits == 1 ? "1 edit" : "\(point.edits) edits"
        guard index > 0 else { return "\(value) · \(edits)" }
        let previous = observations[index - 1].point
        guard previous.hasSnapshot == point.hasSnapshot else { return "\(value) · \(edits)" }
        let delta = point.count - previous.count
        return "\(value) · \(delta > 0 ? "+" : "")\(delta) since \(libraryShortMonth(previous.month)) · \(edits)"
    }

    private func plot(_ series: [Observation], start: Int, end: Int, maxCount: Int, color: Color, selection: Int) -> some View {
        let yMax = libraryIntegerTicks(maxValue: maxCount).last ?? Double(maxCount)
        return Chart {
            if series.contains(where: { $0.id == selection }) {
                RuleMark(x: .value("Selected month", Double(selection))).foregroundStyle(.secondary.opacity(0.45))
            }
            ForEach(series) { item in
                let basis = item.point.hasSnapshot == false ? "recorded additions" : (item.point.hasSnapshot == true ? "tracks" : "estimated tracks")
                let countText = "\(FormatSupport.groupedInteger(item.point.count)) \(basis)"
                LineMark(x: .value("Month", Double(item.id)), y: .value("Count", item.point.count),
                         series: .value("Segment", item.segment))
                    .foregroundStyle(color)
                PointMark(x: .value("Month", Double(item.id)), y: .value("Count", item.point.count))
                    .foregroundStyle(color).symbolSize(selection == item.id ? 90 : 28)
                    .accessibilityLabel(libraryShortMonth(item.point.month))
                    .accessibilityValue("\(countText), \(item.point.edits == 1 ? "1 edit" : "\(item.point.edits) edits")")
            }
        }
        .chartXScale(domain: Double(start - 1)...Double(end + 1))
        .chartYScale(domain: 0...yMax)
        .chartXAxis { libraryMonthOrYearXAxis(minID: start, maxID: end) }
        .chartYAxis { libraryIntegerCountYAxis(maxValue: maxCount) }
        .frame(height: series.count > 0 && observations.contains(where: { $0.point.hasSnapshot == false }) && observations.contains(where: { $0.point.hasSnapshot != false }) ? 150 : 200)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame,
                              geometry[frame].contains(location),
                              let x = proxy.value(atX: location.x - geometry[frame].minX, as: Double.self) else { return }
                        selectedMonth = series.min { abs(Double($0.id) - x) < abs(Double($1.id) - x) }?.id
                    }
            }
        }
        .focusable()
        .onMoveCommand { direction in
            guard let index = observations.firstIndex(where: { $0.id == selection }) else { return }
            if direction == .left && index > 0 { selectedMonth = observations[index - 1].id }
            if direction == .right && index + 1 < observations.count { selectedMonth = observations[index + 1].id }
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
    override var acceptsFirstResponder: Bool { (chord?.playlists.count ?? 0) >= 2 }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Shared playlist tracks diagram")
        setAccessibilityHelp("Use left and right arrow keys to inspect each playlist's shared tracks.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix) {
        guard self.chord != chord else { return }
        self.chord = chord; hoveredIndex = nil; toolTip = nil
        updateAccessibilityValue()
        needsDisplay = true
    }
    private func summaryText(for idx: Int) -> String {
        guard let chord, chord.playlists.indices.contains(idx) else { return "" }
        let pl = chord.playlists[idx]
        let count = min(chord.playlists.count, chord.matrix.count)
        let shared = (0..<count).filter { $0 != idx && idx < chord.matrix.count && $0 < chord.matrix[idx].count && chord.matrix[idx][$0] > 0 }
            .map { "\(chord.playlists[$0].title): \(chord.matrix[idx][$0])" }.joined(separator: ", ")
        return shared.isEmpty
            ? "\(pl.title) (\(pl.count) tracks)"
            : "\(pl.title) (\(pl.count) tracks) · Shared — \(shared)"
    }
    private func updateAccessibilityValue() {
        guard let chord, chord.playlists.count >= 2 else {
            setAccessibilityValue("Not enough playlists to show shared tracks.")
            return
        }
        if let hoveredIndex {
            setAccessibilityValue(summaryText(for: hoveredIndex))
            return
        }
        let overview = chord.playlists.prefix(8).enumerated().map { idx, _ in summaryText(for: idx) }.joined(separator: "; ")
        setAccessibilityValue(overview)
    }
    override func keyDown(with event: NSEvent) {
        guard let chord, chord.playlists.count >= 2 else { super.keyDown(with: event); return }
        let count = min(chord.playlists.count, 8)
        switch event.keyCode {
        case 123: // left
            hoveredIndex = ((hoveredIndex ?? 0) - 1 + count) % count
        case 124: // right
            hoveredIndex = ((hoveredIndex ?? -1) + 1) % count
        default:
            super.keyDown(with: event); return
        }
        if let hoveredIndex {
            toolTip = summaryText(for: hoveredIndex)
            updateAccessibilityValue()
            NSAccessibility.post(element: self, notification: .valueChanged)
            needsDisplay = true
        }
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
