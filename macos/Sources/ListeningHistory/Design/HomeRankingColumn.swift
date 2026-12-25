import AppKit

final class HomeRankingColumn: NSStackView {
    var onSelect: ((MusicRoute) -> Void)?
    var onSeeAll: (() -> Void)?

    private var visibleItems: [HomeRankItem] = []
    private let seeAll = NSButton(title: "See all", target: nil, action: nil)

    init(title: String) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        detachesHiddenViews = false

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        seeAll.controlSize = .small
        seeAll.target = self
        seeAll.action = #selector(showAll)
        seeAll.setAccessibilityLabel("See all \(title)")
        seeAll.toolTip = "See all \(title)"
        let header = NSStackView(views: [heading, NSView(), seeAll])
        header.alignment = .centerY
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        setCustomSpacing(6, after: header)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func showAll() { onSeeAll?() }

    func update(items: [HomeRankItem], limit: Int, covers: CoverLibrary?) {
        seeAll.isHidden = items.count <= limit
        let visible = Array(items.prefix(max(0, limit)))
        guard visibleItems != visible else { return }
        visibleItems = visible
        for row in arrangedSubviews.dropFirst() {
            removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        for item in visible {
            let row = HomeRankButton(rank: item.rank, item: item, covers: covers)
            row.target = self
            row.action = #selector(selectRow(_:))
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    @objc private func selectRow(_ sender: HomeRankButton) { onSelect?(sender.route) }
}

private final class HomeRankButton: NSButton {
    let route: MusicRoute

    init(rank: Int, item: HomeRankItem, covers: CoverLibrary?) {
        route = item.route
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .exterior
        let summary = [String(rank), item.title, item.subtitle, item.value]
            .compactMap { $0 }.joined(separator: ", ")
        toolTip = summary
        setAccessibilityLabel(summary)

        let number = NSTextField(labelWithString: String(rank))
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        number.textColor = .secondaryLabelColor
        number.alignment = .right
        let art: NSView
        if let song = item.song {
            let cover = AlbumArtView(cornerStyle: .rounded(radius: 5))
            cover.display(using: covers, id: song.id, title: song.title, artist: song.displayArtist)
            art = cover
        } else {
            let avatar = ArtistMonogramAvatarView()
            avatar.configure(artistName: item.title)
            art = avatar
        }
        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        labels.setHuggingPriority(.init(100), for: .horizontal)
        labels.setClippingResistancePriority(.defaultLow, for: .horizontal)
        func addLabel(_ text: String, font: NSFont, color: NSColor) {
            let field = NSTextField(labelWithString: text)
            field.font = font
            field.textColor = color
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labels.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        }
        addLabel(item.title, font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            addLabel(subtitle, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        }
        let value = NSTextField(labelWithString: item.value)
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        value.alignment = .right
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [number, art, labels, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            number.leadingAnchor.constraint(equalTo: leadingAnchor),
            number.widthAnchor.constraint(equalToConstant: 23),
            art.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 7),
            art.widthAnchor.constraint(equalToConstant: 30),
            art.heightAnchor.constraint(equalToConstant: 30),
            labels.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 7),
            labels.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -7),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }
}
