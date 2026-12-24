import AppKit

/// Reusable album artwork tile with rounded corners, a crisp aspect-fill
/// image, and an opaque tonal monogram placeholder that stays legible when
/// Reduce Transparency is enabled.
///
/// The view does not perform network or file I/O; callers hand it an `NSImage`
/// (for example loaded through `ArtworkStore`). Layout is stable: `artwork`,
/// `monogram`, and `cornerStyle` only redraw when the value actually changes.
final class AlbumArtView: NSView {
    enum CornerStyle: Equatable {
        case rounded(radius: CGFloat)
        case circular
        case square
    }

    /// Local copy of the drawn image. Assigning the same image instance is a no-op.
    var artwork: NSImage? {
        didSet {
            guard artwork !== oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }

    /// Optional 1-2 character monogram shown when `artwork` is nil.
    var monogram: String {
        get { _monogram }
        set {
            let cleaned = Self.sanitizedMonogram(newValue)
            guard cleaned != _monogram else { return }
            _monogram = cleaned
            updateAccessibility()
            needsDisplay = true
        }
    }

    private var _monogram: String = ""

    var cornerStyle: CornerStyle = .rounded(radius: 10) {
        didSet {
            guard cornerStyle != oldValue else { return }
            needsDisplay = true
        }
    }

    /// Explicit VoiceOver label. When nil, a privacy-safe placeholder or
    /// artwork label is derived from state.
    var accessibilityText: String? {
        didSet {
            guard accessibilityText != oldValue else { return }
            updateAccessibility()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    convenience init(cornerStyle: CornerStyle = .rounded(radius: 10)) {
        self.init(frame: .zero)
        self.cornerStyle = cornerStyle
        updateAccessibility()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        updateAccessibility()
    }

    override var isFlipped: Bool { true }

    override var isOpaque: Bool { false }

    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 44) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if artwork == nil { needsDisplay = true }
    }

    private static func sanitizedMonogram(_ value: String) -> String {
        let letters = value.uppercased().filter { $0.isLetter || $0.isNumber }
        return String(letters.prefix(2))
    }

    private func updateAccessibility() {
        if let accessibilityText, !accessibilityText.isEmpty {
            setAccessibilityLabel(accessibilityText)
        } else if _monogram.isEmpty {
            setAccessibilityLabel("Album artwork placeholder")
        } else {
            setAccessibilityLabel("Album artwork placeholder \(_monogram)")
        }
        setAccessibilityHelp(artwork == nil ? "No local artwork available" : "Album artwork")
    }

    private func cornerPath(in rect: NSRect) -> NSBezierPath {
        switch cornerStyle {
        case .square:
            return NSBezierPath(rect: rect)
        case .circular:
            let radius = min(rect.width, rect.height) / 2
            return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        case .rounded(let radius):
            let clamped = max(0, min(radius, min(rect.width, rect.height) / 2))
            return NSBezierPath(roundedRect: rect, xRadius: clamped, yRadius: clamped)
        }
    }

    private func aspectFillRect(for imageSize: NSSize, in bounds: NSRect) -> NSRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current else { return }
        let path = cornerPath(in: bounds)
        context.saveGraphicsState()
        path.addClip()
        if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
            let target = aspectFillRect(for: artwork.size, in: bounds)
            artwork.draw(
                in: target,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
        } else {
            drawPlaceholder(in: bounds)
        }
        context.restoreGraphicsState()

        // Hairline edge keeps light artwork readable on light surfaces.
        NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
        let border = cornerPath(in: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    private func drawPlaceholder(in rect: NSRect) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let seed = _monogram.unicodeScalars.reduce(0) { (($0 &* 31) &+ Int($1.value)) & 0xFFFF }
        let hue = CGFloat(seed % 360) / 360
        // Opaque tonal fill in every mode; no materials or transparency needed.
        let saturation: CGFloat = reduceTransparency ? 0.30 : 0.38
        let brightness: CGFloat = isDark ? 0.34 : 0.86
        let fill = NSColor(
            calibratedHue: hue,
            saturation: saturation,
            brightness: brightness,
            alpha: 1
        )
        fill.setFill()
        NSBezierPath(rect: rect).fill()

        guard !_monogram.isEmpty else { return }
        let side = min(rect.width, rect.height)
        let fontSize = max(9, min(side * 0.36, 64))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textColor = isDark
            ? NSColor(calibratedWhite: 0.96, alpha: 1)
            : NSColor(calibratedWhite: 0.18, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .kern: fontSize * 0.02
        ]
        let string = NSAttributedString(string: _monogram, attributes: attributes)
        let size = string.size()
        let origin = NSPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )
        string.draw(at: origin)
    }
}
