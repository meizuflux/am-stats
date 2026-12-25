import AppKit

// Local accessible ink tokens (>= 4.5:1 contrast on dark surfaces).
// Surface, border, and iris accent colors pull from InsightPalette so views
// stay seamlessly aligned with the borderless iris-accented shell.
enum DiscoveryTone {
    static let mutedInk = InsightPalette.mutedInk
    static let secondaryInk = InsightPalette.secondaryInk
    static var hairline: NSColor { InsightPalette.hairline }
    static let meterTrack = Theme.meterTrack
    static let rowTint = InsightPalette.surfaceMuted
}

enum DiscoveryCopy {
    static let similarityExplanation = "Similarity reflects shared listening patterns in your history, not audio or musical resemblance."
    static let emptyResultsPrompt = "Search for a song above to see similar songs."
}

// MARK: - Missing discovery state

@MainActor
final class DiscoveryMissingStateView: MissingStateHostView {
    static let discoveryCommand = DiscoveryPresentation.missingCommand

    init(title: String, message: String) {
        super.init(
            title: title,
            message: message,
            symbolName: "sparkle.magnifyingglass",
            commandText: Self.discoveryCommand,
            copyAccessibilityLabel: "Copy discovery command"
        )
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Seed search result

@MainActor
enum DiscoverySymbols {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        cache[name] = image
        return image
    }
}

@MainActor
final class DiscoverySeedResultButton: NSButton {
    private(set) var track: DiscoveryTrack
    private var contentIndent: CGFloat = 6
    private var isCurrentSeed = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var heightConstraint: NSLayoutConstraint?
    private var hasConfigured = false
    private var configuredSelected = false
    private var configuredDisambiguator: String?
    private var configuredIndented = false
    private var fullAttributedTitle = NSAttributedString()
    private var fittedTitleWidth: CGFloat = -1
    private var isFittingTitle = false

    init(track: DiscoveryTrack, isSelected: Bool = false, disambiguator: String? = nil, indented: Bool = false) {
        self.track = track
        self.contentIndent = indented ? 14 : 6
        self.isCurrentSeed = isSelected
        super.init(frame: .zero)
        cell = DiscoveryPillButtonCell()
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        alignment = .left
        cell?.lineBreakMode = .byTruncatingTail
        cell?.wraps = false
        cell?.truncatesLastVisibleLine = true
        imagePosition = .imageTrailing
        imageScaling = .scaleProportionallyDown
        setAccessibilityHelp("Shows similar songs from your listening history for this song.")
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        let height = heightAnchor.constraint(equalToConstant: indented ? 32 : 36)
        height.isActive = true
        heightConstraint = height
        configure(track: track, isSelected: isSelected, disambiguator: disambiguator, indented: indented)
    }

    func configure(track: DiscoveryTrack, isSelected: Bool = false, disambiguator: String? = nil, indented: Bool = false) {
        if hasConfigured, self.track == track, configuredSelected == isSelected,
           configuredDisambiguator == disambiguator, configuredIndented == indented {
            self.track = track
            self.isCurrentSeed = isSelected
            applyBackground()
            return
        }
        hasConfigured = true
        self.track = track
        self.isCurrentSeed = isSelected
        configuredSelected = isSelected
        configuredDisambiguator = disambiguator
        configuredIndented = indented
        let artist = DiscoveryPresentation.artistText(track.artist)
        let secondaryParts: String
        if let disambiguator, !disambiguator.isEmpty {
            secondaryParts = disambiguator
        } else {
            secondaryParts = DiscoveryPresentation.artistAlbumText(artist: track.artist, album: track.album)
        }
        contentIndent = indented ? 14 : 6
        let display = DiscoveryPresentation.trackLabel(title: track.title, artist: track.artist)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.firstLineHeadIndent = contentIndent
        paragraph.headIndent = contentIndent

        let attributed = NSMutableAttributedString(string: track.title, attributes: [
            .font: InsightType.system(indented ? 12 : 12.5, .semibold),
            .foregroundColor: isSelected ? InsightPalette.violetDeep : InsightPalette.graphite,
            .paragraphStyle: paragraph
        ])
        attributed.append(NSAttributedString(string: "  ·  \(secondaryParts)", attributes: [
            .font: InsightType.system(indented ? 11.5 : 12, .regular),
            .foregroundColor: DiscoveryTone.secondaryInk,
            .paragraphStyle: paragraph
        ]))
        fullAttributedTitle = attributed
        attributedTitle = attributed

        image = DiscoverySymbols.image(isSelected ? "checkmark.circle.fill" : "arrow.right")
        symbolConfiguration = .init(pointSize: isSelected ? 12 : 10, weight: .semibold)
        contentTintColor = isSelected ? InsightPalette.violetDeep : DiscoveryTone.mutedInk

        let albumHint = track.album.map { " (\($0))" } ?? ""
        toolTip = isSelected ? "Selected song: \(display)\(albumHint)" : "Show similar songs for \(display)\(albumHint)"
        setAccessibilityLabel("Song \(track.title), \(artist)\(track.album.map { ", album \($0)" } ?? "")")
        let height = indented ? 32 : 36
        if heightConstraint?.constant != CGFloat(height) {
            heightConstraint?.constant = CGFloat(height)
        }
        fittedTitleWidth = -1
        applyFittedTitleIfNeeded()
        applyBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 1, height: contentIndent == 14 ? 32 : 36)
    }

    override func layout() {
        super.layout()
        applyFittedTitleIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyFittedTitleIfNeeded()
    }

    private func applyFittedTitleIfNeeded() {
        guard !isFittingTitle, bounds.width > 1, fullAttributedTitle.length > 0 else { return }
        let titleRect = cell?.titleRect(forBounds: bounds) ?? bounds
        let maxWidth = max(0, min(titleRect.width, bounds.width - titleRect.minX) - contentIndent - 2)
        guard abs(maxWidth - fittedTitleWidth) > 0.5 else { return }
        isFittingTitle = true
        defer { isFittingTitle = false }
        fittedTitleWidth = maxWidth
        let fitted = Self.fittedTitle(fullAttributedTitle, maxWidth: maxWidth)
        if !fitted.isEqual(to: attributedTitle) {
            attributedTitle = fitted
        }
    }

    private static func fittedTitle(_ full: NSAttributedString, maxWidth: CGFloat) -> NSAttributedString {
        guard maxWidth > 1, full.length > 0 else { return NSAttributedString() }
        if full.size().width <= maxWidth { return full }
        let nsString = full.string as NSString
        func candidate(_ length: Int) -> NSAttributedString {
            let result = NSMutableAttributedString(
                attributedString: full.attributedSubstring(from: NSRange(location: 0, length: length))
            )
            let attrIndex = min(max(0, length - 1), full.length - 1)
            let attributes = full.attributes(at: attrIndex, effectiveRange: nil)
            result.append(NSAttributedString(string: "…", attributes: attributes))
            return result
        }
        var low = 0
        var high = full.length
        while low < high {
            let mid = (low + high + 1) / 2
            if candidate(mid).size().width <= maxWidth {
                low = mid
            } else {
                high = mid - 1
            }
        }
        while low > 0 {
            let scalar = nsString.character(at: low - 1)
            if scalar == 32 || scalar == 9 || scalar == 10 || scalar == 13 {
                low -= 1
            } else {
                break
            }
        }
        return candidate(low)
    }
    private func applyBackground() {
        let color: NSColor
        if isCurrentSeed {
            color = InsightPalette.violetSoft
        } else if isHovered {
            color = InsightPalette.surfaceHover
        } else {
            color = DiscoveryTone.rowTint.withAlphaComponent(0.75)
        }
        Motion.animateBackground(self, color: color, key: "motion.seedRow")
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyBackground()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

private final class DiscoveryPillButtonCell: NSButtonCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let base = super.titleRect(forBounds: rect)
        let minX = max(rect.minX, base.minX)
        let maxX = min(rect.maxX, min(base.maxX, rect.maxX - 8) - 14)
        let y = base.minY
        let height = base.height > 0 ? base.height : rect.height
        return NSRect(x: minX, y: y, width: max(0, maxX - minX), height: height)
    }

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        let rect = frame.intersection(controlView.bounds)
        guard rect.width > 1, rect.height > 1 else { return frame }
        let lineHeight = min(rect.height, ceil(title.size().height) + 2)
        let drawRect = NSRect(
            x: rect.minX,
            y: rect.minY + max(0, (rect.height - lineHeight) / 2),
            width: rect.width,
            height: lineHeight
        )
        title.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        return rect
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        let base = super.imageRect(forBounds: rect)
        return base.offsetBy(dx: -10, dy: 0)
    }
}

// MARK: - Expandable version group header

@MainActor
final class DiscoverySeedGroupButton: NSButton {
    let group: DiscoverySearchGroup
    let isExpanded: Bool
    private let containsSelectedSeed: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(group: DiscoverySearchGroup, isExpanded: Bool, containsSelectedSeed: Bool) {
        self.group = group
        self.isExpanded = isExpanded
        self.containsSelectedSeed = containsSelectedSeed
        super.init(frame: .zero)
        cell = DiscoveryPillButtonCell()
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        alignment = .left
        cell?.lineBreakMode = .byTruncatingTail
        cell?.wraps = false
        cell?.truncatesLastVisibleLine = true

        let rep = group.representative
        let artist = DiscoveryPresentation.artistText(rep.artist)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.firstLineHeadIndent = 6
        paragraph.headIndent = 6

        let attributed = NSMutableAttributedString(string: rep.title, attributes: [
            .font: InsightType.system(12.5, .semibold),
            .foregroundColor: containsSelectedSeed ? InsightPalette.violetDeep : InsightPalette.graphite,
            .paragraphStyle: paragraph
        ])
        attributed.append(NSAttributedString(string: "  ·  \(artist)", attributes: [
            .font: InsightType.system(12, .regular),
            .foregroundColor: DiscoveryTone.secondaryInk,
            .paragraphStyle: paragraph
        ]))
        attributed.append(NSAttributedString(string: "  ·  \(group.tracks.count) versions", attributes: [
            .font: InsightType.system(11, .semibold),
            .foregroundColor: InsightPalette.violetDeep,
            .paragraphStyle: paragraph
        ]))
        attributedTitle = attributed

        image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        imagePosition = .imageTrailing
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        contentTintColor = InsightPalette.violetDeep

        toolTip = isExpanded
            ? "Hide \(group.tracks.count) versions of \(rep.title)"
            : "Show \(group.tracks.count) versions of \(rep.title)"
        setAccessibilityLabel("\(rep.title), \(artist), \(group.tracks.count) versions, \(isExpanded ? "expanded" : "collapsed")")
        setAccessibilityHelp("Activates to show or hide individual recordings matching this artist and title.")
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        applyBackground(containsSelectedSeed: containsSelectedSeed)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 1, height: 36)
    }

    private func applyBackground(containsSelectedSeed: Bool? = nil) {
        let selected = containsSelectedSeed ?? self.containsSelectedSeed
        let color: NSColor
        if selected {
            color = InsightPalette.violetSoft.withAlphaComponent(0.7)
        } else if isHovered {
            color = InsightPalette.surfaceHover
        } else {
            color = DiscoveryTone.rowTint.withAlphaComponent(0.85)
        }
        Motion.animateBackground(self, color: color, key: "motion.seedGroupRow")
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyBackground()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Quick-start suggestion pill

@MainActor
final class DiscoveryStarterPillButton: NSButton {
    let track: DiscoveryTrack

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    init(track: DiscoveryTrack) {
        self.track = track
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        setLayerBackground(InsightPalette.violetSoft.withAlphaComponent(0.72))
        attributedTitle = NSAttributedString(string: track.title, attributes: [
            .font: InsightType.system(11.5, .medium),
            .foregroundColor: InsightPalette.violetDeep
        ])
        toolTip = "Show similar songs for \(DiscoveryPresentation.trackLabel(title: track.title, artist: track.artist))"
        setAccessibilityLabel("Try \(track.title), \(DiscoveryPresentation.artistText(track.artist))")
        translatesAutoresizingMaskIntoConstraints = false
        cell?.lineBreakMode = .byTruncatingTail
        cell?.wraps = false
        cell?.truncatesLastVisibleLine = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: min(base.width + 20, 220), height: 26)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Forgotten favorite row

@MainActor
final class DiscoveryForgottenFavoriteButton: NSButton {
    private(set) var favorite: DiscoveryForgottenFavorite
    let labelView = NSTextField(labelWithString: "")
    let summaryLabel = NSTextField(labelWithString: "")
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(favorite: DiscoveryForgottenFavorite) {
        self.favorite = favorite
        super.init(frame: .zero)
        cell = DiscoveryPillButtonCell()
        title = ""
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .default
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)

        labelView.lineBreakMode = .byTruncatingTail
        labelView.maximumNumberOfLines = 1
        labelView.allowsDefaultTighteningForTruncation = false
        labelView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labelView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labelView.setAccessibilityElement(false)
        labelView.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = InsightType.digits(11, .medium)
        summaryLabel.textColor = InsightPalette.violetDeep
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byClipping
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setAccessibilityElement(false)
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(labelView)
        addSubview(summaryLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            labelView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            labelView.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelView.trailingAnchor.constraint(lessThanOrEqualTo: summaryLabel.leadingAnchor, constant: -12),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            summaryLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        configure(favorite: favorite)
    }

    func configure(favorite: DiscoveryForgottenFavorite) {
        self.favorite = favorite
        let artist = DiscoveryPresentation.artistText(favorite.track.artist)
        let summary = DiscoveryPresentation.forgottenFavoriteSummary(
            plays: favorite.totalPlays,
            lastPlayedMonth: favorite.lastPlayedMonth
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        let attributed = NSMutableAttributedString(string: favorite.track.title, attributes: [
            .font: InsightType.system(12.5, .semibold),
            .foregroundColor: InsightPalette.graphite,
            .paragraphStyle: paragraph
        ])
        attributed.append(NSAttributedString(string: "  ·  \(artist)", attributes: [
            .font: InsightType.system(12, .regular),
            .foregroundColor: DiscoveryTone.secondaryInk,
            .paragraphStyle: paragraph
        ]))
        labelView.attributedStringValue = attributed
        summaryLabel.stringValue = summary

        let display = DiscoveryPresentation.trackLabel(title: favorite.track.title, artist: favorite.track.artist)
        toolTip = "Show similar songs for \(display) — \(summary)"
        setAccessibilityLabel(DiscoveryPresentation.forgottenFavoriteAccessibilityLabel(favorite))
        setAccessibilityHelp("Activates to show similar songs from your listening history for this song.")
        applyBackground()
    }

    func refreshAppearance() {
        summaryLabel.textColor = InsightPalette.violetDeep
        configure(favorite: favorite)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 1, height: 36)
    }

    private func applyBackground() {
        let color = isHovered ? InsightPalette.surfaceHover : DiscoveryTone.rowTint.withAlphaComponent(0.75)
        Motion.animateBackground(self, color: color, key: "motion.forgottenRow")
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyBackground()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Ranked neighbor row

@MainActor
final class DiscoveryNeighborRowView: NSView {
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 6))
    private(set) var neighbor: DiscoveryResolvedNeighbor
    private(set) var rank: Int
    let rankLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let scoreLabel = NSTextField(labelWithString: "")
    let similarityLabel = NSTextField(labelWithString: "")
    var onPivotToSeed: ((String) -> Void)?
    var onOpenDetail: (() -> Void)?

    private let meterTrack = NSView()
    private let meterFill = NSView()
    private let pivotButton = NSButton()
    private let separator = NSView()
    private var trackingArea: NSTrackingArea?
    private var fillWidthConstraint: NSLayoutConstraint?

    init(neighbor: DiscoveryResolvedNeighbor, rank: Int, isLast: Bool = false) {
        self.neighbor = neighbor
        self.rank = rank
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous

        rankLabel.font = InsightType.digits(11.5, .semibold)
        rankLabel.alignment = .right
        rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = InsightType.system(13.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        artistLabel.font = InsightType.system(12, .regular)
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artistLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        artistLabel.translatesAutoresizingMaskIntoConstraints = false

        // Explicit fixed-width score column eliminates the truncation bug where
        // NSStackView squeezed neighbor titles down to a few characters.
        let scoreColumn = NSView()
        scoreColumn.translatesAutoresizingMaskIntoConstraints = false

        scoreLabel.font = InsightType.system(12, .semibold)
        scoreLabel.textColor = InsightPalette.violetDeep
        scoreLabel.alignment = .right
        scoreLabel.translatesAutoresizingMaskIntoConstraints = false

        meterTrack.wantsLayer = true
        meterTrack.layer?.cornerRadius = 2
        meterTrack.translatesAutoresizingMaskIntoConstraints = false

        meterFill.wantsLayer = true
        meterFill.layer?.cornerRadius = 2
        meterFill.translatesAutoresizingMaskIntoConstraints = false
        meterTrack.addSubview(meterFill)

        similarityLabel.font = InsightType.system(10, .medium)
        similarityLabel.textColor = DiscoveryTone.mutedInk
        similarityLabel.alignment = .right
        similarityLabel.translatesAutoresizingMaskIntoConstraints = false

        scoreColumn.addSubview(scoreLabel)
        scoreColumn.addSubview(meterTrack)
        scoreColumn.addSubview(similarityLabel)

        pivotButton.wantsLayer = true
        pivotButton.isBordered = false
        pivotButton.bezelStyle = .inline
        pivotButton.focusRingType = .default
        pivotButton.setButtonType(.momentaryChange)
        pivotButton.image = DiscoverySymbols.image("arrow.right.circle")
        pivotButton.imagePosition = .imageOnly
        pivotButton.imageScaling = .scaleProportionallyDown
        pivotButton.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        pivotButton.contentTintColor = DiscoveryTone.mutedInk
        pivotButton.target = self
        pivotButton.action = #selector(pivotPressed)
        pivotButton.translatesAutoresizingMaskIntoConstraints = false

        separator.wantsLayer = true
        separator.isHidden = isLast
        separator.translatesAutoresizingMaskIntoConstraints = false

        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(false)
        for view in [rankLabel, cover, titleLabel, artistLabel, scoreColumn, pivotButton, separator] as [NSView] {
            addSubview(view)
        }
        applyAppearance()

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 60),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rankLabel.widthAnchor.constraint(equalToConstant: 24),
            rankLabel.topAnchor.constraint(equalTo: topAnchor, constant: 13),

            cover.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.widthAnchor.constraint(equalToConstant: 38),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: scoreColumn.leadingAnchor, constant: -14),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 11),

            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(equalTo: scoreColumn.leadingAnchor, constant: -14),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            artistLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),

            scoreColumn.widthAnchor.constraint(equalToConstant: 104),
            scoreColumn.trailingAnchor.constraint(equalTo: pivotButton.leadingAnchor, constant: -8),
            scoreColumn.centerYAnchor.constraint(equalTo: centerYAnchor),
            scoreColumn.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            scoreColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),

            scoreLabel.topAnchor.constraint(equalTo: scoreColumn.topAnchor),
            scoreLabel.trailingAnchor.constraint(equalTo: scoreColumn.trailingAnchor),
            scoreLabel.leadingAnchor.constraint(equalTo: scoreColumn.leadingAnchor),

            meterTrack.topAnchor.constraint(equalTo: scoreLabel.bottomAnchor, constant: 4),
            meterTrack.trailingAnchor.constraint(equalTo: scoreColumn.trailingAnchor),
            meterTrack.widthAnchor.constraint(equalToConstant: 82),
            meterTrack.heightAnchor.constraint(equalToConstant: 3.5),

            meterFill.leadingAnchor.constraint(equalTo: meterTrack.leadingAnchor),
            meterFill.topAnchor.constraint(equalTo: meterTrack.topAnchor),
            meterFill.bottomAnchor.constraint(equalTo: meterTrack.bottomAnchor),

            similarityLabel.topAnchor.constraint(equalTo: meterTrack.bottomAnchor, constant: 3),
            similarityLabel.trailingAnchor.constraint(equalTo: scoreColumn.trailingAnchor),
            similarityLabel.leadingAnchor.constraint(equalTo: scoreColumn.leadingAnchor),
            similarityLabel.bottomAnchor.constraint(equalTo: scoreColumn.bottomAnchor),

            pivotButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            pivotButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            pivotButton.widthAnchor.constraint(equalToConstant: 26),
            pivotButton.heightAnchor.constraint(equalToConstant: 26),

            separator.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])

        configure(neighbor: neighbor, rank: rank, isLast: isLast)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(neighbor: DiscoveryResolvedNeighbor, rank: Int, isLast: Bool) {
        self.neighbor = neighbor
        self.rank = rank
        let scoreRatio = CGFloat(max(0, min(1, neighbor.score)))
        rankLabel.textColor = rank <= 3 ? InsightPalette.violetDeep : DiscoveryTone.mutedInk
        rankLabel.stringValue = "\(rank)"
        titleLabel.stringValue = neighbor.track.title
        titleLabel.toolTip = neighbor.track.title
        let artistText = DiscoveryPresentation.artistAlbumText(artist: neighbor.track.artist, album: neighbor.track.album)
        cover.display(using: nil, id: neighbor.track.id, title: neighbor.track.title,
                      artist: neighbor.track.artist, album: neighbor.track.album)
        artistLabel.textColor = neighbor.track.artist == nil ? DiscoveryTone.mutedInk : DiscoveryTone.secondaryInk
        artistLabel.stringValue = artistText
        artistLabel.toolTip = artistText
        scoreLabel.stringValue = neighbor.reason.title
        similarityLabel.stringValue = neighbor.reason.detail
        scoreLabel.toolTip = neighbor.scoreHelp
        similarityLabel.toolTip = neighbor.scoreHelp
        meterTrack.toolTip = neighbor.scoreHelp
        setAccessibilityHelp(neighbor.scoreHelp)
        meterFill.layer?.backgroundColor = (rank == 1 ? InsightPalette.violet : InsightPalette.violet.withAlphaComponent(0.68)).cgColor
        meterFill.isHidden = scoreRatio <= 0
        let multiplier = max(0.001, scoreRatio > 0 ? max(0.03, scoreRatio) : 0.001)
        let updated = meterFill.widthAnchor.constraint(equalTo: meterTrack.widthAnchor, multiplier: multiplier)
        fillWidthConstraint?.isActive = false
        updated.isActive = true
        fillWidthConstraint = updated
        separator.isHidden = isLast
        pivotButton.toolTip = "Explore similar songs for \(neighbor.track.title)"
        pivotButton.setAccessibilityLabel("Show similar songs for \(neighbor.track.title)")

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Similar song \(rank), \(neighbor.track.title), \(artistText), \(neighbor.explanation)")
    }

    @objc private func pivotPressed() {
        onPivotToSeed?(neighbor.track.id)
    }

    override func mouseDown(with event: NSEvent) {
        if let onOpenDetail {
            onOpenDetail()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpenDetail else { return super.accessibilityPerformPress() }
        onOpenDetail()
        return true
    }

    private func applyAppearance() {
        meterTrack.setLayerBackground(DiscoveryTone.meterTrack)
        meterFill.setLayerBackground(rank == 1 ? InsightPalette.violet : InsightPalette.violet.withAlphaComponent(0.68))
        separator.layer?.backgroundColor = resolvedCGColor(DiscoveryTone.hairline.withAlphaComponent(0.55))
        pivotButton.contentTintColor = DiscoveryTone.mutedInk
        layer?.backgroundColor = NSColor.clear.cgColor
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        Motion.animateBackground(self, color: InsightPalette.surfaceHover, key: "motion.neighborHover")
        pivotButton.contentTintColor = InsightPalette.violetDeep
    }

    override func mouseExited(with event: NSEvent) {
        Motion.animateBackground(self, color: .clear, key: "motion.neighborHover")
        pivotButton.contentTintColor = DiscoveryTone.mutedInk
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onOpenDetail != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
        addCursorRect(pivotButton.frame, cursor: .pointingHand)
    }
}
