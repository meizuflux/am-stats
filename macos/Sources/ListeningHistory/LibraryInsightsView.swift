import AppKit
import QuartzCore

// MARK: - Copy command button

@MainActor
private final class LibraryCopyButton: NSButton {
    private let textToCopy: String
    private let idleTitle: String
    private var resetWorkItem: DispatchWorkItem?
    private var copiedState = false

    init(title: String, textToCopy: String, accessibilityLabel: String) {
        self.idleTitle = title
        self.textToCopy = textToCopy
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        setAccessibilityLabel(accessibilityLabel)
        target = self
        action = #selector(copyText)
        applyState(copied: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(68, base.width + 18), height: 26)
    }

    private func applyState(copied: Bool) {
        copiedState = copied
        let color = InsightPalette.violetDeep
        image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
        contentTintColor = color
        attributedTitle = NSAttributedString(string: copied ? "Copied" : idleTitle, attributes: [
            .font: InsightType.system(11.5, .semibold),
            .foregroundColor: color
        ])
        layer?.borderColor = Theme.hairline.cgColor
        layer?.backgroundColor = (copied ? InsightPalette.violetSoft : InsightPalette.surface)
            .cgColor
        invalidateIntrinsicContentSize()
    }

    @objc private func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textToCopy, forType: .string)
        applyState(copied: true)
        resetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.applyState(copied: false)
        }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Missing / invalid state

@MainActor
final class LibraryMissingStateView: NSView {
    nonisolated static let libraryCommand = LibraryInsightsPresentation.missingCommand

    let titleText: String
    let messageText: String
    let commandLabel = NSTextField(labelWithString: LibraryMissingStateView.libraryCommand)
    private let card = InsightSurfaceView()
    private let iconWell = NSView()
    private let commandBox = NSView()

    init(title: String, message: String) {
        titleText = title
        messageText = message
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Library unavailable")

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = 20
        card.borderWidth = 0.5
        card.shadowOpacity = 0.04
        addSubview(card)

        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 12
        iconWell.layer?.cornerCurve = .continuous
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSImage(systemSymbolName: "books.vertical", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violetDeep
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        let privacyBadge = InsightBadgeLabel(
            text: "LOCAL · PRIVATE",
            textColor: InsightPalette.secondary,
            background: InsightPalette.surfaceMuted,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        privacyBadge.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(iconWell)
        topRow.addSubview(privacyBadge)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = InsightType.system(21, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: message)
        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = InsightPalette.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        commandBox.wantsLayer = true
        commandBox.layer?.cornerRadius = 12
        commandBox.layer?.cornerCurve = .continuous
        commandBox.translatesAutoresizingMaskIntoConstraints = false

        let prompt = NSTextField(labelWithString: "$")
        prompt.font = InsightType.digits(13, .semibold)
        prompt.textColor = InsightPalette.violetDeep
        prompt.translatesAutoresizingMaskIntoConstraints = false

        commandLabel.font = InsightType.digits(13.5, .semibold)
        commandLabel.textColor = InsightPalette.graphite
        commandLabel.isSelectable = true
        commandLabel.setAccessibilityLabel("Run \(LibraryMissingStateView.libraryCommand)")
        commandLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyButton = LibraryCopyButton(
            title: "Copy",
            textToCopy: LibraryMissingStateView.libraryCommand,
            accessibilityLabel: "Copy library insights command"
        )
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        commandBox.addSubview(prompt)
        commandBox.addSubview(commandLabel)
        commandBox.addSubview(copyButton)

        let stack = NSStackView(views: [topRow, titleLabel, detailLabel, commandBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(16, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 480)
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            preferredWidth,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -28),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            iconWell.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            iconWell.topAnchor.constraint(equalTo: topRow.topAnchor),
            iconWell.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            privacyBadge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            privacyBadge.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            commandBox.heightAnchor.constraint(equalToConstant: 44),

            prompt.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: 14),
            prompt.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            commandLabel.leadingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: 9),
            commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -10),
            commandLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
            copyButton.trailingAnchor.constraint(equalTo: commandBox.trailingAnchor, constant: -10),
            copyButton.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor)
        ])
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        iconWell.layer?.backgroundColor = InsightPalette.violetSoft.cgColor
        commandBox.layer?.backgroundColor = InsightPalette.violetSoft
            .withAlphaComponent(0.75)
            .cgColor
        card.fillColor = InsightPalette.surface
        card.borderColor = Theme.hairline
        card.needsDisplay = true
        needsDisplay = true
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
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(summary)
        toolTip = summary
    }

    required init?(coder: NSCoder) { fatalError() }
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
            heightConstraint?.constant = 0
            return
        }
        guard bounds.width >= 120 else { return }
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
        if let heightConstraint, abs(heightConstraint.constant - totalHeight) > 0.5 {
            heightConstraint.constant = totalHeight
        }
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

// MARK: - Library section view

@MainActor
final class LibraryInsightsView: NSView {
    let sourcePath: String?
    private(set) var insights: LibraryInsights?
    let missingStateView: LibraryMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    private let contentStack = NSStackView()

    // Header
    let throughLabel = NSTextField(labelWithString: "")

    // Summary
    let metricGrid = LibraryMetricGrid()

    // Growth
    let growthCard = InsightSurfaceView()
    let growthMetricControl = LibraryPillControl(
        titles: ["Tracks", "Albums", "Artists", "Playlists", "Favorites"],
        accessibilityLabel: "Growth metric",
        toolTip: "Choose whether the timeline counts tracks, albums, artists, playlists or favorites"
    )
    let growthRangeControl = LibraryPillControl(
        titles: ["By year", "By month"],
        accessibilityLabel: "Growth range",
        toolTip: "Choose yearly or monthly additions"
    )
    let growthRowsStack = NSStackView()
    let growthEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let growthFootnoteLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var growthRows: [LibraryBarRowView] = []
    private(set) var growthMetric: LibraryGrowthMetric = .tracks
    private(set) var growthRange: LibraryGrowthRange = .year

    // Listening
    let listeningCard = InsightSurfaceView()
    let overlapBar = LibraryOverlapBarView()
    let listeningNoteBox = InsightSurfaceView()
    let overlapSection = NSStackView()
    let inLibraryValueLabel = NSTextField(labelWithString: "")
    let notInLibraryValueLabel = NSTextField(labelWithString: "")
    let listeningEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let topArtistsTitleLabel = NSTextField(labelWithString: "")
    let topArtistsStack = NSStackView()
    let topArtistsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var topArtistRows: [LibraryArtistRowView] = []

    // Playlists
    let playlistsCard = InsightSurfaceView()
    let playlistSummaryLabel = NSTextField(labelWithString: "")
    let playlistByTypeLabel = NSTextField(wrappingLabelWithString: "")
    let playlistContentStack = NSStackView()
    let playlistEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let playlistColumns = NSStackView()
    let playlistLeftColumn = NSStackView()
    let playlistRightColumn = NSStackView()
    let largestStack = NSStackView()
    let recentlyStack = NSStackView()
    let largestEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let recentlyEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var largestRows: [LibraryPlaylistRowView] = []
    private(set) var recentRows: [LibraryPlaylistRowView] = []

    // Favorites
    let favoritesCard = InsightSurfaceView()
    let favoritesSummaryLabel = NSTextField(labelWithString: "")
    let favoritesByTypeLabel = NSTextField(wrappingLabelWithString: "")
    let favoritesByYearStack = NSStackView()
    let favoritesByYearEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let favoritesContentStack = NSStackView()
    let favoritesEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var favoritesRows: [LibraryBarRowView] = []

    // Activity
    let activityCard = InsightSurfaceView()
    let activitySummaryLabel = NSTextField(wrappingLabelWithString: "")
    let activityChartTitleLabel = NSTextField(labelWithString: "")
    let activityRangeControl = LibraryPillControl(
        titles: ["By year", "By month"],
        accessibilityLabel: "Activity chart range",
        toolTip: "Choose yearly or monthly activity"
    )
    let activityChartLegendStack = NSStackView()
    let activityChartRowsStack = NSStackView()
    let activityChartEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var activityChartRows: [LibraryActivityChartRowView] = []
    private(set) var activityChartRange: LibraryGrowthRange = .year
    let activityRowsStack = NSStackView()
    let activityRowsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let transactionTitleLabel = NSTextField(labelWithString: "")
    let transactionStack = NSStackView()
    let activityContentStack = NSStackView()
    let activityEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var activityRows: [LibraryActivityRowView] = []
    private(set) var transactionRows: [LibraryKeyValueRowView] = []

    // Footnote
    let limitationsStack = NSStackView()
    let limitationsEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    private(set) var limitationLabels: [NSTextField] = []

    init(snapshotPath: String?) {
        self.sourcePath = snapshotPath
        let loaded = LibraryInsights.load(beside: snapshotPath)
        self.insights = loaded

        if loaded == nil {
            let unreadable = HandoffContract.siblingExists(LibraryInsights.fileName, beside: snapshotPath)
            missingStateView = LibraryMissingStateView(
                title: unreadable ? "Library insights unavailable" : "Library insights not found",
                message: unreadable
                    ? "library_insights.json could not be read as schema version 1. Rebuild it beside dashboard.json with complete summary, additions, playlists, favorites, activity and listening fields, then reopen this section. Run this from the repository root:"
                    : "Place the private library_insights.json (schema version 1) beside dashboard.json, then reopen this section. It must include complete summary, additions, playlists, favorites, activity and listening fields. Run this from the repository root:"
            )
            super.init(frame: .zero)
            wantsLayer = true
            setAccessibilityRole(.group)
            setAccessibilityLabel("Library unavailable")
            applyRootAppearance()
            let state = missingStateView!
            state.translatesAutoresizingMaskIntoConstraints = false
            addSubview(state)
            NSLayoutConstraint.activate([
                state.leadingAnchor.constraint(equalTo: leadingAnchor),
                state.trailingAnchor.constraint(equalTo: trailingAnchor),
                state.topAnchor.constraint(equalTo: topAnchor),
                state.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Saved library")
        buildContent()
        updateContent()
        applyAppearance()
    }

    private func applyRootAppearance() {
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        needsDisplay = true
    }

    private func applyAppearance() {
        applyRootAppearance()
        for card in [growthCard, listeningCard, playlistsCard, favoritesCard, activityCard] {
            card.fillColor = InsightPalette.surface
            card.borderColor = Theme.hairline
            card.needsDisplay = true
        }
        listeningNoteBox.fillColor = InsightPalette.violetSoft.withAlphaComponent(0.55)
        listeningNoteBox.borderColor = .clear
        listeningNoteBox.needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Construction helpers

    private func makeCard() -> InsightSurfaceView {
        let card = InsightSurfaceView()
        card.cornerRadius = 16
        card.fillColor = InsightPalette.surface
        card.borderColor = Theme.hairline
        card.borderWidth = 0.5
        card.shadowOpacity = 0.032
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    private func makeCardStack(_ card: InsightSurfaceView, spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ])
        return stack
    }

    private func makeTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = InsightType.system(16.5, .semibold)
        label.textColor = InsightPalette.graphite
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeSubtitle(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(12.5, .regular)
        label.textColor = InsightPalette.secondary
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeCaption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.7
        ])
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        return label
    }

    private func makeEmptyLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = InsightType.system(12.5, .regular)
        label.textColor = InsightPalette.secondary
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func configureVerticalStack(_ stack: NSStackView, spacing: CGFloat) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
    }

    private var fullWidthConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]

    private func addFullWidth(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        let constraint = view.widthAnchor.constraint(equalTo: stack.widthAnchor)
        constraint.isActive = true
        fullWidthConstraints[ObjectIdentifier(view)] = constraint
    }

    private func setVisible(_ view: NSView, _ visible: Bool) {
        let key = ObjectIdentifier(view)
        if visible {
            if view.isHidden { view.isHidden = false }
            fullWidthConstraints[key]?.isActive = true
        } else {
            fullWidthConstraints[key]?.isActive = false
            if !view.isHidden { view.isHidden = true }
        }
    }

    private func removeArranged(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            if let constraint = fullWidthConstraints.removeValue(forKey: ObjectIdentifier(view)) {
                constraint.isActive = false
            }
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    // MARK: Construction

    private func buildContent() {
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        let header = makeHeader()
        let metricCard = makeMetricCard()
        let growth = makeGrowthCard()
        let listening = makeListeningCard()
        let playlists = makePlaylistsCard()
        let favorites = makeFavoritesCard()
        let activity = makeActivityCard()
        let footnote = makeFootnote()

        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [header, metricCard, growth, listening, playlists, favorites, activity, footnote] as [NSView] {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)
        contentStack.setContentHuggingPriority(.required, for: .vertical)

        let bottomPin = contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -30)
        let bottomMatch = contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30)
        bottomMatch.priority = .defaultHigh
        let heightMatch = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        heightMatch.priority = .defaultLow
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),
            heightMatch,

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            bottomPin,
            bottomMatch,
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1000)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func makeHeader() -> NSView {
        let titleLabel = NSTextField(labelWithString: "Library")
        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let badge = InsightBadgeLabel(
            text: "SAVED LIBRARY · INDEPENDENT OF LISTENING",
            textColor: InsightPalette.violetDeep,
            background: InsightPalette.violetSoft,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addSubview(titleLabel)
        titleRow.addSubview(badge)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor),

            badge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 12),
            badge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor)
        ])

        let subtitle = NSTextField(wrappingLabelWithString: "What you've saved, independent of what you've played.")
        subtitle.font = InsightType.system(13, .regular)
        subtitle.textColor = InsightPalette.secondary
        subtitle.maximumNumberOfLines = 0
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        throughLabel.font = InsightType.digits(11.5, .medium)
        throughLabel.textColor = InsightPalette.tertiary
        throughLabel.lineBreakMode = .byTruncatingTail
        throughLabel.toolTip = throughLabel.stringValue
        throughLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(titleRow, to: stack)
        addFullWidth(subtitle, to: stack)
        addFullWidth(throughLabel, to: stack)
        stack.setCustomSpacing(10, after: titleRow)
        return stack
    }

    private func makeMetricCard() -> NSView {
        let card = makeCard()
        let stack = makeCardStack(card, spacing: 12)
        let caption = makeCaption("AT A GLANCE")
        addFullWidth(caption, to: stack)
        addFullWidth(metricGrid, to: stack)
        return card
    }

    private func makeGrowthCard() -> NSView {
        growthCard.cornerRadius = 16
        growthCard.fillColor = InsightPalette.surface
        growthCard.borderColor = Theme.hairline
        growthCard.borderWidth = 0.5
        growthCard.shadowOpacity = 0.032
        growthCard.translatesAutoresizingMaskIntoConstraints = false
        let stack = makeCardStack(growthCard, spacing: 9)

        growthMetricControl.selectedSegment = 0
        growthMetricControl.target = self
        growthMetricControl.action = #selector(growthControlsChanged(_:))

        growthRangeControl.selectedSegment = 0
        growthRangeControl.target = self
        growthRangeControl.action = #selector(growthControlsChanged(_:))

        configureVerticalStack(growthRowsStack, spacing: 4)
        growthEmptyLabel.font = InsightType.system(12.5, .regular)
        growthEmptyLabel.textColor = InsightPalette.secondary
        growthEmptyLabel.maximumNumberOfLines = 0
        growthEmptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        growthFootnoteLabel.font = InsightType.system(11.5, .regular)
        growthFootnoteLabel.textColor = InsightPalette.tertiary
        growthFootnoteLabel.maximumNumberOfLines = 0
        growthFootnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let divider = HairlineView(axis: .horizontal, color: Theme.hairline)

        let title = makeTitle("Growth timeline")
        let subtitle = makeSubtitle("What entered the library, read as tracks, albums, artists, playlists and favorites over time.")
        addFullWidth(title, to: stack)
        addFullWidth(subtitle, to: stack)
        stack.setCustomSpacing(12, after: subtitle)
        addFullWidth(growthMetricControl, to: stack)
        addFullWidth(growthRangeControl, to: stack)
        addFullWidth(growthRowsStack, to: stack)
        addFullWidth(growthEmptyLabel, to: stack)
        stack.setCustomSpacing(12, after: growthEmptyLabel)
        addFullWidth(divider, to: stack)
        addFullWidth(growthFootnoteLabel, to: stack)
        return growthCard
    }

    private func makeListeningCard() -> NSView {
        listeningCard.cornerRadius = 16
        listeningCard.fillColor = InsightPalette.surface
        listeningCard.borderColor = Theme.hairline
        listeningCard.borderWidth = 0.5
        listeningCard.shadowOpacity = 0.032
        listeningCard.translatesAutoresizingMaskIntoConstraints = false
        let stack = makeCardStack(listeningCard, spacing: 10)

        overlapBar.heightAnchor.constraint(equalToConstant: 14).isActive = true

        func legend(caption: String, valueLabel: NSTextField, valueColor: NSColor) -> NSStackView {
            let captionLabel = makeCaption(caption)
            valueLabel.font = InsightType.digits(14, .semibold)
            valueLabel.textColor = valueColor
            valueLabel.lineBreakMode = .byTruncatingTail
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let column = NSStackView()
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 3
            column.translatesAutoresizingMaskIntoConstraints = false
            addFullWidth(captionLabel, to: column)
            addFullWidth(valueLabel, to: column)
            return column
        }

        let inLegend = legend(caption: "IN LIBRARY", valueLabel: inLibraryValueLabel, valueColor: InsightPalette.violetDeep)
        let notLegend = legend(caption: "NOT IN LIBRARY", valueLabel: notInLibraryValueLabel, valueColor: InsightPalette.secondary)
        let legendRow = NSStackView(views: [inLegend, notLegend])
        legendRow.orientation = .horizontal
        legendRow.alignment = .top
        legendRow.distribution = .fillEqually
        legendRow.spacing = 16
        legendRow.translatesAutoresizingMaskIntoConstraints = false
        inLegend.widthAnchor.constraint(equalTo: legendRow.widthAnchor, multiplier: 0.5, constant: -8).isActive = true
        notLegend.widthAnchor.constraint(equalTo: legendRow.widthAnchor, multiplier: 0.5, constant: -8).isActive = true

        configureVerticalStack(overlapSection, spacing: 10)
        addFullWidth(overlapBar, to: overlapSection)
        addFullWidth(legendRow, to: overlapSection)

        listeningEmptyLabel.stringValue = "No recorded listening to compare with the saved library yet."
        listeningEmptyLabel.font = InsightType.system(12.5, .regular)
        listeningEmptyLabel.textColor = InsightPalette.secondary
        listeningEmptyLabel.maximumNumberOfLines = 0

        topArtistsTitleLabel.attributedStringValue = NSAttributedString(
            string: "TOP LIBRARY ARTISTS BY LISTENING TIME",
            attributes: [
                .font: InsightType.system(9.5, .semibold),
                .foregroundColor: InsightPalette.tertiary,
                .kern: 0.7
            ]
        )
        topArtistsTitleLabel.lineBreakMode = .byTruncatingTail
        topArtistsTitleLabel.toolTip = "Top library artists by listening time"
        configureVerticalStack(topArtistsStack, spacing: 0)

        topArtistsEmptyLabel.stringValue = "No library artists with recorded listening in this snapshot."
        topArtistsEmptyLabel.font = InsightType.system(12.5, .regular)
        topArtistsEmptyLabel.textColor = InsightPalette.secondary
        topArtistsEmptyLabel.maximumNumberOfLines = 0

        let noteBox = listeningNoteBox
        noteBox.cornerRadius = 11
        noteBox.borderColor = .clear
        noteBox.borderWidth = 0
        noteBox.shadowOpacity = 0
        noteBox.translatesAutoresizingMaskIntoConstraints = false

        let noteCaption = makeCaption("ABOUT THIS MEASURE")
        noteCaption.translatesAutoresizingMaskIntoConstraints = false
        let caveatLabel = NSTextField(wrappingLabelWithString: LibraryInsightsPresentation.caveat)
        caveatLabel.font = InsightType.system(11.5, .regular)
        caveatLabel.textColor = InsightPalette.graphite
        caveatLabel.maximumNumberOfLines = 0
        caveatLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caveatLabel.setAccessibilityLabel("About listening overlap: \(LibraryInsightsPresentation.caveat)")
        caveatLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBox.addSubview(noteCaption)
        noteBox.addSubview(caveatLabel)
        NSLayoutConstraint.activate([
            noteCaption.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 14),
            noteCaption.trailingAnchor.constraint(lessThanOrEqualTo: noteBox.trailingAnchor, constant: -14),
            noteCaption.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 10),
            caveatLabel.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 14),
            caveatLabel.trailingAnchor.constraint(equalTo: noteBox.trailingAnchor, constant: -14),
            caveatLabel.topAnchor.constraint(equalTo: noteCaption.bottomAnchor, constant: 4),
            caveatLabel.bottomAnchor.constraint(equalTo: noteBox.bottomAnchor, constant: -11)
        ])

        addFullWidth(makeTitle("Listening overlap"), to: stack)
        addFullWidth(makeSubtitle("How recorded listening time divides between saved library tracks and everything else."), to: stack)
        addFullWidth(overlapSection, to: stack)
        addFullWidth(listeningEmptyLabel, to: stack)
        addFullWidth(topArtistsTitleLabel, to: stack)
        addFullWidth(topArtistsStack, to: stack)
        addFullWidth(topArtistsEmptyLabel, to: stack)
        stack.setCustomSpacing(14, after: topArtistsEmptyLabel)
        addFullWidth(noteBox, to: stack)
        return listeningCard
    }

    private func makePlaylistsCard() -> NSView {
        playlistsCard.cornerRadius = 16
        playlistsCard.fillColor = InsightPalette.surface
        playlistsCard.borderColor = Theme.hairline
        playlistsCard.borderWidth = 0.5
        playlistsCard.shadowOpacity = 0.032
        playlistsCard.translatesAutoresizingMaskIntoConstraints = false
        let stack = makeCardStack(playlistsCard, spacing: 10)

        playlistSummaryLabel.font = InsightType.digits(12.5, .medium)
        playlistSummaryLabel.textColor = InsightPalette.graphite
        playlistSummaryLabel.lineBreakMode = .byWordWrapping
        playlistSummaryLabel.maximumNumberOfLines = 0
        playlistSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let byTypeCaption = makeCaption("BY TYPE")
        playlistByTypeLabel.font = InsightType.system(12, .regular)
        playlistByTypeLabel.textColor = InsightPalette.secondary
        playlistByTypeLabel.maximumNumberOfLines = 0
        playlistByTypeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let byTypeStack = NSStackView()
        byTypeStack.orientation = .vertical
        byTypeStack.alignment = .leading
        byTypeStack.spacing = 3
        byTypeStack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(byTypeCaption, to: byTypeStack)
        addFullWidth(playlistByTypeLabel, to: byTypeStack)

        configureVerticalStack(largestStack, spacing: 2)
        configureVerticalStack(recentlyStack, spacing: 2)
        largestEmptyLabel.stringValue = "No largest playlists reported in this snapshot."
        largestEmptyLabel.font = InsightType.system(12, .regular)
        largestEmptyLabel.textColor = InsightPalette.secondary
        largestEmptyLabel.maximumNumberOfLines = 0
        recentlyEmptyLabel.stringValue = "No recent playlist additions reported in this snapshot."
        recentlyEmptyLabel.font = InsightType.system(12, .regular)
        recentlyEmptyLabel.textColor = InsightPalette.secondary
        recentlyEmptyLabel.maximumNumberOfLines = 0

        configureVerticalStack(playlistColumns, spacing: 16)
        configureVerticalStack(playlistLeftColumn, spacing: 6)
        configureVerticalStack(playlistRightColumn, spacing: 6)
        addFullWidth(playlistLeftColumn, to: playlistColumns)
        addFullWidth(playlistRightColumn, to: playlistColumns)
        addFullWidth(makeCaption("LARGEST PLAYLISTS"), to: playlistLeftColumn)
        addFullWidth(largestStack, to: playlistLeftColumn)
        addFullWidth(largestEmptyLabel, to: playlistLeftColumn)
        addFullWidth(makeCaption("RECENTLY ADDED"), to: playlistRightColumn)
        addFullWidth(recentlyStack, to: playlistRightColumn)
        addFullWidth(recentlyEmptyLabel, to: playlistRightColumn)

        configureVerticalStack(playlistContentStack, spacing: 10)
        addFullWidth(playlistSummaryLabel, to: playlistContentStack)
        addFullWidth(byTypeStack, to: playlistContentStack)
        addFullWidth(playlistColumns, to: playlistContentStack)

        playlistEmptyLabel.stringValue = "No playlists saved in this library."
        playlistEmptyLabel.font = InsightType.system(12.5, .regular)
        playlistEmptyLabel.textColor = InsightPalette.secondary
        playlistEmptyLabel.maximumNumberOfLines = 0

        addFullWidth(makeTitle("Playlists"), to: stack)
        addFullWidth(makeSubtitle("Saved playlists, what they contain, and which ones arrived most recently."), to: stack)
        addFullWidth(playlistContentStack, to: stack)
        addFullWidth(playlistEmptyLabel, to: stack)
        return playlistsCard
    }

    private func makeFavoritesCard() -> NSView {
        favoritesCard.cornerRadius = 16
        favoritesCard.fillColor = InsightPalette.surface
        favoritesCard.borderColor = Theme.hairline
        favoritesCard.borderWidth = 0.5
        favoritesCard.shadowOpacity = 0.032
        favoritesCard.translatesAutoresizingMaskIntoConstraints = false
        let stack = makeCardStack(favoritesCard, spacing: 10)

        favoritesSummaryLabel.font = InsightType.digits(13, .semibold)
        favoritesSummaryLabel.textColor = InsightPalette.graphite
        favoritesSummaryLabel.lineBreakMode = .byTruncatingTail

        let byTypeCaption = makeCaption("BY TYPE")
        favoritesByTypeLabel.font = InsightType.system(12, .regular)
        favoritesByTypeLabel.textColor = InsightPalette.secondary
        favoritesByTypeLabel.maximumNumberOfLines = 0
        favoritesByTypeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let byTypeStack = NSStackView()
        byTypeStack.orientation = .vertical
        byTypeStack.alignment = .leading
        byTypeStack.spacing = 3
        byTypeStack.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(byTypeCaption, to: byTypeStack)
        addFullWidth(favoritesByTypeLabel, to: byTypeStack)

        let byYearCaption = makeCaption("FAVORITES BY YEAR ADDED")
        configureVerticalStack(favoritesByYearStack, spacing: 4)
        favoritesByYearEmptyLabel.stringValue = "No favorite additions by year reported in this snapshot."
        favoritesByYearEmptyLabel.font = InsightType.system(12, .regular)
        favoritesByYearEmptyLabel.textColor = InsightPalette.secondary
        favoritesByYearEmptyLabel.maximumNumberOfLines = 0

        configureVerticalStack(favoritesContentStack, spacing: 10)
        addFullWidth(favoritesSummaryLabel, to: favoritesContentStack)
        addFullWidth(byTypeStack, to: favoritesContentStack)
        addFullWidth(byYearCaption, to: favoritesContentStack)
        addFullWidth(favoritesByYearStack, to: favoritesContentStack)
        addFullWidth(favoritesByYearEmptyLabel, to: favoritesContentStack)

        favoritesEmptyLabel.stringValue = "No favorites saved in this library."
        favoritesEmptyLabel.font = InsightType.system(12.5, .regular)
        favoritesEmptyLabel.textColor = InsightPalette.secondary
        favoritesEmptyLabel.maximumNumberOfLines = 0

        addFullWidth(makeTitle("Favorites"), to: stack)
        addFullWidth(makeSubtitle("Favorites saved across tracks, albums, artists and playlists."), to: stack)
        addFullWidth(favoritesContentStack, to: stack)
        addFullWidth(favoritesEmptyLabel, to: stack)
        return favoritesCard
    }

    private func makeActivityCard() -> NSView {
        activityCard.cornerRadius = 16
        activityCard.fillColor = InsightPalette.surface
        activityCard.borderColor = Theme.hairline
        activityCard.borderWidth = 0.5
        activityCard.shadowOpacity = 0.032
        activityCard.translatesAutoresizingMaskIntoConstraints = false
        let stack = makeCardStack(activityCard, spacing: 10)

        activitySummaryLabel.font = InsightType.digits(12, .medium)
        activitySummaryLabel.textColor = InsightPalette.secondary
        activitySummaryLabel.maximumNumberOfLines = 0
        activitySummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        activityChartTitleLabel.attributedStringValue = NSAttributedString(
            string: "ACTIVITY OVER TIME",
            attributes: [
                .font: InsightType.system(9.5, .semibold),
                .foregroundColor: InsightPalette.tertiary,
                .kern: 0.7
            ]
        )
        activityChartTitleLabel.lineBreakMode = .byTruncatingTail
        activityChartTitleLabel.toolTip = "Added versus removed tracks and playlists over time"

        activityRangeControl.selectedSegment = 0
        activityRangeControl.target = self
        activityRangeControl.action = #selector(activityRangeChanged(_:))

        activityChartLegendStack.orientation = .horizontal
        activityChartLegendStack.alignment = .centerY
        activityChartLegendStack.spacing = 14
        activityChartLegendStack.translatesAutoresizingMaskIntoConstraints = false
        let legendItems: [(String, NSColor)] = [
            ("Added tracks", InsightPalette.violet),
            ("Removed tracks", InsightPalette.coral),
            ("Added playlists", InsightPalette.apricot),
            ("Removed playlists", InsightPalette.coral.withAlphaComponent(0.55))
        ]
        for (title, color) in legendItems {
            let swatch = NSView()
            swatch.wantsLayer = true
            swatch.layer?.backgroundColor = color.cgColor
            swatch.layer?.cornerRadius = 3
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.widthAnchor.constraint(equalToConstant: 8).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let label = NSTextField(labelWithString: title)
            label.font = InsightType.system(10.5, .regular)
            label.textColor = InsightPalette.secondary
            label.lineBreakMode = .byTruncatingTail
            let item = NSStackView(views: [swatch, label])
            item.orientation = .horizontal
            item.alignment = .centerY
            item.spacing = 5
            item.translatesAutoresizingMaskIntoConstraints = false
            activityChartLegendStack.addArrangedSubview(item)
        }

        configureVerticalStack(activityChartRowsStack, spacing: 4)
        activityChartEmptyLabel.stringValue = "No dated activity to chart in this snapshot."
        activityChartEmptyLabel.font = InsightType.system(12, .regular)
        activityChartEmptyLabel.textColor = InsightPalette.secondary
        activityChartEmptyLabel.maximumNumberOfLines = 0

        configureVerticalStack(activityRowsStack, spacing: 2)
        activityRowsEmptyLabel.stringValue = "No yearly activity breakdown reported in this snapshot."
        activityRowsEmptyLabel.font = InsightType.system(12, .regular)
        activityRowsEmptyLabel.textColor = InsightPalette.secondary
        activityRowsEmptyLabel.maximumNumberOfLines = 0

        transactionTitleLabel.attributedStringValue = NSAttributedString(
            string: "TRANSACTION TYPES",
            attributes: [
                .font: InsightType.system(9.5, .semibold),
                .foregroundColor: InsightPalette.tertiary,
                .kern: 0.7
            ]
        )
        transactionTitleLabel.lineBreakMode = .byTruncatingTail
        transactionTitleLabel.toolTip = "Transaction types recorded in library activity"
        configureVerticalStack(transactionStack, spacing: 0)

        configureVerticalStack(activityContentStack, spacing: 10)
        addFullWidth(activitySummaryLabel, to: activityContentStack)
        addFullWidth(activityChartTitleLabel, to: activityContentStack)
        addFullWidth(activityRangeControl, to: activityContentStack)
        addFullWidth(activityChartLegendStack, to: activityContentStack)
        addFullWidth(activityChartRowsStack, to: activityContentStack)
        addFullWidth(activityChartEmptyLabel, to: activityContentStack)
        addFullWidth(activityRowsStack, to: activityContentStack)
        addFullWidth(activityRowsEmptyLabel, to: activityContentStack)
        addFullWidth(transactionTitleLabel, to: activityContentStack)
        addFullWidth(transactionStack, to: activityContentStack)

        activityEmptyLabel.stringValue = "No library change activity recorded in this snapshot."
        activityEmptyLabel.font = InsightType.system(12.5, .regular)
        activityEmptyLabel.textColor = InsightPalette.secondary
        activityEmptyLabel.maximumNumberOfLines = 0

        addFullWidth(makeTitle("Activity"), to: stack)
        addFullWidth(makeSubtitle("Library additions and removals recorded in this snapshot."), to: stack)
        addFullWidth(activityContentStack, to: stack)
        addFullWidth(activityEmptyLabel, to: stack)
        return activityCard
    }

    private func makeFootnote() -> NSView {
        let caption = makeCaption("LIMITATIONS")
        configureVerticalStack(limitationsStack, spacing: 4)
        limitationsEmptyLabel.stringValue = "No limitations reported for this snapshot."
        limitationsEmptyLabel.font = InsightType.system(11.5, .regular)
        limitationsEmptyLabel.textColor = InsightPalette.tertiary
        limitationsEmptyLabel.maximumNumberOfLines = 0

        let divider = HairlineView(axis: .horizontal, color: Theme.hairline)
        sourceLabel.font = InsightType.digits(11, .medium)
        sourceLabel.textColor = InsightPalette.tertiary
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.toolTip = sourceLabel.stringValue
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel("Library limitations and source")
        addFullWidth(caption, to: stack)
        addFullWidth(limitationsStack, to: stack)
        addFullWidth(limitationsEmptyLabel, to: stack)
        stack.setCustomSpacing(10, after: limitationsEmptyLabel)
        addFullWidth(divider, to: stack)
        addFullWidth(sourceLabel, to: stack)
        return stack
    }

    // MARK: Updates

    private func updateContent() {
        guard let insights else { return }
        let through = insights.throughDate.map { LibraryInsightsPresentation.formatDate($0) } ?? "date not reported"
        throughLabel.stringValue = "Through \(through)"
        throughLabel.toolTip = throughLabel.stringValue

        let s = insights.summary
        let tiles = [
            LibraryMetricTile(caption: "Tracks", value: LibraryInsightsPresentation.formatInteger(s.tracks),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.importedTracks)) imported"),
            LibraryMetricTile(caption: "Albums", value: LibraryInsightsPresentation.formatInteger(s.albums),
                              detail: "Saved albums"),
            LibraryMetricTile(caption: "Artists", value: LibraryInsightsPresentation.formatInteger(s.artists),
                              detail: "Saved artists"),
            LibraryMetricTile(caption: "Playlists", value: LibraryInsightsPresentation.formatInteger(s.playlists),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.playlistsWithItems)) with items"),
            LibraryMetricTile(caption: "Imported", value: LibraryInsightsPresentation.formatInteger(s.importedTracks),
                              detail: "From imports"),
            LibraryMetricTile(caption: "Playlist-only", value: LibraryInsightsPresentation.formatInteger(s.playlistOnlyTracks),
                              detail: "\(LibraryInsightsPresentation.formatInteger(s.tracksInNoPlaylist)) in no playlist")
        ]
        metricGrid.setTiles(tiles)

        growthMetricControl.selectedSegment = growthMetric.rawValue
        growthRangeControl.selectedSegment = growthRange.rawValue
        activityRangeControl.selectedSegment = activityChartRange.rawValue
        updateGrowth(with: insights)

        updateListening(with: insights)
        updatePlaylists(with: insights)
        updateFavorites(with: insights)
        updateActivity(with: insights)
        updateFootnote(with: insights)
    }

    @objc private func growthControlsChanged(_ sender: LibraryPillControl) {
        if sender === growthMetricControl {
            growthMetric = LibraryGrowthMetric(rawValue: max(0, sender.selectedSegment)) ?? .tracks
        } else if sender === growthRangeControl {
            growthRange = LibraryGrowthRange(rawValue: max(0, sender.selectedSegment)) ?? .year
        }
        if let insights { updateGrowth(with: insights) }
    }

    @objc private func activityRangeChanged(_ sender: LibraryPillControl) {
        activityChartRange = LibraryGrowthRange(rawValue: max(0, sender.selectedSegment)) ?? .year
        if let insights { updateActivity(with: insights) }
    }

    func selectActivityRange(_ range: LibraryGrowthRange) {
        activityChartRange = range
        activityRangeControl.selectedSegment = range.rawValue
        if let insights { updateActivity(with: insights) }
    }

    func selectGrowth(metric: LibraryGrowthMetric, range: LibraryGrowthRange) {
        growthMetric = metric
        growthRange = range
        growthMetricControl.selectedSegment = metric.rawValue
        growthRangeControl.selectedSegment = range.rawValue
        if let insights { updateGrowth(with: insights) }
    }

    private func updateGrowth(with insights: LibraryInsights) {
        removeArranged(growthRowsStack)
        growthRows = []
        let points = LibraryInsightsPresentation.growthPoints(for: insights, metric: growthMetric, range: growthRange)
        let maxCount = points.map(\.count).max() ?? 0
        for point in points {
            let accessibility = LibraryInsightsPresentation.growthAccessibilityLabel(
                metric: growthMetric, range: growthRange, point: point
            )
            let row = LibraryBarRowView(
                label: point.label,
                count: point.count,
                maxCount: maxCount,
                accessibilityLabel: accessibility
            )
            addFullWidth(row, to: growthRowsStack)
            growthRows.append(row)
        }
        growthEmptyLabel.stringValue = LibraryInsightsPresentation.growthEmptyMessage(metric: growthMetric, range: growthRange)
        setVisible(growthEmptyLabel, points.isEmpty)
        setVisible(growthRowsStack, !points.isEmpty)
        growthFootnoteLabel.stringValue = LibraryInsightsPresentation.growthFootnote(for: insights)
    }

    private func updateListening(with insights: LibraryInsights) {
        let listening = insights.listening
        let total = listening.inLibraryMs + listening.notInLibraryMs
        if total <= 0 {
            setVisible(overlapSection, false)
            setVisible(listeningEmptyLabel, true)
            overlapBar.inLibraryFraction = 0
        } else {
            setVisible(overlapSection, true)
            setVisible(listeningEmptyLabel, false)
            let fraction = CGFloat(listening.inLibraryMs) / CGFloat(total)
            overlapBar.inLibraryFraction = fraction
            inLibraryValueLabel.stringValue = "\(LibraryInsightsPresentation.formatDuration(milliseconds: listening.inLibraryMs)) · \(LibraryInsightsPresentation.formatShare(listening.inLibraryShare))"
            notInLibraryValueLabel.stringValue = "\(LibraryInsightsPresentation.formatDuration(milliseconds: listening.notInLibraryMs)) · \(LibraryInsightsPresentation.formatShare(1 - listening.inLibraryShare))"
            inLibraryValueLabel.toolTip = "In library: \(inLibraryValueLabel.stringValue)"
            notInLibraryValueLabel.toolTip = "Not in library: \(notInLibraryValueLabel.stringValue)"
        }

        removeArranged(topArtistsStack)
        topArtistRows = []
        let artists = LibraryInsightsPresentation.sortedTopArtists(listening.topArtists)
        let maxMs = artists.map(\.listenedMs).max() ?? 0
        for (index, artist) in artists.enumerated() {
            let row = LibraryArtistRowView(rank: index + 1, name: artist.name,
                                           milliseconds: artist.listenedMs, maxMilliseconds: maxMs)
            addFullWidth(row, to: topArtistsStack)
            topArtistRows.append(row)
        }
        let hasArtists = !artists.isEmpty
        setVisible(topArtistsTitleLabel, hasArtists)
        setVisible(topArtistsStack, hasArtists)
        setVisible(topArtistsEmptyLabel, !hasArtists)
    }

    private func updatePlaylists(with insights: LibraryInsights) {
        let playlists = insights.playlists
        let isEmpty = playlists.total == 0 && playlists.largest.isEmpty && playlists.recentlyAdded.isEmpty
        setVisible(playlistEmptyLabel, isEmpty)
        setVisible(playlistContentStack, !isEmpty)
        guard !isEmpty else { return }

        playlistSummaryLabel.stringValue = LibraryInsightsPresentation.playlistSummary(playlists)
        playlistByTypeLabel.stringValue = LibraryInsightsPresentation.byTypeSummary(playlists.byType)

        removeArranged(largestStack)
        largestRows = []
        for playlist in playlists.largest {
            let badges = LibraryInsightsPresentation.playlistBadges(playlist)
            let meta = LibraryInsightsPresentation.playlistLargestMeta(playlist)
            let badgeText = badges.isEmpty ? "" : ", \(badges.joined(separator: ", "))"
            let summary = "\(playlist.title), \(meta)\(badgeText)"
            let row = LibraryPlaylistRowView(title: playlist.title, meta: meta, badges: badges,
                                             accessibilityLabel: summary)
            addFullWidth(row, to: largestStack)
            largestRows.append(row)
        }
        setVisible(largestStack, !largestRows.isEmpty)
        setVisible(largestEmptyLabel, largestRows.isEmpty)

        removeArranged(recentlyStack)
        recentRows = []
        for playlist in playlists.recentlyAdded {
            let meta = LibraryInsightsPresentation.playlistRecentMeta(playlist)
            let summary = "\(playlist.title), \(meta)"
            let row = LibraryPlaylistRowView(title: playlist.title, meta: meta, badges: [],
                                             accessibilityLabel: summary)
            addFullWidth(row, to: recentlyStack)
            recentRows.append(row)
        }
        setVisible(recentlyStack, !recentRows.isEmpty)
        setVisible(recentlyEmptyLabel, recentRows.isEmpty)
    }

    private func updateFavorites(with insights: LibraryInsights) {
        let favorites = insights.favorites
        let isEmpty = favorites.total == 0 && favorites.byType.isEmpty && favorites.byYear.isEmpty
        setVisible(favoritesEmptyLabel, isEmpty)
        setVisible(favoritesContentStack, !isEmpty)
        guard !isEmpty else { return }

        favoritesSummaryLabel.stringValue = LibraryInsightsPresentation.formatCount(
            favorites.total, singular: "favorite"
        )
        favoritesByTypeLabel.stringValue = LibraryInsightsPresentation.byTypeSummary(favorites.byType)

        removeArranged(favoritesByYearStack)
        favoritesRows = []
        let years = LibraryInsightsPresentation.sortedYearCounts(favorites.byYear)
        let maxCount = years.map(\.count).max() ?? 0
        for item in years {
            let accessibility = "\(LibraryInsightsPresentation.formatInteger(item.count)) favorites in \(item.year)"
            let row = LibraryBarRowView(label: item.year, count: item.count, maxCount: maxCount,
                                        accessibilityLabel: accessibility)
            addFullWidth(row, to: favoritesByYearStack)
            favoritesRows.append(row)
        }
        setVisible(favoritesByYearStack, !favoritesRows.isEmpty)
        setVisible(favoritesByYearEmptyLabel, favoritesRows.isEmpty)
    }

    private func updateActivity(with insights: LibraryInsights) {
        let activity = insights.activity
        let isEmpty = activity.byYear.isEmpty && activity.byMonth.isEmpty
            && activity.transactionTypes.isEmpty
            && activity.firstDate == nil && activity.lastDate == nil
            && activity.addedTracks == 0 && activity.removedTracks == 0
            && activity.addedPlaylists == 0 && activity.removedPlaylists == 0
        setVisible(activityEmptyLabel, isEmpty)
        setVisible(activityContentStack, !isEmpty)
        guard !isEmpty else { return }

        activitySummaryLabel.stringValue = LibraryInsightsPresentation.activitySummary(activity)
        activityRangeControl.selectedSegment = activityChartRange.rawValue
        updateActivityChart(with: insights)

        removeArranged(activityRowsStack)
        activityRows = []
        for year in LibraryInsightsPresentation.sortedActivity(activity.byYear) {
            let row = LibraryActivityRowView(year: year)
            addFullWidth(row, to: activityRowsStack)
            activityRows.append(row)
        }
        setVisible(activityRowsStack, !activityRows.isEmpty)
        setVisible(activityRowsEmptyLabel, activityRows.isEmpty)

        removeArranged(transactionStack)
        transactionRows = []
        for item in LibraryInsightsPresentation.sortedTypes(activity.transactionTypes) {
            let title = LibraryInsightsPresentation.typeLabel(item.type)
            let value = LibraryInsightsPresentation.formatInteger(item.count)
            let summary = "\(title): \(value)"
            let row = LibraryKeyValueRowView(title: title, value: value, accessibilityLabel: summary)
            addFullWidth(row, to: transactionStack)
            transactionRows.append(row)
        }
        let hasTransactions = !transactionRows.isEmpty
        setVisible(transactionTitleLabel, hasTransactions)
        setVisible(transactionStack, hasTransactions)
    }

    private func updateActivityChart(with insights: LibraryInsights) {
        removeArranged(activityChartRowsStack)
        activityChartRows = []
        let points = LibraryInsightsPresentation.activityChartPoints(for: insights, range: activityChartRange)
        let maxTracks = points.map { max($0.addedTracks, $0.removedTracks) }.max() ?? 0
        let maxPlaylists = points.map { max($0.addedPlaylists, $0.removedPlaylists) }.max() ?? 0
        for point in points {
            let row = LibraryActivityChartRowView(point: point, maxTracks: maxTracks, maxPlaylists: maxPlaylists)
            addFullWidth(row, to: activityChartRowsStack)
            activityChartRows.append(row)
        }
        activityChartEmptyLabel.stringValue = LibraryInsightsPresentation.activityChartEmptyMessage(range: activityChartRange)
        setVisible(activityChartRowsStack, !points.isEmpty)
        setVisible(activityChartEmptyLabel, points.isEmpty)
        setVisible(activityChartLegendStack, !points.isEmpty)
        setVisible(activityChartTitleLabel, true)
        setVisible(activityRangeControl, true)
    }

    private func updateFootnote(with insights: LibraryInsights) {
        removeArranged(limitationsStack)
        limitationLabels = []
        for limitation in insights.limitations {
            let label = NSTextField(wrappingLabelWithString: "• \(limitation)")
            label.font = InsightType.system(11.5, .regular)
            label.textColor = InsightPalette.tertiary
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addFullWidth(label, to: limitationsStack)
            limitationLabels.append(label)
        }
        let hasLimitations = !limitationsStack.arrangedSubviews.isEmpty
        setVisible(limitationsStack, hasLimitations)
        setVisible(limitationsEmptyLabel, !hasLimitations)
        sourceLabel.stringValue = LibraryInsightsPresentation.sourceSummary(throughDate: insights.throughDate)
        sourceLabel.toolTip = sourceLabel.stringValue
    }
}
