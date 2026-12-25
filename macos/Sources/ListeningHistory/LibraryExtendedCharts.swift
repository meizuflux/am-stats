import AppKit

/// Shared harmonious dark-mode palette for extended Library charts.
enum LibraryChartPalette {
    static let series: [NSColor] = [
        NSColor(srgbRed: 0.96, green: 0.31, blue: 0.44, alpha: 1.0), // coral-rose
        NSColor(srgbRed: 0.22, green: 0.80, blue: 0.72, alpha: 1.0), // teal
        NSColor(srgbRed: 0.62, green: 0.48, blue: 0.98, alpha: 1.0), // iris violet
        NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 1.0), // amber
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.72, alpha: 1.0), // pink
        NSColor(srgbRed: 0.36, green: 0.64, blue: 0.98, alpha: 1.0), // sky blue
        NSColor(srgbRed: 0.56, green: 0.84, blue: 0.42, alpha: 1.0), // lime
        NSColor(srgbRed: 0.52, green: 0.55, blue: 0.64, alpha: 1.0), // slate (Other)
    ]

    static func color(at index: Int) -> NSColor {
        series[abs(index) % series.count]
    }
}

private func libraryShortMonth(_ iso: String) -> String {
    let parts = iso.split(separator: "-")
    guard parts.count >= 2, let m = Int(parts[1]), (1...12).contains(m) else { return iso }
    let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    return "\(names[m - 1]) '\(parts[0].suffix(2))"
}

// MARK: - 1. Cumulative Growth & Monthly Churn

final class LibraryGrowthChurnChartView: NSView {
    private var points: [LibraryExtendedInsights.Growth.MonthPoint] = []
    private var hoveredIndex: Int?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(points: [LibraryExtendedInsights.Growth.MonthPoint]) {
        self.points = points
        hoveredIndex = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let local = convert(event.locationInWindow, from: nil)
        let padL: CGFloat = 46, padR: CGFloat = 16
        let w = max(1, bounds.width - padL - padR)
        let ratio = min(max(0, (local.x - padL) / w), 1)
        let idx = min(points.count - 1, max(0, Int((ratio * CGFloat(points.count - 1)).rounded())))
        if idx != hoveredIndex {
            hoveredIndex = idx
            let p = points[idx]
            toolTip = "\(libraryShortMonth(p.month)): \(p.cumulativeTracks) total · +\(p.added) added · -\(p.purged) purged"
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard points.count >= 2, bounds.width > 120, bounds.height > 80 else { return }
        let padL: CGFloat = 46, padR: CGFloat = 16, padT: CGFloat = 20, padB: CGFloat = 26
        let plot = NSRect(x: padL, y: padT, width: bounds.width - padL - padR, height: bounds.height - padT - padB)
        let maxCum = CGFloat(max(points.map(\.cumulativeTracks).max() ?? 1, 1))
        let maxDelta = CGFloat(max(points.map { max($0.added, $0.purged) }.max() ?? 1, 1))

        // Subtle horizontal gridlines
        let gridAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 10, weight: .regular),
            .foregroundColor: InsightPalette.tertiary
        ]
        for step in 0...3 {
            let frac = CGFloat(step) / 3.0
            let y = plot.maxY - frac * plot.height
            let line = NSBezierPath()
            line.move(to: NSPoint(x: plot.minX, y: y))
            line.line(to: NSPoint(x: plot.maxX, y: y))
            Theme.hairline.withAlphaComponent(0.6).setStroke()
            line.lineWidth = 0.75
            line.stroke()
            let val = Int((maxCum * frac).rounded())
            let label = val >= 1000 ? String(format: "%.1fk", Double(val) / 1000.0) : "\(val)"
            (label as NSString).draw(at: NSPoint(x: 4, y: y - 7), withAttributes: gridAttrs)
        }

        // Churn bars along the bottom 36% of the plot (+added upward, -purged downward from baseline)
        let barBaseY = plot.maxY - plot.height * 0.14
        let barMaxH = plot.height * 0.24
        let barW = max(2, min(14, (plot.width / CGFloat(points.count)) * 0.58))
        let stepX = plot.width / CGFloat(points.count - 1)
        for (i, p) in points.enumerated() {
            let cx = plot.minX + CGFloat(i) * stepX
            if p.added > 0 {
                let h = max(1.5, CGFloat(p.added) / maxDelta * barMaxH)
                NSColor(srgbRed: 0.96, green: 0.35, blue: 0.46, alpha: 0.45).setFill()
                NSBezierPath(roundedRect: NSRect(x: cx - barW / 2, y: barBaseY - h, width: barW, height: h), xRadius: 1.5, yRadius: 1.5).fill()
            }
            if p.purged > 0 {
                let h = max(1.5, CGFloat(p.purged) / maxDelta * barMaxH * 0.7)
                NSColor(srgbRed: 0.96, green: 0.67, blue: 0.25, alpha: 0.55).setFill()
                NSBezierPath(roundedRect: NSRect(x: cx - barW / 2, y: barBaseY + 1, width: barW, height: h), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Cumulative line + soft area gradient
        let curve = NSBezierPath()
        var coords: [NSPoint] = []
        for (i, p) in points.enumerated() {
            let x = plot.minX + CGFloat(i) * stepX
            let y = plot.maxY - (CGFloat(p.cumulativeTracks) / maxCum) * plot.height
            let pt = NSPoint(x: x, y: y)
            coords.append(pt)
            if i == 0 { curve.move(to: pt) } else { curve.line(to: pt) }
        }
        let area = curve.copy() as! NSBezierPath
        area.line(to: NSPoint(x: plot.maxX, y: plot.maxY))
        area.line(to: NSPoint(x: plot.minX, y: plot.maxY))
        area.close()
        let accent = LibraryChartPalette.color(at: 0)
        NSGradient(starting: accent.withAlphaComponent(0.28), ending: accent.withAlphaComponent(0.0))?
            .draw(in: area, angle: 90)
        accent.setStroke()
        curve.lineWidth = 2.2
        curve.lineJoinStyle = .round
        curve.stroke()

        // Year ticks along bottom
        var lastYear = ""
        for (i, p) in points.enumerated() {
            let yr = String(p.month.prefix(4))
            if yr != lastYear {
                lastYear = yr
                let x = plot.minX + CGFloat(i) * stepX
                (yr as NSString).draw(at: NSPoint(x: min(plot.maxX - 32, x), y: plot.maxY + 7), withAttributes: gridAttrs)
            }
        }

        // End dot + count callout
        if let last = coords.last, let lastPt = points.last {
            accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)).fill()
            let txt = LibraryInsightsPresentation.formatInteger(lastPt.cumulativeTracks)
            (txt as NSString).draw(at: NSPoint(x: max(plot.minX, last.x - 36), y: max(2, last.y - 18)), withAttributes: [
                .font: FontSupport.monospacedDigit(size: 11, weight: .semibold),
                .foregroundColor: InsightPalette.graphite
            ])
        }

        // Hover crosshair
        if let hIdx = hoveredIndex, coords.indices.contains(hIdx) {
            let pt = coords[hIdx]
            let vline = NSBezierPath()
            vline.move(to: NSPoint(x: pt.x, y: plot.minY))
            vline.line(to: NSPoint(x: pt.x, y: plot.maxY))
            InsightPalette.graphite.withAlphaComponent(0.35).setStroke()
            vline.lineWidth = 1
            vline.stroke()
            InsightPalette.graphite.setFill()
            NSBezierPath(ovalIn: NSRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)).fill()
        }
    }
}

// MARK: - 2. Genre Streamgraph

final class LibraryStreamgraphView: NSView {
    private var stream: LibraryExtendedInsights.Growth.Streamgraph?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ stream: LibraryExtendedInsights.Growth.Streamgraph) {
        self.stream = stream
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let stream, stream.months.count >= 2, !stream.series.isEmpty,
              bounds.width > 180, bounds.height > 80 else { return }
        let labelColW: CGFloat = 112
        let padL: CGFloat = 10, padT: CGFloat = 10, padB: CGFloat = 24
        let plot = NSRect(x: padL, y: padT, width: max(40, bounds.width - padL - labelColW - 10), height: bounds.height - padT - padB)
        let n = stream.months.count
        let totals = stream.months.map { m in stream.series.reduce(0) { $0 + (m.counts[$1] ?? 0) } }
        let maxTotal = CGFloat(max(totals.max() ?? 1, 1))
        let stepX = plot.width / CGFloat(n - 1)
        let midY = plot.midY

        var lower = Array(repeating: CGFloat(0), count: n)
        for i in 0..<n { lower[i] = -CGFloat(totals[i]) / maxTotal * plot.height * 0.48 }

        for (sIdx, name) in stream.series.enumerated() {
            var upper = lower
            for i in 0..<n {
                let val = CGFloat(stream.months[i].counts[name] ?? 0) / maxTotal * plot.height * 0.96
                upper[i] = lower[i] + val
            }
            let path = NSBezierPath()
            for i in 0..<n {
                let pt = NSPoint(x: plot.minX + CGFloat(i) * stepX, y: midY + upper[i])
                if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
            }
            for i in (0..<n).reversed() {
                path.line(to: NSPoint(x: plot.minX + CGFloat(i) * stepX, y: midY + lower[i]))
            }
            path.close()
            let color = name == "Other" ? LibraryChartPalette.series.last! : LibraryChartPalette.color(at: sIdx)
            color.withAlphaComponent(0.86).setFill()
            path.fill()

            // End-of-series pill label
            let endCount = stream.months.last?.counts[name] ?? 0
            let bandMidY = midY + (lower[n - 1] + upper[n - 1]) / 2
            let bandH = upper[n - 1] - lower[n - 1]
            if endCount > 0 && bandH >= 11 {
                let pillRect = NSRect(x: plot.maxX + 8, y: min(max(plot.minY, bandMidY - 7), plot.maxY - 14), width: labelColW - 10, height: 14)
                let label = "\(name)"
                (label as NSString).draw(in: pillRect, withAttributes: [
                    .font: FontSupport.system(size: 10.5, weight: .medium),
                    .foregroundColor: color
                ])
            }
            lower = upper
        }

        // Year ticks
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 10, weight: .regular),
            .foregroundColor: InsightPalette.tertiary
        ]
        var lastYear = ""
        for (i, pt) in stream.months.enumerated() {
            let yr = String(pt.month.prefix(4))
            if yr != lastYear {
                lastYear = yr
                (yr as NSString).draw(at: NSPoint(x: plot.minX + CGFloat(i) * stepX, y: plot.maxY + 6), withAttributes: tickAttrs)
            }
        }
    }
}

// MARK: - 3. Multi-Line Playlist Growth Chart

final class PlaylistGrowthLinesView: NSView {
    private var playlists: [LibraryExtendedInsights.PlaylistEcosystem.PlaylistCurve] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ playlists: [LibraryExtendedInsights.PlaylistEcosystem.PlaylistCurve]) {
        self.playlists = Array(playlists.filter { $0.monthlyPoints.count >= 2 || $0.currentCount > 0 }.prefix(6))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let months = Array(Set(playlists.flatMap { $0.monthlyPoints.map(\.month) })).sorted()
        guard months.count >= 2, !playlists.isEmpty, bounds.width > 180, bounds.height > 80 else { return }
        let labelW: CGFloat = 148
        let padL: CGFloat = 40, padT: CGFloat = 12, padB: CGFloat = 24
        let plot = NSRect(x: padL, y: padT, width: max(40, bounds.width - padL - labelW - 10), height: bounds.height - padT - padB)
        let monthIndex = Dictionary(uniqueKeysWithValues: months.enumerated().map { ($0.element, $0.offset) })
        let maxY = CGFloat(max(playlists.flatMap { $0.monthlyPoints.map(\.count) }.max() ?? 1, playlists.map(\.currentCount).max() ?? 1, 1))
        let stepX = plot.width / CGFloat(months.count - 1)

        let gridAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 10, weight: .regular),
            .foregroundColor: InsightPalette.tertiary
        ]
        for step in 0...3 {
            let f = CGFloat(step) / 3.0
            let y = plot.maxY - f * plot.height
            let path = NSBezierPath()
            path.move(to: NSPoint(x: plot.minX, y: y))
            path.line(to: NSPoint(x: plot.maxX, y: y))
            Theme.hairline.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 0.75
            path.stroke()
            ("\(Int((maxY * f).rounded()))" as NSString).draw(at: NSPoint(x: 4, y: y - 7), withAttributes: gridAttrs)
        }

        for (i, pl) in playlists.enumerated() {
            guard !pl.monthlyPoints.isEmpty else { continue }
            let color = LibraryChartPalette.color(at: i)
            let path = NSBezierPath()
            var lastPt = NSPoint.zero
            for (j, mp) in pl.monthlyPoints.enumerated() {
                guard let mIdx = monthIndex[mp.month] else { continue }
                let x = plot.minX + CGFloat(mIdx) * stepX
                let y = plot.maxY - CGFloat(mp.count) / maxY * plot.height
                let pt = NSPoint(x: x, y: y)
                lastPt = pt
                if j == 0 { path.move(to: pt) } else { path.line(to: pt) }
            }
            color.setStroke()
            path.lineWidth = 2.0
            path.lineJoinStyle = .round
            path.stroke()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: lastPt.x - 3.5, y: lastPt.y - 3.5, width: 7, height: 7)).fill()

            let shortName = pl.title.count > 16 ? String(pl.title.prefix(15)) + "…" : pl.title
            let legendY = plot.minY + CGFloat(i) * 18
            NSBezierPath(roundedRect: NSRect(x: plot.maxX + 10, y: legendY + 4, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
            ("\(shortName) (\(pl.currentCount))" as NSString).draw(at: NSPoint(x: plot.maxX + 24, y: legendY), withAttributes: [
                .font: FontSupport.system(size: 11, weight: .medium),
                .foregroundColor: InsightPalette.graphite
            ])
        }

        var lastYear = ""
        for (i, m) in months.enumerated() {
            let yr = String(m.prefix(4))
            if yr != lastYear {
                lastYear = yr
                (yr as NSString).draw(at: NSPoint(x: plot.minX + CGFloat(i) * stepX, y: plot.maxY + 6), withAttributes: gridAttrs)
            }
        }
    }
}

// MARK: - 4. Pairwise Playlist Chord Overlap Diagram

final class PlaylistChordDiagramView: NSView {
    private var chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix?
    private var lastArcs: [(start: CGFloat, end: CGFloat, mid: CGFloat)] = []
    private var hoveredIndex: Int?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ chord: LibraryExtendedInsights.PlaylistEcosystem.ChordMatrix) {
        self.chord = chord
        hoveredIndex = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard let chord, !chord.playlists.isEmpty else { return }
        let local = convert(event.locationInWindow, from: nil)
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let dx = local.x - center.x, dy = local.y - center.y
        let dist = hypot(dx, dy)
        let outerR = min(bounds.width, bounds.height) * 0.34
        guard dist <= outerR + 36 else {
            if hoveredIndex != nil { hoveredIndex = nil; toolTip = nil; needsDisplay = true }
            return
        }
        var angle = atan2(dy, dx)
        if angle < 0 { angle += 2 * .pi }
        let count = min(chord.playlists.count, lastArcs.count)
        guard count > 0 else { return }
        let idx = (0..<count).first { i in
            angle >= lastArcs[i].start && angle <= lastArcs[i].end
        }
        if idx != hoveredIndex {
            hoveredIndex = idx
            if let idx {
                let pl = chord.playlists[idx]
                let shared = (0..<min(chord.matrix.count, count))
                    .filter { $0 != idx && chord.matrix[idx][$0] > 0 }
                    .map { "\(chord.playlists[$0].title): \(chord.matrix[idx][$0])" }
                    .joined(separator: ", ")
                toolTip = shared.isEmpty ? "\(pl.title) (\(pl.count) tracks)" : "\(pl.title) (\(pl.count) tracks) · Shared — \(shared)"
            } else {
                toolTip = nil
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        toolTip = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let chord, chord.playlists.count >= 2, bounds.width > 160, bounds.height > 160 else { return }
        let count = min(chord.playlists.count, 8)
        let total = max(1, (0..<count).reduce(0) { $0 + max(1, chord.playlists[$1].count) })
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let outerR = min(bounds.width, bounds.height) * 0.34
        let innerR = outerR - 11
        let gap: CGFloat = 0.05
        let avail = 2 * .pi - gap * CGFloat(count)

        var arcs: [(start: CGFloat, end: CGFloat, mid: CGFloat)] = []
        var cursor: CGFloat = 0
        for i in 0..<count {
            let span = avail * CGFloat(max(1, chord.playlists[i].count)) / CGFloat(total)
            arcs.append((cursor, cursor + span, cursor + span / 2))
            cursor += span + gap
        }
        lastArcs = arcs

        // Ribbons first (pairwise shared tracks)
        let maxShared = max(1, (0..<count).flatMap { i in (0..<count).compactMap { j in i < j ? chord.matrix[i][j] : nil } }.max() ?? 1)
        for i in 0..<count {
            for j in (i + 1)..<count {
                let shared = chord.matrix[i][j]
                guard shared > 0 else { continue }
                let highlighted = hoveredIndex == nil || hoveredIndex == i || hoveredIndex == j
                let alpha: CGFloat = highlighted ? min(0.75, max(0.18, CGFloat(shared) / CGFloat(maxShared) * 0.72 + 0.14)) : 0.05
                let p1 = NSPoint(x: center.x + cos(arcs[i].mid) * innerR, y: center.y + sin(arcs[i].mid) * innerR)
                let p2 = NSPoint(x: center.x + cos(arcs[j].mid) * innerR, y: center.y + sin(arcs[j].mid) * innerR)
                let ribbon = NSBezierPath()
                ribbon.move(to: p1)
                ribbon.curve(to: p2, controlPoint1: center, controlPoint2: center)
                LibraryChartPalette.color(at: i).withAlphaComponent(alpha).setStroke()
                ribbon.lineWidth = max(1.5, min(18, CGFloat(shared) / CGFloat(maxShared) * 18))
                ribbon.lineCapStyle = .round
                ribbon.stroke()
            }
        }

        // Outer arcs + crisp radial labels
        for i in 0..<count {
            let arc = arcs[i]
            let color = LibraryChartPalette.color(at: i)
            let dimmed = hoveredIndex != nil && hoveredIndex != i
            let seg = NSBezierPath()
            seg.appendArc(withCenter: center, radius: (innerR + outerR) / 2, startAngle: arc.start * 180 / .pi, endAngle: arc.end * 180 / .pi)
            color.withAlphaComponent(dimmed ? 0.35 : 1.0).setStroke()
            seg.lineWidth = 10
            seg.lineCapStyle = .butt
            seg.stroke()

            let lx = center.x + cos(arc.mid) * (outerR + 14)
            let ly = center.y + sin(arc.mid) * (outerR + 14)
            let pl = chord.playlists[i]
            let name = pl.title.count > 13 ? String(pl.title.prefix(12)) + "…" : pl.title
            let text = "\(name) (\(pl.count))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 10.5, weight: hoveredIndex == i ? .semibold : .medium),
                .foregroundColor: dimmed ? InsightPalette.tertiary : InsightPalette.graphite
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            let drawX = cos(arc.mid) >= 0 ? lx : lx - size.width
            (text as NSString).draw(at: NSPoint(x: drawX, y: ly - size.height / 2), withAttributes: attrs)
        }
    }
}

// MARK: - 5. Inline Playlist Sparkline

final class PlaylistSparklineView: NSView {
    private var values: [Int] = []
    private var strokeColor: NSColor = LibraryChartPalette.color(at: 0)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(values: [Int], color: NSColor) {
        self.values = values
        self.strokeColor = color
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !values.isEmpty, bounds.width > 8, bounds.height > 4 else { return }
        let maxV = CGFloat(max(values.max() ?? 1, 1))
        let path = NSBezierPath()
        if values.count == 1 {
            let y = bounds.height - (CGFloat(values[0]) / maxV) * (bounds.height - 4) - 2
            path.move(to: NSPoint(x: 2, y: y))
            path.line(to: NSPoint(x: bounds.width - 2, y: y))
        } else {
            let step = (bounds.width - 4) / CGFloat(values.count - 1)
            for (i, v) in values.enumerated() {
                let pt = NSPoint(x: 2 + CGFloat(i) * step, y: bounds.height - (CGFloat(v) / maxV) * (bounds.height - 4) - 2)
                if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
            }
        }
        strokeColor.setStroke()
        path.lineWidth = 1.6
        path.lineJoinStyle = .round
        path.stroke()
    }
}

// MARK: - 6. Proportional Stacked Strip

final class LibraryStackedStripView: NSView {
    struct Segment {
        let label: String
        let fraction: Double
        let color: NSColor
    }
    private var segments: [Segment] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ segments: [Segment]) {
        self.segments = segments.filter { $0.fraction > 0 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !segments.isEmpty, bounds.width > 10, bounds.height > 4 else { return }
        let track = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        track.addClip()
        var x: CGFloat = 0
        for (idx, seg) in segments.enumerated() {
            let w = idx == segments.count - 1 ? (bounds.width - x) : max(2, bounds.width * CGFloat(seg.fraction))
            seg.color.setFill()
            NSRect(x: x, y: 0, width: w, height: bounds.height).fill()
            x += w
        }
    }
}

// MARK: - 7. Simple Column Chart (Release Decades / Favorites)

final class LibraryColumnChartView: NSView {
    struct Bar {
        let label: String
        let value: Int
        let highlight: Bool
    }
    private var bars: [Bar] = []
    private var accentColor: NSColor = LibraryChartPalette.color(at: 0)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ bars: [Bar], accent: NSColor = LibraryChartPalette.color(at: 0)) {
        self.bars = bars
        self.accentColor = accent
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !bars.isEmpty, bounds.width > 80, bounds.height > 60 else { return }
        let padT: CGFloat = 18, padB: CGFloat = 22, padH: CGFloat = 8
        let plot = NSRect(x: padH, y: padT, width: bounds.width - padH * 2, height: bounds.height - padT - padB)
        let maxV = CGFloat(max(bars.map(\.value).max() ?? 1, 1))
        let slot = plot.width / CGFloat(bars.count)
        let barW = max(8, min(48, slot * 0.62))
        let total = max(1, bars.reduce(0) { $0 + $1.value })

        for (i, bar) in bars.enumerated() {
            let cx = plot.minX + slot * (CGFloat(i) + 0.5)
            let h = max(3, CGFloat(bar.value) / maxV * plot.height)
            let rect = NSRect(x: cx - barW / 2, y: plot.maxY - h, width: barW, height: h)
            (bar.highlight ? accentColor : InsightPalette.tertiary.withAlphaComponent(0.55)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()

            let pct = String(format: "%.0f%%", Double(bar.value) / Double(total) * 100)
            let pctSize = (pct as NSString).size(withAttributes: [.font: FontSupport.monospacedDigit(size: 10, weight: .semibold)])
            (pct as NSString).draw(at: NSPoint(x: cx - pctSize.width / 2, y: rect.minY - 14), withAttributes: [
                .font: FontSupport.monospacedDigit(size: 10, weight: .semibold),
                .foregroundColor: bar.highlight ? InsightPalette.graphite : InsightPalette.secondary
            ])

            let lblSize = (bar.label as NSString).size(withAttributes: [.font: FontSupport.system(size: 10.5, weight: .regular)])
            (bar.label as NSString).draw(at: NSPoint(x: cx - lblSize.width / 2, y: plot.maxY + 5), withAttributes: [
                .font: FontSupport.system(size: 10.5, weight: .regular),
                .foregroundColor: InsightPalette.tertiary
            ])
        }
    }
}
