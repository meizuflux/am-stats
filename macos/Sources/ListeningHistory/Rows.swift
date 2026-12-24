import AppKit

// MARK: - Ranked Artist Interactive Row (reusable)

final class ArtistRowControl: NSControl {
    private var artist: ArtistStat?
    private var ratio: Double = 0
    private var isSelected = false
    private var hasAnySelection = false
    private var onClick: ((Int) -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    private let rankLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let genreDot = NSView()
    private let genreLabel = NSTextField(labelWithString: "")
    private let activeDaysLabel = NSTextField(labelWithString: "")
    private let checkLabel = NSTextField(labelWithString: "✓")
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barFillWidthConstraint: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        setAccessibilityRole(.button)

        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        rankLabel.alignment = .right
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        genreDot.wantsLayer = true
        genreDot.layer?.cornerRadius = 3
        genreDot.translatesAutoresizingMaskIntoConstraints = false

        genreLabel.font = FontSupport.system(size: 10.5, weight: .medium)
        genreLabel.lineBreakMode = .byTruncatingTail
        genreLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        genreLabel.textColor = Theme.textTertiary
        genreLabel.translatesAutoresizingMaskIntoConstraints = false

        checkLabel.font = FontSupport.system(size: 11, weight: .bold)
        checkLabel.textColor = Theme.raspberry
        checkLabel.isHidden = true
        checkLabel.translatesAutoresizingMaskIntoConstraints = false

        activeDaysLabel.font = FontSupport.monospacedDigit(size: 10.5, weight: .regular)
        activeDaysLabel.textColor = Theme.textTertiary
        activeDaysLabel.translatesAutoresizingMaskIntoConstraints = false

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2.75
        barTrack.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2.75
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .semibold)
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 10.5, weight: .regular)
        shareLabel.alignment = .right
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        [rankLabel, nameLabel, genreDot, genreLabel, checkLabel, activeDaysLabel, barTrack, durationLabel, shareLabel].forEach {
            addSubview($0)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 8)
        barFillWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            genreDot.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 7),
            genreDot.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            genreDot.widthAnchor.constraint(equalToConstant: 6),
            genreDot.heightAnchor.constraint(equalToConstant: 6),

            genreLabel.leadingAnchor.constraint(equalTo: genreDot.trailingAnchor, constant: 4),
            genreLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            checkLabel.leadingAnchor.constraint(equalTo: genreLabel.trailingAnchor, constant: 5),
            checkLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            activeDaysLabel.trailingAnchor.constraint(equalTo: barTrack.trailingAnchor),
            activeDaysLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            activeDaysLabel.leadingAnchor.constraint(greaterThanOrEqualTo: checkLabel.trailingAnchor, constant: 6),

            barTrack.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            barTrack.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -12),
            barTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            barTrack.heightAnchor.constraint(equalToConstant: 4),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            durationLabel.widthAnchor.constraint(equalToConstant: 84),

            shareLabel.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            shareLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            shareLabel.widthAnchor.constraint(equalToConstant: 50)
        ])
    }

    func configure(
        artist: ArtistStat,
        ratio: Double,
        isSelected: Bool,
        hasAnySelection: Bool,
        onClick: @escaping (Int) -> Void
    ) {
        self.artist = artist
        self.ratio = max(0, min(1, ratio))
        self.isSelected = isSelected
        self.hasAnySelection = hasAnySelection
        self.onClick = onClick

        setAccessibilityLabel(
            "\(artist.name), \(artist.genre), \(FormatSupport.formatMinutes(milliseconds: artist.milliseconds)), \(FormatSupport.formatWholePercent(artist.share))"
        )

        rankLabel.stringValue = "\(artist.rank)"
        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: isSelected ? .bold : .semibold)
        rankLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary

        nameLabel.stringValue = artist.name
        nameLabel.font = FontSupport.system(size: 13, weight: isSelected ? .bold : .semibold)
        nameLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textSecondary : Theme.textPrimary

        genreDot.layer?.backgroundColor = Theme.genreColor(for: artist.genre).cgColor
        genreLabel.stringValue = artist.genre

        checkLabel.isHidden = !isSelected

        activeDaysLabel.stringValue = "\(artist.activeDays)d"

        barTrack.layer?.backgroundColor = (
            isSelected ? Theme.raspberryBorder.withAlphaComponent(0.35) : Theme.surfaceSubtle
        ).cgColor

        let fillColor: NSColor
        if isSelected {
            fillColor = Theme.raspberry
        } else if hasAnySelection {
            fillColor = Theme.raspberry.withAlphaComponent(0.24)
        } else {
            fillColor = artist.rank == 1 ? Theme.raspberry : Theme.raspberrySoft.withAlphaComponent(0.80)
        }
        barFill.layer?.backgroundColor = fillColor.cgColor

        durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: artist.milliseconds)
        durationLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textSecondary : Theme.textPrimary

        shareLabel.stringValue = FormatSupport.formatPercent(artist.share)
        shareLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary

        toolTip = isSelected ? "Click to clear \(artist.name) filter" : "Filter chart and stats to \(artist.name)"
        updateBackground()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let trackW = barTrack.bounds.width
        if trackW > 0 {
            barFillWidthConstraint?.constant = max(6, trackW * CGFloat(ratio))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps .inVisibleRect in sync while scrolling.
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
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func mouseDown(with event: NSEvent) {
        guard let artist else { return }
        onClick?(artist.index)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let artist else { return false }
        onClick?(artist.index)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateBackground() {
        if isSelected {
            layer?.backgroundColor = Theme.raspberryTint.cgColor
            layer?.borderColor = Theme.raspberryBorder.cgColor
        } else if isHovered {
            layer?.backgroundColor = Theme.surfaceHover.cgColor
            layer?.borderColor = NSColor.clear.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Unassigned Artist Bucket Row (distinct from ranked people, still filterable)

final class UnassignedArtistRowControl: NSControl {
    private var stat: UnassignedArtistStat?
    private var ratio: Double = 0
    private var isSelected = false
    private var hasAnySelection = false
    private var onClick: ((Int) -> Void)?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    private let rankLabel = NSTextField(labelWithString: "—")
    private let nameLabel = NSTextField(labelWithString: UnassignedArtistStat.displayName)
    private let tagLabel = NSTextField(labelWithString: "No artist attribution")
    private let activeDaysLabel = NSTextField(labelWithString: "")
    private let checkLabel = NSTextField(labelWithString: "✓")
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barFillWidthConstraint: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        setAccessibilityRole(.button)
        toolTip = UnassignedArtistStat.explanation

        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        rankLabel.alignment = .right
        rankLabel.textColor = Theme.textTertiary
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 13, weight: .semibold)
        nameLabel.textColor = Theme.textSecondary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        tagLabel.font = FontSupport.system(size: 10.5, weight: .medium)
        tagLabel.textColor = Theme.textTertiary
        tagLabel.lineBreakMode = .byTruncatingTail
        tagLabel.translatesAutoresizingMaskIntoConstraints = false

        checkLabel.font = FontSupport.system(size: 11, weight: .bold)
        checkLabel.textColor = Theme.raspberry
        checkLabel.isHidden = true
        checkLabel.translatesAutoresizingMaskIntoConstraints = false

        activeDaysLabel.font = FontSupport.monospacedDigit(size: 10.5, weight: .regular)
        activeDaysLabel.textColor = Theme.textTertiary
        activeDaysLabel.translatesAutoresizingMaskIntoConstraints = false

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2.75
        barTrack.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2.75
        barFill.layer?.backgroundColor = NSColor(hex: 0x898795).cgColor
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .semibold)
        durationLabel.alignment = .right
        durationLabel.textColor = Theme.textSecondary
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 10.5, weight: .regular)
        shareLabel.alignment = .right
        shareLabel.textColor = Theme.textTertiary
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        [rankLabel, nameLabel, tagLabel, checkLabel, activeDaysLabel, barTrack, durationLabel, shareLabel].forEach {
            addSubview($0)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 8)
        barFillWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 39),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rankLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),

            tagLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 7),
            tagLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            tagLabel.trailingAnchor.constraint(lessThanOrEqualTo: activeDaysLabel.leadingAnchor, constant: -9),

            checkLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            checkLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            activeDaysLabel.trailingAnchor.constraint(equalTo: barTrack.trailingAnchor),
            activeDaysLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            barTrack.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            barTrack.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -12),
            barTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            barTrack.heightAnchor.constraint(equalToConstant: 4),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            durationLabel.widthAnchor.constraint(equalToConstant: 84),

            shareLabel.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            shareLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            shareLabel.widthAnchor.constraint(equalToConstant: 50)
        ])
    }

    func configure(
        stat: UnassignedArtistStat,
        ratio: Double,
        isSelected: Bool,
        hasAnySelection: Bool,
        onClick: @escaping (Int) -> Void
    ) {
        self.stat = stat
        self.ratio = max(0, min(1, ratio))
        self.isSelected = isSelected
        self.hasAnySelection = hasAnySelection
        self.onClick = onClick

        setAccessibilityLabel(
            "\(UnassignedArtistStat.displayName) bucket, \(FormatSupport.formatMinutes(milliseconds: stat.milliseconds)), \(FormatSupport.formatWholePercent(stat.share)) of recorded time"
        )
        setAccessibilityHelp(UnassignedArtistStat.explanation)

        tagLabel.isHidden = isSelected
        checkLabel.isHidden = !isSelected
        activeDaysLabel.stringValue = "\(stat.activeDays)d"
        durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: stat.milliseconds)
        shareLabel.stringValue = FormatSupport.formatPercent(stat.share)
        durationLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textTertiary : Theme.textPrimary
        nameLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textSecondary
        rankLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary
        barTrack.layer?.backgroundColor = (
            isSelected ? Theme.raspberryBorder.withAlphaComponent(0.35) : Theme.surfaceSubtle
        ).cgColor
        barFill.layer?.backgroundColor = (
            isSelected ? Theme.raspberry : NSColor(hex: 0x898795).withAlphaComponent(hasAnySelection ? 0.35 : 0.72)
        ).cgColor
        toolTip = isSelected
            ? "Click to clear the unassigned artist filter. \(UnassignedArtistStat.explanation)"
            : UnassignedArtistStat.explanation
        updateBackground()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let trackW = barTrack.bounds.width
        if trackW > 0 {
            barFillWidthConstraint?.constant = max(6, trackW * CGFloat(ratio))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps .inVisibleRect in sync while scrolling.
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
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func mouseDown(with event: NSEvent) {
        guard let stat else { return }
        onClick?(stat.index)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let stat else { return false }
        onClick?(stat.index)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateBackground() {
        if isSelected {
            layer?.backgroundColor = Theme.raspberryTint.cgColor
            layer?.borderColor = Theme.raspberryBorder.cgColor
        } else if isHovered {
            layer?.backgroundColor = Theme.surfaceHover.cgColor
            layer?.borderColor = Theme.border.cgColor
        } else {
            layer?.backgroundColor = Theme.surfaceSubtle.withAlphaComponent(0.55).cgColor
            layer?.borderColor = Theme.borderSubtle.cgColor
        }
    }
}

// MARK: - Genre Legend Row (reusable, bidirectional hover with Metal donut)

final class GenreRowView: NSView {
    private var genre: GenreStat?
    var genreKey: String? { genre?.key }
    var onHoverChanged: ((String?) -> Void)?

    private var isHovered = false {
        didSet { updateHoverAppearance() }
    }
    private var trackingArea: NSTrackingArea?

    private let dot = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")
    private let track = NSView()
    private let fill = NSView()
    private var fillWidthConstraint: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHighlighted(_ highlighted: Bool) {
        if isHovered != highlighted {
            isHovered = highlighted
        }
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 13, weight: .medium)
        nameLabel.textColor = Theme.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .semibold)
        durationLabel.textColor = Theme.textPrimary
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
        shareLabel.textColor = Theme.textSecondary
        shareLabel.alignment = .right
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        track.wantsLayer = true
        track.layer?.backgroundColor = Theme.surfaceSubtle.cgColor
        track.layer?.cornerRadius = 2.5
        track.translatesAutoresizingMaskIntoConstraints = false

        fill.wantsLayer = true
        fill.layer?.cornerRadius = 2.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        [dot, nameLabel, durationLabel, shareLabel, track].forEach { addSubview($0) }

        let widthC = fill.widthAnchor.constraint(equalToConstant: 4)
        fillWidthConstraint = widthC

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            nameLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -9),

            shareLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            shareLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            shareLabel.widthAnchor.constraint(equalToConstant: 42),

            durationLabel.trailingAnchor.constraint(equalTo: shareLabel.leadingAnchor, constant: -9),
            durationLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),

            track.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 5),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            widthC
        ])
    }

    func configure(genre: GenreStat) {
        self.genre = genre
        let color = Theme.genreColor(forKey: genre.key, name: genre.name)
        dot.layer?.backgroundColor = color.cgColor
        nameLabel.stringValue = genre.name
        durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: genre.milliseconds)
        shareLabel.stringValue = FormatSupport.formatPercent(genre.share)
        fill.layer?.backgroundColor = color.withAlphaComponent(isHovered ? 1.0 : 0.86).cgColor
        toolTip = genre.isOther
            ? "Other groups \(genre.memberCount) smaller genre\(genre.memberCount == 1 ? "" : "s")"
            : "\(genre.name) · \(FormatSupport.formatMinutes(milliseconds: genre.milliseconds))"
        updateHoverAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = track.bounds.width
        if w > 0, let genre {
            fillWidthConstraint?.constant = max(4, w * CGFloat(genre.share))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps .inVisibleRect in sync while scrolling.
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

    var suspendHover = false

    override func mouseEntered(with event: NSEvent) {
        guard !suspendHover else { return }
        isHovered = true
        if let genreKey { onHoverChanged?(genreKey) }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChanged?(nil)
    }

    private func updateHoverAppearance() {
        guard let genre else { return }
        let color = Theme.genreColor(forKey: genre.key, name: genre.name)
        layer?.backgroundColor = isHovered ? Theme.surfaceHover.cgColor : NSColor.clear.cgColor
        fill.layer?.backgroundColor = color.withAlphaComponent(isHovered ? 1.0 : 0.86).cgColor
    }
}
