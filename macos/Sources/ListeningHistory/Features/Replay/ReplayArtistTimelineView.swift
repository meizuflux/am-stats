import AppKit

final class ReplayArtistTimelineView: NSView {
    private let timeline: ReplayArtistTimeline
    private let buttons = (0..<6).map { _ in NSButton() }
    private var reveal = 1.0
    private var dragging = false
    private(set) var selectedMonth: Int
    var onOpenDetail: ((MusicRoute) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(timeline: ReplayArtistTimeline) {
        self.timeline = timeline
        selectedMonth = timeline.months.lastIndex { $0 != nil } ?? 0
        super.init(frame: .zero)
        for (index, button) in buttons.enumerated() {
            button.isBordered = false
            button.alignment = .left
            button.lineBreakMode = .byTruncatingTail
            button.contentTintColor = Theme.replayInk
            button.tag = index
            button.target = self
            button.action = #selector(openDetail(_:))
            addSubview(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Top artists by month")
        setAccessibilityHelp("Use left and right arrows to change month.")
        selectMonth(selectedMonth)
    }

    override func accessibilityChildren() -> [Any]? {
        buttons.filter { !$0.isHidden }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private var month: ReplayArtistTimeline.Month? { timeline.months[selectedMonth] }
    private var heading: String {
        ReplayStoryFormat.fullMonthName(selectedMonth + 1) + (month?.partial == true ? " · Partial" : "")
    }

    func selectMonth(_ index: Int) {
        selectedMonth = min(11, max(0, index))
        let artists = month?.artists ?? []
        for (i, button) in buttons.enumerated() {
            button.isHidden = true
            if i < artists.count {
                button.title = artists[i].name
                button.toolTip = "#\(i + 1)  \(button.title) · \(percent(artists[i].share))"
            } else if i == 5, let song = month?.topSong {
                button.title = song
                button.toolTip = "Top song · \(song)"
            } else { continue }
            button.setAccessibilityLabel(button.toolTip)
            button.isHidden = false
        }
        setAccessibilityValue(month == nil ? heading + ", no data" : heading)
        needsDisplay = true
    }

    private func percent(_ share: Double) -> String {
        share < 0.005 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0)))
    }

    @objc private func openDetail(_ sender: NSButton) {
        let route = sender.tag == 5
            ? MusicRoute.songLink(id: nil, title: sender.title, artist: nil)
            : MusicRoute.artistLink(sender.title)
        if let route { onOpenDetail?(route) }
    }

    func setRevealProgress(_ raw: Double) {
        reveal = min(1, max(0, raw))
        needsDisplay = true
    }

    private var compact: Bool { bounds.width < 800 }
    private var gutter: CGFloat { compact ? 12 : 24 }
    private var sidebar: CGFloat { bounds.width - max(185, bounds.width * 0.31) }
    private var plot: CGRect {
        let left = gutter + 29
        return CGRect(x: left, y: 80, width: max(1, sidebar - left - gutter - 15),
                      height: max(1, bounds.height - 158))
    }
    private func x(_ i: Int) -> CGFloat { plot.minX + CGFloat(i) * plot.width / 11 }
    private func y(_ rank: Int) -> CGFloat { plot.minY + CGFloat(rank - 1) * plot.height / 4 }

    override func layout() {
        super.layout()
        for (i, button) in buttons.enumerated() {
            let song = i == 5
            let left = sidebar + gutter + (song ? 0 : 17)
            let center = song ? bounds.height - 24 : y(i + 1)
            button.frame = CGRect(x: left, y: center - 13,
                                  width: max(1, bounds.width - gutter - left - (song ? 0 : 43)),
                                  height: 26).integral
            button.font = Typography.system(compact ? 13 : 16, .medium)
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragging = convert(event.locationInWindow, from: nil).x < sidebar
        guard dragging else { return }
        window?.makeFirstResponder(self)
        needsDisplay = true
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let position = convert(event.locationInWindow, from: nil).x
        selectMonth(Int(((position - plot.minX) * 11 / plot.width).rounded()))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            dragging = false
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123: selectMonth(selectedMonth - 1)
        case 124: selectMonth(selectedMonth + 1)
        case 53:
            var parent = superview
            while let view = parent, !view.acceptsFirstResponder { parent = view.superview }
            window?.makeFirstResponder(parent)
        default: super.keyDown(with: event)
        }
    }

    private func color(_ point: ReplayArtistTimeline.Point) -> NSColor {
        let index = CGFloat(timeline.colorIndices[point.name] ?? 0)
        return NSColor(calibratedHue: (0.71 + index * 0.618034).truncatingRemainder(dividingBy: 1),
                       saturation: 0.51, brightness: 0.98, alpha: 1)
    }

    private func label(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor,
                       alignment: NSTextAlignment = .left) {
        let value = NSAttributedString(string: text, attributes: [
            .font: Typography.system(size, .medium), .foregroundColor: color
        ])
        let offset = alignment == .center ? value.size().width / 2 : alignment == .right ? value.size().width : 0
        value.draw(at: CGPoint(x: point.x - offset, y: point.y - value.size().height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        Theme.hairline.withAlphaComponent(0.55).setFill()
        CGRect(x: sidebar, y: 16, width: 1, height: bounds.height - 32).fill()
        let titleSize: CGFloat = compact ? 16 : 20
        label("Top artists by month", at: .init(x: gutter, y: 29), size: titleSize, color: Theme.replayInk)
        label(heading, at: .init(x: sidebar + gutter, y: 29), size: titleSize, color: Theme.accentPale)
        label("Drag or use ← →   ·   Line width shows share of listening time",
              at: .init(x: gutter, y: bounds.height - 20), size: compact ? 11 : 13, color: Theme.textSecondary)
        let width = min(46, plot.width / 12)
        Theme.raspberryTint.setFill()
        NSBezierPath(roundedRect: CGRect(x: x(selectedMonth) - width / 2, y: plot.minY - 17,
                                         width: width, height: plot.height + 57),
                     xRadius: 10, yRadius: 10).fill()
        for rank in 1...5 {
            Theme.hairline.withAlphaComponent(0.45).setFill()
            CGRect(x: plot.minX, y: y(rank), width: plot.width, height: 1).fill()
            label("\(rank)", at: .init(x: gutter, y: y(rank)), size: 13, color: Theme.textSecondary)
        }
        for i in timeline.months.indices {
            let missing = timeline.months[i] == nil
            label(ReplayStoryFormat.monthShortName(i + 1), at: .init(x: x(i), y: plot.maxY + 27), size: compact ? 10 : 12,
                  color: i == selectedMonth ? Theme.replayInk : missing ? Theme.replayTertiary : Theme.textSecondary, alignment: .center)
        }
        drawPaths()
        drawDetails()
    }

    private func drawPaths() {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: CGRect(x: plot.minX - 12, y: 0, width: (plot.width + 24) * reveal, height: bounds.height)).addClip()
        let lineAlpha: CGFloat = dragging ? 0.34 : 0.72
        let mutedDotAlpha: CGFloat = dragging ? 0.42 : 0.92
        for link in timeline.links {
            let i = link.startMonth
            let mid = (x(i) + x(i + 1)) / 2
            let path = NSBezierPath()
            path.move(to: .init(x: x(i), y: y(link.start.rank)))
            path.curve(to: .init(x: x(i + 1), y: y(link.end.rank)),
                       controlPoint1: .init(x: mid, y: y(link.start.rank)),
                       controlPoint2: .init(x: mid, y: y(link.end.rank)))
            path.lineWidth = 1.5 + 8 * sqrt((link.start.share + link.end.share) / 2)
            color(link.start).withAlphaComponent(lineAlpha).setStroke()
            path.stroke()
        }
        for (i, slot) in timeline.months.enumerated() {
            for point in slot?.artists ?? [] {
                let isSelected = i == selectedMonth
                let radius: CGFloat = isSelected ? 7 : 4.5
                let dot = NSBezierPath(ovalIn: CGRect(x: x(i) - radius, y: y(point.rank) - radius,
                                                       width: 2 * radius, height: 2 * radius))
                color(point).withAlphaComponent(isSelected ? 1.0 : mutedDotAlpha).setFill()
                dot.fill()
                if isSelected {
                    Theme.replayInk.setStroke()
                    dot.lineWidth = 2
                    dot.stroke()
                }
            }
        }
    }

    private func drawDetails() {
        let left = sidebar + gutter
        guard let month else {
            label("No monthly data", at: .init(x: left, y: y(1)), size: 14, color: Theme.textSecondary)
            return
        }
        for point in month.artists {
            color(point).setFill()
            NSBezierPath(ovalIn: CGRect(x: left, y: y(point.rank) - 5, width: 10, height: 10)).fill()
            label(percent(point.share), at: .init(x: bounds.width - gutter, y: y(point.rank)),
                  size: compact ? 12 : 14, color: Theme.textSecondary, alignment: .right)
        }
        if month.topSong != nil {
            label("TOP SONG", at: .init(x: left, y: bounds.height - 47), size: 10, color: Theme.textSecondary)
        }
    }
}
