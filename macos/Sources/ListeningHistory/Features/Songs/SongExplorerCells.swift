import AppKit
import QuartzCore

// Local accessible ink tokens (>= 4.5:1 contrast on #FFFFFF, #F5F4F0, #F7F7F3)
enum ExplorerTone {
    static let mutedInk = InsightPalette.mutedInk
    static let secondaryInk = InsightPalette.secondaryInk
    static var hairline: NSColor { InsightPalette.hairline }
    static let detailSurface = InsightPalette.surfaceMuted
    static let listSurface = Theme.sidebar
    static let rowHover = InsightPalette.surfaceHover
    static let inactiveSelection = NSColor(hex: 0x2B2B34)
    static let barTrack = Theme.meterTrack
    static let barPeak = InsightPalette.violet
    static let barNormal = Theme.barMuted
    static let peakPill = InsightPalette.violetSoft
    static let neutralPill = Theme.borderSubtle
    static let successText = Theme.successText
    static let successFill = Theme.successFill
}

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
        InsightPalette.violet.withAlphaComponent(0.78).setFill()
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

        titleLabel.font = InsightType.system(13, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artistLabel.font = InsightType.system(11.5, .regular)
        artistLabel.textColor = ExplorerTone.secondaryInk
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metricsLabel.font = InsightType.digits(11.5, .medium)
        metricsLabel.textColor = ExplorerTone.mutedInk
        metricsLabel.alignment = .right
        metricsLabel.lineBreakMode = .byTruncatingTail
        metricsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricsLabel.setContentHuggingPriority(.required, for: .horizontal)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = ExplorerTone.hairline.withAlphaComponent(0.5).cgColor

        cover.setAccessibilityElement(false)
        rankLabel.font = InsightType.digits(12, .medium)
        rankLabel.alignment = .right
        rankLabel.textColor = ExplorerTone.mutedInk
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
        titleLabel.textColor = InsightPalette.graphite
        artistLabel.textColor = ExplorerTone.secondaryInk
        metricsLabel.textColor = ExplorerTone.mutedInk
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
        artistLabel.textColor = song.displayArtist == nil ? ExplorerTone.mutedInk : ExplorerTone.secondaryInk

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

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 5, dy: 2.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        let fill = isEmphasized ? InsightPalette.violetSoft : ExplorerTone.inactiveSelection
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

        monthLabel.font = InsightType.system(12, .medium)
        monthLabel.textColor = InsightPalette.graphite
        monthLabel.lineBreakMode = .byTruncatingTail

        peakDot.wantsLayer = true
        peakDot.layer?.cornerRadius = 2.5

        playsLabel.font = InsightType.digits(12, .semibold)
        playsLabel.textColor = InsightPalette.graphite
        playsLabel.alignment = .right

        skipsLabel.font = InsightType.digits(12, .regular)
        skipsLabel.textColor = ExplorerTone.mutedInk
        skipsLabel.alignment = .right

        timeLabel.font = InsightType.digits(12, .medium)
        timeLabel.textColor = ExplorerTone.secondaryInk
        timeLabel.alignment = .right

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2.5

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2.5
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        separator.wantsLayer = true
        refreshAppearance()

        for view in [peakDot, monthLabel, barTrack, playsLabel, skipsLabel, timeLabel, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalTo: barTrack.widthAnchor, multiplier: 0.001)
        barWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            peakDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            peakDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            peakDot.widthAnchor.constraint(equalToConstant: 5),
            peakDot.heightAnchor.constraint(equalToConstant: 5),

            monthLabel.leadingAnchor.constraint(equalTo: peakDot.trailingAnchor, constant: 6),
            monthLabel.widthAnchor.constraint(equalToConstant: 78),
            monthLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            barTrack.leadingAnchor.constraint(equalTo: monthLabel.trailingAnchor, constant: 8),
            barTrack.trailingAnchor.constraint(equalTo: playsLabel.leadingAnchor, constant: -10),
            barTrack.centerYAnchor.constraint(equalTo: centerYAnchor),
            barTrack.heightAnchor.constraint(equalToConstant: 5),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            playsLabel.widthAnchor.constraint(equalToConstant: 46),
            playsLabel.trailingAnchor.constraint(equalTo: skipsLabel.leadingAnchor, constant: -8),
            playsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            skipsLabel.widthAnchor.constraint(equalToConstant: 44),
            skipsLabel.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -8),
            skipsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            timeLabel.widthAnchor.constraint(equalToConstant: 62),
            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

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
        monthLabel.font = InsightType.system(12, isPeak ? .semibold : .medium)
        monthLabel.textColor = isPeak ? InsightPalette.violetDeep : InsightPalette.graphite
        peakDot.isHidden = !isPeak

        playsLabel.stringValue = "\(entry.plays)"
        playsLabel.textColor = isPeak ? InsightPalette.violetDeep : InsightPalette.graphite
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
        peakDot.layer?.backgroundColor = resolvedCGColor(InsightPalette.violet)
        barTrack.setLayerBackground(ExplorerTone.barTrack)
        barFill.setLayerBackground(configuredIsPeak ? ExplorerTone.barPeak : ExplorerTone.barNormal)
        separator.layer?.backgroundColor = resolvedCGColor(ExplorerTone.hairline.withAlphaComponent(0.45))
        if configuredIsPeak {
            setLayerBackground(ExplorerTone.peakPill.withAlphaComponent(0.55))
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        monthLabel.textColor = configuredIsPeak ? InsightPalette.violetDeep : InsightPalette.graphite
        playsLabel.textColor = configuredIsPeak ? InsightPalette.violetDeep : InsightPalette.graphite
        skipsLabel.textColor = ExplorerTone.mutedInk
        timeLabel.textColor = ExplorerTone.secondaryInk
    }

    func refreshAppearance() {
        applyColors()
    }
}
