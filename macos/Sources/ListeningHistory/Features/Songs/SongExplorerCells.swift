import AppKit

// MARK: - Table cells

/// All visible rows use the same denominator for the active search and sort.
private final class SongComparisonView: NSView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 0, y: bounds.midY - 2, width: bounds.width, height: 4)
        Theme.meterTrack.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard fraction > 0 else { return }
        var fill = track
        fill.size.width *= min(1, fraction)
        Theme.raspberry.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

extension SongSort {
    func relativeValue(_ song: SongRecord, leader: SongRecord) -> Double {
        func value(_ record: SongRecord) -> Double {
            switch self {
            case .plays: Double(record.totalPlays)
            case .skips: Double(record.totalSkips)
            case .time: Double(record.totalMilliseconds)
            }
        }
        let maximum = value(leader)
        return maximum > 0 ? value(song) / maximum : 0
    }
}

final class SongListCellView: NSTableCellView {
    private let rankLabel = NSTextField(labelWithString: "")
    private let trend = SongComparisonView()
    private var coverInset: NSLayoutConstraint!
    private var trendWidth: NSLayoutConstraint!

    override func layout() {
        let width: CGFloat = rankLabel.isHidden || bounds.width < 520 ? 0 : min(180, bounds.width * 0.2)
        if trendWidth.constant != width {
            trendWidth.constant = width
            trend.isHidden = width == 0
        }
        super.layout()
    }

    let cover = AlbumArtView(cornerStyle: .rounded(radius: 6))
    static let identifier = NSUserInterfaceItemIdentifier("SongListCellView")

    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let metricsLabel = NSTextField(labelWithString: "")
    private let separator = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = Typography.system(13, .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artistLabel.font = Typography.system(11.5, .regular)
        artistLabel.textColor = Theme.secondaryInk
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metricsLabel.font = Typography.digits(11.5, .medium)
        metricsLabel.textColor = Theme.mutedInk
        metricsLabel.alignment = .right
        metricsLabel.lineBreakMode = .byTruncatingTail
        metricsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricsLabel.setContentHuggingPriority(.required, for: .horizontal)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = Theme.divider.withAlphaComponent(0.5).cgColor

        cover.setAccessibilityElement(false)
        rankLabel.font = Typography.digits(12, .medium)
        rankLabel.alignment = .right
        rankLabel.textColor = Theme.mutedInk
        rankLabel.lineBreakMode = .byTruncatingTail
        trend.toolTip = "Relative to the top song in these results"
        for view in [rankLabel, trend, cover, titleLabel, artistLabel, metricsLabel, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        coverInset = cover.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        trendWidth = trend.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            coverInset,
            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 44),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            trendWidth,
            trend.trailingAnchor.constraint(equalTo: metricsLabel.leadingAnchor, constant: -10),
            trend.heightAnchor.constraint(equalToConstant: 24),
            trend.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.widthAnchor.constraint(equalToConstant: 36),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trend.leadingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(lessThanOrEqualTo: trend.leadingAnchor, constant: -10),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),

            metricsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            metricsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            metricsLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateEmphasis() }
    }

    private func updateEmphasis() {
        // Keep text legible against our soft tonal pill selection.
        titleLabel.textColor = Theme.textPrimary
        artistLabel.textColor = Theme.secondaryInk
        metricsLabel.textColor = Theme.mutedInk
    }

    func configure(song: SongRecord, sort: SongSort = .plays, isLast: Bool = false, covers: CoverLibrary? = nil, rank: Int? = nil, leader: SongRecord? = nil) {
        rankLabel.stringValue = rank.map { String($0) } ?? ""
        rankLabel.isHidden = rank == nil
        coverInset.constant = rank == nil ? 10 : 58
        trend.fraction = leader.map { sort.relativeValue(song, leader: $0) } ?? 0
        needsLayout = true
        cover.display(using: covers, id: song.id, title: song.title, artist: song.displayArtist)
        titleLabel.stringValue = song.title
        titleLabel.toolTip = song.title
        let artist = song.displayArtist ?? "Artist not listed"
        artistLabel.stringValue = artist
        artistLabel.toolTip = artist
        artistLabel.textColor = song.displayArtist == nil ? Theme.mutedInk : Theme.secondaryInk

        let playsText = "\(Self.integer(song.totalPlays)) \(song.totalPlays == 1 ? "play" : "plays")"
        let durationText = FormatSupport.formatDuration(milliseconds: song.totalMilliseconds)
        let skipsText = "\(Self.integer(song.totalSkips)) \(song.totalSkips == 1 ? "skip" : "skips")"
        switch sort {
        case .time:
            metricsLabel.stringValue = durationText
        case .skips:
            metricsLabel.stringValue = skipsText
        case .plays:
            metricsLabel.stringValue = playsText
        }
        metricsLabel.toolTip = "\(playsText) · \(skipsText) · \(durationText)"
        separator.isHidden = isLast

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let prefix = rank.map { "Rank \($0), " } ?? ""
        setAccessibilityLabel("\(prefix)\(song.title), \(artist), \(playsText), \(skipsText), \(durationText)")
    }

    private static func integer(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }
}

final class SongTableRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("SongTableRowView")
    private let hoverLayer = CAGradientLayer()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var hoverPeakFraction: CGFloat = 0.5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        hoverLayer.type = .axial
        hoverLayer.startPoint = CGPoint(x: 0, y: 0.5)
        hoverLayer.endPoint = CGPoint(x: 1, y: 0.5)
        hoverLayer.cornerRadius = 8
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        layer?.insertSublayer(hoverLayer, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds.insetBy(dx: 5, dy: 2.5)
        CATransaction.commit()
    }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected { applyHover() }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        hoverPeakFraction = 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.removeAnimation(forKey: "song.rowHover")
        hoverLayer.opacity = 0
        CATransaction.commit()
    }

    private func applyHover() {
        let env = HomeInteractionEnvironment.current
        let active = isHovered && !isSelected
        if env.reduceTransparency {
            let opaque = resolvedCGColor(Theme.sidebarHover)
            hoverLayer.colors = [opaque, opaque, opaque]
            hoverLayer.locations = [0, 0.5, 1]
        } else {
            let peak = env.reduceMotion ? 0.5 : hoverPeakFraction
            let clear = resolvedCGColor(NSColor.white.withAlphaComponent(0))
            hoverLayer.colors = [
                clear,
                resolvedCGColor(NSColor.white.withAlphaComponent(HomeInteractionMetrics.sidebarHoverPeakOpacity)),
                clear
            ]
            hoverLayer.locations = [0, NSNumber(value: Double(peak)), 1]
        }
        HomeInteraction.setOpacity(
            hoverLayer,
            to: active ? 1 : 0,
            inDuration: HomeInteractionMetrics.sidebarHoverIn,
            outDuration: HomeInteractionMetrics.sidebarHoverOut,
            curve: active ? .enter : .exit,
            key: "song.rowHover",
            environment: env,
            windowVisible: window?.isVisible == true
        )
    }

    private func updateHoverPeak(with event: NSEvent) {
        let env = HomeInteractionEnvironment.current
        let rect = hoverLayer.frame
        guard !env.reduceMotion, !env.reduceTransparency, rect.width > 0 else {
            hoverPeakFraction = 0.5
            return
        }
        let x = convert(event.locationInWindow, from: nil).x - rect.minX
        let fraction = min(0.98, max(0.02, x / rect.width))
        hoverPeakFraction = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.locations = [0, NSNumber(value: Double(fraction)), 1]
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverPeak(with: event)
        applyHover()
    }

    override func mouseMoved(with event: NSEvent) {
        guard isHovered, !isSelected else { return }
        updateHoverPeak(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyHover()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 5, dy: 2.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        let fill = isEmphasized ? Theme.raspberryTint : Theme.surfaceSubtle
        fill.setFill()
        path.fill()
    }
}

final class SongMonthRowView: NSView {
    private let monthLabel = NSTextField(labelWithString: "")
    private let playsLabel = NSTextField(labelWithString: "")
    private let skipsLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private let peakDot = NSView()
    private let separator = NSView()
    private var barWidthConstraint: NSLayoutConstraint?
    private var configuredIsPeak = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous

        monthLabel.font = Typography.system(12, .medium)
        monthLabel.textColor = Theme.textPrimary
        monthLabel.lineBreakMode = .byTruncatingTail

        peakDot.wantsLayer = true
        peakDot.layer?.cornerRadius = 2.5

        playsLabel.font = Typography.digits(12, .semibold)
        playsLabel.textColor = Theme.textPrimary
        playsLabel.alignment = .right

        skipsLabel.font = Typography.digits(12, .regular)
        skipsLabel.textColor = Theme.mutedInk
        skipsLabel.alignment = .right

        timeLabel.font = Typography.digits(12, .medium)
        timeLabel.textColor = Theme.secondaryInk
        timeLabel.alignment = .right

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 1
        barTrack.layer?.cornerCurve = .continuous

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 1
        barFill.layer?.cornerCurve = .continuous
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        separator.wantsLayer = true
        refreshAppearance()

        for view in [peakDot, monthLabel, playsLabel, skipsLabel, timeLabel, barTrack, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalTo: barTrack.widthAnchor, multiplier: 0.001)
        barWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            peakDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            peakDot.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            peakDot.widthAnchor.constraint(equalToConstant: 5),
            peakDot.heightAnchor.constraint(equalToConstant: 5),

            monthLabel.leadingAnchor.constraint(equalTo: peakDot.trailingAnchor, constant: 6),
            monthLabel.trailingAnchor.constraint(lessThanOrEqualTo: playsLabel.leadingAnchor, constant: -10),
            monthLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            playsLabel.widthAnchor.constraint(equalToConstant: 46),
            playsLabel.trailingAnchor.constraint(equalTo: skipsLabel.leadingAnchor, constant: -8),
            playsLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            skipsLabel.widthAnchor.constraint(equalToConstant: 44),
            skipsLabel.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -8),
            skipsLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            timeLabel.widthAnchor.constraint(equalToConstant: 62),
            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            barTrack.leadingAnchor.constraint(equalTo: monthLabel.leadingAnchor),
            barTrack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            barTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            barTrack.heightAnchor.constraint(equalToConstant: 2),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(entry: SongMonth, maxPlays: Int, isPeak: Bool, isLast: Bool) {
        let title = SongsPresentation.monthTitle(entry.month)
        monthLabel.stringValue = title
        monthLabel.font = Typography.system(12, isPeak ? .semibold : .medium)
        monthLabel.textColor = isPeak ? Theme.raspberryDeep : Theme.textPrimary
        peakDot.isHidden = !isPeak

        playsLabel.stringValue = "\(entry.plays)"
        playsLabel.textColor = isPeak ? Theme.raspberryDeep : Theme.textPrimary
        skipsLabel.stringValue = "\(entry.skips)"
        let duration = FormatSupport.formatDuration(milliseconds: entry.milliseconds)
        timeLabel.stringValue = duration

        let ratio = maxPlays > 0 ? max(0.03, min(1.0, CGFloat(entry.plays) / CGFloat(maxPlays))) : 0
        barFill.isHidden = entry.plays <= 0
        configuredIsPeak = isPeak
        applyColors()
        separator.isHidden = isLast || isPeak

        barWidthConstraint?.isActive = false
        let updatedWidth = barFill.widthAnchor.constraint(equalTo: barTrack.widthAnchor, multiplier: max(0.001, ratio))
        updatedWidth.isActive = true
        barWidthConstraint = updatedWidth

        let peakNote = isPeak ? ", peak month" : ""
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(title)\(peakNote): \(entry.plays) plays, \(entry.skips) skips, \(duration)")
    }

    private func applyColors() {
        peakDot.layer?.backgroundColor = resolvedCGColor(Theme.raspberry)
        barTrack.setLayerBackground(Theme.meterTrack)
        barFill.setLayerBackground(configuredIsPeak ? Theme.raspberry : Theme.barMuted)
        separator.layer?.backgroundColor = resolvedCGColor(Theme.divider.withAlphaComponent(0.45))
        if configuredIsPeak {
            setLayerBackground(Theme.raspberryTint.withAlphaComponent(0.55))
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        monthLabel.textColor = configuredIsPeak ? Theme.raspberryDeep : Theme.textPrimary
        playsLabel.textColor = configuredIsPeak ? Theme.raspberryDeep : Theme.textPrimary
        skipsLabel.textColor = Theme.mutedInk
        timeLabel.textColor = Theme.secondaryInk
    }

    func refreshAppearance() {
        applyColors()
    }
}
