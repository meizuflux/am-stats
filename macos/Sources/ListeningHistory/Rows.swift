import AppKit

// MARK: - Ranked Artist Interactive Row (editorial, hairline-separated, reusable)

final class ArtistRowControl: NSControl {
    private var artist: ArtistStat?
    private var ratio: Double = 0
    private var isSelected = false
    private var hasAnySelection = false
    private var onClick: ((Int) -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    let cover = AlbumArtView(cornerStyle: .rounded(radius: 5))
    private var configuredCoverArtist: String?
    private var configuredCovers: CoverLibrary?
    private let rankLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let genreDot = NSView()
    private let genreLabel = NSTextField(labelWithString: "")
    private let checkLabel = NSTextField(labelWithString: "✓")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barFillWidthConstraint: NSLayoutConstraint?
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")
    private let divider = NSView()

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.button)
        setAccessibilityElement(true)

        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        rankLabel.alignment = .right
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        cover.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 13.5, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        genreDot.wantsLayer = true
        genreDot.layer?.cornerRadius = 2.75
        genreDot.translatesAutoresizingMaskIntoConstraints = false

        genreLabel.font = FontSupport.system(size: 11, weight: .regular)
        genreLabel.lineBreakMode = .byTruncatingTail
        genreLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        genreLabel.textColor = Theme.textTertiary
        genreLabel.translatesAutoresizingMaskIntoConstraints = false

        checkLabel.font = FontSupport.system(size: 11, weight: .bold)
        checkLabel.textColor = Theme.raspberry
        checkLabel.isHidden = true
        checkLabel.translatesAutoresizingMaskIntoConstraints = false

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2
        barTrack.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        durationLabel.font = FontSupport.monospacedDigit(size: 12.5, weight: .semibold)
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
        shareLabel.alignment = .right
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        [rankLabel, cover, nameLabel, genreDot, genreLabel, checkLabel, barTrack, durationLabel, shareLabel, divider].forEach {
            addSubview($0)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 4)
        barFillWidthConstraint = fillWidth

        let barWidth = barTrack.widthAnchor.constraint(equalToConstant: 96)
        barWidth.priority = .init(47)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 18),

            cover.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 7),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            cover.widthAnchor.constraint(equalToConstant: 24),
            cover.heightAnchor.constraint(equalToConstant: 24),

            nameLabel.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 8),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -14),

            genreDot.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            genreDot.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 5),
            genreDot.widthAnchor.constraint(equalToConstant: 5.5),
            genreDot.heightAnchor.constraint(equalToConstant: 5.5),

            genreLabel.leadingAnchor.constraint(equalTo: genreDot.trailingAnchor, constant: 5),
            genreLabel.centerYAnchor.constraint(equalTo: genreDot.centerYAnchor),
            genreLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -14),

            checkLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            checkLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            checkLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -8),

            barTrack.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -14),
            barTrack.centerYAnchor.constraint(equalTo: centerYAnchor),
            barTrack.heightAnchor.constraint(equalToConstant: 3.5),
            barWidth,

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            durationLabel.widthAnchor.constraint(equalToConstant: 66),

            shareLabel.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            shareLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            shareLabel.widthAnchor.constraint(equalToConstant: 46),

            divider.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    func configure(
        artist: ArtistStat,
        ratio: Double,
        isSelected: Bool,
        hasAnySelection: Bool,
        covers: CoverLibrary? = nil,
        representativeSong: SongRecord? = nil,
        onClick: @escaping (Int) -> Void
    ) {
        let clampedRatio = max(0, min(1, ratio))
        let sameArtist = self.artist == artist && self.ratio == clampedRatio
        let selectionChanged = self.isSelected != isSelected
        self.artist = artist
        self.ratio = clampedRatio
        self.isSelected = isSelected
        self.hasAnySelection = hasAnySelection
        self.onClick = onClick
        updateCover(artistName: artist.name, covers: covers, representativeSong: representativeSong)

        setAccessibilitySelected(isSelected)
        if !sameArtist {
            setAccessibilityLabel(
                "\(artist.name), \(artist.genre), \(FormatSupport.formatMinutes(milliseconds: artist.milliseconds)), \(FormatSupport.formatWholePercent(artist.share))"
            )
            rankLabel.stringValue = "\(artist.rank)"
            nameLabel.stringValue = artist.name
            nameLabel.toolTip = artist.name
            genreLabel.stringValue = "\(artist.genre) · \(artist.activeDays)d"
            genreLabel.toolTip = genreLabel.stringValue
            durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: artist.milliseconds)
            shareLabel.stringValue = FormatSupport.formatPercent(artist.share)
        }
        nameLabel.font = FontSupport.system(size: 13.5, weight: isSelected ? .semibold : .medium)
        checkLabel.isHidden = !isSelected
        toolTip = isSelected ? "Click to clear \(artist.name) filter" : "Filter chart and stats to \(artist.name)"
        applyColors()
        updateBackground()
        if !sameArtist || selectionChanged { needsLayout = true }
    }

    private func updateCover(artistName: String, covers: CoverLibrary?, representativeSong: SongRecord?) {
        if configuredCovers !== covers || configuredCoverArtist != artistName {
            configuredCovers = covers
            configuredCoverArtist = artistName
            cover.display(using: covers, artist: artistName)
        }
        let tooltip: String
        let accessibility: String
        if let song = representativeSong {
            let songArtist = song.displayArtist ?? artistName
            tooltip = "Representative song cover: \(song.title) · \(songArtist)"
            accessibility = "Representative song cover for \(song.title) by \(songArtist)"
        } else {
            tooltip = "Cover for \(artistName)"
            accessibility = "Cover for \(artistName)"
        }
        if cover.toolTip != tooltip { cover.toolTip = tooltip }
        if cover.accessibilityText != accessibility { cover.accessibilityText = accessibility }
    }

    private func applyColors() {
        guard let artist else { return }
        divider.layer?.backgroundColor = resolvedCGColor(Theme.borderSubtle)
        rankLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary
        nameLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textSecondary : Theme.textPrimary
        genreDot.layer?.backgroundColor = resolvedCGColor(Theme.genreColor(for: artist.genre))
        barTrack.layer?.backgroundColor = resolvedCGColor(
            isSelected ? Theme.raspberryBorder.withAlphaComponent(0.45) : Theme.surfaceSubtle
        )
        let fillColor: NSColor
        if isSelected {
            fillColor = Theme.raspberry
        } else if hasAnySelection {
            fillColor = Theme.raspberry.withAlphaComponent(0.24)
        } else {
            fillColor = artist.rank == 1 ? Theme.raspberry : Theme.raspberrySoft.withAlphaComponent(0.75)
        }
        barFill.layer?.backgroundColor = resolvedCGColor(fillColor)
        durationLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textSecondary : Theme.textPrimary
        shareLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary
    }

    func refreshAppearance() {
        applyColors()
        updateBackground()
    }

    override func layout() {
        super.layout()
        let trackW = barTrack.bounds.width
        if trackW > 0 {
            barFillWidthConstraint?.constant = max(4, trackW * CGFloat(ratio))
        }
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
            setLayerBackground(Theme.raspberryTint)
            divider.isHidden = true
        } else if isHovered {
            setLayerBackground(Theme.surfaceHover)
            divider.isHidden = true
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            divider.isHidden = false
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
    private let checkLabel = NSTextField(labelWithString: "✓")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barFillWidthConstraint: NSLayoutConstraint?
    private let durationLabel = NSTextField(labelWithString: "")
    private let shareLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
        toolTip = UnassignedArtistStat.explanation

        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        rankLabel.alignment = .right
        rankLabel.textColor = Theme.textTertiary
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 13, weight: .medium)
        nameLabel.textColor = Theme.textSecondary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        tagLabel.font = FontSupport.system(size: 11, weight: .regular)
        tagLabel.textColor = Theme.textTertiary
        tagLabel.lineBreakMode = .byTruncatingTail
        tagLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)
        tagLabel.translatesAutoresizingMaskIntoConstraints = false

        checkLabel.font = FontSupport.system(size: 11, weight: .bold)
        checkLabel.textColor = Theme.raspberry
        checkLabel.isHidden = true
        checkLabel.translatesAutoresizingMaskIntoConstraints = false

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2
        barTrack.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2
        barFill.layer?.backgroundColor = Theme.unknownGenreColor.cgColor
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        durationLabel.font = FontSupport.monospacedDigit(size: 12.5, weight: .semibold)
        durationLabel.alignment = .right
        durationLabel.textColor = Theme.textSecondary
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 11, weight: .regular)
        shareLabel.alignment = .right
        shareLabel.textColor = Theme.textTertiary
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        [rankLabel, nameLabel, tagLabel, checkLabel, barTrack, durationLabel, shareLabel].forEach {
            addSubview($0)
        }

        let fillWidth = barFill.widthAnchor.constraint(equalToConstant: 4)
        barFillWidthConstraint = fillWidth

        let barWidth = barTrack.widthAnchor.constraint(equalToConstant: 96)
        barWidth.priority = .init(47)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -14),

            tagLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            tagLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1),
            tagLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -14),

            checkLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            checkLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            checkLabel.trailingAnchor.constraint(lessThanOrEqualTo: barTrack.leadingAnchor, constant: -8),

            barTrack.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -14),
            barTrack.centerYAnchor.constraint(equalTo: centerYAnchor),
            barWidth,
            barTrack.heightAnchor.constraint(equalToConstant: 3.5),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            fillWidth,

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            durationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            durationLabel.widthAnchor.constraint(equalToConstant: 66),

            shareLabel.trailingAnchor.constraint(equalTo: durationLabel.trailingAnchor),
            shareLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            shareLabel.widthAnchor.constraint(equalToConstant: 46)
        ])
    }

    func configure(
        stat: UnassignedArtistStat,
        ratio: Double,
        isSelected: Bool,
        hasAnySelection: Bool,
        onClick: @escaping (Int) -> Void
    ) {
        let clampedRatio = max(0, min(1, ratio))
        let sameStat = self.stat == stat && self.ratio == clampedRatio
        let selectionChanged = self.isSelected != isSelected
        self.stat = stat
        self.ratio = clampedRatio
        self.isSelected = isSelected
        self.hasAnySelection = hasAnySelection
        self.onClick = onClick

        setAccessibilitySelected(isSelected)
        if !sameStat {
            setAccessibilityLabel(
                "\(UnassignedArtistStat.displayName) bucket, \(FormatSupport.formatMinutes(milliseconds: stat.milliseconds)), \(FormatSupport.formatWholePercent(stat.share)) of recorded time"
            )
            setAccessibilityHelp(UnassignedArtistStat.explanation)
            tagLabel.stringValue = "No artist attribution · \(stat.activeDays)d"
            durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: stat.milliseconds)
            shareLabel.stringValue = FormatSupport.formatPercent(stat.share)
        }
        checkLabel.isHidden = !isSelected
        toolTip = isSelected
            ? "Click to clear the unassigned artist filter. \(UnassignedArtistStat.explanation)"
            : UnassignedArtistStat.explanation
        applyColors()
        updateBackground()
        if !sameStat || selectionChanged { needsLayout = true }
        checkLabel.isHidden = !isSelected
        durationLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textTertiary : Theme.textSecondary
        nameLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textSecondary
        rankLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary
        toolTip = isSelected
            ? "Click to clear the unassigned artist filter. \(UnassignedArtistStat.explanation)"
            : UnassignedArtistStat.explanation
        applyColors()
        updateBackground()
        if !sameStat { needsLayout = true }
    }

    private func applyColors() {
        durationLabel.textColor = (hasAnySelection && !isSelected) ? Theme.textTertiary : Theme.textSecondary
        nameLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textSecondary
        rankLabel.textColor = isSelected ? Theme.raspberryDeep : Theme.textTertiary
        barTrack.layer?.backgroundColor = resolvedCGColor(
            isSelected ? Theme.raspberryBorder.withAlphaComponent(0.45) : Theme.surfaceSubtle
        )
        let fillColor = isSelected ? Theme.raspberry : Theme.unknownGenreColor.withAlphaComponent(hasAnySelection ? 0.35 : 0.72)
        barFill.layer?.backgroundColor = resolvedCGColor(fillColor)
    }

    func refreshAppearance() {
        applyColors()
        updateBackground()
    }

    override func layout() {
        super.layout()
        let trackW = barTrack.bounds.width
        if trackW > 0 {
            barFillWidthConstraint?.constant = max(4, trackW * CGFloat(ratio))
        }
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
            setLayerBackground(Theme.raspberryTint)
        } else if isHovered {
            setLayerBackground(Theme.surfaceHover)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Genre Legend Row (calm inline swatch + hairline bar, bidirectional hover)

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
        dot.layer?.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        nameLabel.textColor = Theme.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .medium)
        durationLabel.textColor = Theme.textSecondary
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        shareLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .semibold)
        shareLabel.textColor = Theme.textPrimary
        shareLabel.alignment = .right
        shareLabel.translatesAutoresizingMaskIntoConstraints = false

        track.wantsLayer = true
        track.layer?.cornerRadius = 1.5
        track.translatesAutoresizingMaskIntoConstraints = false

        fill.wantsLayer = true
        fill.layer?.cornerRadius = 1.5
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        [dot, nameLabel, durationLabel, shareLabel, track].forEach { addSubview($0) }

        let widthC = fill.widthAnchor.constraint(equalToConstant: 4)
        fillWidthConstraint = widthC

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 29),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -8),

            shareLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            shareLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
            shareLabel.widthAnchor.constraint(equalToConstant: 42),

            durationLabel.trailingAnchor.constraint(equalTo: shareLabel.leadingAnchor, constant: -8),
            durationLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),

            track.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            track.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            track.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            track.heightAnchor.constraint(equalToConstant: 3),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            widthC
        ])
    }

    func configure(genre: GenreStat) {
        if self.genre == genre { return }
        self.genre = genre
        nameLabel.stringValue = genre.name
        nameLabel.toolTip = genre.name
        durationLabel.stringValue = FormatSupport.formatDuration(milliseconds: genre.milliseconds)
        shareLabel.stringValue = FormatSupport.formatPercent(genre.share)
        toolTip = genre.isOther
            ? "Other groups \(genre.memberCount) smaller genre\(genre.memberCount == 1 ? "" : "s")"
            : "\(genre.name) · \(FormatSupport.formatMinutes(milliseconds: genre.milliseconds))"
        applyColors()
        updateHoverAppearance()
        needsLayout = true
    }

    private func applyColors() {
        guard let genre else { return }
        let color = Theme.genreColor(forKey: genre.key, name: genre.name)
        dot.layer?.backgroundColor = resolvedCGColor(color)
        track.layer?.backgroundColor = resolvedCGColor(Theme.surfaceSubtle)
        fill.layer?.backgroundColor = resolvedCGColor(color.withAlphaComponent(isHovered ? 1.0 : 0.80))
    }

    func refreshAppearance() {
        applyColors()
        updateHoverAppearance()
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
        layer?.backgroundColor = isHovered ? resolvedCGColor(Theme.surfaceHover) : NSColor.clear.cgColor
        fill.layer?.backgroundColor = resolvedCGColor(color.withAlphaComponent(isHovered ? 1.0 : 0.80))
    }
}
