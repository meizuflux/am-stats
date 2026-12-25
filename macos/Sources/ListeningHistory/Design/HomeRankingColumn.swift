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
    var onSelect: ((MusicRoute) -> Void)?
    var onSeeAll: (() -> Void)?

    private var visibleItems: [HomeRankItem] = []
    private var rowViews: [HomeRankButton] = []
    private weak var hoveredRow: HomeRankButton?
    private let seeAll = HomeLinkButton(title: "See all", target: nil, action: nil)
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let artworkStyle: AlbumArtView.CornerStyle

    init(title: String, artworkStyle: AlbumArtView.CornerStyle = .rounded(radius: 6)) {
        self.artworkStyle = artworkStyle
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
        seeAll.toolTip = "See all \(title)"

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

        emptyLabel.font = FontSupport.system(size: 12, weight: .regular)
        emptyLabel.textColor = Theme.textTertiary
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.isHidden = true
        addArrangedSubview(emptyLabel)
        emptyLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func showAll() { onSeeAll?() }

    func setSubtitle(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        subtitleLabel.stringValue = trimmed
        subtitleLabel.toolTip = trimmed.isEmpty ? nil : trimmed
        subtitleLabel.isHidden = trimmed.isEmpty
    }

    func update(items: [HomeRankItem], limit: Int, covers: CoverLibrary?, emptyMessage: String? = nil) {
        seeAll.isHidden = items.count <= limit
        let visible = Array(items.prefix(max(0, limit)))
        if let emptyMessage, visible.isEmpty {
            emptyLabel.stringValue = emptyMessage
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        guard visibleItems != visible else { return }
        visibleItems = visible
        hoveredRow = nil
        for row in rowViews {
            removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rowViews.removeAll(keepingCapacity: true)
        for item in visible {
            let row = HomeRankButton(rank: item.rank, item: item, artworkStyle: artworkStyle, covers: covers)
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
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            rowViews.append(row)
        }
    }

    @objc private func selectRow(_ sender: HomeRankButton) { onSelect?(sender.route) }
}

private final class HomeRankButton: NSButton {
    let route: MusicRoute
    var onHoverChange: ((Bool) -> Void)?
    private let shareRatio: CGFloat
    private let isLeader: Bool
    private let shareBarFill = NSView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(rank: Int, item: HomeRankItem, artworkStyle: AlbumArtView.CornerStyle, covers: CoverLibrary?) {
        route = item.route
        shareRatio = CGFloat(max(0, min(1, item.shareRatio)))
        isLeader = rank == 1
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        title = ""
        isBordered = false
        focusRingType = .exterior
        let summary = [String(rank), item.title, item.subtitle, item.value]
            .compactMap { $0 }.joined(separator: ", ")
        toolTip = summary
        setAccessibilityLabel(summary)

        let number = NSTextField(labelWithString: String(rank))
        number.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        number.textColor = Theme.textTertiary
        number.alignment = .right

        let cover = AlbumArtView(cornerStyle: artworkStyle)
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

        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        labels.setHuggingPriority(.defaultLow, for: .horizontal)
        labels.setClippingResistancePriority(.defaultLow, for: .horizontal)

        func addLabel(_ text: String, font: NSFont, color: NSColor) {
            let field = NSTextField(labelWithString: text)
            field.font = font
            field.textColor = color
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labels.addArrangedSubview(field)
            field.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        }
        addLabel(item.title, font: FontSupport.system(size: 13, weight: .medium), color: Theme.textPrimary)
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            addLabel(subtitle, font: FontSupport.system(size: 11.5, weight: .regular), color: Theme.textSecondary)
        }

        let value = NSTextField(labelWithString: item.value)
        value.font = FontSupport.monospacedDigit(size: 12, weight: .medium)
        value.textColor = Theme.textSecondary
        value.alignment = .right
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [number, cover, labels, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1).isActive = true
        }

        if shareRatio > 0.01 {
            let shareTrack = NSView()
            shareTrack.translatesAutoresizingMaskIntoConstraints = false
            shareTrack.setAccessibilityElement(false)
            shareBarFill.wantsLayer = true
            shareBarFill.layer?.cornerRadius = 1
            shareBarFill.layer?.cornerCurve = .continuous
            shareBarFill.translatesAutoresizingMaskIntoConstraints = false
            shareBarFill.setAccessibilityElement(false)
            shareTrack.addSubview(shareBarFill)
            addSubview(shareTrack, positioned: .below, relativeTo: number)

            NSLayoutConstraint.activate([
                shareTrack.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
                shareTrack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                shareTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
                shareTrack.heightAnchor.constraint(equalToConstant: 2),

                shareBarFill.leadingAnchor.constraint(equalTo: shareTrack.leadingAnchor),
                shareBarFill.topAnchor.constraint(equalTo: shareTrack.topAnchor),
                shareBarFill.bottomAnchor.constraint(equalTo: shareTrack.bottomAnchor),
                shareBarFill.widthAnchor.constraint(equalTo: shareTrack.widthAnchor, multiplier: shareRatio)
            ])
            updateShareBarColor()
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 50),

            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            number.widthAnchor.constraint(equalToConstant: 18),

            cover.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8),
            cover.widthAnchor.constraint(equalToConstant: 40),
            cover.heightAnchor.constraint(equalToConstant: 40),

            labels.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -10),

            // Right-align metrics vertically across rows; wider column gutter in HomeRankings limits empty gaps.
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateShareBarColor() {
        let baseAlpha: CGFloat = isLeader ? 0.68 : 0.30
        shareBarFill.setLayerBackground(Theme.raspberry.withAlphaComponent(isHovered ? min(1.0, baseAlpha + 0.16) : baseAlpha))
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        if shareRatio > 0.01 { updateShareBarColor() }
        needsDisplay = true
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
        // Re-verify whether the pointer is actually still inside this row after scroll/layout.
        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = !isHidden && visibleRect.contains(local)
            if inside != isHovered {
                setHovered(inside)
                onHoverChange?(inside)
            }
        } else if isHovered {
            setHovered(false)
            onHoverChange?(false)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isHovered {
            setHovered(false)
            onHoverChange?(false)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        if isHovered {
            setHovered(false)
            onHoverChange?(false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        onHoverChange?(false)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            Theme.raspberryTint.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            return
        }
        if isHovered {
            Theme.surfaceHover.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
    }
}
