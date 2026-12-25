import AppKit
import QuartzCore

// MARK: - Explicit Songs destination action

/// A request to jump to the dedicated Songs section. `songID` selects an exact
/// song when one exists; otherwise `query` can prefill the explorer search.
struct MusicSongsAction: Equatable, Sendable {
    let songID: String?
    let query: String?

    init(songID: String? = nil, query: String? = nil) {
        self.songID = songID
        self.query = query
    }
}

// MARK: - Link button

final class MusicLinkButton: NSButton {
    var onClick: (() -> Void)?
    var route: MusicRoute?

    private var linkColor: NSColor
    private var linkFont: NSFont
    private var linkAlignment: NSTextAlignment

    init(
        title: String,
        accessibilityLabel: String? = nil,
        toolTip: String? = nil,
        identifier: String? = nil,
        color: NSColor = Theme.raspberryDeep,
        fontSize: CGFloat = 13,
        weight: NSFont.Weight = .medium,
        alignment: NSTextAlignment = .left
    ) {
        self.linkColor = color
        self.linkFont = Typography.system(fontSize, weight)
        self.linkAlignment = alignment
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        self.alignment = alignment
        focusRingType = .exterior
        contentTintColor = color
        cell?.lineBreakMode = .byTruncatingTail
        cell?.wraps = false
        cell?.isScrollable = false
        target = self
        action = #selector(clicked)
        applyTitle(title)
        setAccessibilityLabel(accessibilityLabel ?? title)
        self.toolTip = toolTip ?? title
        if let identifier { self.identifier = NSUserInterfaceItemIdentifier(identifier) }
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.init(48), for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        title: String,
        accessibilityLabel: String? = nil,
        toolTip: String? = nil,
        color: NSColor? = nil,
        font: NSFont? = nil,
        alignment: NSTextAlignment? = nil
    ) {
        if let color {
            linkColor = color
            contentTintColor = color
        }
        if let font {
            linkFont = font
        }
        if let alignment {
            linkAlignment = alignment
            self.alignment = alignment
        }
        applyTitle(title)
        if let accessibilityLabel { setAccessibilityLabel(accessibilityLabel) }
        self.toolTip = toolTip
    }

    private func applyTitle(_ text: String) {
        self.title = text
        let style = NSMutableParagraphStyle()
        style.alignment = linkAlignment
        style.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: linkFont,
            .foregroundColor: linkColor,
            .paragraphStyle: style
        ])
    }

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

    @objc private func clicked() {
        onClick?()
    }
}

// MARK: - Share bar

/// Thin capsule meter used by bento list rows. The track stays muted while the
/// fill uses the iris-violet accent tokens.
final class BentoShareBarView: NSView {
    private let fraction: Double
    private let fillColor: NSColor
    private let fillView = NSView()

    init(fraction: Double, fillColor: NSColor) {
        self.fraction = max(0, min(1, fraction))
        self.fillColor = fillColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        fillView.wantsLayer = true
        fillView.layer?.cornerCurve = .continuous
        addSubview(fillView)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        layer?.backgroundColor = resolvedCGColor(Theme.raspberryTint)
        fillView.layer?.backgroundColor = resolvedCGColor(fillColor)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let radius = bounds.height / 2
        layer?.cornerRadius = radius
        fillView.layer?.cornerRadius = radius
        fillView.frame = CGRect(
            x: 0,
            y: 0,
            width: bounds.width * CGFloat(fraction),
            height: bounds.height
        )
    }
}

// MARK: - Hero ambient wash

/// Quiet iris-violet wash behind the hero identity, clipped to the card radius.
final class HeroAmbientWashView: NSView {
    private let gradient = CAGradientLayer()

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.0, y: 1.0)
        gradient.endPoint = CGPoint(x: 1.0, y: 0.0)
        gradient.locations = [0, 0.55, 1]
        layer?.addSublayer(gradient)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        gradient.colors = [
            resolvedCGColor(Theme.raspberry.withAlphaComponent(0.22)),
            resolvedCGColor(Theme.raspberry.withAlphaComponent(0.08)),
            resolvedCGColor(NSColor.clear)
        ]
        gradient.frame = bounds
        needsLayout = true
    }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

struct RankedRowArtwork {
    let id: String?
    let title: String?
    let artist: String?
    let album: String?
}

// MARK: - Shared UI builders

@MainActor
enum MusicDetailUI {
    static func appendFullWidth(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    static func buildScopeBar(
        _ bar: NSView,
        label: NSTextField,
        button: HomeLinkButton,
        identifier: String,
        target: AnyObject,
        action: Selector
    ) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        label.font = FontSupport.system(size: 11.5, weight: .medium)
        label.textColor = Theme.textTertiary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.font = FontSupport.system(size: 11.5, weight: .semibold)
        button.contentTintColor = Theme.raspberryDeep
        button.focusRingType = .exterior
        button.target = target
        button.action = action
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        bar.addSubview(label)
        bar.addSubview(button)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8),
            button.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
    }

    static func configureCloseButton(
        _ button: HomeLinkButton,
        identifier: String,
        target: AnyObject,
        action: Selector
    ) {
        button.title = ""
        button.isBordered = false
        button.contentTintColor = Theme.textSecondary
        button.focusRingType = .exterior
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityLabel("Close")
        if let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) {
            image.isTemplate = true
            button.image = image
        }
        button.target = target
        button.action = action
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    static func stateLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.system(12, .regular)
        label.textColor = Theme.textSecondary
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func stateTitleLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.system(13, .medium)
        label.textColor = Theme.textSecondary
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func metaLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.system(11, .regular)
        label.textColor = Theme.textTertiary
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func metricRow(_ title: String, _ value: String) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = Typography.system(11.5, .regular)
        titleLabel.textColor = Theme.textSecondary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = Typography.digits(12, .semibold)
        valueLabel.textColor = Theme.textPrimary
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.toolTip = value
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [titleLabel, valueLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    static func linkRow(button: MusicLinkButton, meta: NSTextField) -> NSStackView {
        linkRow(titleView: button, meta: meta)
    }

    static func linkRow(titleView: NSView, meta: NSTextField) -> NSStackView {
        let row = NSStackView(views: [titleView, meta])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 2
        row.translatesAutoresizingMaskIntoConstraints = false
        titleView.translatesAutoresizingMaskIntoConstraints = false
        meta.translatesAutoresizingMaskIntoConstraints = false
        titleView.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        meta.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        return row
    }

    static func makeKPICard(title: String, value: String, detail: String, toolTip: String? = nil) -> NSView {
        let surface = AppSurfaceView()
        surface.cornerRadius = 12
        surface.fillColor = Theme.surface
        surface.borderColor = Theme.borderSubtle
        surface.borderWidth = 1
        surface.shadowOpacity = 0
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel("\(title): \(value). \(detail)")

        let titleLabel = NSTextField(labelWithString: title.uppercased())
        titleLabel.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.textTertiary,
            .kern: 0.75
        ])
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = Typography.digits(20, .semibold)
        valueLabel.textColor = Theme.textPrimary
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.maximumNumberOfLines = 1
        valueLabel.setContentCompressionResistancePriority(.init(700), for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = Typography.system(11, .regular)
        detailLabel.textColor = Theme.textTertiary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, valueLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            surface.heightAnchor.constraint(equalToConstant: 92),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: surface.bottomAnchor, constant: -12),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            valueLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        if let toolTip {
            surface.toolTip = toolTip
            titleLabel.toolTip = toolTip
        }
        return surface
    }

    static func makeShareBar(fraction: Double, color: NSColor = Theme.raspberry) -> BentoShareBarView {
        let bar = BentoShareBarView(fraction: fraction, fillColor: color)
        bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return bar
    }

    static func makeShareBarLine(
        fraction: Double,
        label: String,
        color: NSColor = Theme.raspberry,
        toolTip: String? = nil
    ) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let bar = makeShareBar(fraction: fraction, color: color)
        let percent = NSTextField(labelWithString: label)
        percent.font = Typography.digits(10.5, .semibold)
        percent.textColor = Theme.raspberryDeep
        percent.alignment = .right
        percent.lineBreakMode = .byTruncatingTail
        percent.setContentHuggingPriority(.required, for: .horizontal)
        percent.setContentCompressionResistancePriority(.required, for: .horizontal)
        percent.translatesAutoresizingMaskIntoConstraints = false
        if let toolTip {
            container.toolTip = toolTip
            bar.toolTip = toolTip
            percent.toolTip = toolTip
        }
        container.addSubview(bar)
        container.addSubview(percent)
        let minBar = bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 8)
        minBar.priority = .init(750)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 18),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            minBar,
            percent.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 8),
            percent.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            percent.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    static func makeShareBarMetricRow(
        title: String,
        value: String,
        fraction: Double,
        color: NSColor = Theme.raspberry
    ) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(metricRow(title, value), to: stack)
        let line = makeShareBarLine(
            fraction: fraction,
            label: FormatSupport.formatWholePercent(fraction),
            color: color,
            toolTip: "\(title): \(FormatSupport.formatWholePercent(fraction)) share"
        )
        appendFullWidth(line, to: stack)
        return stack
    }

    static func makeTrackColumnHeader() -> NSView {
        let title = NSTextField(labelWithString: "TRACK")
        title.attributedStringValue = NSAttributedString(string: "TRACK", attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.textTertiary,
            .kern: 0.75
        ])
        title.translatesAutoresizingMaskIntoConstraints = false
        let rate = NSTextField(labelWithString: "SKIP RATE")
        rate.attributedStringValue = NSAttributedString(string: "SKIP RATE", attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.textTertiary,
            .kern: 0.75
        ])
        rate.alignment = .right
        rate.setContentHuggingPriority(.required, for: .horizontal)
        rate.setContentCompressionResistancePriority(.required, for: .horizontal)
        rate.translatesAutoresizingMaskIntoConstraints = false
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let row = NSStackView(views: [spacer, title, rate])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        rate.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return row
    }

    static func trackSkipRate(plays: MusicCounterCoverage, skips: MusicCounterCoverage) -> String {
        guard plays.state != .unavailable,
              skips.state != .unavailable,
              let playCount = plays.value,
              let skipCount = skips.value,
              playCount > 0 else { return "—" }
        return String(format: "%.1f%%", Double(skipCount) / Double(playCount) * 100)
    }

    static func makeRankedRow(
        rank: Int,
        titleView: NSView,
        meta: NSTextField,
        covers: CoverLibrary? = nil,
        artwork: RankedRowArtwork? = nil,
        shareFraction: Double? = nil,
        shareText: String? = nil,
        color: NSColor = Theme.raspberry,
        shareToolTip: String? = nil,
        trailingValue: String? = nil,
        trailingWidth: CGFloat = 72
    ) -> NSView {
        let rankLabel = NSTextField(labelWithString: "\(rank)")
        rankLabel.font = Typography.digits(10.5, .semibold)
        rankLabel.textColor = Theme.textTertiary
        rankLabel.alignment = .right
        rankLabel.translatesAutoresizingMaskIntoConstraints = false
        rankLabel.setContentHuggingPriority(.required, for: .horizontal)
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 3
        body.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(titleView, to: body)
        appendFullWidth(meta, to: body)
        if let shareFraction {
            body.setCustomSpacing(5, after: meta)
            let line = makeShareBarLine(
                fraction: shareFraction,
                label: shareText ?? FormatSupport.formatWholePercent(shareFraction),
                color: color,
                toolTip: shareToolTip
            )
            appendFullWidth(line, to: body)
        }

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(rankLabel)
        rankLabel.widthAnchor.constraint(equalToConstant: 22).isActive = true

        var bodyInset: CGFloat = 30
        if let artwork {
            let thumb = AlbumArtView(cornerStyle: .rounded(radius: 5))
            thumb.translatesAutoresizingMaskIntoConstraints = false
            thumb.display(using: covers, id: artwork.id, title: artwork.title, artist: artwork.artist, album: artwork.album)
            if let name = artwork.title ?? artwork.album ?? artwork.artist, !name.isEmpty {
                thumb.toolTip = "Artwork for \(name)"
                thumb.accessibilityText = "Artwork for \(name)"
            }
            NSLayoutConstraint.activate([
                thumb.widthAnchor.constraint(equalToConstant: 28),
                thumb.heightAnchor.constraint(equalToConstant: 28)
            ])
            row.addArrangedSubview(thumb)
            bodyInset += 36
        }
        row.addArrangedSubview(body)

        if let trailingValue {
            let trailingLabel = NSTextField(labelWithString: trailingValue)
            trailingLabel.font = Typography.digits(11.5, .semibold)
            trailingLabel.textColor = Theme.textPrimary
            trailingLabel.alignment = .right
            trailingLabel.lineBreakMode = .byTruncatingTail
            trailingLabel.toolTip = "Skip rate · skips ÷ plays"
            trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
            trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            trailingLabel.translatesAutoresizingMaskIntoConstraints = false
            trailingLabel.widthAnchor.constraint(equalToConstant: trailingWidth).isActive = true
            row.addArrangedSubview(trailingLabel)
            bodyInset += trailingWidth + 8
        }
        body.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -bodyInset).isActive = true
        return row
    }

    static func makeBentoCard(title: String, source: String? = nil, body: [NSView]) -> NSView {
        let surface = AppSurfaceView()
        surface.cornerRadius = 14
        surface.fillColor = Theme.surface
        surface.borderColor = Theme.borderSubtle
        surface.borderWidth = 1
        surface.shadowOpacity = 0
        surface.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: title.uppercased())
        caption.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.textTertiary,
            .kern: 0.75
        ])
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.toolTip = nil
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel(title)
        if let source, !source.isEmpty {
            caption.setAccessibilityHelp("Source: \(source)")
            surface.setAccessibilityHelp("Source: \(source)")
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        appendFullWidth(caption, to: stack)
        stack.setCustomSpacing(10, after: caption)
        for view in body {
            appendFullWidth(view, to: stack)
        }
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -14)
        ])
        return surface
    }

    static func dateText(_ iso: String) -> String {
        if let civil = CivilDate.parseISO(iso) {
            return civil.monthDayYear
        }
        return iso
    }

    static func counterText(_ coverage: MusicCounterCoverage, noun: String) -> String {
        let value = coverage.value ?? 0
        let label = value == 1 ? noun : noun + "s"
        switch coverage.state {
        case .unavailable:
            return "\(noun)s not covered"
        case .complete:
            return "\(FormatSupport.groupedInteger(value)) \(label)"
        case .partial:
            return "\(FormatSupport.groupedInteger(value)) \(label) (\(coverage.matchedRows) of \(coverage.totalRows) rows matched)"
        }
    }

    static func kpiCounter(
        _ coverage: MusicCounterCoverage,
        noun: String
    ) -> (value: String, detail: String, help: String) {
        let help = counterText(coverage, noun: noun)
        switch coverage.state {
        case .unavailable:
            return ("—", "not covered", help)
        case .complete:
            return (FormatSupport.groupedInteger(coverage.value ?? 0), "daily history", help)
        case .partial:
            return (
                FormatSupport.groupedInteger(coverage.value ?? 0),
                "partial · \(coverage.matchedRows) of \(coverage.totalRows) rows",
                help
            )
        }
    }

    static func refreshBentoAppearance(in view: NSView) {
        if let surface = view as? AppSurfaceView {
            surface.refreshAppearance()
        }
        if let badge = view as? InsightBadgeLabel {
            badge.refreshAppearance()
        }
        if let bar = view as? BentoShareBarView {
            bar.refreshAppearance()
        }
        if let wash = view as? HeroAmbientWashView {
            wash.refreshAppearance()
        }
        for subview in view.subviews {
            refreshBentoAppearance(in: subview)
        }
    }
}
