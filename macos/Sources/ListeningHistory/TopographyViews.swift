import AppKit

// MARK: - Archive (analysis/topography.py, schemaVersion 1)

struct TopographyYearSlice: Codable, Sendable, Equatable {
    let monthHour: [[Int64]]
    let totalMs: Int64
}

struct TopographyStreaks: Codable, Sendable, Equatable {
    let activeDays: Int
    let currentStreak: Int
    let longestStreak: Int
    let longestStreakStart: String?
    let longestStreakEnd: String?
}

struct TopographyEnvironmentItem: Codable, Sendable, Equatable {
    let label: String
    let ms: Int64
    let share: Double
}

struct TopographyPeakMonthHour: Codable, Sendable, Equatable {
    let month: Int
    let hour: Int
    let ms: Int64
}

struct TopographyPeaks: Codable, Sendable, Equatable {
    let peakHour: Int
    let peakWeekday: Int
    let peakMonth: Int
    let peakMonthHour: TopographyPeakMonthHour
}

struct TopographyArchive: Codable, Sendable, Equatable {
    static let fileName = "topography.json"

    let schemaVersion: Int
    let throughDate: String?
    let totalRowsRead: Int
    let validRows: Int
    let totalMs: Int64
    let timezoneNote: String
    let byHour: [Int64]
    let byWeekday: [Int64]
    let byWeekdayHour: [[Int64]]
    let byMonthHour: [[Int64]]
    let byYear: [String: TopographyYearSlice]
    let streaks: TopographyStreaks
    let environment: [TopographyEnvironmentItem]
    let peaks: TopographyPeaks

    var hasUsableShape: Bool {
        byHour.count == 24
            && byWeekday.count == 7
            && byWeekdayHour.count == 7
            && byWeekdayHour.allSatisfy { $0.count == 24 }
            && byMonthHour.count == 12
            && byMonthHour.allSatisfy { $0.count == 24 }
            && byYear.values.allSatisfy {
                $0.monthHour.count == 12 && $0.monthHour.allSatisfy { $0.count == 24 }
            }
    }

    static func decode(_ data: Data) -> TopographyArchive? {
        guard let archive = try? JSONDecoder().decode(TopographyArchive.self, from: data),
              archive.schemaVersion == 1,
              archive.hasUsableShape else {
            return nil
        }
        return archive
    }

    /// Loads `topography.json` beside `dashboard.json`, returning nil when the
    /// handout is missing, unreadable, malformed, or has a foreign schema.
    static func load(beside dashboardPath: String?) -> TopographyArchive? {
        guard let dashboardPath, !dashboardPath.isEmpty else { return nil }
        let dashboardURL = URL(fileURLWithPath: dashboardPath)
        guard dashboardURL.lastPathComponent == "dashboard.json" else { return nil }
        let directory = dashboardURL.deletingLastPathComponent()
        let url: URL
        if SnapshotGeneration.isGeneration(directory) {
            guard let verified = SnapshotGeneration.verifiedTopography(in: directory) else { return nil }
            url = verified
        } else {
            url = directory.appendingPathComponent(fileName)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        return decode(data)
    }
}

// MARK: - Shared style & drawing helpers

private enum TopographyStyle {
    static let surface = Theme.surface
    static let surfaceSubtle = Theme.surfaceSubtle
    static let track = NSColor(hex: 0x262630)
    static let border = Theme.borderSubtle
    static let borderStrong = Theme.border
    static let hairline = Theme.hairline
    static let ink = Theme.textPrimary
    static let secondary = Theme.textSecondary
    static let tertiary = Theme.textTertiary
    static let iris = Theme.raspberry
    static let irisSoft = Theme.raspberrySoft
    static let irisDeep = Theme.raspberryDeep
    static let irisTint = Theme.raspberryTint
    static let irisBorder = Theme.raspberryBorder
    static let amber = NSColor(hex: 0xF0B37A)
    static let amberDeep = NSColor(hex: 0xD9AE5C)
    static let amberTint = NSColor(hex: 0x3A2C1E)

    static let rampStops: [(CGFloat, NSColor)] = [
        (0.00, NSColor(hex: 0x1B1830)),
        (0.28, NSColor(hex: 0x342A72)),
        (0.55, NSColor(hex: 0x6C52E8)),
        (0.78, NSColor(hex: 0x9A8BF7)),
        (1.00, NSColor(hex: 0xF0B37A))
    ]

    static let environmentPalette: [NSColor] = [
        NSColor(hex: 0x8B7BF5),
        NSColor(hex: 0x6C8FE8),
        NSColor(hex: 0x4FB3AE),
        NSColor(hex: 0xE08A70),
        NSColor(hex: 0xB27BC8),
        NSColor(hex: 0xD9AE5C),
        NSColor(hex: 0x62B37F)
    ]

    static func ramp(_ t: CGFloat, alpha: CGFloat = 1) -> NSColor {
        let clamped = max(0, min(1, t))
        var lower = rampStops[0]
        var upper = rampStops[rampStops.count - 1]
        for index in 0..<(rampStops.count - 1) {
            let a = rampStops[index]
            let b = rampStops[index + 1]
            if clamped >= a.0 && clamped <= b.0 {
                lower = a
                upper = b
                break
            }
        }
        let span = max(0.0001, upper.0 - lower.0)
        let local = (clamped - lower.0) / span
        let mixed = interpolate(lower.1, upper.1, local)
        return mixed.withAlphaComponent(alpha)
    }

    static func environmentColor(index: Int, label: String) -> NSColor {
        if label == "Other" { return Theme.otherGenreColor }
        if label == "Unknown" { return Theme.unknownGenreColor }
        return environmentPalette[index % environmentPalette.count]
    }

    private static func interpolate(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        ca.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        cb.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let k = max(0, min(1, t))
        return NSColor(
            srgbRed: ar + (br - ar) * k,
            green: ag + (bg - ag) * k,
            blue: ab + (bb - ab) * k,
            alpha: aa + (ba - aa) * k
        )
    }
}

private let topographyMonths = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
]

private let topographyWeekdays = [
    "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"
]

private let topographyWeekdayShort = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

private func topographyClockHour(_ hour: Int) -> String {
    let h = ((hour % 24) + 24) % 24
    switch h {
    case 0: return "12 AM"
    case 12: return "12 PM"
    case 1...11: return "\(h) AM"
    default: return "\(h - 12) PM"
    }
}

private func topographyGridPeak(in grid: [[Int64]]) -> (month: Int, hour: Int, ms: Int64) {
    var best: (month: Int, hour: Int, ms: Int64) = (0, 0, 0)
    for (month, row) in grid.enumerated() {
        for (hour, value) in row.enumerated() where value > best.ms {
            best = (month, hour, value)
        }
    }
    return best
}

private func topoTextAttributes(_ font: NSFont, _ color: NSColor, alignment: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineBreakMode = .byTruncatingTail
    return [.font: font, .foregroundColor: color, .paragraphStyle: style]
}

private func drawTopoText(_ text: String, at point: NSPoint, font: NSFont, color: NSColor) {
    (text as NSString).draw(at: point, withAttributes: topoTextAttributes(font, color))
}

private func drawTopoTextRightAligned(_ text: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
    let attrs = topoTextAttributes(font, color)
    let size = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(at: NSPoint(x: rightX - size.width, y: y), withAttributes: attrs)
}

private func drawTopoTextCentered(_ text: String, centerX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
    let attrs = topoTextAttributes(font, color)
    let size = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(at: NSPoint(x: centerX - size.width / 2, y: y), withAttributes: attrs)
}

private func drawTopographyEmptyState(
    in bounds: CGRect,
    title: String,
    message: String
) {
    let titleFont = InsightType.system(13, .semibold)
    let messageFont = InsightType.system(11.5, .regular)
    let titleAttrs = topoTextAttributes(titleFont, TopographyStyle.secondary, alignment: .center)
    let messageAttrs = topoTextAttributes(messageFont, TopographyStyle.tertiary, alignment: .center)
    let width = max(80, bounds.width - 48)
    let titleSize = (title as NSString).boundingRect(
        with: CGSize(width: width, height: 40),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: titleAttrs
    )
    let messageSize = (message as NSString).boundingRect(
        with: CGSize(width: width, height: 48),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: messageAttrs
    )
    let total = titleSize.height + 6 + messageSize.height
    var y = bounds.midY - total / 2
    let titleRect = CGRect(x: bounds.midX - width / 2, y: y, width: width, height: titleSize.height + 2)
    (title as NSString).draw(
        with: titleRect,
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: titleAttrs
    )
    y += titleSize.height + 6
    let messageRect = CGRect(x: bounds.midX - width / 2, y: y, width: width, height: messageSize.height + 2)
    (message as NSString).draw(
        with: messageRect,
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: messageAttrs
    )
}

private func drawTopographyCalloutPin(at point: CGPoint, label: String, in bounds: CGRect) {
    let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3))
    TopographyStyle.amber.withAlphaComponent(0.45).setStroke()
    ring.lineWidth = 1.5
    ring.stroke()
    TopographyStyle.amber.setFill()
    NSBezierPath(ovalIn: dot).fill()

    let font = InsightType.system(9.5, .semibold)
    let attrs = topoTextAttributes(font, TopographyStyle.amber)
    let textSize = (label as NSString).size(withAttributes: attrs)
    let pillW = textSize.width + 24
    let pillH: CGFloat = 20
    var x = point.x + 11
    if x + pillW > bounds.maxX - 6 { x = point.x - 11 - pillW }
    x = min(max(x, bounds.minX + 6), max(bounds.minX + 6, bounds.maxX - pillW - 6))
    var y = point.y - pillH - 8
    if y < bounds.minY + 4 { y = point.y + 11 }
    y = min(max(y, bounds.minY + 4), max(bounds.minY + 4, bounds.maxY - pillH - 4))

    let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
    let pill = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
    TopographyStyle.surface.withAlphaComponent(0.94).setFill()
    pill.fill()
    TopographyStyle.amber.withAlphaComponent(0.45).setStroke()
    pill.lineWidth = 1
    pill.stroke()

    TopographyStyle.amber.setFill()
    NSBezierPath(ovalIn: CGRect(x: pillRect.minX + 8, y: pillRect.midY - 2, width: 4, height: 4)).fill()
    drawTopoText(label, at: NSPoint(x: pillRect.minX + 15, y: pillRect.midY - textSize.height / 2), font: font, color: TopographyStyle.amber)
}

// MARK: - Topography render modes

private enum TopographyRenderMode {
    case surface3D
    case heatContours
}

// MARK: - Listening Topography plot

private final class TopographyPlotView: NSView {
    var monthHour: [[Int64]] = []
    var peakMonth = 0
    var peakHour = 0
    var mode: TopographyRenderMode = .surface3D
    var hasData = false
    var emptyTitle = "No listening topography yet"
    var emptyMessage = "Run the local topography analysis to write topography.json beside dashboard.json."

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Listening topography chart")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(monthHour: [[Int64]], peakMonth: Int, peakHour: Int, hasData: Bool) {
        self.monthHour = monthHour
        self.peakMonth = monthHour.isEmpty ? 0 : min(max(peakMonth, 0), monthHour.count - 1)
        self.peakHour = monthHour.isEmpty ? 0 : min(max(peakHour, 0), max(0, (monthHour.first?.count ?? 1) - 1))
        self.hasData = hasData
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasData,
              monthHour.count == 12,
              monthHour.allSatisfy({ $0.count == 24 }),
              bounds.width > 40,
              bounds.height > 40 else {
            drawTopographyEmptyState(in: bounds, title: emptyTitle, message: emptyMessage)
            return
        }
        switch mode {
        case .heatContours:
            drawHeatContours()
        case .surface3D:
            drawSurface()
        }
    }

    private func drawHeatContours() {
        let left: CGFloat = 38
        let right: CGFloat = 12
        let top: CGFloat = 10
        let bottom: CGFloat = 24
        let plot = CGRect(
            x: left,
            y: top,
            width: max(1, bounds.width - left - right),
            height: max(1, bounds.height - top - bottom)
        )
        let peakValue = max(Int64(1), monthHour.flatMap { $0 }.max() ?? 0)
        let cellW = plot.width / 24
        let cellH = plot.height / 12
        let gap = max(1, min(cellW, cellH) * 0.10)
        let radius = min(cellW, cellH) * 0.22

        for month in 0..<12 {
            let highlighted = month == peakMonth
            let monthFont = InsightType.system(9.5, highlighted ? .semibold : .regular)
            let monthColor = highlighted ? TopographyStyle.amber : TopographyStyle.tertiary
            drawTopoTextRightAligned(
                topographyMonths[month],
                rightX: plot.minX - 8,
                y: plot.minY + CGFloat(month) * cellH + cellH / 2 - 5.5,
                font: monthFont,
                color: monthColor
            )
            for hour in 0..<24 {
                let value = monthHour[month][hour]
                let rect = CGRect(
                    x: plot.minX + CGFloat(hour) * cellW + gap / 2,
                    y: plot.minY + CGFloat(month) * cellH + gap / 2,
                    width: max(1, cellW - gap),
                    height: max(1, cellH - gap)
                )
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                let color: NSColor
                if value <= 0 {
                    color = TopographyStyle.track.withAlphaComponent(0.70)
                } else {
                    let t = CGFloat(sqrt(Double(value) / Double(peakValue)))
                    color = TopographyStyle.ramp(t)
                }
                color.setFill()
                path.fill()
                if month == peakMonth && hour == peakHour {
                    TopographyStyle.amber.setStroke()
                    path.lineWidth = 1.4
                    path.stroke()
                }
            }
        }

        let baseline = NSBezierPath()
        baseline.move(to: CGPoint(x: plot.minX, y: plot.maxY + 0.5))
        baseline.line(to: CGPoint(x: plot.maxX, y: plot.maxY + 0.5))
        TopographyStyle.hairline.setStroke()
        baseline.lineWidth = 1
        baseline.stroke()

        let axisFont = InsightType.system(9, .regular)
        let ticks: [(Int, String)] = [(0, "00:00"), (6, "06:00"), (12, "12:00"), (18, "18:00"), (24, "24:00")]
        for (hour, label) in ticks {
            let attrs = topoTextAttributes(axisFont, TopographyStyle.tertiary)
            let size = (label as NSString).size(withAttributes: attrs)
            let x = plot.minX + plot.width * CGFloat(hour) / 24
            var drawX = x - size.width / 2
            if hour == 0 { drawX = plot.minX }
            if hour == 24 { drawX = plot.maxX - size.width }
            (label as NSString).draw(
                at: NSPoint(x: drawX, y: plot.maxY + 6),
                withAttributes: attrs
            )
        }

        let peakCenter = CGPoint(
            x: plot.minX + (CGFloat(peakMonth) + 0.5) * cellW,
            y: plot.minY + (CGFloat(peakHour) + 0.5) * cellH
        )
        let label = "Peak · \(topographyMonths[min(max(peakMonth, 0), 11)]) · \(topographyClockHour(peakHour))"
        drawTopographyCalloutPin(at: peakCenter, label: label, in: bounds)
    }

    private func drawSurface() {
        let peakValue = max(Double(1), Double(monthHour.flatMap { $0 }.max() ?? 0))
        let plot = CGRect(
            x: 36,
            y: 12,
            width: max(1, bounds.width - 36 - 14),
            height: max(1, bounds.height - 12 - 26)
        )

        func normalized(_ month: Int, _ hour: Int) -> CGFloat {
            let value = Double(monthHour[month][hour])
            guard value > 0 else { return 0 }
            return CGFloat(sqrt(value / peakValue))
        }

        func rawPoint(_ month: Int, _ hour: Int, _ height: CGFloat) -> CGPoint {
            let u = CGFloat(hour) / 23.0
            let v = CGFloat(month) / 11.0
            return CGPoint(
                x: u + v * 0.22,
                y: v * 0.72 - u * 0.18 - height * 0.52
            )
        }

        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for month in 0..<12 {
            for hour in 0..<24 {
                let h = normalized(month, hour)
                let points = [rawPoint(month, hour, h), rawPoint(month, hour, 0)]
                for point in points {
                    minX = min(minX, point.x)
                    maxX = max(maxX, point.x)
                    minY = min(minY, point.y)
                    maxY = max(maxY, point.y)
                }
            }
        }
        let rawW = max(0.001, maxX - minX)
        let rawH = max(0.001, maxY - minY)
        let scale = min(plot.width / rawW, plot.height / rawH)
        let offsetX = plot.minX + (plot.width - rawW * scale) / 2
        let offsetY = plot.minY + (plot.height - rawH * scale) / 2

        func project(_ raw: CGPoint) -> CGPoint {
            CGPoint(
                x: offsetX + (raw.x - minX) * scale,
                y: offsetY + (raw.y - minY) * scale
            )
        }

        var vertices = [[CGPoint]](repeating: [CGPoint](repeating: .zero, count: 24), count: 12)
        var baseVertices = [[CGPoint]](repeating: [CGPoint](repeating: .zero, count: 24), count: 12)
        for month in 0..<12 {
            for hour in 0..<24 {
                let h = normalized(month, hour)
                vertices[month][hour] = project(rawPoint(month, hour, h))
                baseVertices[month][hour] = project(rawPoint(month, hour, 0))
            }
        }

        func strokeRidge(_ month: Int) {
            let path = NSBezierPath()
            path.move(to: vertices[month][0])
            for hour in 1..<24 {
                path.line(to: vertices[month][hour])
            }
            let rowMax = Double(monthHour[month].max() ?? 0)
            let t = rowMax > 0 ? CGFloat(sqrt(rowMax / peakValue)) : 0
            TopographyStyle.ramp(max(0.26, t), alpha: 0.92).setStroke()
            path.lineWidth = month == peakMonth ? 1.7 : 1.1
            path.stroke()
        }

        strokeRidge(11)
        for month in stride(from: 10, through: 0, by: -1) {
            let frontWeight = 1 - CGFloat(month) / 11
            for hour in 0..<23 {
                let quad = NSBezierPath()
                quad.move(to: vertices[month][hour])
                quad.line(to: vertices[month][hour + 1])
                quad.line(to: vertices[month + 1][hour + 1])
                quad.line(to: vertices[month + 1][hour])
                quad.close()
                let average = (
                    Double(monthHour[month][hour])
                        + Double(monthHour[month][hour + 1])
                        + Double(monthHour[month + 1][hour])
                        + Double(monthHour[month + 1][hour + 1])
                ) / 4
                let t = average > 0 ? CGFloat(sqrt(average / peakValue)) : 0
                let tint = TopographyStyle.ramp(max(0.04, t))
                tint.withAlphaComponent(0.78 + 0.18 * frontWeight).setFill()
                quad.fill()

                let rib = NSBezierPath()
                rib.move(to: vertices[month][hour])
                rib.line(to: vertices[month + 1][hour])
                TopographyStyle.irisDeep.withAlphaComponent(0.14).setStroke()
                rib.lineWidth = 0.6
                rib.stroke()
            }
            strokeRidge(month)
        }

        let monthFont = InsightType.system(7.5, .medium)
        for month in stride(from: 0, through: 10, by: 2) {
            let base = baseVertices[month][0]
            let y = min(max(base.y - 4.5, 2), bounds.height - 11)
            drawTopoTextRightAligned(
                topographyMonths[month],
                rightX: plot.minX - 5,
                y: y,
                font: monthFont,
                color: TopographyStyle.tertiary
            )
        }

        let hourFont = InsightType.system(7.5, .regular)
        let hourTicks: [(Int, String)] = [(0, "00"), (6, "06"), (12, "12"), (18, "18"), (23, "24")]
        for (hour, label) in hourTicks {
            let base = baseVertices[0][hour]
            let attrs = topoTextAttributes(hourFont, TopographyStyle.tertiary)
            let size = (label as NSString).size(withAttributes: attrs)
            let x = min(max(base.x - size.width / 2, 2), bounds.width - size.width - 2)
            let y = min(base.y + 5, bounds.height - size.height - 1)
            (label as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }

        let clampedMonth = min(max(peakMonth, 0), 11)
        let clampedHour = min(max(peakHour, 0), 23)
        let peakPoint = vertices[clampedMonth][clampedHour]
        let label = "Peak · \(topographyMonths[clampedMonth]) · \(topographyClockHour(clampedHour))"
        drawTopographyCalloutPin(at: peakPoint, label: label, in: bounds)
    }
}

// MARK: - Listening Topography card

final class ListeningTopographyView: NSView {
    private let eyebrowLabel = NSTextField(labelWithString: "LISTENING TOPOGRAPHY & SEASONAL RHYTHM")
    private let modeControl = NSSegmentedControl(
        labels: ["3D Surface", "Heat Contours"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let yearPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let plotView = TopographyPlotView()
    private var archive: TopographyArchive?
    private var selectedYear: String?
    private var yearKeys: [String] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 380)
    }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        layer?.borderWidth = 1
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        eyebrowLabel.font = InsightType.system(10.5, .semibold)
        eyebrowLabel.textColor = TopographyStyle.secondary
        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.maximumNumberOfLines = 1
        eyebrowLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        eyebrowLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false
        eyebrowLabel.setAccessibilityLabel("Listening topography and seasonal rhythm")

        modeControl.selectedSegment = 0
        modeControl.segmentStyle = .rounded
        modeControl.controlSize = .small
        modeControl.font = InsightType.system(11, .medium)
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.setAccessibilityLabel("Topography render mode")
        modeControl.translatesAutoresizingMaskIntoConstraints = false

        yearPopUp.controlSize = .small
        yearPopUp.font = InsightType.system(11, .medium)
        yearPopUp.target = self
        yearPopUp.action = #selector(yearChanged(_:))
        yearPopUp.addItem(withTitle: "All Time")
        yearPopUp.setAccessibilityLabel("Topography year")
        yearPopUp.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        spacer.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [eyebrowLabel, spacer, modeControl, yearPopUp])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        plotView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(plotView)

        let preferredPlotHeight = plotView.heightAnchor.constraint(greaterThanOrEqualToConstant: 220)
        preferredPlotHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            plotView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            plotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            plotView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            plotView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            preferredPlotHeight
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening topography and seasonal rhythm")
        refreshAppearance()
    }

    func configure(archive: TopographyArchive?) {
        self.archive = archive
        let usable = archive != nil && (archive?.totalMs ?? 0) > 0 && (archive?.hasUsableShape ?? false)
        yearKeys = archive.map { $0.byYear.keys.sorted() } ?? []
        if let selectedYear, !yearKeys.contains(selectedYear) {
            self.selectedYear = nil
        }

        yearPopUp.removeAllItems()
        yearPopUp.addItem(withTitle: "All Time")
        for key in yearKeys {
            yearPopUp.addItem(withTitle: key)
        }
        if let selectedYear {
            yearPopUp.selectItem(withTitle: selectedYear)
        } else {
            yearPopUp.selectItem(at: 0)
        }
        yearPopUp.isEnabled = usable && !yearKeys.isEmpty
        yearPopUp.isHidden = yearKeys.isEmpty
        modeControl.isEnabled = usable
        plotView.mode = modeControl.selectedSegment == 0 ? .surface3D : .heatContours

        if usable, let archive {
            applySelection(archive: archive)
        } else {
            plotView.hasData = false
            plotView.update(monthHour: [], peakMonth: 0, peakHour: 0, hasData: false)
        }
        updateAccessibilityLabel()
    }

    func refreshAppearance() {
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        eyebrowLabel.textColor = TopographyStyle.secondary
        plotView.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        plotView.mode = sender.selectedSegment == 0 ? .surface3D : .heatContours
        plotView.needsDisplay = true
        updateAccessibilityLabel()
    }

    @objc private func yearChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        selectedYear = index > 0 && index - 1 < yearKeys.count ? yearKeys[index - 1] : nil
        if let archive {
            applySelection(archive: archive)
        }
        updateAccessibilityLabel()
    }

    private func applySelection(archive: TopographyArchive) {
        let grid: [[Int64]]
        if let selectedYear, let slice = archive.byYear[selectedYear], slice.monthHour.count == 12 {
            grid = slice.monthHour
        } else {
            grid = archive.byMonthHour
        }
        let peak = topographyGridPeak(in: grid)
        let hasData = peak.ms > 0
        plotView.mode = modeControl.selectedSegment == 0 ? .surface3D : .heatContours
        plotView.update(monthHour: grid, peakMonth: peak.month, peakHour: peak.hour, hasData: hasData)
        plotView.setAccessibilityLabel(accessibilityDescription())
    }

    private func updateAccessibilityLabel() {
        setAccessibilityLabel(accessibilityDescription())
        plotView.setAccessibilityLabel(accessibilityDescription())
    }

    private func accessibilityDescription() -> String {
        guard let archive, archive.totalMs > 0, archive.hasUsableShape else {
            return "Listening topography and seasonal rhythm. No topography data available."
        }
        let grid: [[Int64]]
        if let selectedYear, let slice = archive.byYear[selectedYear] {
            grid = slice.monthHour
        } else {
            grid = archive.byMonthHour
        }
        let peak = topographyGridPeak(in: grid)
        let scope = selectedYear ?? "All time"
        return "Listening topography and seasonal rhythm, \(scope). Peak \(topographyMonths[min(max(peak.month, 0), 11)]) at \(topographyClockHour(peak.hour))."
    }
}

// MARK: - Weekly rhythm plot

private final class WeeklyRhythmPlotView: NSView {
    var byHour: [Int64] = []
    var byWeekdayHour: [[Int64]] = []
    var peakHour = 0
    var peakWeekday = 0
    var hasData = false
    var emptyTitle = "No listening rhythm yet"
    var emptyMessage = "Run the local topography analysis to write topography.json beside dashboard.json."

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Weekly listening rhythm chart")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(byHour: [Int64], byWeekdayHour: [[Int64]], peakHour: Int, peakWeekday: Int, hasData: Bool) {
        self.byHour = byHour
        self.byWeekdayHour = byWeekdayHour
        self.peakHour = min(max(peakHour, 0), 23)
        self.peakWeekday = min(max(peakWeekday, 0), 6)
        self.hasData = hasData
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasData,
              byHour.count == 24,
              byWeekdayHour.count == 7,
              byWeekdayHour.allSatisfy({ $0.count == 24 }),
              bounds.width > 120,
              bounds.height > 80 else {
            drawTopographyEmptyState(in: bounds, title: emptyTitle, message: emptyMessage)
            return
        }

        let gap: CGFloat = 18
        let leftWidth = max(132, floor((bounds.width - gap) * 0.44))
        let leftRect = CGRect(x: 0, y: 0, width: leftWidth, height: bounds.height)
        let rightRect = CGRect(
            x: leftRect.maxX + gap,
            y: 0,
            width: max(1, bounds.width - leftRect.maxX - gap),
            height: bounds.height
        )

        drawClockPulse(in: leftRect)
        drawWeekdayHeatmap(in: rightRect)
    }

    private func drawClockPulse(in rect: CGRect) {
        let captionFont = InsightType.system(9.5, .semibold)
        drawTopoText(
            "24-HOUR LISTENING PULSE",
            at: NSPoint(x: rect.minX, y: 0),
            font: captionFont,
            color: TopographyStyle.tertiary
        )

        let area = CGRect(x: rect.minX, y: 18, width: rect.width, height: max(1, rect.height - 18 - 22))
        let center = CGPoint(x: area.midX, y: area.midY)
        let baseRadius = max(24, min(area.width, area.height) / 2 - 18)
        let maxValue = max(Double(1), Double(byHour.max() ?? 0))

        // Outer guide ring and 24 radial ticks.
        let ring = NSBezierPath(ovalIn: CGRect(
            x: center.x - baseRadius,
            y: center.y - baseRadius,
            width: baseRadius * 2,
            height: baseRadius * 2
        ))
        TopographyStyle.hairline.setStroke()
        ring.lineWidth = 1
        ring.stroke()

        let innerRadius = baseRadius * 0.24
        let innerRing = NSBezierPath(ovalIn: CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        ))
        TopographyStyle.hairline.withAlphaComponent(0.7).setStroke()
        innerRing.lineWidth = 0.75
        innerRing.stroke()

        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let dir = CGPoint(x: cos(angle), y: sin(angle))
            let tickStart = baseRadius - (hour % 6 == 0 ? 5 : 2.5)
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: center.x + dir.x * tickStart, y: center.y + dir.y * tickStart))
            tick.line(to: CGPoint(x: center.x + dir.x * (baseRadius + 1), y: center.y + dir.y * (baseRadius + 1)))
            TopographyStyle.borderStrong.withAlphaComponent(hour % 6 == 0 ? 0.9 : 0.45).setStroke()
            tick.lineWidth = hour % 6 == 0 ? 1.0 : 0.75
            tick.stroke()
        }

        var points: [CGPoint] = []
        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let value = Double(byHour[hour])
            let normalized = value > 0 ? CGFloat(sqrt(value / maxValue)) : 0
            let radius = baseRadius * (0.26 + 0.74 * normalized)
            points.append(CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
        }

        let spline = closedSmoothPath(points: points)
        TopographyStyle.irisSoft.withAlphaComponent(0.24).setFill()
        spline.fill()
        TopographyStyle.irisDeep.withAlphaComponent(0.92).setStroke()
        spline.lineWidth = 1.6
        spline.lineJoinStyle = .round
        spline.stroke()

        for (index, point) in points.enumerated() {
            let dotRadius: CGFloat = index == peakHour ? 3.4 : 1.5
            let dot = NSBezierPath(ovalIn: CGRect(
                x: point.x - dotRadius,
                y: point.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            ))
            (index == peakHour ? TopographyStyle.amber : TopographyStyle.irisDeep.withAlphaComponent(0.8)).setFill()
            dot.fill()
        }

        let labelRadius = baseRadius + 12
        let labelFont = InsightType.system(7.5, .medium)
        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let label = String(format: "%02d", hour)
            let attrs = topoTextAttributes(
                labelFont,
                hour == peakHour ? TopographyStyle.amber : TopographyStyle.tertiary
            )
            let size = (label as NSString).size(withAttributes: attrs)
            let x = center.x + cos(angle) * labelRadius - size.width / 2
            let y = center.y + sin(angle) * labelRadius - size.height / 2
            (label as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }

        let callout = NSMutableAttributedString(
            string: "Peak hour · ",
            attributes: topoTextAttributes(InsightType.system(10, .medium), TopographyStyle.secondary)
        )
        callout.append(NSAttributedString(
            string: topographyClockHour(peakHour),
            attributes: topoTextAttributes(InsightType.system(10, .semibold), TopographyStyle.amber)
        ))
        let calloutSize = callout.size()
        callout.draw(at: NSPoint(x: rect.midX - calloutSize.width / 2, y: rect.maxY - 15))
    }

    private func drawWeekdayHeatmap(in rect: CGRect) {
        drawTopoText(
            "WEEKLY PATTERN HEATMAP",
            at: NSPoint(x: rect.minX, y: 0),
            font: InsightType.system(9.5, .semibold),
            color: TopographyStyle.tertiary
        )

        let gridRect = CGRect(
            x: rect.minX + 20,
            y: 18,
            width: max(1, rect.width - 20),
            height: max(1, rect.height - 18 - 38)
        )
        let maxValue = max(Double(1), Double(byWeekdayHour.flatMap { $0 }.max() ?? 0))
        let cellW = gridRect.width / 7
        let cellH = gridRect.height / 24
        let gap = max(0.8, min(cellW, cellH) * 0.16)
        let radius = min(cellW, cellH) * 0.25

        for weekday in 0..<7 {
            for hour in 0..<24 {
                let value = byWeekdayHour[weekday][hour]
                let cell = CGRect(
                    x: gridRect.minX + CGFloat(weekday) * cellW + gap / 2,
                    y: gridRect.minY + CGFloat(hour) * cellH + gap / 2,
                    width: max(0.8, cellW - gap),
                    height: max(0.8, cellH - gap)
                )
                let path = NSBezierPath(roundedRect: cell, xRadius: radius, yRadius: radius)
                let color: NSColor
                if value <= 0 {
                    color = TopographyStyle.track.withAlphaComponent(0.55)
                } else {
                    let t = CGFloat(sqrt(Double(value) / maxValue))
                    color = TopographyStyle.ramp(t)
                }
                color.setFill()
                path.fill()
                if weekday == peakWeekday && hour == peakHour {
                    TopographyStyle.amber.setStroke()
                    path.lineWidth = 1.2
                    path.stroke()
                }
            }
        }

        let hourFont = InsightType.system(7.5, .regular)
        let hourTicks: [(Int, String)] = [(0, "00"), (6, "06"), (12, "12"), (18, "18")]
        for (hour, label) in hourTicks {
            let y = gridRect.minY + (CGFloat(hour) + 0.5) * cellH - 4.5
            drawTopoTextRightAligned(
                label,
                rightX: gridRect.minX - 5,
                y: y,
                font: hourFont,
                color: TopographyStyle.tertiary
            )
        }

        for weekday in 0..<7 {
            let highlighted = weekday == peakWeekday
            let centerX = gridRect.minX + (CGFloat(weekday) + 0.5) * cellW
            drawTopoTextCentered(
                topographyWeekdayShort[weekday],
                centerX: centerX,
                y: gridRect.maxY + 5,
                font: InsightType.system(8.5, highlighted ? .semibold : .medium),
                color: highlighted ? TopographyStyle.amber : TopographyStyle.tertiary
            )
        }

        let callout = NSMutableAttributedString(
            string: "Peak weekday · ",
            attributes: topoTextAttributes(InsightType.system(10, .medium), TopographyStyle.secondary)
        )
        callout.append(NSAttributedString(
            string: topographyWeekdays[peakWeekday],
            attributes: topoTextAttributes(InsightType.system(10, .semibold), TopographyStyle.amber)
        ))
        let calloutSize = callout.size()
        callout.draw(at: NSPoint(x: rect.midX - calloutSize.width / 2, y: rect.maxY - 15))
    }

    private func closedSmoothPath(points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        let count = points.count
        guard count >= 3 else {
            if let first = points.first {
                path.move(to: first)
                for point in points.dropFirst() { path.line(to: point) }
                path.close()
            }
            return path
        }
        for index in 0..<count {
            let p0 = points[(index - 1 + count) % count]
            let p1 = points[index]
            let p2 = points[(index + 1) % count]
            let p3 = points[(index + 2) % count]
            let c1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6,
                y: p1.y + (p2.y - p0.y) / 6
            )
            let c2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6,
                y: p2.y - (p3.y - p1.y) / 6
            )
            if index == 0 {
                path.move(to: p1)
            }
            path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
        }
        path.close()
        return path
    }
}

// MARK: - Weekly Rhythm card

final class WeeklyRhythmCardView: NSView {
    private let eyebrowLabel = NSTextField(labelWithString: "WEEKLY LISTENING RHYTHM")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let plotView = WeeklyRhythmPlotView()
    private var archive: TopographyArchive?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 320)
    }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        layer?.borderWidth = 1
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        eyebrowLabel.font = InsightType.system(10.5, .semibold)
        eyebrowLabel.textColor = TopographyStyle.secondary
        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.maximumNumberOfLines = 1
        eyebrowLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        eyebrowLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false
        eyebrowLabel.setAccessibilityLabel("Weekly listening rhythm")

        summaryLabel.font = InsightType.digits(11, .medium)
        summaryLabel.textColor = TopographyStyle.secondary
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.init(500), for: .horizontal)
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        spacer.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [eyebrowLabel, spacer, summaryLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        plotView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(plotView)

        let preferredPlotHeight = plotView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        preferredPlotHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            plotView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            plotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            plotView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            plotView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            preferredPlotHeight
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Weekly listening rhythm")
        refreshAppearance()
    }

    func configure(archive: TopographyArchive?) {
        self.archive = archive
        let usable = archive != nil
            && (archive?.totalMs ?? 0) > 0
            && (archive?.hasUsableShape ?? false)

        if usable, let archive {
            let hour = min(max(archive.peaks.peakHour, 0), 23)
            let weekday = min(max(archive.peaks.peakWeekday, 0), 6)
            let hourText = topographyClockHour(hour)
            let weekdayText = topographyWeekdays[weekday]
            summaryLabel.stringValue = "\(hourText) · \(weekdayText)"
            plotView.update(
                byHour: archive.byHour,
                byWeekdayHour: archive.byWeekdayHour,
                peakHour: hour,
                peakWeekday: weekday,
                hasData: true
            )
            setAccessibilityLabel("Weekly listening rhythm. Peak hour \(hourText), peak weekday \(weekdayText).")
        } else {
            summaryLabel.stringValue = "No rhythm data"
            plotView.update(
                byHour: [],
                byWeekdayHour: [],
                peakHour: 0,
                peakWeekday: 0,
                hasData: false
            )
            setAccessibilityLabel("Weekly listening rhythm. No rhythm data available.")
        }
    }

    func refreshAppearance() {
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        eyebrowLabel.textColor = TopographyStyle.secondary
        summaryLabel.textColor = TopographyStyle.secondary
        plotView.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }
}

// MARK: - Environment card

private struct TopographyEnvironmentSegment {
    let color: NSColor
    let share: Double
}

private final class TopographyEnvironmentDonutView: NSView {
    var segments: [TopographyEnvironmentSegment] = [] {
        didSet { needsDisplay = true }
    }
    var centerValue: String = "" {
        didSet { needsDisplay = true }
    }
    var centerCaption: String = "listening" {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Listening environment share ring")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let thickness = max(10, min(16, min(bounds.width, bounds.height) * 0.105))
        let radius = max(8, min(bounds.width, bounds.height) / 2 - thickness / 2 - 3)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        let track = NSBezierPath(ovalIn: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
        TopographyStyle.track.withAlphaComponent(0.9).setStroke()
        track.lineWidth = thickness
        track.stroke()

        let totalShare = segments.reduce(0.0) { $0 + max(0, $1.share) }
        if totalShare > 0 {
            let segmentCount = segments.filter { $0.share > 0 }.count
            let gapAngle: CGFloat = segmentCount > 1 ? 0.035 : 0
            let usableAngle = CGFloat.pi * 2 - gapAngle * CGFloat(segmentCount)
            var cursor: CGFloat = -CGFloat.pi / 2
            for segment in segments where segment.share > 0 {
                let sweep = usableAngle * CGFloat(segment.share / totalShare)
                let delta = max(0.002, sweep - gapAngle)
                let steps = max(3, Int(delta * 36))
                let path = NSBezierPath()
                for step in 0...steps {
                    let angle = cursor + delta * CGFloat(step) / CGFloat(steps)
                    let point = CGPoint(
                        x: center.x + cos(angle) * radius,
                        y: center.y + sin(angle) * radius
                    )
                    if step == 0 {
                        path.move(to: point)
                    } else {
                        path.line(to: point)
                    }
                }
                segment.color.setStroke()
                path.lineWidth = thickness
                path.lineCapStyle = .butt
                path.stroke()
                cursor += sweep
            }
        }

        let valueFont = InsightType.digits(14, .semibold)
        let captionFont = InsightType.system(9.5, .medium)
        let valueAttrs = topoTextAttributes(valueFont, TopographyStyle.ink, alignment: .center)
        let captionAttrs = topoTextAttributes(captionFont, TopographyStyle.tertiary, alignment: .center)
        let valueSize = (centerValue as NSString).size(withAttributes: valueAttrs)
        let captionSize = (centerCaption as NSString).size(withAttributes: captionAttrs)
        (centerValue as NSString).draw(
            at: NSPoint(x: center.x - valueSize.width / 2, y: center.y - valueSize.height / 2 - 3),
            withAttributes: valueAttrs
        )
        (centerCaption as NSString).draw(
            at: NSPoint(x: center.x - captionSize.width / 2, y: center.y + valueSize.height / 2 - 4),
            withAttributes: captionAttrs
        )
    }
}

private final class TopographyEnvironmentLegendRowView: NSView {
    init(label: String, percentText: String, color: NSColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = color.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: label)
        nameLabel.font = InsightType.system(12, .regular)
        nameLabel.textColor = TopographyStyle.secondary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setAccessibilityElement(false)

        let percentLabel = NSTextField(labelWithString: percentText)
        percentLabel.font = InsightType.digits(12, .medium)
        percentLabel.textColor = TopographyStyle.ink
        percentLabel.alignment = .right
        percentLabel.lineBreakMode = .byClipping
        percentLabel.maximumNumberOfLines = 1
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.setAccessibilityElement(false)

        addSubview(dot)
        addSubview(nameLabel)
        addSubview(percentLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: percentLabel.leadingAnchor, constant: -8),

            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(label), \(percentText)")
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class ListeningEnvironmentCardView: NSView {
    private let eyebrowLabel = NSTextField(labelWithString: "LISTENING ENVIRONMENT")
    private let subtitleLabel = NSTextField(labelWithString: "Share of listening time")
    private let donutView = TopographyEnvironmentDonutView()
    private let legendStack = NSStackView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private var archive: TopographyArchive?
    private var legendRows: [NSView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 240)
    }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        layer?.borderWidth = 1
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        eyebrowLabel.font = InsightType.system(10.5, .semibold)
        eyebrowLabel.textColor = TopographyStyle.secondary
        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.maximumNumberOfLines = 1
        eyebrowLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        eyebrowLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false
        eyebrowLabel.setAccessibilityLabel("Listening environment")

        subtitleLabel.font = InsightType.system(10.5, .regular)
        subtitleLabel.textColor = TopographyStyle.tertiary
        subtitleLabel.alignment = .right
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        spacer.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [eyebrowLabel, spacer, subtitleLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        donutView.translatesAutoresizingMaskIntoConstraints = false

        legendStack.orientation = .vertical
        legendStack.alignment = .leading
        legendStack.spacing = 4
        legendStack.distribution = .fill
        legendStack.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = InsightType.system(11.5, .regular)
        emptyLabel.textColor = TopographyStyle.tertiary
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true

        addSubview(header)
        addSubview(donutView)
        addSubview(legendStack)
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            donutView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            donutView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            donutView.widthAnchor.constraint(equalToConstant: 136),
            donutView.heightAnchor.constraint(equalToConstant: 136),
            donutView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -14),

            legendStack.leadingAnchor.constraint(equalTo: donutView.trailingAnchor, constant: 20),
            legendStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            legendStack.centerYAnchor.constraint(equalTo: donutView.centerYAnchor),
            legendStack.topAnchor.constraint(greaterThanOrEqualTo: header.bottomAnchor, constant: 12),
            legendStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),

            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 10)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening environment")
        refreshAppearance()
    }

    func configure(archive: TopographyArchive?) {
        self.archive = archive
        let usable = archive != nil
            && (archive?.totalMs ?? 0) > 0
            && !(archive?.environment.isEmpty ?? true)

        for row in legendRows {
            legendStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        legendRows = []

        guard usable, let archive else {
            donutView.segments = []
            donutView.centerValue = ""
            donutView.isHidden = true
            legendStack.isHidden = true
            emptyLabel.stringValue = "No listening environment data yet.\nRun the local topography analysis to write topography.json beside dashboard.json."
            emptyLabel.isHidden = false
            setAccessibilityLabel("Listening environment. No environment data available.")
            return
        }

        let totalMs = max(Int64(1), archive.totalMs)
        var segments: [TopographyEnvironmentSegment] = []
        var spokenParts: [String] = []
        for (index, item) in archive.environment.enumerated() {
            var share = item.share
            if !(share > 0) {
                share = Double(item.ms) / Double(totalMs)
            }
            guard share > 0 else { continue }
            share = min(max(share, 0), 1)
            let color = TopographyStyle.environmentColor(index: index, label: item.label)
            segments.append(TopographyEnvironmentSegment(color: color, share: share))
            let percentText = String(format: "%.1f%%", share * 100)
            let row = TopographyEnvironmentLegendRowView(label: item.label, percentText: percentText, color: color)
            legendStack.addArrangedSubview(row)
            legendRows.append(row)
            spokenParts.append("\(item.label) \(percentText)")
        }

        guard !segments.isEmpty else {
            donutView.segments = []
            donutView.isHidden = true
            legendStack.isHidden = true
            emptyLabel.stringValue = "No listening environment data yet.\nRun the local topography analysis to write topography.json beside dashboard.json."
            emptyLabel.isHidden = false
            setAccessibilityLabel("Listening environment. No environment data available.")
            return
        }

        donutView.segments = segments
        donutView.centerValue = FormatSupport.formatDuration(milliseconds: archive.totalMs)
        donutView.centerCaption = "listening"
        donutView.isHidden = false
        legendStack.isHidden = false
        emptyLabel.isHidden = true
        setAccessibilityLabel("Listening environment. \(spokenParts.joined(separator: ", ")).")
    }

    func refreshAppearance() {
        setLayerBackground(TopographyStyle.surface)
        setLayerBorder(TopographyStyle.border)
        eyebrowLabel.textColor = TopographyStyle.secondary
        subtitleLabel.textColor = TopographyStyle.tertiary
        emptyLabel.textColor = TopographyStyle.tertiary
        donutView.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }
}
