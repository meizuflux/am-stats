import AppKit
import QuartzCore

// MARK: - Missing / invalid state

@MainActor
final class LibraryMissingStateView: MissingStateHostView {
    nonisolated static let libraryCommand = LibraryInsightsPresentation.missingCommand

    init(title: String, message: String) {
        super.init(
            title: title,
            message: message,
            symbolName: "books.vertical",
            commandText: Self.libraryCommand,
            copyAccessibilityLabel: "Copy library insights command",
            accessibilityLabel: "Library unavailable",
            accessibilityHelp: "\(title). \(message)"
        )
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Reusable bars, rows and tiles

@MainActor
final class LibraryBarView: NSView {
    var fraction: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    var fillColor: NSColor = InsightPalette.violet {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let track = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            InsightPalette.surfaceMuted.setFill()
            track.fill()
            let clamped = min(1, max(0, fraction))
            guard clamped > 0, bounds.width > 0 else { return }
            let width = max(bounds.height, bounds.width * clamped)
            let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, width), height: bounds.height)
            let fill = NSBezierPath(roundedRect: fillRect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            fillColor.setFill()
            fill.fill()
        }
    }
}

@MainActor
final class LibraryBarRowView: NSView {
    let labelLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let bar = LibraryBarView()
    let summaryText: String

    init(label: String, count: Int, maxCount: Int, accessibilityLabel: String,
         color: NSColor = InsightPalette.violet) {
        summaryText = accessibilityLabel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        labelLabel.stringValue = label
        labelLabel.font = InsightType.digits(11.5, .medium)
        labelLabel.textColor = InsightPalette.secondary
        labelLabel.lineBreakMode = .byTruncatingTail
        labelLabel.toolTip = label
        labelLabel.translatesAutoresizingMaskIntoConstraints = false
        labelLabel.setAccessibilityElement(false)

        valueLabel.stringValue = LibraryInsightsPresentation.formatInteger(count)
        valueLabel.font = InsightType.digits(11.5, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setAccessibilityElement(false)
        valueLabel.toolTip = accessibilityLabel

        bar.fillColor = color
        bar.fraction = maxCount > 0 ? CGFloat(min(max(count, 0), maxCount)) / CGFloat(maxCount) : 0

        addSubview(labelLabel)
        addSubview(bar)
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            labelLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            labelLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelLabel.widthAnchor.constraint(equalToConstant: 96),

            bar.leadingAnchor.constraint(equalTo: labelLabel.trailingAnchor, constant: 10),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 8),
            bar.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -10),

            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 66)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(accessibilityLabel)
        toolTip = accessibilityLabel
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LibraryPillControl: NSView {
    let titles: [String]
    private(set) var buttons: [NSButton] = []
    private let stack = NSStackView()
    weak var target: AnyObject?
    var action: Selector?
    var selectedSegment: Int = 0 {
        didSet {
            selectedSegment = min(max(0, selectedSegment), max(0, titles.count - 1))
            updateSelection()
        }
    }

    init(titles: [String], accessibilityLabel: String, toolTip: String) {
        self.titles = titles
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = InsightPalette.surfaceMuted.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = Theme.hairline.cgColor
        setAccessibilityRole(.group)
        setAccessibilityLabel(accessibilityLabel)
        self.toolTip = toolTip

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
        for (index, title) in titles.enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(pillClicked(_:)))
            button.tag = index
            button.isBordered = false
            button.bezelStyle = .inline
            button.setButtonType(.momentaryChange)
            button.focusRingType = .none
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.layer?.cornerCurve = .continuous
            button.imagePosition = .noImage
            button.toolTip = "\(title) — \(toolTip)"
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(title)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            stack.addArrangedSubview(button)
            buttons.append(button)
        }
        updateSelection()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateSelection() {
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedSegment
            button.layer?.backgroundColor = (selected ? InsightPalette.violetSoft : NSColor.clear).cgColor
            button.attributedTitle = NSAttributedString(string: titles[index], attributes: [
                .font: InsightType.system(11.5, .semibold),
                .foregroundColor: selected ? InsightPalette.violetDeep : InsightPalette.secondary
            ])
            button.setAccessibilityValue(selected ? "selected" : "not selected")
        }
    }

    @objc private func pillClicked(_ sender: NSButton) {
        selectedSegment = sender.tag
        sendAction(action, to: target)
    }

    func sendAction(_ action: Selector?, to target: Any?) {
        guard let action else { return }
        NSApp.sendAction(action, to: target, from: self)
    }
}

@MainActor
final class LibraryDivergingBarView: NSView {
    var positiveFraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var negativeFraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var positiveColor: NSColor = InsightPalette.violet { didSet { needsDisplay = true } }
    var negativeColor: NSColor = InsightPalette.coral { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let radius = bounds.height / 2
            let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            InsightPalette.surfaceMuted.setFill()
            track.fill()
            let centerX = bounds.midX
            let halfWidth = max(0, bounds.width / 2 - 1)
            let axis = NSRect(x: centerX - 0.5, y: 0, width: 1, height: bounds.height)
            InsightPalette.border.setFill()
            axis.fill()
            let positive = min(1, max(0, positiveFraction))
            if positive > 0, halfWidth > 0 {
                let width = max(bounds.height, halfWidth * positive)
                let rect = NSRect(x: centerX, y: 0, width: min(halfWidth, width), height: bounds.height)
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                positiveColor.setFill()
                path.fill()
            }
            let negative = min(1, max(0, negativeFraction))
            if negative > 0, halfWidth > 0 {
                let width = max(bounds.height, halfWidth * negative)
                let rect = NSRect(x: centerX - min(halfWidth, width), y: 0, width: min(halfWidth, width), height: bounds.height)
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                negativeColor.setFill()
                path.fill()
            }
        }
    }
}

@MainActor
final class LibraryActivityChartRowView: NSView {
    let periodLabel = NSTextField(labelWithString: "")
    let tracksCaption = NSTextField(labelWithString: "Tracks")
    let playlistsCaption = NSTextField(labelWithString: "Playlists")
    let tracksBar = LibraryDivergingBarView()
    let playlistsBar = LibraryDivergingBarView()
    let tracksValueLabel = NSTextField(labelWithString: "")
    let playlistsValueLabel = NSTextField(labelWithString: "")
    let summaryText: String
    let point: LibraryActivityChartPoint

    init(point: LibraryActivityChartPoint, maxTracks: Int, maxPlaylists: Int) {
        self.point = point
        summaryText = LibraryInsightsPresentation.activityChartAccessibilityLabel(point)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        periodLabel.stringValue = point.label
        periodLabel.font = InsightType.digits(11.5, .semibold)
        periodLabel.textColor = InsightPalette.graphite
        periodLabel.lineBreakMode = .byTruncatingTail
        periodLabel.toolTip = point.label
        periodLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.setAccessibilityElement(false)

        for caption in [tracksCaption, playlistsCaption] {
            caption.font = InsightType.system(10.5, .regular)
            caption.textColor = InsightPalette.tertiary
            caption.lineBreakMode = .byTruncatingTail
            caption.translatesAutoresizingMaskIntoConstraints = false
            caption.setAccessibilityElement(false)
        }
        for bar in [tracksBar, playlistsBar] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        }
        tracksBar.positiveColor = InsightPalette.violet
        tracksBar.negativeColor = InsightPalette.coral
        playlistsBar.positiveColor = InsightPalette.apricot
        playlistsBar.negativeColor = InsightPalette.coral.withAlphaComponent(0.55)
        let trackScale = max(1, maxTracks)
        let playlistScale = max(1, maxPlaylists)
        tracksBar.positiveFraction = CGFloat(point.addedTracks) / CGFloat(trackScale)
        tracksBar.negativeFraction = CGFloat(point.removedTracks) / CGFloat(trackScale)
        playlistsBar.positiveFraction = CGFloat(point.addedPlaylists) / CGFloat(playlistScale)
        playlistsBar.negativeFraction = CGFloat(point.removedPlaylists) / CGFloat(playlistScale)

        let valueText: (Int, Int) -> String = { added, removed in
            "+\(LibraryInsightsPresentation.formatInteger(added)) / −\(LibraryInsightsPresentation.formatInteger(removed))"
        }
        tracksValueLabel.stringValue = valueText(point.addedTracks, point.removedTracks)
        playlistsValueLabel.stringValue = valueText(point.addedPlaylists, point.removedPlaylists)
        for label in [tracksValueLabel, playlistsValueLabel] {
            label.font = InsightType.digits(10.5, .medium)
            label.textColor = InsightPalette.secondary
            label.alignment = .right
            label.lineBreakMode = .byTruncatingTail
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityElement(false)
        }

        for subview in [periodLabel, tracksCaption, tracksBar, tracksValueLabel,
                        playlistsCaption, playlistsBar, playlistsValueLabel] as [NSView] {
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            periodLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            periodLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            periodLabel.widthAnchor.constraint(equalToConstant: 82),

            tracksCaption.leadingAnchor.constraint(equalTo: periodLabel.trailingAnchor, constant: 6),
            tracksCaption.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            tracksCaption.widthAnchor.constraint(equalToConstant: 48),

            tracksBar.leadingAnchor.constraint(equalTo: tracksCaption.trailingAnchor, constant: 6),
            tracksBar.centerYAnchor.constraint(equalTo: tracksCaption.centerYAnchor),
            tracksBar.trailingAnchor.constraint(equalTo: tracksValueLabel.leadingAnchor, constant: -8),

            tracksValueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            tracksValueLabel.centerYAnchor.constraint(equalTo: tracksCaption.centerYAnchor),
            tracksValueLabel.widthAnchor.constraint(equalToConstant: 108),

            playlistsCaption.leadingAnchor.constraint(equalTo: tracksCaption.leadingAnchor),
            playlistsCaption.topAnchor.constraint(equalTo: tracksCaption.bottomAnchor, constant: 6),
            playlistsCaption.widthAnchor.constraint(equalToConstant: 48),

            playlistsBar.leadingAnchor.constraint(equalTo: playlistsCaption.trailingAnchor, constant: 6),
            playlistsBar.centerYAnchor.constraint(equalTo: playlistsCaption.centerYAnchor),
            playlistsBar.trailingAnchor.constraint(equalTo: playlistsValueLabel.leadingAnchor, constant: -8),

            playlistsValueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            playlistsValueLabel.centerYAnchor.constraint(equalTo: playlistsCaption.centerYAnchor),
            playlistsValueLabel.widthAnchor.constraint(equalToConstant: 108)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(summaryText)
        toolTip = summaryText
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LibraryArtistRowView: NSView {
    let rankLabel = NSTextField(labelWithString: "")
    let nameLabel = NSTextField(labelWithString: "")
    let durationLabel = NSTextField(labelWithString: "")
    let bar = LibraryBarView()
    var onOpen: (() -> Void)?

    init(rank: Int, name: String, milliseconds: Int, maxMilliseconds: Int) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let duration = LibraryInsightsPresentation.formatDuration(milliseconds: milliseconds)

        rankLabel.stringValue = "\(rank)"
        rankLabel.font = InsightType.digits(11, .semibold)
        rankLabel.textColor = InsightPalette.tertiary
        rankLabel.alignment = .center
        rankLabel.translatesAutoresizingMaskIntoConstraints = false
        rankLabel.setAccessibilityElement(false)

        nameLabel.stringValue = name
        nameLabel.font = InsightType.system(12.5, .medium)
        nameLabel.textColor = InsightPalette.graphite
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.toolTip = name
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setAccessibilityElement(false)

        durationLabel.stringValue = duration
        durationLabel.font = InsightType.digits(11.5, .semibold)
        durationLabel.textColor = InsightPalette.secondary
        durationLabel.alignment = .right
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.setAccessibilityElement(false)

        bar.fraction = maxMilliseconds > 0
            ? CGFloat(min(max(milliseconds, 0), maxMilliseconds)) / CGFloat(maxMilliseconds)
            : 0

        addSubview(rankLabel)
        addSubview(nameLabel)
        addSubview(durationLabel)
        addSubview(bar)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),
            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rankLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 6),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            nameLabel.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -10),

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            durationLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            bar.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 5),
            bar.heightAnchor.constraint(equalToConstant: 4),
            bar.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -3)
        ])

        let summary = "Top library artist \(rank), \(name), \(duration) listened"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(summary)
        setAccessibilityHelp("Opens artist detail page")
        toolTip = summary
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if let onOpen {
            onOpen()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return super.accessibilityPerformPress() }
        onOpen()
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onOpen != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

@MainActor
final class LibraryBadgeView: NSView {
    let text: String
    let textLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    private let isFavorite: Bool

    init(text: String, isFavorite: Bool) {
        self.text = text
        self.isFavorite = isFavorite
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous

        textLabel.stringValue = text.uppercased()
        textLabel.font = InsightType.system(9, .semibold)
        textLabel.lineBreakMode = .byClipping
        textLabel.alignment = .center
        addSubview(textLabel)
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = (isFavorite ? InsightPalette.violetSoft : InsightPalette.surfaceMuted)
            .cgColor
        textLabel.textColor = isFavorite ? InsightPalette.violetDeep : InsightPalette.secondary
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = textLabel.intrinsicContentSize
        return NSSize(width: ceil(size.width) + 12, height: ceil(size.height) + 4)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let size = textLabel.intrinsicContentSize
        textLabel.frame = NSRect(
            x: (bounds.width - ceil(size.width)) / 2,
            y: (bounds.height - ceil(size.height)) / 2,
            width: ceil(size.width),
            height: ceil(size.height)
        )
    }
}

@MainActor
final class LibraryBadgeRowView: NSView {
    let badges: [LibraryBadgeView]
    let spacing: CGFloat

    override var isFlipped: Bool { true }

    init(badges: [LibraryBadgeView], spacing: CGFloat = 5) {
        self.badges = badges
        self.spacing = spacing
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
        for badge in badges { addSubview(badge) }
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let sizes = badges.map(\.intrinsicContentSize)
        let width = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, badges.count - 1)) * spacing
        let height = sizes.map(\.height).max() ?? 0
        return NSSize(width: ceil(width), height: ceil(height))
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        let height = bounds.height
        for badge in badges {
            let size = badge.intrinsicContentSize
            badge.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + spacing
            badge.layoutSubtreeIfNeeded()
        }
    }
}

@MainActor
final class LibraryPlaylistRowView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let metaLabel = NSTextField(labelWithString: "")
    let badgeLabels: [LibraryBadgeView]
    private(set) var badgeRow: LibraryBadgeRowView?
    let summaryText: String

    init(title: String, meta: String, badges: [String], accessibilityLabel: String) {
        summaryText = accessibilityLabel
        badgeLabels = badges.map { badge in
            LibraryBadgeView(text: badge, isFavorite: badge == "Favorite")
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = InsightType.system(12.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = "\(title)\n\(meta)"
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setAccessibilityElement(false)

        metaLabel.stringValue = meta
        metaLabel.font = InsightType.system(11, .regular)
        metaLabel.textColor = InsightPalette.secondary
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.toolTip = "\(title)\n\(meta)"
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.setAccessibilityElement(false)

        addSubview(titleLabel)
        addSubview(metaLabel)

        var constraints = [
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            metaLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            metaLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ]

        if badgeLabels.isEmpty {
            constraints.append(contentsOf: [
                titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
                metaLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        } else {
            let row = LibraryBadgeRowView(badges: badgeLabels)
            addSubview(row)
            badgeRow = row
            constraints.append(contentsOf: [
                titleLabel.trailingAnchor.constraint(equalTo: row.leadingAnchor, constant: -8),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                metaLabel.trailingAnchor.constraint(equalTo: row.leadingAnchor, constant: -8)
            ])
        }
        NSLayoutConstraint.activate(constraints)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(accessibilityLabel)
        toolTip = "\(title)\n\(meta)"
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LibraryActivityRowView: NSView {
    let yearLabel = NSTextField(labelWithString: "")
    let eventsLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let summaryText: String

    init(year: LibraryActivityYear) {
        let events = "\(LibraryInsightsPresentation.formatInteger(year.activityEvents)) \(year.activityEvents == 1 ? "change" : "changes")"
        let detail = LibraryInsightsPresentation.activityDetail(year)
        summaryText = "\(year.year): \(events). \(detail)"
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        yearLabel.stringValue = year.year
        yearLabel.font = InsightType.digits(11.5, .semibold)
        yearLabel.textColor = InsightPalette.graphite
        yearLabel.translatesAutoresizingMaskIntoConstraints = false
        yearLabel.setAccessibilityElement(false)

        eventsLabel.stringValue = events
        eventsLabel.font = InsightType.system(11.5, .semibold)
        eventsLabel.textColor = InsightPalette.secondary
        eventsLabel.lineBreakMode = .byTruncatingTail
        eventsLabel.toolTip = summaryText
        eventsLabel.translatesAutoresizingMaskIntoConstraints = false
        eventsLabel.setAccessibilityElement(false)

        detailLabel.stringValue = detail
        detailLabel.font = InsightType.system(11, .regular)
        detailLabel.textColor = InsightPalette.tertiary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setAccessibilityElement(false)

        addSubview(yearLabel)
        addSubview(eventsLabel)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            yearLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            yearLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            yearLabel.widthAnchor.constraint(equalToConstant: 44),

            eventsLabel.leadingAnchor.constraint(equalTo: yearLabel.trailingAnchor, constant: 6),
            eventsLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            eventsLabel.trailingAnchor.constraint(equalTo: trailingAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: eventsLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: eventsLabel.bottomAnchor, constant: 2),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(summaryText)
        toolTip = summaryText
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LibraryKeyValueRowView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let summaryText: String

    init(title: String, value: String, accessibilityLabel: String) {
        summaryText = accessibilityLabel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = InsightType.system(11.5, .regular)
        titleLabel.textColor = InsightPalette.secondary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = title
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setAccessibilityElement(false)

        valueLabel.stringValue = value
        valueLabel.font = InsightType.digits(11.5, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setAccessibilityElement(false)

        addSubview(titleLabel)
        addSubview(valueLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 21),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -10),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(accessibilityLabel)
        toolTip = accessibilityLabel
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class LibraryMetricTile: NSView {
    let captionLabel = NSTextField(labelWithString: "")
    let valueLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")

    init(caption: String, value: String, detail: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = true
        applyTileAppearance()

        let captionText = caption.uppercased()
        captionLabel.attributedStringValue = NSAttributedString(string: captionText, attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.65
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.toolTip = caption
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.setAccessibilityElement(false)

        valueLabel.stringValue = value
        valueLabel.font = InsightType.digits(20, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setAccessibilityElement(false)

        detailLabel.stringValue = detail
        detailLabel.font = InsightType.system(10.5, .regular)
        detailLabel.textColor = InsightPalette.secondary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.toolTip = detail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setAccessibilityElement(false)

        addSubview(captionLabel)
        addSubview(valueLabel)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            captionLabel.topAnchor.constraint(equalTo: topAnchor, constant: 11),

            valueLabel.leadingAnchor.constraint(equalTo: captionLabel.leadingAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: captionLabel.trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 3),

            detailLabel.leadingAnchor.constraint(equalTo: captionLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: captionLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: valueLabel.bottomAnchor, constant: 2)
        ])

        let summary = "\(caption): \(value), \(detail)"
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(summary)
        toolTip = summary
    }

    private func applyTileAppearance() {
        layer?.backgroundColor = InsightPalette.surfaceMuted
            .withAlphaComponent(0.72)
            .cgColor
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Lays out summary tiles in six, three or two columns depending on available width.
@MainActor
final class LibraryMetricGrid: NSView {
    private(set) var tiles: [LibraryMetricTile] = []
    private var heightConstraint: NSLayoutConstraint?
    private var lastWidth: CGFloat = -1

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let constraint = heightAnchor.constraint(equalToConstant: 86)
        constraint.isActive = true
        heightConstraint = constraint
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTiles(_ newTiles: [LibraryMetricTile]) {
        for tile in tiles { tile.removeFromSuperview() }
        tiles = newTiles
        for tile in newTiles {
            tile.frame = NSRect(x: 0, y: 0, width: 160, height: 86)
            addSubview(tile)
        }
        lastWidth = -1
        needsLayout = true
    }

    func columnCount(for width: CGFloat) -> Int {
        if width >= 760 { return 6 }
        if width >= 520 { return 3 }
        return 2
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        guard !tiles.isEmpty else {
            setGridHeight(0)
            return
        }
        guard bounds.width >= 120 else {
            setGridHeight(0)
            return
        }
        let columns = columnCount(for: bounds.width)
        let gap: CGFloat = 10
        let rows = Int(ceil(Double(tiles.count) / Double(columns)))
        let tileHeight: CGFloat = 86
        let tileWidth = max(1, (bounds.width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        for (index, tile) in tiles.enumerated() {
            let row = index / columns
            let column = index % columns
            tile.frame = NSRect(
                x: CGFloat(column) * (tileWidth + gap),
                y: CGFloat(row) * (tileHeight + gap),
                width: tileWidth,
                height: tileHeight
            )
            tile.layoutSubtreeIfNeeded()
        }
        let totalHeight = CGFloat(rows) * tileHeight + CGFloat(max(0, rows - 1)) * gap
        setGridHeight(totalHeight)
    }

    private func setGridHeight(_ height: CGFloat) {
        guard let heightConstraint, abs(heightConstraint.constant - height) > 0.5 else { return }
        heightConstraint.constant = height
    }
}

@MainActor
final class LibraryOverlapBarView: NSView {
    var inLibraryFraction: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let radius = bounds.height / 2
            let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            InsightPalette.surfaceMuted.setFill()
            track.fill()

            let clamped = min(1, max(0, inLibraryFraction))
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            let split = bounds.width * clamped
            if split > 0 {
                InsightPalette.violet.setFill()
                NSRect(x: 0, y: 0, width: split, height: bounds.height).fill()
            }
            if split < bounds.width {
                Theme.axisBaseline.setFill()
                NSRect(x: split, y: 0, width: bounds.width - split, height: bounds.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

}

