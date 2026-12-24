import AppKit

// MARK: - Abstract vector artwork

enum ReplayArtworkMode {
    case orbit(centerTitle: String, dailyValues: [Int64], plays: Int, activeDays: Int, artistCount: Int, songCount: Int, albumCount: Int)
    case pulse(buckets: [ReplayBucket])
    case signal(insightCount: Int)
}

final class ReplayArtworkView: NSView {
    let mode: ReplayArtworkMode
    var showsGlass = true
    private(set) var progress: Double = 1

    init(mode: ReplayArtworkMode, showsGlass: Bool = true) {
        self.mode = mode
        self.showsGlass = showsGlass
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        switch mode {
        case .orbit:
            setAccessibilityLabel("Radial listening artwork built from daily listening time")
        case .pulse(let buckets):
            setAccessibilityLabel("Listening rhythm artwork across \(buckets.count) periods")
        case .signal(let count):
            setAccessibilityLabel("Concentric signal artwork for \(count) insights")
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - progress) > 0.0004 || (clamped == 1 && progress != 1) else { return }
        progress = clamped
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsGlass {
            ReplayGlass.draw(in: bounds, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                         xRadius: min(26, bounds.width * 0.07) - 1,
                         yRadius: min(26, bounds.width * 0.07) - 1).addClip()
        }
        defer { if showsGlass { NSGraphicsContext.restoreGraphicsState() } }
        switch mode {
        case .orbit(let centerTitle, let daily, let plays, let activeDays, let artistCount, let songCount, let albumCount):
            drawOrbit(centerTitle: centerTitle, daily: daily, plays: plays, activeDays: activeDays,
                      artistCount: artistCount, songCount: songCount, albumCount: albumCount)
        case .pulse(let buckets):
            drawPulse(buckets: buckets)
        case .signal(let count):
            drawSignal(count: count)
        }
    }

    private var eased: CGFloat {
        let t = CGFloat(min(1, max(0, progress)))
        return 1 - pow(1 - t, 3)
    }

    // MARK: Orbit

    private func drawOrbit(centerTitle: String, daily: [Int64], plays: Int, activeDays: Int,
                           artistCount: Int, songCount: Int, albumCount: Int) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, h = bounds.height
        let center = CGPoint(x: w / 2, y: h / 2 + 12)
        let shortest = min(w, h - 28)
        let base = max(56, min(shortest * 0.35, (shortest * 0.5 - 20) / 1.48))
        let innerR = base * 0.46
        let spokeMax = base * 0.72
        let ease = eased
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Warm core glow.
        if let glow = CGGradient(colorsSpace: colorSpace, colors: [
            ReplayPalette.violetBright.withAlphaComponent(0.34).cgColor,
            ReplayPalette.violet.withAlphaComponent(0.12).cgColor,
            ReplayPalette.violet.withAlphaComponent(0).cgColor
        ] as CFArray, locations: [0, 0.5, 1]) {
            ctx.saveGState()
            ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: base * 1.55, options: [])
            ctx.restoreGState()
        }

        // Tilted orbit ellipses with travelling planets.
        let orbitRadii: [CGFloat] = [base * 1.02, base * 1.24, base * 1.46]
        let orbitColors: [NSColor] = [ReplayPalette.violetBright, ReplayPalette.apricot, ReplayPalette.coral]
        let orbitRotations: [CGFloat] = [-0.32, 0.22, -0.12]
        for index in 0..<orbitRadii.count {
            let radius = orbitRadii[index]
            let rotation = orbitRotations[index]
            let squash: CGFloat = 0.56
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: rotation)
            ctx.scaleBy(x: 1, y: squash)
            let path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil)
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()
            // Planet on the orbit.
            let angle = CGFloat(index) * 2.15 + 0.9 - (1 - ease) * 0.7
            let px = cos(angle) * radius
            let py = sin(angle) * radius
            let planetR: CGFloat = index == 1 ? 5.5 : 4.2
            let color = orbitColors[index]
            ctx.setFillColor(color.withAlphaComponent(0.22).cgColor)
            ctx.fillEllipse(in: CGRect(x: px - planetR * 2.1, y: py - planetR * 2.1, width: planetR * 4.2, height: planetR * 4.2))
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: px - planetR, y: py - planetR, width: planetR * 2, height: planetR * 2))
            ctx.restoreGState()
        }

        // Dotted base ring.
        let ringPath = CGPath(ellipseIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2), transform: nil)
        ctx.saveGState()
        ctx.addPath(ringPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [1.5, 5])
        ctx.strokePath()
        ctx.restoreGState()

        // Radial spokes resampled from real daily listening values.
        let valueCount = daily.count
        let spokeCount = 68
        let maxValue = CGFloat(max(1, daily.max() ?? 0))
        let values: [CGFloat] = (0..<spokeCount).map { index in
            guard valueCount > 0 else { return 0 }
            let start = index * valueCount / spokeCount
            let end = max(start + 1, (index + 1) * valueCount / spokeCount)
            var sum: Int64 = 0
            var count = 0
            for i in start..<min(valueCount, end) { sum += max(0, daily[i]); count += 1 }
            return count > 0 ? CGFloat(sum) / CGFloat(count) / maxValue : 0
        }
        let lowColor = NSColor(hex: 0x6E52F2)
        let highColor = ReplayPalette.apricot
        let peakColor = ReplayPalette.coral
        for index in 0..<spokeCount {
            let raw = values[index]
            let t = raw > 0 ? sqrt(raw) : 0
            let angle = CGFloat(index) / CGFloat(spokeCount) * 2 * .pi - .pi / 2
            let length = (t > 0 ? (6 + t * spokeMax) * ease : 3 * ease)
            let r0 = innerR + 5
            let r1 = r0 + length
            let color: NSColor
            if t > 0.86 {
                color = highColor.mixed(with: peakColor, fraction: (t - 0.86) / 0.14)
            } else if t > 0.42 {
                color = ReplayPalette.violetBright.mixed(with: highColor, fraction: (t - 0.42) / 0.44)
            } else {
                color = lowColor.mixed(with: ReplayPalette.violetBright, fraction: t / 0.42)
            }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: center.x + cos(angle) * r0, y: center.y + sin(angle) * r0))
            path.addLine(to: CGPoint(x: center.x + cos(angle) * r1, y: center.y + sin(angle) * r1))
            ctx.addPath(path)
            ctx.setStrokeColor(color.withAlphaComponent(t > 0 ? 0.95 : 0.35).cgColor)
            ctx.setLineWidth(t > 0.7 ? 3.6 : 3.0)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }

        // Accent arcs.
        let arcRadii: [CGFloat] = [base * 1.20, base * 1.38]
        let arcColors: [NSColor] = [ReplayPalette.apricot, ReplayPalette.coral]
        let arcStarts: [CGFloat] = [0.55, 2.6]
        let arcSweeps: [CGFloat] = [1.05, 0.62]
        for index in 0..<arcRadii.count {
            let radius = arcRadii[index]
            let start = arcStarts[index]
            let sweep = arcSweeps[index] * ease
            guard sweep > 0.01 else { continue }
            let path = CGMutablePath()
            path.addArc(center: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
            ctx.addPath(path)
            ctx.setStrokeColor(arcColors[index].withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(2.4)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }

        // Inner disc.
        let discR = innerR * 0.92
        let discRect = CGRect(x: center.x - discR, y: center.y - discR, width: discR * 2, height: discR * 2)
        ctx.saveGState()
        ctx.addEllipse(in: discRect)
        ctx.clip()
        if let discGradient = CGGradient(colorsSpace: colorSpace, colors: [
            NSColor(hex: 0x2C1D68).cgColor,
            NSColor(hex: 0x120C2A).cgColor
        ] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(discGradient, start: CGPoint(x: center.x - discR, y: center.y + discR),
                                   end: CGPoint(x: center.x + discR, y: center.y - discR), options: [])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(ReplayPalette.violetBright.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: discRect)

        // Center period label.
        let titleSize = max(18, min(30, discR * 0.58))
        let titleFont = ReplayType.font(titleSize, .heavy)
        let titleAttr = ReplayDraw.attributed(centerTitle, font: titleFont, color: ReplayPalette.ice, alignment: .center, lineBreak: .byTruncatingTail)
        let titleH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
        ReplayDraw.draw(titleAttr, in: CGRect(x: center.x - discR, y: center.y - titleH * 0.42, width: discR * 2, height: titleH + 4))
        let captionFont = ReplayType.font(9.5, .semibold)
        let captionAttr = ReplayDraw.attributed("REPLAY", font: captionFont, color: ReplayPalette.apricot, alignment: .center, tracking: 1.8)
        ReplayDraw.draw(captionAttr, in: CGRect(x: center.x - discR, y: center.y - titleH * 0.42 - 16, width: discR * 2, height: 14))

        // Quiet summary chips along the bottom: only values that exist.
        var chips: [String] = []
        if plays > 0 { chips.append("\(ReplayStoryFormat.integer(plays)) plays") }
        if activeDays > 0 { chips.append("\(ReplayStoryFormat.integer(activeDays)) active days") }
        if artistCount > 0 { chips.append("\(ReplayStoryFormat.integer(artistCount)) artists") }
        if chips.isEmpty, songCount > 0 { chips.append("\(ReplayStoryFormat.integer(songCount)) tracks") }
        if chips.isEmpty, albumCount > 0 { chips.append("\(ReplayStoryFormat.integer(albumCount)) albums") }
        guard !chips.isEmpty else { return }
        let chipFont = ReplayType.font(10.5, .semibold)
        let text = chips.joined(separator: "  ·  ")
        let width = min(w - 40, ceil(ReplayDraw.textSize(text, font: chipFont, maxWidth: w).width) + 26)
        let chipRect = CGRect(x: center.x - width / 2, y: 18, width: width, height: 24)
        let chipPath = ReplayDraw.rounded(chipRect, radius: 12)
        NSColor(hex: 0x0E0A22, alpha: 0.72).setFill()
        chipPath.fill()
        NSColor.white.withAlphaComponent(0.10).setStroke()
        chipPath.lineWidth = 1
        chipPath.stroke()
        ReplayDraw.draw(ReplayDraw.attributed(text, font: chipFont, color: ReplayPalette.ice, alignment: .center, lineBreak: .byTruncatingTail),
                        in: CGRect(x: chipRect.minX + 8, y: chipRect.minY + (24 - ReplayDraw.lineHeight(chipFont)) / 2, width: width - 16, height: 18))
    }

    // MARK: Pulse

    private func drawPulse(buckets: [ReplayBucket]) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, h = bounds.height
        let left: CGFloat = 28, right: CGFloat = 26, top: CGFloat = 34, bottom: CGFloat = 44
        let chart = CGRect(x: left, y: bottom, width: max(10, w - left - right), height: max(10, h - top - bottom))
        let ease = eased
        let count = max(1, buckets.count)
        let maxValue = CGFloat(max(1, buckets.map(\.milliseconds).max() ?? 0))

        // Baseline grid.
        ctx.saveGState()
        for step in 1...3 {
            let y = chart.minY + chart.height * CGFloat(step) / 3
            ctx.move(to: CGPoint(x: chart.minX, y: y))
            ctx.addLine(to: CGPoint(x: chart.maxX, y: y))
        }
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.075).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [3, 6])
        ctx.strokePath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.move(to: CGPoint(x: chart.minX, y: chart.minY))
        ctx.addLine(to: CGPoint(x: chart.maxX, y: chart.minY))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()

        // Honest 0-baseline linear scale indicator.
        ReplayDraw.drawLine("Linear scale · from 0", font: ReplayType.font(10, .medium),
                            color: ReplayPalette.muted.withAlphaComponent(0.9),
                            in: CGRect(x: left, y: h - 26, width: w - left - right, height: 14), alignment: .left)

        let slot = chart.width / CGFloat(count)
        let barWidth = max(6, min(34, slot * 0.46))
        let maxBarHeight = chart.height * 0.84
        var tops: [CGPoint] = []
        var peakIndex = buckets.firstIndex(where: { $0.isPeak })

        for (index, bucket) in buckets.enumerated() {
            let x = chart.minX + slot * (CGFloat(index) + 0.5) - barWidth / 2
            let raw = CGFloat(max(0, bucket.milliseconds)) / maxValue
            let barHeight = max(bucket.milliseconds > 0 ? 4 : 2, raw * maxBarHeight * ease)
            let rect = CGRect(x: x, y: chart.minY, width: barWidth, height: barHeight)
            let path = ReplayDraw.rounded(rect, radius: min(barWidth / 2, 8))
            let isPeak = bucket.isPeak

            if isPeak, bucket.milliseconds > 0 {
                // Subtle focused halo behind the peak bar only.
                ctx.saveGState()
                let bloomRect = rect.insetBy(dx: -10, dy: -4)
                if let bloom = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
                    ReplayPalette.apricot.withAlphaComponent(0.18).cgColor,
                    NSColor.clear.cgColor
                ] as CFArray, locations: [0.0, 1.0]) {
                    ctx.addEllipse(in: bloomRect)
                    ctx.clip()
                    ctx.drawRadialGradient(bloom, startCenter: CGPoint(x: rect.midX, y: rect.midY), startRadius: 0,
                                           endCenter: CGPoint(x: rect.midX, y: rect.midY),
                                           endRadius: max(bloomRect.width, bloomRect.height) * 0.65, options: [])
                }
                ctx.restoreGState()
            }

            if bucket.milliseconds > 0 {
                if isPeak {
                    NSGradient(colors: [ReplayPalette.coral, ReplayPalette.apricot])?.draw(in: path, angle: 90)
                } else {
                    NSGradient(colors: [
                        NSColor(hex: 0x3F2AB0),
                        ReplayPalette.violet,
                        ReplayPalette.violetBright
                    ])?.draw(in: path, angle: 90)
                }
            } else {
                NSColor.white.withAlphaComponent(0.10).setFill()
                path.fill()
            }
            tops.append(CGPoint(x: rect.midX, y: rect.maxY))

            // Bucket label.
            let labelFont = ReplayType.font(10.5, isPeak ? .bold : .medium)
            let labelColor = isPeak ? ReplayPalette.apricot : ReplayPalette.lavender
            let label = bucket.label
            ReplayDraw.drawLine(label, font: labelFont, color: labelColor,
                                in: CGRect(x: chart.minX + slot * CGFloat(index), y: 10, width: slot, height: 16), alignment: .center)
        }

        // Envelope line through the bar tops.
        if tops.count > 1, ease > 0.05 {
            let line = NSBezierPath()
            line.move(to: CGPoint(x: tops[0].x, y: chart.minY + (tops[0].y - chart.minY) * ease))
            for index in 1..<tops.count {
                let p = CGPoint(x: tops[index].x, y: chart.minY + (tops[index].y - chart.minY) * ease)
                let previous = line.currentPoint
                let mid = CGPoint(x: (previous.x + p.x) / 2, y: (previous.y + p.y) / 2)
                line.curve(to: p, controlPoint1: CGPoint(x: mid.x, y: previous.y), controlPoint2: CGPoint(x: mid.x, y: p.y))
            }
            ReplayPalette.apricot.withAlphaComponent(0.85).setStroke()
            line.lineWidth = 1.8
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.stroke()
            for top in tops {
                let y = chart.minY + (top.y - chart.minY) * ease
                let dot = NSBezierPath(ovalIn: CGRect(x: top.x - 2.6, y: y - 2.6, width: 5.2, height: 5.2))
                ReplayPalette.ice.setFill()
                dot.fill()
            }
        }

        // Peak callout.
        if peakIndex == nil, let maxValue = buckets.map(\.milliseconds).max(), maxValue > 0 {
            peakIndex = buckets.firstIndex(where: { $0.milliseconds == maxValue })
        }
        if let peakIndex, peakIndex < buckets.count, buckets[peakIndex].milliseconds > 0, ease > 0.35 {
            let bucket = buckets[peakIndex]
            let topPoint = CGPoint(x: tops[peakIndex].x, y: chart.minY + (tops[peakIndex].y - chart.minY) * ease)
            let text = ReplayStoryFormat.duration(milliseconds: bucket.milliseconds)
            let font = ReplayType.font(10.5, .bold)
            let textWidth = ceil(ReplayDraw.textSize(text, font: font, maxWidth: w).width)
            let pillW = textWidth + 20
            let pillH: CGFloat = 22
            var pillX = topPoint.x - pillW / 2
            pillX = min(max(chart.minX, pillX), chart.maxX - pillW)
            let pillY = min(chart.maxY - pillH, topPoint.y + 9)
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            let pillPath = ReplayDraw.rounded(pillRect, radius: 11)
            NSColor(hex: 0x140E2E, alpha: 0.94).setFill()
            pillPath.fill()
            ReplayPalette.apricot.withAlphaComponent(0.65).setStroke()
            pillPath.lineWidth = 1
            pillPath.stroke()
            ReplayDraw.drawLine(text, font: font, color: ReplayPalette.apricot, in: pillRect, alignment: .center)
        }
    }

    // MARK: Signal

    private func drawSignal(count: Int) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, h = bounds.height
        let center = CGPoint(x: w / 2, y: h / 2 + 2)
        let radius = min(w, h) * 0.36
        let ease = eased
        let ringCount = min(3, max(1, count))
        let colors: [NSColor] = [ReplayPalette.violetBright, ReplayPalette.apricot, ReplayPalette.coral]

        // Glow.
        if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            ReplayPalette.violetBright.withAlphaComponent(0.28).cgColor,
            NSColor.clear.cgColor
        ] as CFArray, locations: [0, 1]) {
            ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius * 1.5, options: [])
        }

        // Thin guide orbits.
        for index in 0..<3 {
            let r = radius * (0.54 + 0.27 * CGFloat(index))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.07).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }

        // Active ripples.
        for index in 0..<ringCount {
            let r = radius * (0.54 + 0.27 * CGFloat(index))
            let lineW: CGFloat = 10 - CGFloat(index) * 1.5
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(lineW)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))

            let start = -CGFloat.pi / 2 + CGFloat(index) * 0.85
            let sweep = (0.68 - CGFloat(index) * 0.11) * 2 * .pi
            let end = start + sweep * ease
            let color = colors[index % colors.count]
            let path = CGMutablePath()
            path.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
            ctx.addPath(path)
            ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(lineW)
            ctx.setLineCap(.round)
            ctx.strokePath()

            // End node.
            let node = CGPoint(x: center.x + cos(end) * r, y: center.y + sin(end) * r)
            let nr: CGFloat = 5.8
            ctx.setFillColor(color.withAlphaComponent(0.28).cgColor)
            ctx.fillEllipse(in: CGRect(x: node.x - nr * 2, y: node.y - nr * 2, width: nr * 4, height: nr * 4))
            ctx.setFillColor(ReplayPalette.ice.cgColor)
            ctx.fillEllipse(in: CGRect(x: node.x - nr, y: node.y - nr, width: nr * 2, height: nr * 2))
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: node.x - nr * 0.52, y: node.y - nr * 0.52, width: nr * 1.04, height: nr * 1.04))
        }

        // Center mark.
        let coreR = radius * 0.22
        let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
        ctx.saveGState()
        ctx.addEllipse(in: coreRect)
        ctx.clip()
        if let core = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            ReplayPalette.apricot.cgColor,
            ReplayPalette.violet.cgColor
        ] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(core, start: CGPoint(x: coreRect.minX, y: coreRect.maxY),
                                   end: CGPoint(x: coreRect.maxX, y: coreRect.minY), options: [])
        }
        ctx.restoreGState()

        // Four-point sparkle.
        let s = coreR * 0.56 * max(0.3, ease)
        let spark = CGMutablePath()
        spark.move(to: CGPoint(x: center.x, y: center.y + s))
        spark.addQuadCurve(to: CGPoint(x: center.x + s, y: center.y), control: CGPoint(x: center.x + s * 0.18, y: center.y + s * 0.18))
        spark.addQuadCurve(to: CGPoint(x: center.x, y: center.y - s), control: CGPoint(x: center.x + s * 0.18, y: center.y - s * 0.18))
        spark.addQuadCurve(to: CGPoint(x: center.x - s, y: center.y), control: CGPoint(x: center.x - s * 0.18, y: center.y - s * 0.18))
        spark.addQuadCurve(to: CGPoint(x: center.x, y: center.y + s), control: CGPoint(x: center.x - s * 0.18, y: center.y + s * 0.18))
        spark.closeSubpath()
        ctx.addPath(spark)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
        ctx.fillPath()
    }
}

// MARK: - Ranked list panel

final class ReplayRankPanel: ReplayPanelView {
    let ranking: ReplayRanking
    let kind: ReplayChapterKind
    private(set) var revealProgress: Double = 1

    init(ranking: ReplayRanking, kind: ReplayChapterKind) {
        self.ranking = ranking
        self.kind = kind
        super.init(frame: .zero)
        let heading: String
        switch kind {
        case .artists: heading = "Top artists"
        case .tracks: heading = "Top tracks"
        default: heading = "Top albums"
        }
        let summary = ranking.items.map { "\($0.rank), \($0.name), \($0.durationText)" }.joined(separator: "; ")
        setAccessibilityLabel("\(heading). \(summary)")
        toolTip = ranking.items.map { "\($0.rank). \($0.name) — \($0.durationText)" }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRevealProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - revealProgress) > 0.0005 || (clamped == 1 && revealProgress != 1) else { return }
        revealProgress = clamped
        needsDisplay = true
    }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 22
        let headingFont = ReplayType.font(13.5, .semibold)
        let heading: String
        let detail: String
        switch kind {
        case .artists: heading = "Top artists"; detail = "by listening time"
        case .tracks: heading = "Top tracks"; detail = "by listening time"
        default: heading = "Top albums"; detail = "by detailed minutes"
        }
        ReplayDraw.drawLine(heading, font: headingFont, color: ReplayPalette.ice,
                            in: CGRect(x: pad, y: 18, width: w * 0.55, height: 18), alignment: .left)
        ReplayDraw.drawLine(detail, font: ReplayType.font(10.5, .medium), color: ReplayPalette.muted,
                            in: CGRect(x: w * 0.45, y: 19, width: w * 0.55 - pad, height: 16), alignment: .right)

        let items = Array(ranking.items.prefix(8))
        guard !items.isEmpty else {
            let font = ReplayType.font(14, .medium)
            let attr = ReplayDraw.attributed(ranking.emptyMessage, font: font, color: ReplayPalette.lavender, alignment: .center)
            ReplayDraw.draw(attr, in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }

        let listTop: CGFloat = 50
        let listBottom: CGFloat = 18
        let available = max(40, h - listTop - listBottom)
        let rowH = min(68, available / CGFloat(items.count))
        let totalBlockH = rowH * CGFloat(items.count)
        let blockTop = listTop + (items.count <= 5 ? max(0, (available - totalBlockH) * 0.35) : 0)
        let maxMs = max(1, items[0].milliseconds)
        let trailingW: CGFloat = min(112, max(82, w * 0.22))
        let nameX = pad + 28
        let nameW = max(60, w - nameX - trailingW - pad - 10)
        let ease = 1 - pow(1 - CGFloat(revealProgress), 3)

        for (index, item) in items.enumerated() {
            let rowY = blockTop + CGFloat(index) * rowH
            let isTop = index == 0
            let dividerY = rowY + rowH - 1

            // Name, up to two lines with tail truncation, paired tightly with the progress bar below.
            let baseSize: CGFloat = rowH >= 52 ? 13.5 : (rowH >= 42 ? 12.5 : 12)
            let nameFont = ReplayType.font(baseSize, isTop ? .bold : .medium)
            let lineH = ceil(nameFont.ascender - nameFont.descender + nameFont.leading)
            let nameAttrs = ReplayDraw.attributed(item.name, font: nameFont,
                                                  color: isTop ? ReplayPalette.ice : ReplayPalette.ice.withAlphaComponent(0.94),
                                                  lineBreak: .byWordWrapping)
            let barH: CGFloat = 3.5
            let nameBarGap: CGFloat = 6
            let maxNameH = max(lineH, min(lineH * 2 + 2, rowH - 20 - nameBarGap - barH))
            let measuredName = nameAttrs.boundingRect(with: CGSize(width: nameW, height: maxNameH),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading])
            let usedNameH = min(maxNameH, max(lineH, ceil(measuredName.height)))
            let pairH = usedNameH + nameBarGap + barH
            let contentTop = rowY + max(4, floor((rowH - 1 - pairH) * 0.5))
            let nameRect = CGRect(x: nameX, y: contentTop, width: nameW, height: usedNameH + 2)
            let barY = min(dividerY - 9, contentTop + usedNameH + nameBarGap)

            // Rank.
            let rankFont = ReplayType.font(11.5, .semibold)
            ReplayDraw.drawLine(String(format: "%02d", item.rank), font: rankFont,
                                color: isTop ? ReplayPalette.apricot : ReplayPalette.muted,
                                in: CGRect(x: pad, y: contentTop + 1, width: 24, height: 16), alignment: .left)

            ReplayDraw.draw(nameAttrs, in: nameRect, truncates: true)

            // Bar track and fill.
            let trackRect = CGRect(x: nameX, y: barY, width: nameW, height: barH)
            ReplayPalette.ice.withAlphaComponent(0.08).setFill()
            ReplayDraw.rounded(trackRect, radius: barH * 0.5).fill()
            let fraction = max(0, min(1, CGFloat(item.milliseconds) / CGFloat(maxMs))) * ease
            let fillW = max(item.milliseconds > 0 ? 4 : 0, nameW * fraction)
            if fillW > 0.5 {
                let fillRect = CGRect(x: nameX, y: barY, width: min(nameW, fillW), height: barH)
                let color = isTop ? ReplayPalette.apricot : ReplayPalette.violetBright.withAlphaComponent(max(0.55, 0.95 - CGFloat(index) * 0.06))
                color.setFill()
                ReplayDraw.rounded(fillRect, radius: barH * 0.5).fill()
            }

            // Trailing duration aligned with the name baseline and optional plays below.
            let trailingX = w - pad - trailingW
            let durationFont = ReplayType.digits(12.5, .semibold)
            let durationAttrs = ReplayDraw.attributed(item.durationText, font: durationFont,
                                                      color: isTop ? ReplayPalette.apricot : ReplayPalette.ice,
                                                      alignment: .right)
            let durH = ceil(durationFont.ascender - durationFont.descender + durationFont.leading)
            let trailingBlockH = (ranking.showsPlays && item.playsText != nil) ? durH + 15 : durH
            let trailingTop = rowY + max(4, floor((rowH - 1 - trailingBlockH) * 0.5))
            ReplayDraw.draw(durationAttrs, in: CGRect(x: trailingX, y: trailingTop, width: trailingW, height: durH + 2))
            if ranking.showsPlays, let playsText = item.playsText {
                let secondary = ReplayDraw.attributed(playsText, font: ReplayType.font(10.5, .medium),
                                                      color: ReplayPalette.muted, alignment: .right)
                ReplayDraw.draw(secondary, in: CGRect(x: trailingX, y: trailingTop + durH + 1, width: trailingW, height: 15))
            }

            // Hairline separator with crisp margin.
            if index < items.count - 1 {
                NSColor.white.withAlphaComponent(0.06).setFill()
                CGRect(x: pad, y: dividerY, width: w - pad * 2, height: 1).fill()
            }
        }
    }
}

// MARK: - Genre panel

final class ReplayGenrePanel: ReplayPanelView {
    let genres: ReplayGenres
    private(set) var revealProgress: Double = 1

    init(genres: ReplayGenres) {
        self.genres = genres
        super.init(frame: .zero)
        let summary = genres.genres.map { "\($0.name), \(ReplayStoryFormat.percent($0.shareOfTagged))" }.joined(separator: "; ")
        let gapNote = (genres.coverage > 0 && genres.coverage < 0.995)
            ? " (\(ReplayStoryFormat.percent(1 - genres.coverage)) untagged)"
            : ""
        setAccessibilityLabel("Genre coverage \(ReplayStoryFormat.percent(genres.coverage))\(gapNote). \(summary)")
        toolTip = genres.genres.map { "\($0.name) — \(ReplayRecordDuration.text($0.milliseconds)) · \(ReplayStoryFormat.percent($0.shareOfTagged)) of tagged time" }.joined(separator: "\n") + (gapNote.isEmpty ? "" : "\nCoverage gap:\(gapNote)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRevealProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - revealProgress) > 0.0005 || (clamped == 1 && revealProgress != 1) else { return }
        revealProgress = clamped
        needsDisplay = true
    }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 22
        guard !genres.genres.isEmpty, genres.taggedMilliseconds > 0 else {
            let font = ReplayType.font(14, .medium)
            ReplayDraw.draw(ReplayDraw.attributed(genres.emptyMessage, font: font, color: ReplayPalette.lavender, alignment: .center),
                            in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }
        let ease = 1 - pow(1 - CGFloat(revealProgress), 3)
        let items = genres.genres
        let cols = items.count > 1 ? 2 : 1
        let rowCount = Int(ceil(Double(items.count) / Double(cols)))
        let rowH: CGFloat = 23
        let legendH = CGFloat(rowCount) * rowH
        let legendTop = h - pad - legendH + 2
        let areaTop = pad - 4
        let areaH = max(80, legendTop - 8 - areaTop)
        let center = CGPoint(x: w / 2, y: areaTop + areaH / 2)
        let outer = min(w - pad * 2, areaH) * 0.46
        let strokeW = max(13, min(21, outer * 0.20))
        let ringR = outer - strokeW / 2

        // Track.
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: ringR, startAngle: 0, endAngle: 360, clockwise: false)
        track.lineWidth = strokeW
        NSColor.white.withAlphaComponent(0.065).setStroke()
        track.stroke()

        // Outer hairline orbit.
        let orbit = NSBezierPath()
        orbit.appendArc(withCenter: center, radius: outer + 9, startAngle: 0, endAngle: 360, clockwise: false)
        orbit.lineWidth = 1
        NSColor.white.withAlphaComponent(0.07).setStroke()
        orbit.stroke()

        let total = Double(genres.taggedMilliseconds)
        let gapDegrees: CGFloat = items.count > 1 ? 3.0 : 0
        var cursor: CGFloat = -90
        for (index, item) in items.enumerated() {
            let fraction = total > 0 ? min(1, max(0, Double(item.milliseconds) / total)) : 0
            let sweep = CGFloat(fraction) * 360
            guard sweep > 0.2 else { continue }
            let start = cursor + (items.count > 1 ? gapDegrees / 2 : 0)
            let end = cursor + sweep - (items.count > 1 ? gapDegrees / 2 : 0)
            let animatedEnd = start + max(0, end - start) * ease
            if animatedEnd > start + 0.1 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: ringR, startAngle: start, endAngle: animatedEnd, clockwise: false)
                arc.lineWidth = strokeW
                arc.lineCapStyle = .butt
                ReplayPalette.artPalette[index % ReplayPalette.artPalette.count].setStroke()
                arc.stroke()
            }
            // Thin outer tick for each legend share.
            let tick = NSBezierPath()
            tick.appendArc(withCenter: center, radius: outer + 4, startAngle: start, endAngle: animatedEnd, clockwise: false)
            tick.lineWidth = 2
            tick.lineCapStyle = .round
            ReplayPalette.artPalette[index % ReplayPalette.artPalette.count].withAlphaComponent(0.85).setStroke()
            tick.stroke()
            cursor += sweep
        }

        // Center copy including honest untagged coverage gap when present.
        let valueText = genres.coverage > 0 ? ReplayStoryFormat.percent(genres.coverage) : "—"
        let valueFont = ReplayType.digits(27, .bold)
        let hasGap = genres.coverage > 0 && genres.coverage < 0.995
        let untaggedText = "\(ReplayStoryFormat.percent(1 - genres.coverage)) untagged"
        ReplayDraw.drawLine(valueText, font: valueFont, color: ReplayPalette.ice,
                            in: CGRect(x: center.x - ringR, y: center.y - (hasGap ? 24 : 18), width: ringR * 2, height: 28), alignment: .center, lineBreak: .byClipping)
        ReplayDraw.drawLine("tagged", font: ReplayType.font(10.5, .semibold), color: ReplayPalette.lavender,
                            in: CGRect(x: center.x - ringR, y: center.y + (hasGap ? 4 : 10), width: ringR * 2, height: 15), alignment: .center, tracking: 0.6)
        if hasGap {
            ReplayDraw.drawLine(untaggedText, font: ReplayType.font(10, .medium), color: ReplayPalette.muted,
                                in: CGRect(x: center.x - ringR, y: center.y + 19, width: ringR * 2, height: 14), alignment: .center)
        }

        // Legend.
        let colGap: CGFloat = 18
        let colW = (w - pad * 2 - colGap * CGFloat(cols - 1)) / CGFloat(cols)
        for (index, item) in items.enumerated() {
            let col = index % cols
            let row = index / cols
            let x = pad + CGFloat(col) * (colW + colGap)
            let y = legendTop + CGFloat(row) * rowH
            let color = ReplayPalette.artPalette[index % ReplayPalette.artPalette.count]
            color.setFill()
            ReplayDraw.rounded(CGRect(x: x, y: y + 6.5, width: 8, height: 8), radius: 4).fill()
            let percentW: CGFloat = 42
            ReplayDraw.drawLine(item.name, font: ReplayType.font(12, .medium), color: ReplayPalette.ice.withAlphaComponent(0.94),
                                in: CGRect(x: x + 15, y: y + 2, width: colW - 15 - percentW - 6, height: 17))
            ReplayDraw.drawLine(ReplayStoryFormat.percent(item.shareOfTagged), font: ReplayType.digits(11.5, .semibold),
                                color: ReplayPalette.lavender, in: CGRect(x: x + colW - percentW, y: y + 2, width: percentW, height: 17),
                                alignment: .right)
        }
    }
}

enum ReplayRecordDuration {
    static func text(_ milliseconds: Int64) -> String {
        ReplayStoryFormat.duration(milliseconds: milliseconds)
    }
}

// MARK: - Calendar panel

final class ReplayCalendarPanel: ReplayPanelView {
    let calendar: ReplayCalendarData?
    let streakDays: Int
    let emptyMessage: String
    private(set) var revealProgress: Double = 1

    init(calendar: ReplayCalendarData?, streakDays: Int, emptyMessage: String) {
        self.calendar = calendar
        self.streakDays = streakDays
        self.emptyMessage = emptyMessage
        super.init(frame: .zero)
        if let calendar {
            setAccessibilityLabel("Calendar of active listening from \(calendar.firstDay) to \(calendar.lastDay), longest streak \(streakDays) days")
            toolTip = "Active listening days from \(calendar.firstDay) to \(calendar.lastDay).\nLongest streak: \(streakDays) days."
        } else {
            setAccessibilityLabel(emptyMessage)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRevealProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - revealProgress) > 0.0005 || (clamped == 1 && revealProgress != 1) else { return }
        revealProgress = clamped
        needsDisplay = true
    }

    private static func mondayFirst(_ date: CivilDate) -> Int {
        (date.weekdayIndex + 3) % 7
    }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 18
        guard let calendar, let first = CivilDate.parseISO(calendar.firstDay),
              let last = CivilDate.parseISO(calendar.lastDay), last.dayNumber >= first.dayNumber,
              !calendar.days.isEmpty else {
            ReplayDraw.draw(ReplayDraw.attributed(emptyMessage, font: ReplayType.font(14, .medium), color: ReplayPalette.lavender, alignment: .center),
                            in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }

        var months: [(year: Int, month: Int)] = []
        var cursor = (year: first.year, month: first.month)
        var guardCount = 0
        while (cursor.year < last.year || (cursor.year == last.year && cursor.month <= last.month)) && guardCount < 36 {
            months.append(cursor)
            guardCount += 1
            if cursor.month == 12 { cursor = (cursor.year + 1, 1) } else { cursor.month += 1 }
        }
        guard !months.isEmpty else { return }

        var dayValues: [Int: Int64] = [:]
        var maxValue: Int64 = 0
        for day in calendar.days {
            guard let date = CivilDate.parseISO(day.date) else { continue }
            dayValues[date.dayNumber] = max(dayValues[date.dayNumber] ?? 0, day.milliseconds)
            maxValue = max(maxValue, day.milliseconds)
        }
        let streakStart = calendar.streakStart.flatMap(CivilDate.parseISO)?.dayNumber
        let streakEnd = calendar.streakEnd.flatMap(CivilDate.parseISO)?.dayNumber

        let n = months.count
        let cols: Int
        if n == 1 { cols = 1 } else if n <= 4 { cols = 2 } else if n <= 6 { cols = 3 } else { cols = 4 }
        let rows = Int(ceil(Double(n) / Double(cols)))
        let legendH: CGFloat = 20
        let gridRect = CGRect(x: pad, y: pad - 2, width: w - pad * 2, height: h - pad * 2 + 2 - legendH)
        let monthW = gridRect.width / CGFloat(cols)
        let monthH = gridRect.height / CGFloat(rows)
        let ease = min(1, max(0, revealProgress))

        let lowColor = NSColor(hex: 0x3A28A3)
        let highColor = ReplayPalette.apricot
        let weekdayFont = ReplayType.font(n == 1 ? 10 : 8.5, .semibold)
        let labelFont = ReplayType.font(n == 1 ? 12 : 10, .semibold)
        let multiYear = first.year != last.year
        let weekdayLetters = ["M", "T", "W", "T", "F", "S", "S"]

        for (index, month) in months.enumerated() {
            let col = index % cols
            let row = index / cols
            let cellArea = CGRect(x: gridRect.minX + CGFloat(col) * monthW,
                                  y: gridRect.minY + CGFloat(row) * monthH,
                                  width: monthW, height: monthH)
            let insetX: CGFloat = n == 1 ? 14 : 8
            let insetY: CGFloat = n == 1 ? 12 : 6
            let area = cellArea.insetBy(dx: insetX, dy: insetY)
            let labelH: CGFloat = n == 1 ? 18 : 14
            let weekdayH: CGFloat = n == 1 ? 16 : 12
            let usableW = area.width
            let usableH = area.height - labelH - weekdayH
            let raw = min(usableW / 7, usableH / 6)
            let spacing = max(1.4, raw * 0.17)
            let cell = max(3, raw - spacing)
            let gridW = cell * 7 + spacing * 6
            let gridH = cell * 6 + spacing * 5
            let startX = area.midX - gridW / 2
            let startY = area.minY + labelH + weekdayH + max(0, (usableH - gridH) / 2)

            let label = ReplayStoryFormat.monthShortName(month.month).uppercased() + (multiYear ? " \(month.year)" : "")
            ReplayDraw.drawLine(label, font: labelFont, color: ReplayPalette.lavender,
                                in: CGRect(x: area.minX, y: area.minY, width: area.width, height: labelH),
                                alignment: n == 1 ? .center : .left, lineBreak: .byClipping, tracking: 0.9)

            for weekday in 0..<7 {
                let cx = startX + (cell + spacing) * CGFloat(weekday) + cell / 2
                let color = (weekday == 5 || weekday == 6) ? ReplayPalette.muted : ReplayPalette.lavender.withAlphaComponent(0.85)
                ReplayDraw.drawLine(weekdayLetters[weekday], font: weekdayFont, color: color,
                                    in: CGRect(x: cx - cell / 2 - 3, y: area.minY + labelH, width: cell + 6, height: weekdayH),
                                    alignment: .center, lineBreak: .byClipping)
            }

            let monthFirst = CivilDate(year: month.year, month: month.month, day: 1)
            let nextMonth = month.month == 12
                ? CivilDate(year: month.year + 1, month: 1, day: 1)
                : CivilDate(year: month.year, month: month.month + 1, day: 1)
            let dayCount = nextMonth.dayNumber - monthFirst.dayNumber
            let offset = Self.mondayFirst(monthFirst)
            let radius = min(cell * 0.28, 6)
            let numberFont = ReplayType.digits(max(9, min(13, cell * 0.4)), .semibold)

            for day in 1...dayCount {
                let slot = offset + day - 1
                let c = slot % 7
                let r = slot / 7
                let dayNumber = monthFirst.dayNumber + day - 1
                let x = startX + CGFloat(c) * (cell + spacing)
                let y = startY + CGFloat(r) * (cell + spacing)
                let rect = CGRect(x: x, y: y, width: cell, height: cell)
                let path = ReplayDraw.rounded(rect, radius: radius)
                let value = dayValues[dayNumber] ?? 0
                let intensity: CGFloat
                if value > 0, maxValue > 0 {
                    intensity = pow(CGFloat(value) / CGFloat(maxValue), 0.7)
                } else {
                    intensity = 0
                }
                let shown = intensity * ease
                let color: NSColor
                if value > 0 {
                    if shown < 0.55 { color = lowColor.mixed(with: ReplayPalette.violet, fraction: shown / 0.55) }
                    else { color = ReplayPalette.violet.mixed(with: highColor, fraction: (shown - 0.55) / 0.45) }
                } else {
                    color = NSColor.white.withAlphaComponent(0.052)
                }
                color.setFill()
                path.fill()

                // Streak ring (refined opacity so full-period streaks stay calm and legible).
                if let streakStart, let streakEnd, dayNumber >= streakStart, dayNumber <= streakEnd {
                    let ring = ReplayDraw.rounded(rect.insetBy(dx: 0.7, dy: 0.7), radius: max(1, radius - 0.7))
                    ReplayPalette.apricot.withAlphaComponent(0.72 * ease).setStroke()
                    ring.lineWidth = max(1.0, min(1.7, cell * 0.075))
                    ring.stroke()
                }

                if cell >= 21 {
                    let textColor: NSColor
                    if value > 0 {
                        textColor = shown > 0.55 ? NSColor(hex: 0x1B102E) : ReplayPalette.ice
                    } else {
                        textColor = ReplayPalette.muted.withAlphaComponent(0.62)
                    }
                    ReplayDraw.drawLine("\(day)", font: numberFont, color: textColor.withAlphaComponent(min(1, 0.55 + ease * 0.45)),
                                        in: rect, alignment: .center, lineBreak: .byClipping)
                }
            }
        }

        // Legend (including no-data gap swatch whenever any rendered month cell has no data).
        let legendY = h - pad - 14
        let lessFont = ReplayType.font(9.5, .medium)
        var lx = pad + 2
        let renderedMonthDays = months.reduce(0) { sum, m in
            let mf = CivilDate(year: m.year, month: m.month, day: 1)
            let nm = m.month == 12 ? CivilDate(year: m.year + 1, month: 1, day: 1) : CivilDate(year: m.year, month: m.month + 1, day: 1)
            return sum + (nm.dayNumber - mf.dayNumber)
        }
        let hasGapDays = max(renderedMonthDays, last.dayNumber - first.dayNumber + 1) > dayValues.values.filter({ $0 > 0 }).count
        if hasGapDays {
            NSColor.white.withAlphaComponent(0.08).setFill()
            ReplayDraw.rounded(CGRect(x: lx, y: legendY + 3.5, width: 7, height: 7), radius: 2).fill()
            lx += 11
            let noDataW = ceil(ReplayDraw.textSize("No data", font: lessFont, maxWidth: 60).width)
            ReplayDraw.drawLine("No data", font: lessFont, color: ReplayPalette.muted,
                                in: CGRect(x: lx, y: legendY, width: noDataW + 4, height: 14))
            lx += noDataW + 12
        }
        let lessW = ceil(ReplayDraw.textSize("Less", font: lessFont, maxWidth: 60).width)
        ReplayDraw.drawLine("Less", font: lessFont, color: ReplayPalette.muted,
                            in: CGRect(x: lx, y: legendY, width: lessW + 4, height: 14))
        lx += lessW + 8
        let swatches: [NSColor] = [NSColor.white.withAlphaComponent(0.10), lowColor, ReplayPalette.violet, ReplayPalette.rose, ReplayPalette.apricot]
        for swatch in swatches {
            swatch.setFill()
            ReplayDraw.rounded(CGRect(x: lx, y: legendY + 3.5, width: 7, height: 7), radius: 2).fill()
            lx += 11
        }
        ReplayDraw.drawLine("More", font: lessFont, color: ReplayPalette.muted,
                            in: CGRect(x: lx, y: legendY, width: 44, height: 14))
        if streakStart != nil, streakEnd != nil {
            let label = "streak"
            let labelW = ceil(ReplayDraw.textSize(label, font: lessFont, maxWidth: 60).width)
            let rx = w - pad - 2 - labelW
            ReplayDraw.drawLine(label, font: lessFont, color: ReplayPalette.lavender,
                                in: CGRect(x: rx, y: legendY, width: labelW + 2, height: 14), alignment: .right)
            let ring = ReplayDraw.rounded(CGRect(x: rx - 15, y: legendY + 2.5, width: 9, height: 9), radius: 2.5)
            ReplayPalette.apricot.setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

// MARK: - Insights panel

final class ReplayInsightCardView: FlippedView {
    let insight: ListeningInsight
    let accent: NSColor

    init(insight: ListeningInsight, accent: NSColor) {
        self.insight = insight
        self.accent = accent
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(insight.title). \(insight.detail)")
        toolTip = "\(insight.title)\n\(insight.detail)\nEvidence: \(insight.evidence)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = ReplayDraw.rounded(rect, radius: 15)
        NSColor.white.withAlphaComponent(0.055).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.085).setStroke()
        path.lineWidth = 1
        path.stroke()

        let titleFont = ReplayType.font(13, .semibold)
        let lineH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
        let detailFont = ReplayType.font(11.5, .regular)
        let textW = max(40, bounds.width - 42)
        let detailH = ReplayTextView.measuredHeight(insight.detail, font: detailFont, width: textW, maxLines: 2, lineSpacing: 1.5)
        let captionH: CGFloat = 12
        let blockH = captionH + 3 + lineH + 4 + detailH
        let topY = max(11, (bounds.height - blockH) * 0.5)

        accent.setFill()
        ReplayDraw.rounded(CGRect(x: 15, y: topY + 2, width: 3.5, height: max(20, blockH - 4)), radius: 1.75).fill()

        ReplayDraw.drawLine("DERIVED SIGNAL", font: ReplayType.font(8.5, .semibold), color: ReplayPalette.muted,
                            in: CGRect(x: 27, y: topY, width: textW, height: captionH), alignment: .left, tracking: 1.2)
        let titleAttrs = ReplayDraw.attributed(insight.title, font: titleFont, color: ReplayPalette.ice, lineBreak: .byTruncatingTail)
        ReplayDraw.draw(titleAttrs, in: CGRect(x: 27, y: topY + captionH + 3, width: textW, height: lineH + 2))

        let detailAttr = ReplayDraw.attributed(insight.detail, font: detailFont, color: ReplayPalette.lavender,
                                               lineSpacing: 1.5, lineBreak: .byWordWrapping)
        ReplayDraw.draw(detailAttr, in: CGRect(x: 27, y: topY + captionH + 3 + lineH + 4, width: textW,
                                               height: detailH + 2), truncates: true)
    }
}

final class ReplayInsightsPanel: ReplayPanelView {
    let body: ReplayInsightsBody
    private let artwork: ReplayArtworkView
    private var cards: [ReplayInsightCardView] = []

    init(body: ReplayInsightsBody) {
        self.body = body
        self.artwork = ReplayArtworkView(mode: .signal(insightCount: body.totalCount), showsGlass: false)
        super.init(frame: .zero)
        let accents: [NSColor] = [ReplayPalette.apricot, ReplayPalette.coral]
        cards = body.others.enumerated().map { index, insight in
            ReplayInsightCardView(insight: insight, accent: accents[index % accents.count])
        }
        addSubview(artwork)
        for card in cards { addSubview(card) }
        let summary = ([body.top] + body.others).map { "\($0.title): \($0.detail)" }.joined(separator: " ")
        setAccessibilityLabel("Insights. \(summary)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRevealProgress(_ value: Double) {
        artwork.setProgress(value)
        let clamped = min(1, max(0, value))
        for (index, card) in cards.enumerated() {
            let delayed = min(1, max(0, (clamped - 0.25 - CGFloat(index) * 0.12) / 0.6))
            card.alphaValue = 0.25 + 0.75 * delayed
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 14
        let gap: CGFloat = 10
        let count = cards.count
        if count == 0 {
            artwork.frame = bounds
            return
        }
        let cardRegion = min(h * 0.42, CGFloat(count) * 84 + CGFloat(count - 1) * gap)
        let cardH = max(62, (cardRegion - CGFloat(count - 1) * gap) / CGFloat(count))
        let artH = max(120, h - pad - cardRegion - gap - pad)
        artwork.frame = CGRect(x: 4, y: 0, width: w - 8, height: artH)
        var y = artH + gap
        for card in cards {
            card.frame = CGRect(x: pad, y: y, width: w - pad * 2, height: cardH)
            y += cardH + gap
        }
    }
}

// MARK: - Recap panel

final class ReplayRecapPanel: ReplayPanelView {
    let tiles: [ReplayRecapTile]
    private(set) var revealProgress: Double = 1

    init(tiles: [ReplayRecapTile]) {
        self.tiles = tiles
        super.init(frame: .zero)
        setAccessibilityLabel("Period recap. " + tiles.map { "\($0.label): \($0.value), \($0.detail)" }.joined(separator: "; "))
        toolTip = tiles.map { "\($0.label): \($0.value) (\($0.detail))" }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRevealProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - revealProgress) > 0.0005 || (clamped == 1 && revealProgress != 1) else { return }
        revealProgress = clamped
        needsDisplay = true
    }

    override func drawPanelContent() {
        guard !tiles.isEmpty else { return }
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 18
        let gap: CGFloat = 12
        let cols = 2
        let rows = Int(ceil(Double(tiles.count) / Double(cols)))
        let tileW = (w - pad * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let tileH = (h - pad * 2 - gap * CGFloat(max(0, rows - 1))) / CGFloat(max(1, rows))
        let accentColors: [NSColor] = [ReplayPalette.apricot, ReplayPalette.violetBright, ReplayPalette.coral, ReplayPalette.lilac, ReplayPalette.rose, ReplayPalette.peach]
        let ease = min(1, max(0, revealProgress))

        for (index, tile) in tiles.enumerated() {
            let col = index % cols
            let row = index / cols
            let x = pad + CGFloat(col) * (tileW + gap)
            let y = pad + CGFloat(row) * (tileH + gap)
            let rect = CGRect(x: x, y: y, width: tileW, height: tileH)
            let path = ReplayDraw.rounded(rect, radius: 17)
            NSColor.white.withAlphaComponent(0.052 + 0.03 * ease).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.085).setStroke()
            path.lineWidth = 1
            path.stroke()

            // Accent dot + label.
            let accent = accentColors[index % accentColors.count]
            accent.setFill()
            ReplayDraw.rounded(CGRect(x: x + 16, y: y + 17, width: 7, height: 7), radius: 3.5).fill()
            let labelFont = ReplayType.font(10, .semibold)
            ReplayDraw.drawLine(tile.label.uppercased(), font: labelFont, color: ReplayPalette.muted,
                                in: CGRect(x: x + 29, y: y + 13, width: tileW - 44, height: 14),
                                alignment: .left, lineBreak: .byTruncatingTail, tracking: 1.0)

            // Detail at the bottom.
            let detailFont = ReplayType.font(11, .medium)
            let detailY = y + tileH - 25
            ReplayDraw.drawLine(tile.detail, font: detailFont, color: accent.withAlphaComponent(0.92),
                                in: CGRect(x: x + 16, y: detailY, width: tileW - 32, height: 15))

            // Value: vertically balanced between the label and bottom detail (no giant empty middle void).
            let isNumeric = tile.label == "Listening time" || tile.label == "Longest streak"
            let valueTop = y + 34
            let textW = tileW - 32
            let availableH = max(18, detailY - 8 - valueTop)
            let maxFont: CGFloat = tileH >= 150 ? 22 : (tileH >= 125 ? 19 : 16.5)
            let valueFont = fittedValueFont(tile.value, numeric: isNumeric, width: textW, height: availableH, maximum: maxFont)
            let valueLine = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
            let valueAttrs = ReplayDraw.attributed(tile.value, font: valueFont, color: ReplayPalette.ice.withAlphaComponent(0.35 + 0.65 * ease),
                                                   lineSpacing: 0, lineBreak: .byWordWrapping)
            let measured = valueAttrs.boundingRect(with: CGSize(width: textW, height: availableH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            let shownH = min(availableH, max(valueLine, ceil(measured.height) + 2))
            let centeredY = valueTop + max(0, (availableH - shownH) * 0.44)
            ReplayDraw.draw(valueAttrs, in: CGRect(x: x + 16, y: centeredY, width: textW, height: shownH), truncates: true)
        }
    }

    private func fittedValueFont(_ text: String, numeric: Bool, width: CGFloat, height: CGFloat, maximum: CGFloat = 16.5) -> NSFont {
        let maxLines = 3
        var size: CGFloat = maximum
        while size > 11.5 {
            let font = numeric ? ReplayType.digits(size, .bold) : ReplayType.font(size, .bold)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let rect = attr.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            let lineH = ceil(font.ascender - font.descender + font.leading)
            if rect.height <= height + 1, rect.height <= lineH * CGFloat(maxLines) + 2, rect.width <= width + 0.5 {
                return font
            }
            size -= 0.5
        }
        return numeric ? ReplayType.digits(11.5, .bold) : ReplayType.font(11.5, .bold)
    }
}
