import AppKit
import Charts
@preconcurrency import Metal
import SwiftUI

// MARK: - Archive (analysis/topography.py, schemaVersion 1)

struct TopographyYearSlice: Codable, Sendable, Equatable {
    let monthHour: [[Int64]]
    let totalMs: Int64
    let weekdayHour: [[Int64]]?
    let monthWeekdayHour: [[[Int64]]]?

    init(
        monthHour: [[Int64]],
        totalMs: Int64,
        weekdayHour: [[Int64]]? = nil,
        monthWeekdayHour: [[[Int64]]]? = nil
    ) {
        self.monthHour = monthHour
        self.totalMs = totalMs
        self.weekdayHour = weekdayHour
        self.monthWeekdayHour = monthWeekdayHour
    }

    var usableWeekdayHour: [[Int64]]? {
        guard let weekdayHour, weekdayHour.count == 7,
              weekdayHour.allSatisfy({ $0.count == 24 }) else { return nil }
        return weekdayHour
    }

    var usableMonthWeekdayHour: [[[Int64]]]? {
        guard let monthWeekdayHour, monthWeekdayHour.count == 12,
              monthWeekdayHour.allSatisfy({ month in
                  month.count == 7 && month.allSatisfy { $0.count == 24 }
              }) else { return nil }
        return monthWeekdayHour
    }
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

    func weekdayHourGrid(for period: ListeningPeriod) -> [[Int64]]? {
        let start = CivilDate.fromDayNumber(period.days.lowerBound)
        let end = CivilDate.fromDayNumber(period.days.upperBound)
        guard let through = throughDate.flatMap(CivilDate.parseISO),
              through.dayNumber >= period.days.upperBound else { return nil }
        switch period.kind {
        case .year:
            guard start.year == period.startYear, end.year == period.startYear else { return nil }
            return byYear[String(period.startYear)]?.usableWeekdayHour
        case .month:
            guard start.year == period.startYear, start.month == period.startMonth,
                  end.year == period.startYear, end.month == period.startMonth else { return nil }
            return byYear[String(period.startYear)]?.usableMonthWeekdayHour?[period.startMonth - 1]
        case .era:
            return nil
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
    static let surface = Theme.surface, surfaceSubtle = Theme.surfaceSubtle, track = NSColor(hex: 0x262630)
    static let border = Theme.borderSubtle, borderStrong = Theme.border, hairline = Theme.hairline
    static let ink = Theme.textPrimary, secondary = Theme.textSecondary, tertiary = Theme.textTertiary
    static let iris = Theme.raspberry, irisSoft = Theme.raspberrySoft, irisDeep = Theme.raspberryDeep
    static let irisTint = Theme.raspberryTint, irisBorder = Theme.raspberryBorder
    static let amber = NSColor(hex: 0xF0B37A), amberDeep = NSColor(hex: 0xD9AE5C), amberTint = NSColor(hex: 0x3A2C1E)

    static let rampStops: [(CGFloat, NSColor)] = [
        (0.00, NSColor(hex: 0x1B1830)), (0.28, NSColor(hex: 0x342A72)), (0.55, NSColor(hex: 0x6C52E8)),
        (0.78, NSColor(hex: 0x9A8BF7)), (1.00, NSColor(hex: 0xF0B37A))
    ]

    static let environmentPalette: [NSColor] = [
        NSColor(hex: 0x8B7BF5), NSColor(hex: 0x6C8FE8), NSColor(hex: 0x4FB3AE), NSColor(hex: 0xE08A70),
        NSColor(hex: 0xB27BC8), NSColor(hex: 0xD9AE5C), NSColor(hex: 0x62B37F)
    ]

    static func ramp(_ t: CGFloat, alpha: CGFloat = 1) -> NSColor {
        let clamped = max(0, min(1, t))
        var lower = rampStops[0], upper = rampStops[rampStops.count - 1]
        for index in 0..<(rampStops.count - 1) {
            let a = rampStops[index], b = rampStops[index + 1]
            if clamped >= a.0 && clamped <= b.0 { lower = a; upper = b; break }
        }
        let local = (clamped - lower.0) / max(0.0001, upper.0 - lower.0)
        return interpolate(lower.1, upper.1, local).withAlphaComponent(alpha)
    }

    static func environmentColor(index: Int, label: String) -> NSColor {
        if label == "Other" { return Theme.otherGenreColor }
        if label == "Unknown" { return Theme.unknownGenreColor }
        return environmentPalette[index % environmentPalette.count]
    }

    private static func interpolate(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a, cb = b.usingColorSpace(.sRGB) ?? b
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        ca.getRed(&ar, green: &ag, blue: &ab, alpha: &aa); cb.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let k = max(0, min(1, t))
        return NSColor(srgbRed: ar + (br - ar) * k, green: ag + (bg - ag) * k, blue: ab + (bb - ab) * k, alpha: aa + (ba - aa) * k)
    }
}

private let topographyMonths = CivilDate.monthNames
private let topographyWeekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
private let topographyWeekdayShort = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

private func topographyClockHour(_ hour: Int) -> String {
    let h = ((hour % 24) + 24) % 24
    switch h {
    case 0: return "12 AM"; case 12: return "12 PM"; case 1...11: return "\(h) AM"; default: return "\(h - 12) PM"
    }
}

private func topographyGridPeak(in grid: [[Int64]]) -> (month: Int, hour: Int, ms: Int64) {
    var best: (month: Int, hour: Int, ms: Int64) = (0, 0, 0)
    for (month, row) in grid.enumerated() {
        for (hour, value) in row.enumerated() where value > best.ms { best = (month, hour, value) }
    }
    return best
}

private func topoTextAttributes(_ font: NSFont, _ color: NSColor, alignment: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment; style.lineBreakMode = .byTruncatingTail
    return [.font: font, .foregroundColor: color, .paragraphStyle: style]
}

private func drawTopoText(_ text: String, at point: NSPoint, font: NSFont, color: NSColor) {
    (text as NSString).draw(at: point, withAttributes: topoTextAttributes(font, color))
}

private func drawTopoTextRightAligned(_ text: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
    let attrs = topoTextAttributes(font, color), size = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(at: NSPoint(x: rightX - size.width, y: y), withAttributes: attrs)
}

private func drawTopoTextCentered(_ text: String, centerX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
    let attrs = topoTextAttributes(font, color), size = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(at: NSPoint(x: centerX - size.width / 2, y: y), withAttributes: attrs)
}

private func drawTopographyCalloutPin(at point: CGPoint, label: String, in bounds: CGRect) {
    let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3))
    TopographyStyle.amber.withAlphaComponent(0.45).setStroke(); ring.lineWidth = 1.5; ring.stroke()
    TopographyStyle.amber.setFill(); NSBezierPath(ovalIn: dot).fill()

    let font = InsightType.system(9.5, .semibold), attrs = topoTextAttributes(font, TopographyStyle.amber)
    let textSize = (label as NSString).size(withAttributes: attrs), pillW = textSize.width + 24, pillH: CGFloat = 20
    var x = point.x + 11
    if x + pillW > bounds.maxX - 6 { x = point.x - 11 - pillW }
    x = min(max(x, bounds.minX + 6), max(bounds.minX + 6, bounds.maxX - pillW - 6))
    var y = point.y - pillH - 8
    if y < bounds.minY + 4 { y = point.y + 11 }
    y = min(max(y, bounds.minY + 4), max(bounds.minY + 4, bounds.maxY - pillH - 4))

    let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
    let pill = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
    TopographyStyle.surface.withAlphaComponent(0.94).setFill(); pill.fill()
    TopographyStyle.amber.withAlphaComponent(0.45).setStroke(); pill.lineWidth = 1; pill.stroke()
    TopographyStyle.amber.setFill()
    NSBezierPath(ovalIn: CGRect(x: pillRect.minX + 8, y: pillRect.midY - 2, width: 4, height: 4)).fill()
    drawTopoText(label, at: NSPoint(x: pillRect.minX + 15, y: pillRect.midY - textSize.height / 2), font: font, color: TopographyStyle.amber)
}

// MARK: - Topography render modes

enum TopographyRenderMode: Hashable {
    case surface3D
    case heatContours
}

// MARK: - Listening Topography plot

func topographyCellCenter(month: Int, hour: Int, in plot: CGRect) -> CGPoint {
    CGPoint(x: plot.minX + (CGFloat(hour) + 0.5) * plot.width / 24,
            y: plot.minY + (CGFloat(month) + 0.5) * plot.height / 12)
}

// One offscreen pass per selected grid. Resizing reuses the image, and the
// discrete grid remains available while rendering or on systems without Metal.
@MainActor
enum ListeningContours {
    static func render(_ grid: [[Int64]], completion: @escaping @MainActor @Sendable (CGImage?) -> Void) {
        guard grid.count == 12, grid.allSatisfy({ $0.count == 24 }),
              let engine = MetalChartEngine.shared, let pipeline = engine.contourPipeline,
              let command = engine.commandQueue.makeCommandBuffer() else { return completion(nil) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1440, height: 576, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let texture = engine.device.makeTexture(descriptor: descriptor) else { return completion(nil) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return completion(nil) }
        let values = grid.flatMap { $0 }
        let peak = Float(max(1, values.max() ?? 0))
        let samples = values.map { Float(max(0, $0)) / peak }
        let ramp = TopographyStyle.rampStops.map { Theme.simdColor($0.1, alpha: Float($0.0)) }
        encoder.setRenderPipelineState(pipeline)
        samples.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        ramp.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.addCompletedHandler { buffer in
            let image = buffer.status == .completed ? MetalCaptureHelper.cgImage(from: texture) : nil
            Task { @MainActor in completion(image) }
        }
        command.commit()
    }
}

@MainActor
private final class TopographyPlotView: NSView {
    private var contours: NSImage?
    private var requestedGrid: [[Int64]]?
    var monthHour: [[Int64]] = []
    var peakMonth = 0, peakHour = 0
    var mode: TopographyRenderMode = .heatContours
    var hasData = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); wantsLayer = true
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Listening topography chart")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(monthHour: [[Int64]], peakMonth: Int, peakHour: Int, hasData: Bool) {
        self.monthHour = monthHour
        self.peakMonth = monthHour.isEmpty ? 0 : min(max(peakMonth, 0), monthHour.count - 1)
        self.peakHour = monthHour.isEmpty ? 0 : min(max(peakHour, 0), max(0, (monthHour.first?.count ?? 1) - 1))
        self.hasData = hasData; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasData, monthHour.count == 12, monthHour.allSatisfy({ $0.count == 24 }), bounds.width > 40, bounds.height > 40 else { return }
        switch mode {
        case .heatContours: drawHeatContours()
        case .surface3D: drawSurface()
        }
    }

    private func drawHeatContours() {
        let left: CGFloat = 38, right: CGFloat = 12, top: CGFloat = 10, bottom: CGFloat = 24
        let plot = CGRect(x: left, y: top, width: max(1, bounds.width - left - right), height: max(1, bounds.height - top - bottom))
        let peakValue = max(Int64(1), monthHour.flatMap { $0 }.max() ?? 0)
        let cellW = plot.width / 24, cellH = plot.height / 12
        let gap = max(1, min(cellW, cellH) * 0.10), radius = min(cellW, cellH) * 0.22

        if requestedGrid != monthHour {
            contours = nil
            requestedGrid = monthHour
            ListeningContours.render(monthHour) { [weak self, grid = monthHour] image in
                guard let self, requestedGrid == grid, let image else { return }
                contours = NSImage(cgImage: image, size: .zero)
                needsDisplay = true
            }
        }
        contours?.draw(in: plot, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        for month in 0..<12 {
            let highlighted = month == peakMonth
            drawTopoTextRightAligned(
                topographyMonths[month], rightX: plot.minX - 8,
                y: plot.minY + CGFloat(month) * cellH + cellH / 2 - 5.5,
                font: InsightType.system(9.5, highlighted ? .semibold : .regular),
                color: highlighted ? TopographyStyle.amber : TopographyStyle.tertiary
            )
            guard contours == nil else { continue }
            for hour in 0..<24 {
                let value = monthHour[month][hour]
                let rect = CGRect(
                    x: plot.minX + CGFloat(hour) * cellW + gap / 2, y: plot.minY + CGFloat(month) * cellH + gap / 2,
                    width: max(1, cellW - gap), height: max(1, cellH - gap)
                )
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                let color = value <= 0 ? TopographyStyle.track.withAlphaComponent(0.70)
                    : TopographyStyle.ramp(CGFloat(sqrt(Double(value) / Double(peakValue))))
                color.setFill(); path.fill()
                if month == peakMonth && hour == peakHour { TopographyStyle.amber.setStroke(); path.lineWidth = 1.4; path.stroke() }
            }
        }

        let baseline = NSBezierPath()
        baseline.move(to: CGPoint(x: plot.minX, y: plot.maxY + 0.5)); baseline.line(to: CGPoint(x: plot.maxX, y: plot.maxY + 0.5))
        TopographyStyle.hairline.setStroke(); baseline.lineWidth = 1; baseline.stroke()

        let axisFont = InsightType.system(9, .regular)
        for (hour, label) in [(0, "00:00"), (6, "06:00"), (12, "12:00"), (18, "18:00"), (24, "24:00")] {
            let attrs = topoTextAttributes(axisFont, TopographyStyle.tertiary), size = (label as NSString).size(withAttributes: attrs)
            let x = plot.minX + plot.width * CGFloat(hour) / 24
            var drawX = x - size.width / 2
            if hour == 0 { drawX = plot.minX }
            if hour == 24 { drawX = plot.maxX - size.width }
            (label as NSString).draw(at: NSPoint(x: drawX, y: plot.maxY + 6), withAttributes: attrs)
        }

        let peakCenter = topographyCellCenter(month: peakMonth, hour: peakHour, in: plot)
        drawTopographyCalloutPin(at: peakCenter, label: "Peak · \(topographyMonths[min(max(peakMonth, 0), 11)]) · \(topographyClockHour(peakHour))", in: bounds)
    }

    private func drawSurface() {
        let peakValue = max(Double(1), Double(monthHour.flatMap { $0 }.max() ?? 0))
        let plot = CGRect(x: 36, y: 12, width: max(1, bounds.width - 36 - 14), height: max(1, bounds.height - 12 - 26))

        func normalized(_ month: Int, _ hour: Int) -> CGFloat {
            let value = Double(monthHour[month][hour])
            return value > 0 ? CGFloat(sqrt(value / peakValue)) : 0
        }
        func rawPoint(_ month: Int, _ hour: Int, _ height: CGFloat) -> CGPoint {
            let u = CGFloat(hour) / 23.0, v = CGFloat(month) / 11.0
            return CGPoint(x: u + v * 0.22, y: v * 0.72 - u * 0.18 - height * 0.52)
        }

        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for month in 0..<12 {
            for hour in 0..<24 {
                let h = normalized(month, hour)
                for point in [rawPoint(month, hour, h), rawPoint(month, hour, 0)] {
                    minX = min(minX, point.x); maxX = max(maxX, point.x); minY = min(minY, point.y); maxY = max(maxY, point.y)
                }
            }
        }
        let rawW = max(0.001, maxX - minX), rawH = max(0.001, maxY - minY)
        let scale = min(plot.width / rawW, plot.height / rawH)
        let offsetX = plot.minX + (plot.width - rawW * scale) / 2, offsetY = plot.minY + (plot.height - rawH * scale) / 2

        func project(_ raw: CGPoint) -> CGPoint {
            CGPoint(x: offsetX + (raw.x - minX) * scale, y: offsetY + (raw.y - minY) * scale)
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
            let path = NSBezierPath(); path.move(to: vertices[month][0])
            for hour in 1..<24 { path.line(to: vertices[month][hour]) }
            let rowMax = Double(monthHour[month].max() ?? 0), t = rowMax > 0 ? CGFloat(sqrt(rowMax / peakValue)) : 0
            TopographyStyle.ramp(max(0.26, t), alpha: 0.92).setStroke()
            path.lineWidth = month == peakMonth ? 1.7 : 1.1; path.stroke()
        }

        strokeRidge(11)
        for month in stride(from: 10, through: 0, by: -1) {
            let frontWeight = 1 - CGFloat(month) / 11
            for hour in 0..<23 {
                let quad = NSBezierPath()
                quad.move(to: vertices[month][hour]); quad.line(to: vertices[month][hour + 1])
                quad.line(to: vertices[month + 1][hour + 1]); quad.line(to: vertices[month + 1][hour]); quad.close()
                let average = (
                    Double(monthHour[month][hour]) + Double(monthHour[month][hour + 1])
                        + Double(monthHour[month + 1][hour]) + Double(monthHour[month + 1][hour + 1])
                ) / 4
                let t = average > 0 ? CGFloat(sqrt(average / peakValue)) : 0
                TopographyStyle.ramp(max(0.04, t)).withAlphaComponent(0.78 + 0.18 * frontWeight).setFill(); quad.fill()
                let rib = NSBezierPath(); rib.move(to: vertices[month][hour]); rib.line(to: vertices[month + 1][hour])
                TopographyStyle.irisDeep.withAlphaComponent(0.14).setStroke(); rib.lineWidth = 0.6; rib.stroke()
            }
            strokeRidge(month)
        }

        let monthFont = InsightType.system(7.5, .medium)
        for month in stride(from: 0, through: 10, by: 2) {
            let base = baseVertices[month][0], y = min(max(base.y - 4.5, 2), bounds.height - 11)
            drawTopoTextRightAligned(topographyMonths[month], rightX: plot.minX - 5, y: y, font: monthFont, color: TopographyStyle.tertiary)
        }

        let hourFont = InsightType.system(7.5, .regular)
        for (hour, label) in [(0, "00"), (6, "06"), (12, "12"), (18, "18"), (23, "24")] {
            let base = baseVertices[0][hour], attrs = topoTextAttributes(hourFont, TopographyStyle.tertiary)
            let size = (label as NSString).size(withAttributes: attrs)
            let x = min(max(base.x - size.width / 2, 2), bounds.width - size.width - 2)
            let y = min(base.y + 5, bounds.height - size.height - 1)
            (label as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }

        let clampedMonth = min(max(peakMonth, 0), 11), clampedHour = min(max(peakHour, 0), 23)
        drawTopographyCalloutPin(at: vertices[clampedMonth][clampedHour], label: "Peak · \(topographyMonths[clampedMonth]) · \(topographyClockHour(clampedHour))", in: bounds)
    }
}

// MARK: - Weekly rhythm plot

@MainActor
private final class WeeklyRhythmPlotView: NSView {
    var byHour: [Int64] = [], byWeekdayHour: [[Int64]] = []
    var peakHour = 0, peakWeekday = 0
    var hasData = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); wantsLayer = true
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Weekly listening rhythm chart")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(byHour: [Int64], byWeekdayHour: [[Int64]], peakHour: Int, peakWeekday: Int, hasData: Bool) {
        self.byHour = byHour; self.byWeekdayHour = byWeekdayHour
        self.peakHour = min(max(peakHour, 0), 23); self.peakWeekday = min(max(peakWeekday, 0), 6)
        self.hasData = hasData; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hasData, byHour.count == 24, byWeekdayHour.count == 7, byWeekdayHour.allSatisfy({ $0.count == 24 }), bounds.width > 120, bounds.height > 80 else { return }
        let gap: CGFloat = 18, leftWidth = max(132, floor((bounds.width - gap) * 0.44))
        let leftRect = CGRect(x: 0, y: 0, width: leftWidth, height: bounds.height)
        let rightRect = CGRect(x: leftRect.maxX + gap, y: 0, width: max(1, bounds.width - leftRect.maxX - gap), height: bounds.height)
        drawClockPulse(in: leftRect); drawWeekdayHeatmap(in: rightRect)
    }

    private func drawClockPulse(in rect: CGRect) {
        drawTopoText("24-HOUR LISTENING PULSE", at: NSPoint(x: rect.minX, y: 0), font: InsightType.system(9.5, .semibold), color: TopographyStyle.tertiary)

        let area = CGRect(x: rect.minX, y: 18, width: rect.width, height: max(1, rect.height - 18 - 22))
        let center = CGPoint(x: area.midX, y: area.midY)
        let baseRadius = max(24, min(area.width, area.height) / 2 - 18)
        let maxValue = max(Double(1), Double(byHour.max() ?? 0))

        // Outer guide ring, inner ring and 24 radial ticks.
        let ring = NSBezierPath(ovalIn: CGRect(x: center.x - baseRadius, y: center.y - baseRadius, width: baseRadius * 2, height: baseRadius * 2))
        TopographyStyle.hairline.setStroke(); ring.lineWidth = 1; ring.stroke()
        let innerRadius = baseRadius * 0.24
        let innerRing = NSBezierPath(ovalIn: CGRect(x: center.x - innerRadius, y: center.y - innerRadius, width: innerRadius * 2, height: innerRadius * 2))
        TopographyStyle.hairline.withAlphaComponent(0.7).setStroke(); innerRing.lineWidth = 0.75; innerRing.stroke()

        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let dir = CGPoint(x: cos(angle), y: sin(angle)), tickStart = baseRadius - (hour % 6 == 0 ? 5 : 2.5)
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: center.x + dir.x * tickStart, y: center.y + dir.y * tickStart))
            tick.line(to: CGPoint(x: center.x + dir.x * (baseRadius + 1), y: center.y + dir.y * (baseRadius + 1)))
            TopographyStyle.borderStrong.withAlphaComponent(hour % 6 == 0 ? 0.9 : 0.45).setStroke()
            tick.lineWidth = hour % 6 == 0 ? 1.0 : 0.75; tick.stroke()
        }

        var points: [CGPoint] = []
        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let value = Double(byHour[hour]), normalized = value > 0 ? CGFloat(sqrt(value / maxValue)) : 0
            let radius = baseRadius * (0.26 + 0.74 * normalized)
            points.append(CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
        }

        let spline = closedSmoothPath(points: points)
        TopographyStyle.irisSoft.withAlphaComponent(0.24).setFill(); spline.fill()
        TopographyStyle.irisDeep.withAlphaComponent(0.92).setStroke()
        spline.lineWidth = 1.6; spline.lineJoinStyle = .round; spline.stroke()

        for (index, point) in points.enumerated() {
            let dotRadius: CGFloat = index == peakHour ? 3.4 : 1.5
            let dot = NSBezierPath(ovalIn: CGRect(x: point.x - dotRadius, y: point.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
            (index == peakHour ? TopographyStyle.amber : TopographyStyle.irisDeep.withAlphaComponent(0.8)).setFill(); dot.fill()
        }

        let labelRadius = baseRadius + 12, labelFont = InsightType.system(7.5, .medium)
        for hour in 0..<24 {
            let angle = -CGFloat.pi / 2 + CGFloat(hour) / 24 * 2 * .pi
            let label = String(format: "%02d", hour)
            let attrs = topoTextAttributes(labelFont, hour == peakHour ? TopographyStyle.amber : TopographyStyle.tertiary)
            let size = (label as NSString).size(withAttributes: attrs)
            let x = center.x + cos(angle) * labelRadius - size.width / 2, y = center.y + sin(angle) * labelRadius - size.height / 2
            (label as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }

        let callout = NSMutableAttributedString(string: "Peak hour · ", attributes: topoTextAttributes(InsightType.system(10, .medium), TopographyStyle.secondary))
        callout.append(NSAttributedString(string: topographyClockHour(peakHour), attributes: topoTextAttributes(InsightType.system(10, .semibold), TopographyStyle.amber)))
        let calloutSize = callout.size()
        callout.draw(at: NSPoint(x: rect.midX - calloutSize.width / 2, y: rect.maxY - 15))
    }

    private func drawWeekdayHeatmap(in rect: CGRect) {
        drawTopoText("WEEKLY PATTERN HEATMAP", at: NSPoint(x: rect.minX, y: 0), font: InsightType.system(9.5, .semibold), color: TopographyStyle.tertiary)

        let gridRect = CGRect(x: rect.minX + 20, y: 18, width: max(1, rect.width - 20), height: max(1, rect.height - 18 - 38))
        let maxValue = max(Double(1), Double(byWeekdayHour.flatMap { $0 }.max() ?? 0))
        let cellW = gridRect.width / 7, cellH = gridRect.height / 24
        let gap = max(0.8, min(cellW, cellH) * 0.16), radius = min(cellW, cellH) * 0.25

        for weekday in 0..<7 {
            for hour in 0..<24 {
                let value = byWeekdayHour[weekday][hour]
                let cell = CGRect(
                    x: gridRect.minX + CGFloat(weekday) * cellW + gap / 2, y: gridRect.minY + CGFloat(hour) * cellH + gap / 2,
                    width: max(0.8, cellW - gap), height: max(0.8, cellH - gap)
                )
                let path = NSBezierPath(roundedRect: cell, xRadius: radius, yRadius: radius)
                let color = value <= 0 ? TopographyStyle.track.withAlphaComponent(0.55)
                    : TopographyStyle.ramp(CGFloat(sqrt(Double(value) / maxValue)))
                color.setFill(); path.fill()
                if weekday == peakWeekday && hour == peakHour { TopographyStyle.amber.setStroke(); path.lineWidth = 1.2; path.stroke() }
            }
        }

        let hourFont = InsightType.system(7.5, .regular)
        for (hour, label) in [(0, "00"), (6, "06"), (12, "12"), (18, "18")] {
            let y = gridRect.minY + (CGFloat(hour) + 0.5) * cellH - 4.5
            drawTopoTextRightAligned(label, rightX: gridRect.minX - 5, y: y, font: hourFont, color: TopographyStyle.tertiary)
        }

        for weekday in 0..<7 {
            let highlighted = weekday == peakWeekday, centerX = gridRect.minX + (CGFloat(weekday) + 0.5) * cellW
            drawTopoTextCentered(
                topographyWeekdayShort[weekday], centerX: centerX, y: gridRect.maxY + 5,
                font: InsightType.system(8.5, highlighted ? .semibold : .medium),
                color: highlighted ? TopographyStyle.amber : TopographyStyle.tertiary
            )
        }

        let callout = NSMutableAttributedString(string: "Peak weekday · ", attributes: topoTextAttributes(InsightType.system(10, .medium), TopographyStyle.secondary))
        callout.append(NSAttributedString(string: topographyWeekdays[peakWeekday], attributes: topoTextAttributes(InsightType.system(10, .semibold), TopographyStyle.amber)))
        let calloutSize = callout.size()
        callout.draw(at: NSPoint(x: rect.midX - calloutSize.width / 2, y: rect.maxY - 15))
    }

    private func closedSmoothPath(points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath(), count = points.count
        guard count >= 3 else {
            if let first = points.first {
                path.move(to: first)
                for point in points.dropFirst() { path.line(to: point) }
                path.close()
            }
            return path
        }
        for index in 0..<count {
            let p0 = points[(index - 1 + count) % count], p1 = points[index]
            let p2 = points[(index + 1) % count], p3 = points[(index + 2) % count]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            if index == 0 { path.move(to: p1) }
            path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
        }
        path.close()
        return path
    }
}

// MARK: - SwiftUI stores & shared chrome

@MainActor
final class TopographyStore: ObservableObject {
    @Published var renderMode: TopographyRenderMode = .heatContours {
        didSet { if oldValue != renderMode { notifyAccessibility() } }
    }
    @Published var selectedYear: String? {
        didSet { guard oldValue != selectedYear else { return }; updateSelection(); notifyAccessibility() }
    }
    @Published private(set) var yearKeys: [String] = []
    @Published private(set) var usable = false
    @Published private(set) var grid: [[Int64]] = []
    @Published private(set) var peakMonth = 0
    @Published private(set) var peakHour = 0
    @Published private(set) var hasData = false
    private var archive: TopographyArchive?
    var onAccessibilityChange: ((String) -> Void)?

    func configure(_ archive: TopographyArchive?) {
        self.archive = archive
        yearKeys = archive.map { $0.byYear.keys.sorted() } ?? []
        if let selectedYear, !yearKeys.contains(selectedYear) { self.selectedYear = nil }
        usable = archive != nil && (archive?.totalMs ?? 0) > 0 && (archive?.hasUsableShape ?? false)
        updateSelection(); notifyAccessibility()
    }

    private func selectedGrid(from archive: TopographyArchive) -> [[Int64]] {
        if let selectedYear, let slice = archive.byYear[selectedYear], slice.monthHour.count == 12 { return slice.monthHour }
        return archive.byMonthHour
    }

    private func updateSelection() {
        guard usable, let archive else { grid = []; peakMonth = 0; peakHour = 0; hasData = false; return }
        let grid = selectedGrid(from: archive), peak = topographyGridPeak(in: grid)
        self.grid = grid; peakMonth = peak.month; peakHour = peak.hour; hasData = peak.ms > 0
    }

    private func notifyAccessibility() { onAccessibilityChange?(accessibilityDescription) }

    var accessibilityDescription: String {
        guard let archive, archive.totalMs > 0, archive.hasUsableShape else {
            return "Listening topography and seasonal rhythm. No topography data available."
        }
        let peak = topographyGridPeak(in: selectedGrid(from: archive)), scope = selectedYear ?? "All time"
        return "Listening topography and seasonal rhythm, \(scope). Peak \(topographyMonths[min(max(peak.month, 0), 11)]) at \(topographyClockHour(peak.hour))."
    }
}

@MainActor
final class WeeklyRhythmStore: ObservableObject {
    @Published private(set) var summary = ""
    @Published private(set) var byHour: [Int64] = []
    @Published private(set) var byWeekdayHour: [[Int64]] = []
    @Published private(set) var peakHour = 0
    @Published private(set) var peakWeekday = 0
    @Published private(set) var hasData = false
    var onAccessibilityChange: ((String) -> Void)?

    func configure(_ archive: TopographyArchive?) {
        let usable = archive != nil && (archive?.totalMs ?? 0) > 0 && (archive?.hasUsableShape ?? false)
        if usable, let archive {
            let hour = min(max(archive.peaks.peakHour, 0), 23), weekday = min(max(archive.peaks.peakWeekday, 0), 6)
            let hourText = topographyClockHour(hour), weekdayText = topographyWeekdays[weekday]
            summary = "\(hourText) · \(weekdayText)"
            byHour = archive.byHour; byWeekdayHour = archive.byWeekdayHour
            peakHour = hour; peakWeekday = weekday; hasData = true
            onAccessibilityChange?("Weekly listening rhythm. Peak hour \(hourText), peak weekday \(weekdayText).")
        } else {
            summary = "No rhythm data"; byHour = []; byWeekdayHour = []
            peakHour = 0; peakWeekday = 0; hasData = false
            onAccessibilityChange?("Weekly listening rhythm. No rhythm data available.")
        }
    }
}

struct TopographyEnvironmentSegment: Identifiable {
    let id: Int, label: String, color: NSColor, share: Double, percentText: String
}

@MainActor
final class EnvironmentStore: ObservableObject {
    @Published private(set) var segments: [TopographyEnvironmentSegment] = []
    @Published private(set) var centerValue = ""
    @Published private(set) var hasData = false
    var onAccessibilityChange: ((String) -> Void)?

    func configure(_ archive: TopographyArchive?) {
        let usable = archive != nil && (archive?.totalMs ?? 0) > 0 && !(archive?.environment.isEmpty ?? true)
        guard usable, let archive else {
            clear()
            onAccessibilityChange?("Listening environment. No environment data available.")
            return
        }
        let totalMs = max(Int64(1), archive.totalMs)
        var segments: [TopographyEnvironmentSegment] = []
        var spokenParts: [String] = []
        for (index, item) in archive.environment.enumerated() {
            var share = item.share
            if !(share > 0) { share = Double(item.ms) / Double(totalMs) }
            guard share > 0 else { continue }
            share = min(max(share, 0), 1)
            let color = TopographyStyle.environmentColor(index: index, label: item.label)
            let percentText = String(format: "%.1f%%", share * 100)
            segments.append(TopographyEnvironmentSegment(id: index, label: item.label, color: color, share: share, percentText: percentText))
            spokenParts.append("\(item.label) \(percentText)")
        }
        guard !segments.isEmpty else {
            clear()
            onAccessibilityChange?("Listening environment. No environment data available.")
            return
        }
        self.segments = segments
        centerValue = FormatSupport.formatDuration(milliseconds: archive.totalMs); hasData = true
        onAccessibilityChange?("Listening environment. \(spokenParts.joined(separator: ", ")).")
    }

    private func clear() { segments = []; centerValue = ""; hasData = false }
}

@MainActor
private struct TopographyCardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: Theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(nsColor: Theme.borderSubtle), lineWidth: 1))
    }
}

@MainActor
private struct TopographyEmptyState: View {
    let title: String, message: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(nsColor: TopographyStyle.secondary))
            Text(message).font(.system(size: 11.5)).foregroundStyle(Color(nsColor: TopographyStyle.tertiary))
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - SwiftUI plot representables

@MainActor
private struct TopographyPlotRepresentable: NSViewRepresentable {
    let grid: [[Int64]]
    let peakMonth: Int, peakHour: Int
    let hasData: Bool
    let mode: TopographyRenderMode
    let accessibilityLabel: String

    func makeNSView(context: Context) -> TopographyPlotView { let view = TopographyPlotView(); apply(to: view); return view }
    func updateNSView(_ nsView: TopographyPlotView, context: Context) { apply(to: nsView) }

    private func apply(to view: TopographyPlotView) {
        view.mode = mode
        view.update(monthHour: grid, peakMonth: peakMonth, peakHour: peakHour, hasData: hasData)
        view.setAccessibilityLabel(accessibilityLabel)
    }
}

@MainActor
private struct WeeklyRhythmPlotRepresentable: NSViewRepresentable {
    let byHour: [Int64]
    let byWeekdayHour: [[Int64]]
    let peakHour: Int, peakWeekday: Int
    let hasData: Bool

    func makeNSView(context: Context) -> WeeklyRhythmPlotView {
        let view = WeeklyRhythmPlotView()
        view.update(byHour: byHour, byWeekdayHour: byWeekdayHour, peakHour: peakHour, peakWeekday: peakWeekday, hasData: hasData)
        return view
    }

    func updateNSView(_ nsView: WeeklyRhythmPlotView, context: Context) {
        nsView.update(byHour: byHour, byWeekdayHour: byWeekdayHour, peakHour: peakHour, peakWeekday: peakWeekday, hasData: hasData)
    }
}

// MARK: - Listening Topography card (SwiftUI content)

@MainActor
private struct ListeningTopographyCard: View {
    @ObservedObject var store: TopographyStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Listening by month and hour")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(nsColor: TopographyStyle.ink))
                    .lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("Listening topography and seasonal rhythm")
                Spacer(minLength: 8)
                Picker("Render mode", selection: $store.renderMode) {
                    Text("Terrain").tag(TopographyRenderMode.surface3D)
                    Text("Contours").tag(TopographyRenderMode.heatContours)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .font(.system(size: 11, weight: .medium)).fixedSize()
                .disabled(!store.usable).accessibilityLabel("Topography render mode")
                if !store.yearKeys.isEmpty {
                    Picker("Year", selection: $store.selectedYear) {
                        Text("All Time").tag(String?.none)
                        ForEach(store.yearKeys, id: \.self) { key in Text(key).tag(Optional(key)) }
                    }
                    .pickerStyle(.menu).labelsHidden().controlSize(.small)
                    .font(.system(size: 11, weight: .medium)).fixedSize()
                    .disabled(!store.usable).accessibilityLabel("Topography year")
                }
            }
            if store.hasData {
                TopographyPlotRepresentable(
                    grid: store.grid, peakMonth: store.peakMonth, peakHour: store.peakHour,
                    hasData: store.hasData, mode: store.renderMode,
                    accessibilityLabel: store.accessibilityDescription
                )
                .frame(maxWidth: .infinity).frame(height: 316)
                if store.renderMode == .heatContours {
                    Text("Brighter areas mean more listening time. Contour lines mark 10% steps up to the selected peak.")
                        .font(.caption).foregroundStyle(Color(nsColor: TopographyStyle.secondary))
                }
            } else {
                TopographyEmptyState(
                    title: "No listening topography yet",
                    message: "Run the local topography analysis to write topography.json beside dashboard.json."
                )
                .frame(maxWidth: .infinity).frame(height: 316)
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, minHeight: 380, alignment: .topLeading)
        .modifier(TopographyCardChrome())
    }
}

// MARK: - Weekly Rhythm card (SwiftUI content)

@MainActor
private struct WeeklyRhythmCard: View {
    @ObservedObject var store: WeeklyRhythmStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Weekly rhythm")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(nsColor: TopographyStyle.ink))
                    .lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("Weekly listening rhythm")
                Spacer(minLength: 8)
                Text(store.summary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: TopographyStyle.secondary))
                    .lineLimit(1).truncationMode(.tail).layoutPriority(1)
            }
            if store.hasData {
                WeeklyRhythmPlotRepresentable(
                    byHour: store.byHour, byWeekdayHour: store.byWeekdayHour,
                    peakHour: store.peakHour, peakWeekday: store.peakWeekday, hasData: store.hasData
                )
                .frame(maxWidth: .infinity).frame(height: 266)
            } else {
                TopographyEmptyState(
                    title: "No listening rhythm yet",
                    message: "Run the local topography analysis to write topography.json beside dashboard.json."
                )
                .frame(maxWidth: .infinity).frame(height: 266)
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        .modifier(TopographyCardChrome())
    }
}

// MARK: - Environment card (SwiftUI content)

@MainActor
private struct EnvironmentDonutChart: View {
    let segments: [TopographyEnvironmentSegment], centerValue: String

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color(nsColor: TopographyStyle.track).opacity(0.9), lineWidth: 18).padding(10)
            Chart(segments) { segment in
                SectorMark(angle: .value("Share", segment.share), innerRadius: .ratio(0.66), angularInset: 1)
                    .foregroundStyle(Color(nsColor: segment.color))
            }
            .chartLegend(.hidden)
            VStack(spacing: 1) {
                Text(centerValue)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(nsColor: TopographyStyle.ink)).lineLimit(1).minimumScaleFactor(0.65)
                Text("listening").font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: TopographyStyle.tertiary)).lineLimit(1)
            }
            .frame(maxWidth: 76)
        }
        .frame(width: 136, height: 136)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening environment share ring")
    }
}

@MainActor
private struct ListeningEnvironmentCard: View {
    @ObservedObject var store: EnvironmentStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Listening environment")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(nsColor: TopographyStyle.ink))
                    .lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("Listening environment")
                Spacer(minLength: 8)
                Text("Share of listening time").font(.system(size: 10.5))
                    .foregroundStyle(Color(nsColor: TopographyStyle.tertiary)).lineLimit(1)
            }
            if store.hasData {
                HStack(alignment: .center, spacing: 20) {
                    EnvironmentDonutChart(segments: store.segments, centerValue: store.centerValue)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.segments) { segment in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color(nsColor: segment.color)).frame(width: 8, height: 8)
                                Text(segment.label).font(.system(size: 12))
                                    .foregroundStyle(Color(nsColor: TopographyStyle.secondary))
                                    .lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 8)
                                Text(segment.percentText)
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Color(nsColor: TopographyStyle.ink)).lineLimit(1)
                            }
                            .frame(height: 18)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(segment.label), \(segment.percentText)")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("No listening environment data yet.\nRun the local topography analysis to write topography.json beside dashboard.json.")
                    .font(.system(size: 11.5)).foregroundStyle(Color(nsColor: TopographyStyle.tertiary))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
        .modifier(TopographyCardChrome())
    }
}

// MARK: - NSHostingView card hosts

@MainActor
private func mountCard<Content: View>(_ hostingView: NSHostingView<Content>, in parent: NSView) {
    hostingView.sizingOptions = [.intrinsicContentSize]
    hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal); hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    hostingView.setContentHuggingPriority(.defaultHigh, for: .vertical); hostingView.setContentCompressionResistancePriority(.required, for: .vertical)
    hostingView.pin(to: parent)
}

@MainActor
final class ListeningTopographyView: NSView {
    private let store = TopographyStore()
    private let hostingView: NSHostingView<ListeningTopographyCard>

    override init(frame frameRect: NSRect) {
        hostingView = NSHostingView(rootView: ListeningTopographyCard(store: store)); super.init(frame: frameRect); setup()
    }

    required init?(coder: NSCoder) {
        hostingView = NSHostingView(rootView: ListeningTopographyCard(store: store)); super.init(coder: coder); setup()
    }

    private func setup() {
        wantsLayer = true
        store.onAccessibilityChange = { [weak self] label in self?.setAccessibilityLabel(label) }
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Listening topography and seasonal rhythm")
        mountCard(hostingView, in: self)
    }

    func configure(archive: TopographyArchive?) { store.configure(archive) }
    func refreshAppearance() { hostingView.needsDisplay = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); refreshAppearance()
    }
}

@MainActor
final class WeeklyRhythmCardView: NSView {
    private let store = WeeklyRhythmStore()
    private let hostingView: NSHostingView<WeeklyRhythmCard>

    override init(frame frameRect: NSRect) {
        hostingView = NSHostingView(rootView: WeeklyRhythmCard(store: store)); super.init(frame: frameRect); setup()
    }

    required init?(coder: NSCoder) {
        hostingView = NSHostingView(rootView: WeeklyRhythmCard(store: store)); super.init(coder: coder); setup()
    }

    private func setup() {
        wantsLayer = true
        store.onAccessibilityChange = { [weak self] label in self?.setAccessibilityLabel(label) }
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Weekly listening rhythm")
        mountCard(hostingView, in: self)
    }

    func configure(archive: TopographyArchive?) { store.configure(archive) }
    func refreshAppearance() { hostingView.needsDisplay = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); refreshAppearance()
    }
}

@MainActor
final class ListeningEnvironmentCardView: NSView {
    private let store = EnvironmentStore()
    private let hostingView: NSHostingView<ListeningEnvironmentCard>

    override init(frame frameRect: NSRect) {
        hostingView = NSHostingView(rootView: ListeningEnvironmentCard(store: store)); super.init(frame: frameRect); setup()
    }

    required init?(coder: NSCoder) {
        hostingView = NSHostingView(rootView: ListeningEnvironmentCard(store: store)); super.init(coder: coder); setup()
    }

    private func setup() {
        wantsLayer = true
        store.onAccessibilityChange = { [weak self] label in self?.setAccessibilityLabel(label) }
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Listening environment")
        mountCard(hostingView, in: self)
    }

    func configure(archive: TopographyArchive?) { store.configure(archive) }
    func refreshAppearance() { hostingView.needsDisplay = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); refreshAppearance()
    }
}
