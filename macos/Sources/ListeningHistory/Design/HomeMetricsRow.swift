import AppKit

// MARK: - Compact Flat Home Metrics Row (~78pt, no bordered cards)

struct HomeMetricDelta: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case up
        case down
        case flat
    }

    let text: String
    let direction: Direction
}

struct HomeMetricsData: Equatable, Sendable {
    let listeningTime: String
    let listeningFootnote: String
    let listeningDelta: HomeMetricDelta?
    let listeningHelp: String

    let totalPlays: String
    let playsFootnote: String
    let playsDelta: HomeMetricDelta?
    let playsAvailable: Bool
    let playsHelp: String

    let uniqueArtists: String
    let artistsFootnote: String
    let artistsDelta: HomeMetricDelta?
    let artistsHelp: String

    let uniqueSongs: String
    let songsFootnote: String
    let songsDelta: HomeMetricDelta?
    let songsAvailable: Bool
    let songsHelp: String

    let activeArtistFilter: String?
}

@MainActor
final class HomeMetricButton: NSControl {
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "—")
    private let footnoteLabel = NSTextField(labelWithString: "")
    private let comparisonLabel = NSTextField(labelWithString: "")
    private let valueRow = NSStackView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    var onPress: (() -> Void)?
    private var isInteractive = false
    private let isPrimary: Bool

    init(title: String, isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        focusRingType = .exterior
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.attributedStringValue = NSAttributedString(
            string: title.uppercased(),
            attributes: [
                .font: FontSupport.system(size: 10, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 0.7
            ]
        )
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = FontSupport.monospacedDigit(size: isPrimary ? 36 : 30, weight: isPrimary ? .bold : .semibold)
        valueLabel.textColor = isPrimary ? Theme.textPrimary : Theme.textPrimary.withAlphaComponent(0.86)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        comparisonLabel.font = FontSupport.monospacedDigit(size: isPrimary ? 11.5 : 11, weight: .semibold)
        comparisonLabel.textColor = Theme.textTertiary
        comparisonLabel.lineBreakMode = .byTruncatingTail
        comparisonLabel.isHidden = true
        comparisonLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        comparisonLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        footnoteLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        footnoteLabel.textColor = Theme.textSecondary
        footnoteLabel.lineBreakMode = .byTruncatingTail
        footnoteLabel.maximumNumberOfLines = 1
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueRow.orientation = .horizontal
        valueRow.alignment = .firstBaseline
        valueRow.spacing = 7
        valueRow.addArrangedSubview(valueLabel)
        valueRow.addArrangedSubview(comparisonLabel)

        let stack = NSStackView(views: [titleLabel, valueRow, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = isPrimary ? 1 : 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -2)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        title: String,
        value: String,
        footnote: String,
        delta: HomeMetricDelta? = nil,
        interactive: Bool,
        help: String,
        isDimmed: Bool = false
    ) {
        valueLabel.stringValue = value
        if isDimmed {
            valueLabel.textColor = Theme.textTertiary
        } else {
            valueLabel.textColor = isPrimary ? Theme.textPrimary : Theme.textPrimary.withAlphaComponent(0.86)
        }
        footnoteLabel.stringValue = footnote
        footnoteLabel.textColor = isDimmed ? Theme.textTertiary : Theme.textSecondary
        if let delta, !delta.text.isEmpty {
            comparisonLabel.stringValue = delta.text
            switch delta.direction {
            case .up: comparisonLabel.textColor = Theme.successText
            case .down: comparisonLabel.textColor = Theme.raspberrySoft
            case .flat: comparisonLabel.textColor = Theme.textTertiary
            }
            comparisonLabel.isHidden = false
        } else {
            comparisonLabel.stringValue = ""
            comparisonLabel.isHidden = true
        }
        let wasInteractive = isInteractive
        isInteractive = interactive
        if wasInteractive != interactive {
            window?.invalidateCursorRects(for: self)
        }
        toolTip = help
        setAccessibilityRole(interactive ? .button : .staticText)
        let parts = [title, value, delta?.text, footnote].compactMap { $0 }.filter { !$0.isEmpty }
        setAccessibilityLabel(parts.joined(separator: ", "))
        setAccessibilityHelp(help)
        updateHoverAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isInteractive else { return }
        isHovered = true
        updateHoverAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered {
            isHovered = false
            updateHoverAppearance()
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isInteractive }

    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
    }

    override func keyDown(with event: NSEvent) {
        if isInteractive && (event.keyCode == 36 || event.keyCode == 49) { // Return / Space
            onPress?()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractive else { return false }
        onPress?()
        return true
    }

    override func resetCursorRects() {
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private func updateHoverAppearance() {
        if isInteractive && isHovered {
            setLayerBackground(Theme.surfaceHover.withAlphaComponent(0.65))
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

@MainActor
final class HomeMetricsRow: NSView {
    var onOpenPlays: (() -> Void)?
    var onOpenArtists: (() -> Void)?
    var onOpenSongs: (() -> Void)?
    var onClearArtistFilter: (() -> Void)?

    private let listeningMetric = HomeMetricButton(title: "Listening time", isPrimary: true)
    private let playsMetric = HomeMetricButton(title: "Total plays", isPrimary: false)
    private let artistsMetric = HomeMetricButton(title: "Unique artists", isPrimary: false)
    private let songsMetric = HomeMetricButton(title: "Unique songs", isPrimary: false)
    private let filterChip = FilterChipButton()

    private let div1 = HairlineView(axis: .vertical, color: Theme.hairline)
    private let div2 = HairlineView(axis: .vertical, color: Theme.hairline)
    private let div3 = HairlineView(axis: .vertical, color: Theme.hairline)

    private var wideConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []
    private var songsTrailingToChip: NSLayoutConstraint?
    private var isCompact = false
    static let compactThreshold: CGFloat = 720
    static let standardHeight: CGFloat = 78

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        playsMetric.onPress = { [weak self] in self?.onOpenPlays?() }
        artistsMetric.onPress = { [weak self] in self?.onOpenArtists?() }
        songsMetric.onPress = { [weak self] in self?.onOpenSongs?() }

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true
        filterChip.translatesAutoresizingMaskIntoConstraints = false

        for view in [listeningMetric, div1, playsMetric, div2, artistsMetric, div3, songsMetric, filterChip] as [NSView] {
            addSubview(view)
        }

        let chipGap = songsMetric.trailingAnchor.constraint(lessThanOrEqualTo: filterChip.leadingAnchor, constant: -10)
        songsTrailingToChip = chipGap

        wideConstraints = [
            heightAnchor.constraint(equalToConstant: Self.standardHeight),

            listeningMetric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -4),
            listeningMetric.topAnchor.constraint(equalTo: topAnchor),
            listeningMetric.bottomAnchor.constraint(equalTo: bottomAnchor),
            listeningMetric.widthAnchor.constraint(greaterThanOrEqualTo: playsMetric.widthAnchor, multiplier: 1.32),

            div1.leadingAnchor.constraint(equalTo: listeningMetric.trailingAnchor, constant: 18),
            div1.centerYAnchor.constraint(equalTo: centerYAnchor),
            div1.heightAnchor.constraint(equalToConstant: 42),

            playsMetric.leadingAnchor.constraint(equalTo: div1.trailingAnchor, constant: 18),
            playsMetric.topAnchor.constraint(equalTo: topAnchor),
            playsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),

            div2.leadingAnchor.constraint(equalTo: playsMetric.trailingAnchor, constant: 18),
            div2.centerYAnchor.constraint(equalTo: centerYAnchor),
            div2.heightAnchor.constraint(equalToConstant: 42),

            artistsMetric.leadingAnchor.constraint(equalTo: div2.trailingAnchor, constant: 18),
            artistsMetric.topAnchor.constraint(equalTo: topAnchor),
            artistsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),
            artistsMetric.widthAnchor.constraint(equalTo: playsMetric.widthAnchor),

            div3.leadingAnchor.constraint(equalTo: artistsMetric.trailingAnchor, constant: 18),
            div3.centerYAnchor.constraint(equalTo: centerYAnchor),
            div3.heightAnchor.constraint(equalToConstant: 42),

            songsMetric.leadingAnchor.constraint(equalTo: div3.trailingAnchor, constant: 18),
            songsMetric.trailingAnchor.constraint(equalTo: trailingAnchor),
            songsMetric.topAnchor.constraint(equalTo: topAnchor),
            songsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),
            songsMetric.widthAnchor.constraint(equalTo: playsMetric.widthAnchor),

            filterChip.trailingAnchor.constraint(equalTo: trailingAnchor),
            filterChip.topAnchor.constraint(equalTo: topAnchor, constant: 2)
        ]

        compactConstraints = [
            listeningMetric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -4),
            listeningMetric.topAnchor.constraint(equalTo: topAnchor),
            listeningMetric.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5, constant: -8),
            listeningMetric.heightAnchor.constraint(equalToConstant: 70),

            playsMetric.leadingAnchor.constraint(equalTo: listeningMetric.trailingAnchor, constant: 16),
            playsMetric.trailingAnchor.constraint(equalTo: trailingAnchor),
            playsMetric.topAnchor.constraint(equalTo: topAnchor),
            playsMetric.heightAnchor.constraint(equalToConstant: 70),

            artistsMetric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -4),
            artistsMetric.topAnchor.constraint(equalTo: listeningMetric.bottomAnchor, constant: 10),
            artistsMetric.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5, constant: -8),
            artistsMetric.heightAnchor.constraint(equalToConstant: 64),
            artistsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),

            songsMetric.leadingAnchor.constraint(equalTo: artistsMetric.trailingAnchor, constant: 16),
            songsMetric.trailingAnchor.constraint(equalTo: trailingAnchor),
            songsMetric.topAnchor.constraint(equalTo: playsMetric.bottomAnchor, constant: 10),
            songsMetric.heightAnchor.constraint(equalToConstant: 64),
            songsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),

            filterChip.trailingAnchor.constraint(equalTo: trailingAnchor),
            filterChip.topAnchor.constraint(equalTo: topAnchor, constant: 2)
        ]

        NSLayoutConstraint.activate(wideConstraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let shouldCompact = bounds.width < Self.compactThreshold
        if shouldCompact != isCompact {
            isCompact = shouldCompact
            div1.isHidden = shouldCompact
            div2.isHidden = shouldCompact
            div3.isHidden = shouldCompact
            NSLayoutConstraint.deactivate(shouldCompact ? wideConstraints : compactConstraints)
            NSLayoutConstraint.activate(shouldCompact ? compactConstraints : wideConstraints)
            songsTrailingToChip?.isActive = !shouldCompact && !filterChip.isHidden
            superview?.needsLayout = true
        }
    }

    func update(data: HomeMetricsData) {
        listeningMetric.configure(
            title: "Listening time",
            value: data.listeningTime,
            footnote: data.listeningFootnote,
            delta: data.listeningDelta,
            interactive: false,
            help: data.listeningHelp
        )
        playsMetric.configure(
            title: "Total plays",
            value: data.totalPlays,
            footnote: data.playsFootnote,
            delta: data.playsDelta,
            interactive: data.playsAvailable,
            help: data.playsHelp,
            isDimmed: !data.playsAvailable
        )
        artistsMetric.configure(
            title: "Unique artists",
            value: data.uniqueArtists,
            footnote: data.artistsFootnote,
            delta: data.artistsDelta,
            interactive: true,
            help: data.artistsHelp
        )
        songsMetric.configure(
            title: "Unique songs",
            value: data.uniqueSongs,
            footnote: data.songsFootnote,
            delta: data.songsDelta,
            interactive: data.songsAvailable,
            help: data.songsHelp,
            isDimmed: !data.songsAvailable
        )
        if let artist = data.activeArtistFilter, !artist.isEmpty {
            filterChip.setArtist(artist)
            filterChip.isHidden = false
            songsTrailingToChip?.isActive = !isCompact
        } else {
            filterChip.isHidden = true
            songsTrailingToChip?.isActive = false
        }
    }
}
