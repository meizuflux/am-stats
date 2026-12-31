import AppKit


final class GenreRowView: NSView {
    private var genre: GenreStat?
    var onSelectGenre: ((GenreStat) -> Void)? {
        didSet {
            updateHoverAppearance()
            updateAccessibility()
            window?.invalidateCursorRects(for: self)
        }
    }

    private var showsFocusRing = false

    private var isHovered = false {
        didSet { updateHoverAppearance() }
    }
    private var isPointerHovered = false {
        didSet { updateHoverAppearance() }
    }
    private var isInteractive: Bool {
        guard onSelectGenre != nil, let genre else { return false }
        return !genre.isOther && !genre.isUnknown
    }
    private var showsHover: Bool { isHovered || (isPointerHovered && isInteractive) }
    private var trackingArea: NSTrackingArea?

    private let dot = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")
    private let track = NSView()
    private let fill = NSView()
    private var fillWidthConstraint: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHighlighted(_ highlighted: Bool) {
        if isHovered != highlighted {
            isHovered = highlighted
        }
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        nameLabel.textColor = Theme.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .medium)
        durationLabel.textColor = Theme.textSecondary
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        shareLabel.textColor = Theme.textPrimary
        shareLabel.alignment = .right
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        track.wantsLayer = true
        track.layer?.cornerRadius = 1.5
        track.translatesAutoresizingMaskIntoConstraints = false

        fill.wantsLayer = true
        fill.layer?.cornerRadius = 1.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        [dot, nameLabel, durationLabel, shareLabel, track].forEach { addSubview($0) }
        [dot, nameLabel, durationLabel, shareLabel, track, fill].forEach { $0.setAccessibilityElement(false) }
        setAccessibilityElement(true)

        let widthC = fill.widthAnchor.constraint(equalToConstant: 4)
        fillWidthConstraint = widthC

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 29),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),

            shareLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            shareLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            shareLabel.widthAnchor.constraint(equalToConstant: 42),

            durationLabel.trailingAnchor.constraint(equalTo: shareLabel.leadingAnchor, constant: -8),
            durationLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),

            track.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 3),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            widthC
        ])
    }

    func configure(genre: GenreStat) {
        if self.genre == genre { return }
        let wasInteractive = isInteractive
        self.genre = genre
        nameLabel.stringValue = genre.name
        nameLabel.toolTip = genre.name
        durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: genre.milliseconds)
        shareLabel.stringValue = FormatSupport.formatPercent(genre.share)
        toolTip = genre.isOther
            ? "Other groups \(genre.memberCount) smaller genre\(genre.memberCount == 1 ? "" : "s")"
            : "\(genre.name) · \(FormatSupport.formatMinutes(milliseconds: genre.milliseconds))"
        updateAccessibility()
        applyColors()
        updateHoverAppearance()
        if wasInteractive != isInteractive {
            window?.invalidateCursorRects(for: self)
        }
        needsLayout = true
    }

    private func updateAccessibility() {
        guard let genre else {
            setAccessibilityLabel(nil)
            return
        }
        setAccessibilityLabel("\(genre.name), \(durationLabel.stringValue), \(shareLabel.stringValue)")
        setAccessibilityRole(isInteractive ? .button : .staticText)
    }

    override var acceptsFirstResponder: Bool { isInteractive }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        showsFocusRing = result
        needsDisplay = true
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        showsFocusRing = false
        needsDisplay = true
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsFocusRing else { return }
        let ringRect = bounds.insetBy(dx: 1.25, dy: 1.25)
        let ring = NSBezierPath(roundedRect: ringRect, xRadius: 6, yRadius: 6)
        Theme.focusRing.setStroke()
        ring.lineWidth = 2
        ring.stroke()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractive, let onSelectGenre, let genre else { return false }
        onSelectGenre(genre)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: // Return, keypad Enter, Space
            if !accessibilityPerformPress() {
                super.keyDown(with: event)
            }
        case 125: // Down arrow
            moveKeyboardFocus(delta: 1)
        case 126: // Up arrow
            moveKeyboardFocus(delta: -1)
        default:
            super.keyDown(with: event)
        }
    }

    private func moveKeyboardFocus(delta: Int) {
        guard let window, let superview else { return }
        let rows = superview.subviews
            .compactMap { $0 as? GenreRowView }
            .filter { !$0.isHidden && $0.isInteractive }
        guard let index = rows.firstIndex(where: { $0 === self }),
              rows.indices.contains(index + delta) else { return }
        window.makeFirstResponder(rows[index + delta])
    }

    private func applyColors() {
        guard let genre else { return }
        let color = Theme.genreColor(forKey: genre.key, name: genre.name)
        let active = showsHover
        let swatch = active ? (color.blended(withFraction: 0.16, of: .white) ?? color) : color
        dot.layer?.backgroundColor = resolvedCGColor(swatch)
        track.layer?.backgroundColor = resolvedCGColor(Theme.surfaceSubtle)
        fill.layer?.backgroundColor = resolvedCGColor(color.withAlphaComponent(active ? 1.0 : 0.80))
    }

    func refreshAppearance() {
        applyColors()
        updateHoverAppearance()
    }

    override func layout() {
        super.layout()
        let w = track.bounds.width
        if w > 0, let genre {
            fillWidthConstraint?.constant = max(4, w * CGFloat(genre.share))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HoverTracker.refresh(
            on: self,
            replacing: &trackingArea,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
        if !inside, isPointerHovered || isHovered {
            isPointerHovered = false
            isHovered = false
        }
    }

    var suspendHover = false

    override func mouseEntered(with event: NSEvent) {
        guard !suspendHover else { return }
        isPointerHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerHovered = false
        isHovered = false
    }

    private func clearHover() {
        if isPointerHovered || isHovered {
            isPointerHovered = false
            isHovered = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            clearHover()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func windowResignedKey() { clearHover() }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, let onSelectGenre, let genre else { return }
        onSelectGenre(genre)
    }

    override func resetCursorRects() {
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private func updateHoverAppearance() {
        guard genre != nil else { return }
        let wash = InteractionEnvironment.current.reduceTransparency
            ? Theme.surfaceHover
            : NSColor.white.withAlphaComponent(InteractionMetrics.rowHoverWhite)
        layer?.backgroundColor = showsHover ? resolvedCGColor(wash) : NSColor.clear.cgColor
        applyColors()
    }

    var isRowHoverActiveForTesting: Bool { showsHover }
}
