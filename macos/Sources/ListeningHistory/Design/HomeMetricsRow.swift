import AppKit

// MARK: - Shared Home Layout & Hover Tracking Helpers

enum HomeLayout {
    static let metricsHeight: CGFloat = 78
    static let metricsCompactThreshold: CGFloat = 720
    static let secondaryMetricAlpha: CGFloat = 0.86

    static let chartsHeight: CGFloat = 215
    static let chartsStackThreshold: CGFloat = 700
    static let chartsGutter: CGFloat = 24

    static let rankingRowHeight: CGFloat = 50
    static let rankingArtworkSize: CGFloat = 40
    static let rankingColumnGutter: CGFloat = 48
    static let rankingsStackThreshold: CGFloat = 600

    static let genreWideThreshold: CGFloat = 600
    static let genreDonutSize = NSSize(width: 240, height: 184)
}

private enum HomeMetricHoverMetrics {
    static let horizontalPadding: CGFloat = 15
    static let verticalPadding: CGFloat = 9
    static let cornerRadius: CGFloat = 13
    static let chevronGap: CGFloat = 8
}

@MainActor
enum HomeHoverTracker {
    /// Ensures an enter/exit tracking area is installed and returns whether the pointer is
    /// currently inside the view's visible clipped rect after scroll/layout.
    static func refresh(
        on view: NSView,
        replacing existing: inout NSTrackingArea?,
        options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
    ) -> Bool {
        // AppKit keeps .inVisibleRect areas in sync through scrolling and layout.
        if existing?.options != options {
            if let existing { view.removeTrackingArea(existing) }
            let area = NSTrackingArea(rect: .zero, options: options, owner: view, userInfo: nil)
            view.addTrackingArea(area)
            existing = area
        }
        guard let window = view.window, !view.isHidden else { return false }
        let local = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.visibleRect.contains(local)
    }
}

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
    struct Style: Equatable, Sendable {
        let valueSize: CGFloat
        let valueWeight: NSFont.Weight
        let valueAlpha: CGFloat
        let deltaSize: CGFloat
        let labelSpacing: CGFloat

        static let primary = Style(
            valueSize: 36,
            valueWeight: .bold,
            valueAlpha: 1.0,
            deltaSize: 11.5,
            labelSpacing: 1
        )
        static let secondary = Style(
            valueSize: 30,
            valueWeight: .semibold,
            valueAlpha: HomeLayout.secondaryMetricAlpha,
            deltaSize: 11,
            labelSpacing: 2
        )
    }

    private let titleLabel = NSTextField(labelWithString: "")
    private let hoverChevron = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "—")
    private let footnoteLabel = NSTextField(labelWithString: "")
    private let comparisonLabel = NSTextField(labelWithString: "")
    private let valueRow = NSStackView()
    private let contentStack = NSStackView()
    private let glassBacking: LiquidGlassSurfaceView
    private var isHovered = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    var onPress: (() -> Void)?
    var environmentOverride: HomeInteractionEnvironment?
    private var isInteractive = false
    private let style: Style

    init(title: String, style: Style) {
        self.style = style
        glassBacking = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: HomeMetricHoverMetrics.cornerRadius,
            tintColor: nil,
            interactive: false,
            fallbackMaterial: .hudWindow,
            fallbackColor: Theme.surfaceRaised,
            fallbackBorderColor: Theme.borderSubtle,
            fallbackBorderWidth: 0.75,
            groupingSpacing: nil
        ))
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

        valueLabel.font = FontSupport.monospacedDigit(size: style.valueSize, weight: style.valueWeight)
        valueLabel.textColor = Theme.textPrimary.withAlphaComponent(style.valueAlpha)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        comparisonLabel.font = FontSupport.monospacedDigit(size: style.deltaSize, weight: .semibold)
        comparisonLabel.textColor = Theme.textTertiary
        comparisonLabel.lineBreakMode = .byTruncatingTail
        comparisonLabel.isHidden = true
        comparisonLabel.setContentHuggingPriority(.required, for: .horizontal)
        comparisonLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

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

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = style.labelSpacing
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(valueRow)
        contentStack.addArrangedSubview(footnoteLabel)
        addSubview(contentStack)
        glassBacking.translatesAutoresizingMaskIntoConstraints = true
        glassBacking.layer?.opacity = 0
        glassBacking.isHidden = true
        addSubview(glassBacking, positioned: .below, relativeTo: contentStack)

        hoverChevron.translatesAutoresizingMaskIntoConstraints = false
        hoverChevron.contentTintColor = Theme.textTertiary
        hoverChevron.isHidden = true
        if let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) {
            chevron.isTemplate = true
            hoverChevron.image = chevron
        }
        addSubview(hoverChevron)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: hoverChevron.leadingAnchor, constant: -HomeMetricHoverMetrics.chevronGap),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 2),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -2),

            hoverChevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverChevron.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            hoverChevron.widthAnchor.constraint(equalToConstant: 10),
            hoverChevron.heightAnchor.constraint(equalToConstant: 12)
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
        valueLabel.textColor = isDimmed ? Theme.textTertiary : Theme.textPrimary.withAlphaComponent(style.valueAlpha)
        footnoteLabel.stringValue = footnote
        footnoteLabel.textColor = isDimmed ? Theme.textTertiary : Theme.textSecondary
        if let delta, !delta.text.isEmpty {
            // Keep the inline delta compact ("−4%", "+17%") so it never truncates;
            // the comparison period suffix lives once in the header and full text in VoiceOver.
            let compact = delta.text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? delta.text
            comparisonLabel.stringValue = compact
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
        toolTip = nil
        setAccessibilityRole(interactive ? .button : .staticText)
        let parts = [title, value, delta?.text, footnote].compactMap { $0 }.filter { !$0.isEmpty }
        setAccessibilityLabel(parts.joined(separator: ", "))
        setAccessibilityHelp(help)
        needsLayout = true
        updateHoverAppearance()
    }

    override func layout() {
        super.layout()
        updateBackingFrame()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? super.hitTest(point) : nil
    }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        updateHoverAppearance()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        updateHoverAppearance()
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isHovered = false
            isKeyboardFocused = false
            updateHoverAppearance()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HomeHoverTracker.refresh(on: self, replacing: &trackingArea)
        let nextHover = isInteractive && inside
        if nextHover != isHovered {
            isHovered = nextHover
            updateHoverAppearance()
        }
    }

    var suspendHover = false

    func clearHover() {
        if isHovered {
            isHovered = false
            updateHoverAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !suspendHover else { return }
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

    private func updateBackingFrame() {
        let content = contentStack.frame
        guard content.width > 0, content.height > 0 else { backingFrame = .zero; return }
        let chevron = hoverChevron.frame
        let minY = min(content.minY, chevron.minY)
        let maxY = max(content.maxY, chevron.maxY)
        let right = max(content.maxX, chevron.maxX)
        let padH = HomeMetricHoverMetrics.horizontalPadding
        let padV = HomeMetricHoverMetrics.verticalPadding
        backingFrame = NSRect(x: content.minX - padH, y: minY - padV,
                              width: right - content.minX + padH * 2,
                              height: maxY - minY + padV * 2).integral
        glassBacking.frame = backingFrame
    }

    private func updateHoverAppearance() {
        let env = environmentOverride ?? .current
        let kind = LiquidGlassPolicy.surfaceKind(
            osSupportsGlass: LiquidGlassPolicy.osSupportsGlass,
            reduceTransparency: env.reduceTransparency,
            increaseContrast: env.increaseContrast,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
        if glassBacking.effectiveSurfaceKind != kind { glassBacking.applySurface(kind: kind) }
        let active = isInteractive && (isHovered || isKeyboardFocused)
        hoverChevron.isHidden = !active
        glassBacking.isHidden = !active
        layer?.backgroundColor = NSColor.clear.cgColor
        guard let backingLayer = glassBacking.layer else { return }
        HomeInteraction.setOpacity(backingLayer, to: active ? 1 : 0, inDuration: 0.14, outDuration: 0.18,
            curve: active ? .enter : .exit, key: "home.metric.glass", environment: env,
            windowVisible: window?.isVisible == true)
    }

    private var backingFrame: NSRect = .zero
    var backingOpacityForTesting: Float { glassBacking.layer?.opacity ?? 0 }
    var backingFrameForTesting: NSRect { backingFrame }
    var contentFrameForTesting: NSRect { contentStack.frame }
    var chevronFrameForTesting: NSRect { hoverChevron.frame }
    var backingSurfaceKindForTesting: LiquidGlassSurfaceKind { glassBacking.effectiveSurfaceKind }
    var backingAnimationForTesting: CAAnimation? { glassBacking.layer?.animation(forKey: "home.metric.glass") }
    var isKeyboardFocusedForTesting: Bool { isKeyboardFocused }
    var isChevronHiddenForTesting: Bool { hoverChevron.isHidden }
    var isBackingHiddenForTesting: Bool { glassBacking.isHidden }
}

// MARK: - Quiet Editorial Context Header Above KPIs

@MainActor
final class HomeHeaderView: NSView {
    var onClearArtistFilter: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let spanLabel = NSTextField(labelWithString: "")
    private let coverageLabel = NSTextField(labelWithString: "")
    private let filterChip = FilterChipButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = FontSupport.system(size: 22, weight: .bold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        spanLabel.font = FontSupport.system(size: 12.5, weight: .regular)
        spanLabel.textColor = Theme.textTertiary
        spanLabel.lineBreakMode = .byTruncatingTail
        spanLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        coverageLabel.font = FontSupport.system(size: 11.5, weight: .medium)
        coverageLabel.textColor = Theme.textTertiary
        coverageLabel.lineBreakMode = .byTruncatingTail
        coverageLabel.isHidden = true
        coverageLabel.setContentHuggingPriority(.required, for: .horizontal)

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true
        filterChip.translatesAutoresizingMaskIntoConstraints = false

        let left = NSStackView(views: [titleLabel, spanLabel])
        left.orientation = .horizontal
        left.alignment = .firstBaseline
        left.spacing = 10
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = NSStackView(views: [coverageLabel, filterChip])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 10
        right.detachesHiddenViews = true
        right.translatesAutoresizingMaskIntoConstraints = false

        addSubview(left)
        addSubview(right)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            left.leadingAnchor.constraint(equalTo: leadingAnchor),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: trailingAnchor),
            right.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }

    func update(title: String, span: String, coverageNote: String?, activeArtist: String?) {
        titleLabel.stringValue = title
        spanLabel.stringValue = span
        spanLabel.isHidden = span.isEmpty
        if let coverageNote, !coverageNote.isEmpty {
            coverageLabel.stringValue = coverageNote
            coverageLabel.isHidden = false
        } else {
            coverageLabel.stringValue = ""
            coverageLabel.isHidden = true
        }
        if let activeArtist, !activeArtist.isEmpty {
            filterChip.setArtist(activeArtist)
            filterChip.isHidden = false
        } else {
            filterChip.isHidden = true
        }
    }
}

@MainActor
final class HomeMetricsRow: NSView {
    var onOpenPlays: (() -> Void)?
    var onOpenArtists: (() -> Void)?
    var onOpenSongs: (() -> Void)?
    var onClearArtistFilter: (() -> Void)?

    private let listeningMetric = HomeMetricButton(title: "Listening time", style: .primary)
    private let playsMetric = HomeMetricButton(title: "Total plays", style: .secondary)
    private let artistsMetric = HomeMetricButton(title: "Unique artists", style: .secondary)
    private let songsMetric = HomeMetricButton(title: "Unique songs", style: .secondary)

    private let div1 = HairlineView(axis: .vertical, color: Theme.hairline)
    private let div2 = HairlineView(axis: .vertical, color: Theme.hairline)
    private let div3 = HairlineView(axis: .vertical, color: Theme.hairline)

    private var wideConstraints: [NSLayoutConstraint] = []
    private var compactConstraints: [NSLayoutConstraint] = []
    private var isCompact = false
    static let compactThreshold: CGFloat = HomeLayout.metricsCompactThreshold
    static let standardHeight: CGFloat = HomeLayout.metricsHeight

    var suspendHover = false {
        didSet {
            for metric in [listeningMetric, playsMetric, artistsMetric, songsMetric] {
                metric.suspendHover = suspendHover
            }
        }
    }

    func clearHover() {
        for metric in [listeningMetric, playsMetric, artistsMetric, songsMetric] {
            metric.clearHover()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        playsMetric.onPress = { [weak self] in self?.onOpenPlays?() }
        artistsMetric.onPress = { [weak self] in self?.onOpenArtists?() }
        songsMetric.onPress = { [weak self] in self?.onOpenSongs?() }

        for view in [listeningMetric, div1, playsMetric, div2, artistsMetric, div3, songsMetric] as [NSView] {
            addSubview(view)
        }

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
            songsMetric.widthAnchor.constraint(equalTo: playsMetric.widthAnchor)
        ]

        compactConstraints = [
            listeningMetric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -4),
            listeningMetric.topAnchor.constraint(equalTo: topAnchor),
            listeningMetric.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5, constant: -8),
            listeningMetric.heightAnchor.constraint(equalToConstant: 72),

            playsMetric.leadingAnchor.constraint(equalTo: listeningMetric.trailingAnchor, constant: 16),
            playsMetric.trailingAnchor.constraint(equalTo: trailingAnchor),
            playsMetric.topAnchor.constraint(equalTo: topAnchor),
            playsMetric.heightAnchor.constraint(equalToConstant: 72),

            artistsMetric.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -4),
            artistsMetric.topAnchor.constraint(equalTo: listeningMetric.bottomAnchor, constant: 12),
            artistsMetric.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5, constant: -8),
            artistsMetric.heightAnchor.constraint(equalToConstant: 72),
            artistsMetric.bottomAnchor.constraint(equalTo: bottomAnchor),

            songsMetric.leadingAnchor.constraint(equalTo: artistsMetric.trailingAnchor, constant: 16),
            songsMetric.trailingAnchor.constraint(equalTo: trailingAnchor),
            songsMetric.topAnchor.constraint(equalTo: playsMetric.bottomAnchor, constant: 12),
            songsMetric.heightAnchor.constraint(equalToConstant: 72),
            songsMetric.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]

        NSLayoutConstraint.activate(wideConstraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
    }
}
