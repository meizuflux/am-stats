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

