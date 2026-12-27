import AppKit

/// Borderless button that shows a pointing-hand cursor when enabled and visible.
final class HomeLinkButton: NSButton {
    override func resetCursorRects() {
        if isEnabled && !isHidden {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { window?.invalidateCursorRects(for: self) }
        }
    }
}

final class HomeRankingColumn: NSStackView {
    var onSelect: ((MusicRoute) -> Void)? {
        didSet {
            let interactive = onSelect != nil
            for row in rowViews { row.isInteractive = interactive }
        }
    }
    var onSeeAll: (() -> Void)? {
        didSet {
            seeAll.isHidden = isShowingLoading || onSeeAll == nil || totalItemCount <= currentLimit
        }
    }
    var environmentOverride: HomeInteractionEnvironment? { didSet { for row in rowViews { row.environmentOverride = environmentOverride } } }

    private var totalItemCount = 0
    private var currentLimit = 5
    private var visibleItems: [HomeRankItem] = []
    private var rowViews: [HomeRankButton] = []
    private weak var hoveredRow: HomeRankButton?
    private let seeAll = HomeLinkButton(title: "See all", target: nil, action: nil)
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyActionButton = HomeLinkButton(title: "", target: nil, action: nil)
    private let loadingView: ObsidianLoadingWellView
    private var isShowingLoading = false
    private var onEmptyAction: (() -> Void)?
    private let artworkStyle: AlbumArtView.CornerStyle

    init(title: String, artworkStyle: AlbumArtView.CornerStyle = .rounded(radius: 6)) {
        self.artworkStyle = artworkStyle
        loadingView = ObsidianLoadingWellView(
            pattern: .rankingRows(count: 5, artworkCircular: artworkStyle == .circular),
            accessibilityLabel: "Loading \(title.lowercased())"
        )
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        detachesHiddenViews = true

        let heading = NSTextField(labelWithString: title)
        heading.font = FontSupport.system(size: 14.5, weight: .semibold)
        heading.textColor = Theme.textPrimary
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        seeAll.isBordered = false
        seeAll.font = FontSupport.system(size: 12, weight: .medium)
        seeAll.contentTintColor = Theme.raspberryDeep
        seeAll.focusRingType = .exterior
        seeAll.target = self
        seeAll.action = #selector(showAll)
        seeAll.setAccessibilityLabel("See all \(title)")
        seeAll.isHidden = true

        subtitleLabel.font = FontSupport.system(size: 11, weight: .regular)
        subtitleLabel.textColor = Theme.textTertiary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isHidden = true
        subtitleLabel.setContentCompressionResistancePriority(.init(100), for: .horizontal)

        let header = NSStackView(views: [heading, subtitleLabel, NSView(), seeAll])
        header.alignment = .firstBaseline
        header.spacing = 8
        header.setContentHuggingPriority(.required, for: .vertical)
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        header.heightAnchor.constraint(equalToConstant: 24).isActive = true
        setCustomSpacing(8, after: header)

        loadingView.translatesAutoresizingMaskIntoConstraints = false
        loadingView.isHidden = true
        addArrangedSubview(loadingView)
        loadingView.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        emptyLabel.font = FontSupport.system(size: 12, weight: .regular)
        emptyLabel.textColor = Theme.textTertiary
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.isHidden = true
        addArrangedSubview(emptyLabel)
        emptyLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        emptyActionButton.isBordered = false
        emptyActionButton.font = FontSupport.system(size: 12, weight: .semibold)
        emptyActionButton.contentTintColor = Theme.raspberryDeep
        emptyActionButton.focusRingType = .exterior
        emptyActionButton.target = self
        emptyActionButton.action = #selector(emptyActionPressed)
        emptyActionButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func showAll() { onSeeAll?() }
    @objc private func emptyActionPressed() { onEmptyAction?() }

    func clearHover() {
        hoveredRow?.setHovered(false)
        hoveredRow = nil
    }

    private static func isLoadingMessage(_ message: String?) -> Bool {
        guard let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return trimmed.hasPrefix("Loading ")
    }

    var isLoadingForTesting: Bool { isShowingLoading }
    var loadingViewForTesting: ObsidianLoadingWellView { loadingView }

    func setSubtitle(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        subtitleLabel.stringValue = trimmed
        subtitleLabel.isHidden = trimmed.isEmpty
    }

    func update(
        items: [HomeRankItem],
        limit: Int,
        covers: CoverLibrary?,
        emptyMessage: String? = nil,
        emptyActionTitle: String? = nil,
        onEmptyAction: (() -> Void)? = nil,
        loading: Bool = false
    ) {
        totalItemCount = items.count
        currentLimit = limit
        let visible = Array(items.prefix(max(0, limit)))
        let effectiveLoading = visible.isEmpty && (loading || Self.isLoadingMessage(emptyMessage))
        if effectiveLoading != isShowingLoading || loadingView.isHidden == effectiveLoading {
            isShowingLoading = effectiveLoading
            loadingView.isHidden = !effectiveLoading
            loadingView.setLoading(effectiveLoading)
        }
        if effectiveLoading {
            seeAll.isHidden = true
            emptyLabel.isHidden = true
            self.onEmptyAction = nil
            emptyActionButton.isHidden = true
            if emptyActionButton.superview === self {
                removeArrangedSubview(emptyActionButton)
                emptyActionButton.removeFromSuperview()
            }
            hoveredRow?.setHovered(false)
            hoveredRow = nil
            guard !visibleItems.isEmpty || rowViews.contains(where: { $0.superview === self }) else { return }
            visibleItems = []
            for row in rowViews {
                row.isHidden = true
                if row.superview === self {
                    removeArrangedSubview(row)
                    row.removeFromSuperview()
                }
            }
            return
        }
        seeAll.isHidden = onSeeAll == nil || items.count <= limit
        if let emptyMessage, visible.isEmpty {
            emptyLabel.stringValue = emptyMessage
            emptyLabel.isHidden = false
            if let emptyActionTitle, let onEmptyAction {
                emptyActionButton.title = emptyActionTitle
                emptyActionButton.setAccessibilityLabel(emptyActionTitle)
                self.onEmptyAction = onEmptyAction
                if emptyActionButton.superview !== self {
                    addArrangedSubview(emptyActionButton)
                    setCustomSpacing(6, after: emptyLabel)
                }
                emptyActionButton.isHidden = false
            } else {
                self.onEmptyAction = nil
                emptyActionButton.isHidden = true
                if emptyActionButton.superview === self {
                    removeArrangedSubview(emptyActionButton)
                    emptyActionButton.removeFromSuperview()
                }
            }
        } else {
            emptyLabel.isHidden = true
            self.onEmptyAction = nil
            emptyActionButton.isHidden = true
            if emptyActionButton.superview === self {
                removeArrangedSubview(emptyActionButton)
                emptyActionButton.removeFromSuperview()
            }
        }
        guard visibleItems != visible else { return }
        visibleItems = visible
        hoveredRow?.setHovered(false)
        hoveredRow = nil

        // Pool HomeRankButton rows in memory while keeping only visible rows arranged.
        while rowViews.count < visible.count {
            let row = HomeRankButton(artworkStyle: artworkStyle)
            row.isInteractive = onSelect != nil
            row.environmentOverride = environmentOverride
            row.target = self
            row.action = #selector(selectRow(_:))
            row.onHoverChange = { [weak self, weak row] inside in
                guard let self, let row else { return }
                if inside {
                    if let previous = self.hoveredRow, previous !== row {
                        previous.setHovered(false)
                    }
                    self.hoveredRow = row
                } else if self.hoveredRow === row {
                    self.hoveredRow = nil
                }
            }
            rowViews.append(row)
        }
        for (idx, row) in rowViews.enumerated() {
            if idx < visible.count {
                let item = visible[idx]
                row.configure(rank: item.rank, item: item, artworkStyle: artworkStyle, covers: covers)
                row.isHidden = false
                if row.superview !== self {
                    addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
                }
            } else {
                row.isHidden = true
                if row.superview === self {
                    removeArrangedSubview(row)
                    row.removeFromSuperview()
                }
            }
        }
    }

    @objc private func selectRow(_ sender: HomeRankButton) {
        guard let route = sender.route else { return }
        onSelect?(route)
    }
}

final class HomeRankButton: NSButton {
    private(set) var route: MusicRoute?
    var isInteractive: Bool = true {
        didSet {
            guard oldValue != isInteractive else { return }
            focusRingType = isInteractive ? .exterior : .none
            setAccessibilityRole(isInteractive ? .button : .staticText)
            window?.invalidateCursorRects(for: self)
        }
    }
    var onHoverChange: ((Bool) -> Void)?
    var environmentOverride: HomeInteractionEnvironment?
    private let number = NSTextField(labelWithString: "")
    private let cover: AlbumArtView
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let labels = NSStackView()
    private let valueField = NSTextField(labelWithString: "")
    private let shareTrack = NSView()
    private let shareBarFill = NSView()
    private let highlightLayer = CALayer()
    private let sheen = HomeArtworkSheenView(frame: .zero)
    private var shareWidthConstraint: NSLayoutConstraint?
    private var shareRatio: CGFloat = 0
    private var isLeader = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var interactionEnvironment: HomeInteractionEnvironment { environmentOverride ?? .current }

    init(artworkStyle: AlbumArtView.CornerStyle) {
        cover = AlbumArtView(cornerStyle: artworkStyle)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        highlightLayer.cornerRadius = 7; highlightLayer.cornerCurve = .continuous; highlightLayer.opacity = 0
        layer?.insertSublayer(highlightLayer, at: 0)
        sheen.pin(to: cover)
        sheen.configure(cornerStyle: artworkStyle)
        title = ""
        isBordered = false
        focusRingType = .exterior

        number.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        number.textColor = Theme.textTertiary
        number.alignment = .right

        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        labels.detachesHiddenViews = true
        labels.setHuggingPriority(.defaultLow, for: .horizontal)
        labels.setClippingResistancePriority(.defaultLow, for: .horizontal)

        for (field, font, color) in [
            (titleField, FontSupport.system(size: 13, weight: .medium), Theme.textPrimary),
            (subtitleField, FontSupport.system(size: 11.5, weight: .regular), Theme.textSecondary)
        ] {
            field.font = font
            field.textColor = color
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labels.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        }

        valueField.font = FontSupport.monospacedDigit(size: 12, weight: .medium)
        valueField.textColor = Theme.textSecondary
        valueField.alignment = .right
        valueField.setContentHuggingPriority(.required, for: .horizontal)
        valueField.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [number, cover, labels, valueField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1).isActive = true
        }

        shareTrack.translatesAutoresizingMaskIntoConstraints = false
        shareTrack.setAccessibilityElement(false)
        shareBarFill.wantsLayer = true
        shareBarFill.layer?.cornerRadius = 1
        shareBarFill.layer?.cornerCurve = .continuous
        shareBarFill.translatesAutoresizingMaskIntoConstraints = false
        shareBarFill.setAccessibilityElement(false)
        shareTrack.addSubview(shareBarFill)
        addSubview(shareTrack, positioned: .below, relativeTo: number)

        let widthC = shareBarFill.widthAnchor.constraint(equalToConstant: 0)
        shareWidthConstraint = widthC

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: HomeLayout.rankingRowHeight),

            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            number.widthAnchor.constraint(equalToConstant: 18),

            cover.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8),
            cover.widthAnchor.constraint(equalToConstant: HomeLayout.rankingArtworkSize),
            cover.heightAnchor.constraint(equalToConstant: HomeLayout.rankingArtworkSize),
            labels.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(equalTo: valueField.leadingAnchor, constant: -10),
            valueField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),

            shareTrack.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            shareTrack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            shareTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            shareTrack.heightAnchor.constraint(equalToConstant: 2),

            shareBarFill.leadingAnchor.constraint(equalTo: shareTrack.leadingAnchor),
            shareBarFill.topAnchor.constraint(equalTo: shareTrack.topAnchor),
            shareBarFill.bottomAnchor.constraint(equalTo: shareTrack.bottomAnchor),
            widthC
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(rank: Int, item: HomeRankItem, artworkStyle: AlbumArtView.CornerStyle, covers: CoverLibrary?) {
        route = item.route
        shareRatio = CGFloat(max(0, min(1, item.shareRatio)))
        isLeader = rank == 1
        number.stringValue = String(rank)
        titleField.stringValue = item.title
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            subtitleField.stringValue = subtitle
            subtitleField.isHidden = false
        } else {
            subtitleField.stringValue = ""
            subtitleField.isHidden = true
        }
        valueField.stringValue = item.value
        let summary = [String(rank), item.title, item.subtitle, item.value]
            .compactMap { $0 }.joined(separator: ", ")
        setAccessibilityLabel(summary)

        if let song = item.song {
            cover.display(using: covers, id: song.id, title: song.title, artist: song.displayArtist)
            cover.accessibilityText = artworkStyle == .circular
                ? "Portrait artwork for \(item.title)"
                : "Cover artwork for \(item.title)"
        } else {
            cover.display(using: covers, artist: item.title)
            cover.accessibilityText = artworkStyle == .circular
                ? "Portrait for \(item.title)"
                : "Artwork for \(item.title)"
        }

        shareTrack.isHidden = shareRatio <= 0.01
        resetHoverInteraction()
        updateShareBarColor()
        updateShareBarWidth()
    }

    private func resetHoverInteraction() {
        isHovered = false
        highlightLayer.removeAnimation(forKey: "home.ranking.highlight"); highlightLayer.opacity = 0
        cover.layer?.removeAnimation(forKey: "home.artworkScale"); cover.layer?.transform = CATransform3DIdentity
        sheen.layer?.removeAnimation(forKey: "home.sheen"); sheen.layer?.opacity = 0
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        highlightLayer.frame = bounds
        CATransaction.commit()
        updateShareBarWidth()
    }

    private func updateShareBarWidth() {
        let trackW = shareTrack.bounds.width
        if trackW > 0 {
            shareWidthConstraint?.constant = shareRatio > 0.01 ? max(4, trackW * shareRatio) : 0
        }
    }

    private func updateShareBarColor() {
        let baseAlpha: CGFloat = isLeader ? 0.68 : 0.30
        shareBarFill.setLayerBackground(Theme.raspberry.withAlphaComponent(isHovered ? min(1.0, baseAlpha + 0.16) : baseAlpha))
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        let env = interactionEnvironment
        highlightLayer.backgroundColor = resolvedCGColor(env.reduceTransparency ? Theme.surfaceHover : NSColor.white.withAlphaComponent(HomeInteractionMetrics.rowHoverWhite))
        HomeInteraction.setOpacity(highlightLayer, to: hovered ? 1 : 0, inDuration: 0.14, outDuration: 0.18, curve: hovered ? .enter : .exit, key: "home.ranking.highlight", environment: env, windowVisible: window?.isVisible == true)
        HomeInteraction.setArtworkScale(cover, hovered: hovered, environment: env)
        sheen.setVisible(hovered, environment: env)
        if shareRatio > 0.01 { updateShareBarColor() }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HomeHoverTracker.refresh(on: self, replacing: &trackingArea)
        if inside != isHovered { setHovered(inside); onHoverChange?(inside) }
    }

    private func clearHoverAndNotify() {
        if isHovered { setHovered(false); onHoverChange?(false) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            clearHoverAndNotify()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func windowResignedKey() { clearHoverAndNotify() }
    override func viewDidHide() { super.viewDidHide(); clearHoverAndNotify() }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        onHoverChange?(false)
    }

    override var acceptsFirstResponder: Bool { isInteractive }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        super.mouseDown(with: event)
    }

    override func performClick(_ sender: Any?) {
        guard isInteractive else { return }
        super.performClick(sender)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractive else { return false }
        return super.accessibilityPerformPress()
    }

    override func resetCursorRects() {
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isInteractive && isHighlighted else { return }
        Theme.raspberryTint.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }

    var isHoveredForTesting: Bool { isHovered }
    var coverScaleForTesting: CGFloat { cover.layer?.transform.m11 ?? 1 }
    var highlightOpacityForTesting: Float { highlightLayer.opacity }
    var highlightColorForTesting: CGColor? { highlightLayer.backgroundColor }
    var sheenOpacityForTesting: Float { sheen.layer?.opacity ?? 0 }
}
