import AppKit

/// Flat horizontal share meter used for exposure and unattributed shares.
/// Accessibility: progress indicator with label and percentage value.
final class EraProgressBarView: NSView {
    var fraction: Double = 0 {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var fillColor: NSColor = EraPalette.iris { didSet { needsDisplay = true } }
    var trackColor: NSColor = EraPalette.meterTrack { didSet { needsDisplay = true } }
    private let barHeight: CGFloat

    init(height: CGFloat = 5, fillColor: NSColor = EraPalette.iris, trackColor: NSColor = EraPalette.meterTrack) {
        self.barHeight = height
        self.fillColor = fillColor
        self.trackColor = trackColor
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Share")
        updateAccessibilityValue()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateAccessibilityValue() {
        setAccessibilityValue(ListeningErasPresentation.percent(min(max(fraction, 0), 1)))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let radius = min(bounds.height / 2, 2)
        trackColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let clamped = min(max(fraction, 0), 1)
        guard clamped > 0 else { return }
        let width = max(min(bounds.width, bounds.height), bounds.width * CGFloat(clamped))
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, width), height: bounds.height)
        fillColor.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
    }
}

/// Centered-zero diverging bar scaled to the driver group's largest magnitude.
/// Retained for the app's era bar accessibility contract.
final class EraDivergingBarView: NSView {
    var delta: Double = 0 {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var maxMagnitude: Double = 1 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Listening share change")
        updateAccessibilityValue()
    }

    private func updateAccessibilityValue() {
        setAccessibilityValue(ListeningErasPresentation.signedPoints(delta))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 120, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let barHeight: CGFloat = 6
        let y = (bounds.height - barHeight) / 2
        EraPalette.meterTrack.setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: barHeight).fill()

        let midX = bounds.midX
        let halfWidth = max(1, bounds.width / 2 - 1)
        let norm = maxMagnitude > 0 ? min(abs(delta) / maxMagnitude, 1) : 0
        if norm > 0.001 {
            let length = max(3, halfWidth * CGFloat(norm))
            let color = delta >= 0 ? EraPalette.mint : EraPalette.coral
            let barRect = delta >= 0
                ? NSRect(x: midX, y: y, width: length, height: barHeight)
                : NSRect(x: midX - length, y: y, width: length, height: barHeight)
            color.setFill()
            barRect.fill()
        }
        EraPalette.meterZero.setFill()
        NSRect(x: midX - 0.5, y: y - 2, width: 1, height: barHeight + 4).fill()
    }
}

/// Diverging share-change bar with a 95% confidence whisker, used in the
/// "What changed" rows. Reads the delta as an image with a spoken value.
final class EraDriverPlotView: NSView {
    var delta: Double = 0 { didSet { needsDisplay = true } }
    var low: Double?
    var high: Double?
    var maxMagnitude: Double = 1 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Share change")
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let scale = max(maxMagnitude, 0.01)
        let midX = bounds.midX
        let half = max(1, bounds.width / 2 - 2)
        func x(_ value: Double) -> CGFloat {
            midX + CGFloat(max(-scale, min(scale, value)) / scale) * half
        }

        // Zero line and faint track for the +/- range.
        EraPalette.hairline.setStroke()
        let axis = NSBezierPath()
        axis.lineWidth = 1
        axis.move(to: NSPoint(x: bounds.minX, y: bounds.midY))
        axis.line(to: NSPoint(x: bounds.maxX, y: bounds.midY))
        axis.stroke()

        // Share-change bar.
        let barHalfHeight: CGFloat = 3
        let x0 = x(0)
        let x1 = x(delta)
        let barRect = NSRect(x: min(x0, x1), y: bounds.midY - barHalfHeight, width: abs(x1 - x0), height: barHalfHeight * 2)
        (delta >= 0 ? EraPalette.mint : EraPalette.coral).setFill()
        barRect.fill()

        // 95% confidence whisker.
        if let low, let high {
            let lx = x(low)
            let hx = x(high)
            let whisker = NSBezierPath()
            whisker.lineWidth = 1.5
            let color = EraPalette.paper.withAlphaComponent(0.72)
            color.setStroke()
            whisker.move(to: NSPoint(x: lx, y: bounds.midY - 6))
            whisker.line(to: NSPoint(x: lx, y: bounds.midY + 6))
            whisker.move(to: NSPoint(x: hx, y: bounds.midY - 6))
            whisker.line(to: NSPoint(x: hx, y: bounds.midY + 6))
            whisker.move(to: NSPoint(x: min(lx, hx), y: bounds.midY))
            whisker.line(to: NSPoint(x: max(lx, hx), y: bounds.midY))
            whisker.stroke()
        }

        // Center tick on top so zero stays legible.
        EraPalette.ash.setFill()
        NSRect(x: midX - 0.5, y: bounds.midY - 7, width: 1, height: 14).fill()
    }
}

/// Flat metric readout with an optional thin meter. Kept for the existing
/// era metric-tile accessibility contract and reused as a compact figure.
final class EraMetricTileView: NSView {
    let caption: String
    let valueLabel = NSTextField(labelWithString: "")
    let bar: EraProgressBarView

    init(caption: String, valueText: String, fraction: Double, barColor: NSColor) {
        self.caption = caption
        self.bar = EraProgressBarView(height: 4, fillColor: barColor, trackColor: EraPalette.meterTrack)
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        refreshAppearance()

        let captionLabel = eraLabel(caption, font: EraType.text(11.5, .medium), color: EraPalette.ash)
        valueLabel.stringValue = valueText
        valueLabel.font = EraType.figures(18, .semibold)
        valueLabel.textColor = EraPalette.paper
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.fraction = fraction
        bar.setAccessibilityLabel("\(caption), \(valueText)")

        let stack = NSStackView(views: [captionLabel, valueLabel, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(7, after: valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(caption), \(valueText)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        valueLabel.textColor = EraPalette.paper
    }
}
