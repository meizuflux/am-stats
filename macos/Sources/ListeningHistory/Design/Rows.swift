import AppKit

// MARK: - Genre Legend Row (calm inline swatch + hairline bar)

final class GenreRowView: NSView {
    private var genre: GenreStat?
    var genreKey: String? { genre?.key }
    var onSelectGenre: ((GenreStat) -> Void)? {
        didSet {
            updateHoverAppearance()
            window?.invalidateCursorRects(for: self)
        }
    }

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
        applyColors()
        updateHoverAppearance()
        if wasInteractive != isInteractive {
            window?.invalidateCursorRects(for: self)
        }
        needsLayout = true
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
        let inside = HomeHoverTracker.refresh(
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
        let wash = HomeInteractionEnvironment.current.reduceTransparency
            ? Theme.surfaceHover
            : NSColor.white.withAlphaComponent(HomeInteractionMetrics.rowHoverWhite)
        layer?.backgroundColor = showsHover ? resolvedCGColor(wash) : NSColor.clear.cgColor
        applyColors()
    }

    var isRowHoverActiveForTesting: Bool { showsHover }
    var dotColorForTesting: CGColor? { dot.layer?.backgroundColor }
    var fillColorForTesting: CGColor? { fill.layer?.backgroundColor }
}
