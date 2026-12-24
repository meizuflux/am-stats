import AppKit

// MARK: - Formatting from reported fields only

enum ListeningErasPresentation {
    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    static func decimal(_ value: Double, places: Int = 2) -> String {
        String(format: "%.\(places)f", value)
    }

    static func signedPoints(_ value: Double) -> String {
        String(format: "%+.2f pp", value)
    }

    static func summary(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let weeks = era.supportedWeeks { parts.append("\(weeks) supported weeks") }
        if let duration = era.durationMs {
            parts.append("\(FormatSupport.formatDuration(milliseconds: duration)) recorded")
        }
        if let plays = era.plays { parts.append("\(plays) plays") }
        return parts.isEmpty ? "Summary not reported in this file." : parts.joined(separator: " · ")
    }

    static func attribution(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let artist = era.topArtist {
            parts.append("Top known artist: \(artist.name) (\(percent(artist.fraction)) of exposure)")
        }
        if let genre = era.topGenre {
            parts.append("Top known genre: \(genre.name) (\(percent(genre.fraction)) of exposure)")
        }
        if let unknown = era.unknownArtistShare {
            parts.append("Unknown artist share: \(percent(unknown))")
        }
        if let unknown = era.unknownGenreShare {
            parts.append("Unknown genre share: \(percent(unknown))")
        }
        if let effective = era.effectiveArtists {
            parts.append("Effective known artists: \(decimal(effective, places: 1))")
        }
        if let hhi = era.artistHHI {
            parts.append("Artist HHI (known): \(decimal(hhi, places: 3))")
        }
        return parts.isEmpty
            ? "Attribution and concentration details are not included in this report."
            : parts.joined(separator: "\n")
    }

    static func uncertainty(for era: ListeningErasReport.Era) -> String {
        var lines: [String] = []
        if !era.confidenceReasons.isEmpty {
            lines.append("Confidence basis: " + era.confidenceReasons.joined(separator: " · "))
        }
        let order: [(String, String, (Double) -> String)] = [
            ("effective_artists", "Effective artists", { decimal($0, places: 1) }),
            ("top1_artist_share", "Top-1 artist share", percent),
            ("top5_artist_share", "Top-5 artist share", percent),
            ("unknown_artist_share", "Unknown artist share", percent),
            ("artist_hhi_known", "Artist HHI", { decimal($0, places: 3) }),
            ("concentration", "Concentration", { decimal($0, places: 3) }),
            ("unknown_genre_share", "Unknown genre share", percent),
            ("genre_hhi_known", "Genre HHI", { decimal($0, places: 3) })
        ]
        var intervals: [String] = []
        var seen = Set<String>()
        for (key, label, format) in order where !seen.contains(key) {
            guard let interval = era.uncertainty[key] else { continue }
            seen.insert(key)
            intervals.append("\(label) \(format(interval.low))–\(format(interval.high))")
        }
        if !intervals.isEmpty {
            lines.append("95% week-block bootstrap intervals: " + intervals.joined(separator: "; "))
        }
        if lines.isEmpty {
            lines.append("No confidence basis or bootstrap intervals reported in this file.")
        }
        return lines.joined(separator: "\n")
    }

    static func boundary(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Boundary evidence requires the full eras.json report."
        }
        if era.isFirstInBlock {
            return "First era in its coverage block; the block edge is a coverage edge, not a detected break."
        }
        guard let boundary = era.boundary else {
            return "Boundary evidence not reported for this era."
        }
        var parts: [String] = []
        if let artist = boundary.hellingerArtist {
            parts.append("Hellinger artist \(decimal(artist, places: 4))")
        }
        if let genre = boundary.hellingerGenre {
            parts.append("Hellinger genre \(decimal(genre, places: 4))")
        }
        if let exact = boundary.recoveryExact {
            parts.append("exact bootstrap recovery \(percent(exact))")
        }
        if let near = boundary.recoveryNear {
            parts.append("within 1 week \(percent(near))")
        }
        return parts.isEmpty
            ? "Boundary evidence not reported for this era."
            : parts.joined(separator: " · ")
    }

    static func drivers(_ family: ListeningErasReport.DriverFamily?, category: String) -> String {
        guard let family else {
            return "\(category) drivers not reported in this file."
        }
        var lines: [String] = []
        for (label, rows) in [("Rising", family.rising), ("Falling", family.falling)] {
            for row in rows {
                var details: [String] = [signedPoints(row.deltaPP)]
                if let low = row.lowPP, let high = row.highPP {
                    details.append("95% CI \(signedPoints(low)) to \(signedPoints(high))")
                }
                if let q = row.qValue {
                    details.append("q=\(decimal(q, places: 3))")
                }
                if let previous = row.previousPlays, let current = row.currentPlays {
                    details.append("plays \(previous) → \(current)")
                }
                if let consistent = row.chronologicalSignConsistent {
                    details.append("chronological sign check \(consistent ? "consistent" : "inconsistent")")
                }
                lines.append("\(label): \(row.name) \(details.joined(separator: ", "))")
            }
        }
        if lines.isEmpty {
            lines.append("No \(category.lowercased()) changes above the materiality threshold reported.")
        }
        if let unknown = family.unknownShareDeltaPP {
            lines.append("Unknown share change: \(signedPoints(unknown))")
        }
        if let tested = family.candidatesTested, let significant = family.significantCount {
            lines.append("Candidates tested: \(tested) · q ≤ 0.1: \(significant)")
        }
        return lines.joined(separator: "\n")
    }

    static func tracks(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Representative tracks require the full eras.json report."
        }
        guard !era.tracks.isEmpty else {
            return "No safely artist-linked representative tracks reported for this era."
        }
        return era.tracks.map { track in
            var details: [String] = []
            if let artist = track.linkedArtist { details.append(artist) }
            if let plays = track.plays { details.append("\(plays) plays") }
            if let duration = track.durationMs {
                details.append(FormatSupport.formatDuration(milliseconds: duration))
            }
            return details.isEmpty
                ? track.reference
                : "\(track.reference) (\(details.joined(separator: ", ")))"
        }.joined(separator: "\n")
    }

    static func coverage(report: ListeningErasReport) -> String {
        guard !report.eras.isEmpty else { return "" }
        var lines: [String] = []
        if report.gaps.isEmpty {
            lines.append("Coverage gaps: none between modeled eras.")
        } else {
            let descriptions = report.gaps.map { "\($0.span) (\($0.dayCount) days unobserved)" }
            lines.append("Coverage gaps: " + descriptions.joined(separator: " · "))
        }
        if !report.suppressedBlocks.isEmpty {
            let blocks = report.suppressedBlocks.map { block -> String in
                var detail = block.span
                if let weeks = block.supportedWeeks { detail += ", \(weeks) supported weeks" }
                if let plays = block.plays { detail += ", \(plays) plays" }
                if let duration = block.durationMs {
                    detail += ", \(FormatSupport.formatDuration(milliseconds: duration))"
                }
                return detail
            }
            lines.append("Suppressed sparse blocks (not modeled, not bridged): " + blocks.joined(separator: " · "))
        }
        if let observed = report.observedWeeks, let supported = report.supportedWeeks {
            lines.append("Coverage: \(supported) supported of \(observed) observed weeks.")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Interactive timeline

final class EraTimelineView: NSView {
    let eras: [ListeningErasReport.Era]
    let gaps: [ListeningErasReport.Gap]
    var onSelect: ((Int) -> Void)?
    var selectedIndex: Int? {
        didSet {
            needsDisplay = true
            updateAccessibility()
        }
    }
    private var hoveredIndex: Int?
    private var tracking: NSTrackingArea?

    static let preferredHeight: CGFloat = 112

    init(report: ListeningErasReport) {
        eras = report.eras
        gaps = report.gaps
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening eras timeline")
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rects = eraRects(in: bounds)
        for rect in rects {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    private var dayBounds: (first: Int, count: Int)? {
        guard let first = eras.map({ $0.start.dayNumber }).min(),
              let last = eras.map({ $0.end.dayNumber }).max(), last >= first else { return nil }
        return (first, last - first + 1)
    }

    private var trackRect: NSRect {
        NSRect(x: 12, y: 12, width: max(1, bounds.width - 24), height: 56)
    }

    private func x(forDay day: Int, first: Int, count: Int, track: NSRect) -> CGFloat {
        track.minX + CGFloat(day - first) / CGFloat(count) * track.width
    }

    func eraRects(in bounds: NSRect) -> [NSRect] {
        guard let dayBounds else { return [] }
        let track = trackRect
        _ = bounds
        return eras.map { era in
            let x1 = x(forDay: era.start.dayNumber, first: dayBounds.first, count: dayBounds.count, track: track)
            let x2 = x(forDay: era.end.dayNumber + 1, first: dayBounds.first, count: dayBounds.count, track: track)
            return NSRect(x: x1 + 1, y: track.minY, width: max(5, x2 - x1 - 2), height: track.height)
        }
    }

    func gapRects(in bounds: NSRect) -> [NSRect] {
        guard let dayBounds else { return [] }
        let track = trackRect
        _ = bounds
        return gaps.map { gap in
            let x1 = x(forDay: gap.start.dayNumber, first: dayBounds.first, count: dayBounds.count, track: track)
            let x2 = x(forDay: gap.end.dayNumber + 1, first: dayBounds.first, count: dayBounds.count, track: track)
            return NSRect(x: x1, y: track.minY, width: max(2, x2 - x1), height: track.height)
        }
    }

    func eraIndex(at point: NSPoint) -> Int? {
        guard trackRect.contains(point) else { return nil }
        let rects = eraRects(in: bounds)
        for (index, rect) in rects.enumerated() where rect.contains(point) {
            return index
        }
        // Very short eras still need a usable pointer target.
        var closest: (index: Int, distance: CGFloat)?
        for (index, rect) in rects.enumerated() {
            let distance = abs(point.x - rect.midX)
            if distance <= 4, distance < (closest?.distance ?? .greatestFiniteMagnitude) {
                closest = (index, distance)
            }
        }
        return closest?.index
    }

    func selectFromPointer(_ point: NSPoint) {
        if let index = eraIndex(at: point) {
            onSelect?(index)
        }
    }

    func handleKey(code: UInt16) -> Bool {
        guard !eras.isEmpty else { return false }
        switch code {
        case 123, 124: // left, right
            let delta = code == 123 ? -1 : 1
            let base = selectedIndex ?? (delta > 0 ? -1 : eras.count)
            let next = min(max(base + delta, 0), eras.count - 1)
            guard next != selectedIndex else { return false }
            onSelect?(next)
            return true
        case 115: // home
            guard selectedIndex != 0 else { return false }
            onSelect?(0)
            return true
        case 119: // end
            guard selectedIndex != eras.count - 1 else { return false }
            onSelect?(eras.count - 1)
            return true
        case 36 where selectedIndex == nil:
            onSelect?(0)
            return true
        default:
            return false
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectFromPointer(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = eraIndex(at: convert(event.locationInWindow, from: nil))
        if hit != hoveredIndex {
            hoveredIndex = hit
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(code: event.keyCode) {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard dayBounds != nil else { return }
        let track = trackRect
        let clip = NSBezierPath(roundedRect: track, xRadius: 9, yRadius: 9)
        InsightPalette.surfaceMuted.setFill()
        clip.fill()

        // Gaps are hatched so they read as unobserved time, never as an era.
        let gapRects = gapRects(in: bounds)
        for (index, rect) in gapRects.enumerated() {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            InsightPalette.surfaceMuted.setFill()
            rect.fill()
            NSColor(hex: 0xB9B7C2).withAlphaComponent(0.55).setStroke()
            let hatch = NSBezierPath()
            hatch.lineWidth = 1
            var x = rect.minX - rect.height
            while x < rect.maxX + rect.height {
                hatch.move(to: NSPoint(x: x, y: rect.maxY))
                hatch.line(to: NSPoint(x: x + rect.height, y: rect.minY))
                x += 7
            }
            hatch.stroke()
            NSGraphicsContext.restoreGraphicsState()
            if rect.width >= 54, gaps.indices.contains(index) {
                let label = "Gap · \(gaps[index].dayCount)d"
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: InsightType.system(10.5, .medium),
                    .foregroundColor: InsightPalette.secondary,
                    .paragraphStyle: style
                ]
                let height: CGFloat = 16
                (label as NSString).draw(
                    in: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                    withAttributes: attrs
                )
            }
        }

        let rects = eraRects(in: bounds)
        for (index, rect) in rects.enumerated() where eras.indices.contains(index) {
            let era = eras[index]
            let selected = selectedIndex == index
            let fill: NSColor = selected
                ? InsightPalette.violet
                : (hoveredIndex == index ? InsightPalette.violetSoft : InsightPalette.violet.withAlphaComponent(0.18))
            let stroke: NSColor = selected ? InsightPalette.violetDeep : InsightPalette.violetBorder
            let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = selected ? 1.5 : 1
            path.stroke()

            if rect.width >= 34 {
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: InsightType.system(11, selected ? .semibold : .medium),
                    .foregroundColor: selected ? NSColor.white : InsightPalette.violetDeep,
                    .paragraphStyle: style
                ]
                (era.title as NSString).draw(
                    in: NSRect(x: rect.minX + 2, y: track.minY + 18, width: rect.width - 4, height: 18),
                    withAttributes: attrs
                )
            }
        }

        // Timeline edge labels show the actual reported span, never inferred dates.
        if let first = eras.first, let last = eras.last {
            let left = "\(first.start.isoString)"
            let right = "\(last.end.isoString)"
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            let attrs: [NSAttributedString.Key: Any] = [
                .font: InsightType.digits(10, .medium),
                .foregroundColor: InsightPalette.tertiary
            ]
            (left as NSString).draw(
                in: NSRect(x: track.minX, y: track.maxY + 9, width: track.width / 2, height: 14),
                withAttributes: attrs
            )
            (right as NSString).draw(
                in: NSRect(x: track.midX, y: track.maxY + 9, width: track.width / 2 - 2, height: 14),
                withAttributes: [.font: InsightType.digits(10, .medium),
                                 .foregroundColor: InsightPalette.tertiary,
                                 .paragraphStyle: style]
            )
        }
    }

    private func updateAccessibility() {
        if let selectedIndex, eras.indices.contains(selectedIndex) {
            let era = eras[selectedIndex]
            setAccessibilityValue("\(era.title), \(era.span)")
        } else if eras.isEmpty {
            setAccessibilityValue("No modeled eras")
        } else {
            setAccessibilityValue("No era selected")
        }
    }
}

// MARK: - Era detail

final class EraDetailView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let confidenceLabel = InsightBadgeLabel(text: "Confidence not reported")
    let spanLabel = NSTextField(labelWithString: "")
    let summaryLabel = NSTextField(wrappingLabelWithString: "")
    let attributionLabel = NSTextField(wrappingLabelWithString: "")
    let uncertaintyLabel = NSTextField(wrappingLabelWithString: "")
    let boundaryLabel = NSTextField(wrappingLabelWithString: "")
    let artistDriversLabel = NSTextField(wrappingLabelWithString: "")
    let genreDriversLabel = NSTextField(wrappingLabelWithString: "")
    let tracksLabel = NSTextField(wrappingLabelWithString: "")
    let exploratoryLabel = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = InsightType.system(21, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        spanLabel.font = InsightType.digits(12.5, .medium)
        spanLabel.textColor = InsightPalette.secondary
        spanLabel.lineBreakMode = .byTruncatingTail

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        spanLabel.translatesAutoresizingMaskIntoConstraints = false
        for label in [summaryLabel, attributionLabel, uncertaintyLabel, boundaryLabel,
                      artistDriversLabel, genreDriversLabel, tracksLabel, exploratoryLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = InsightType.system(12.5, .regular)
            label.textColor = InsightPalette.secondary
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        artistDriversLabel.textColor = InsightPalette.graphite
        genreDriversLabel.textColor = InsightPalette.graphite
        uncertaintyLabel.textColor = InsightPalette.graphite
        exploratoryLabel.textColor = InsightPalette.tertiary
        exploratoryLabel.font = InsightType.system(11.5, .medium)

        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 10
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        confidenceLabel.translatesAutoresizingMaskIntoConstraints = false
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(confidenceLabel)
        titleRow.addArrangedSubview(spacer)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        confidenceLabel.setContentHuggingPriority(.required, for: .horizontal)

        let stack = NSStackView(views: [
            titleRow,
            spanLabel,
            section("OVERVIEW", summaryLabel),
            section("ATTRIBUTION", attributionLabel),
            section("UNCERTAINTY", uncertaintyLabel),
            section("BOUNDARY", boundaryLabel),
            section("ARTIST DRIVERS VS PRIOR ERA", artistDriversLabel),
            section("GENRE DRIVERS VS PRIOR ERA", genreDriversLabel),
            section("REPRESENTATIVE TRACKS", tracksLabel),
            exploratoryLabel
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        exploratoryLabel.stringValue = "Exploratory segmentation · boundaries depend on analysis settings and sampling; treat periods as descriptive hypotheses about recorded exposure, not causes or preferences."
    }

    required init?(coder: NSCoder) { fatalError() }

    private func section(_ title: String, _ body: NSTextField) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = InsightType.system(10, .semibold)
        heading.textColor = InsightPalette.tertiary
        heading.translatesAutoresizingMaskIntoConstraints = false
        body.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [heading, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        body.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    func update(era: ListeningErasReport.Era) {
        titleLabel.stringValue = era.title
        confidenceLabel.text = era.confidenceTitle
        let confidence = era.confidence?.lowercased()
        if confidence == "low" {
            confidenceLabel.layer?.backgroundColor = NSColor(hex: 0xFFF2E6).cgColor
            confidenceLabel.layer?.borderColor = NSColor(hex: 0xF3D2B3).cgColor
            confidenceLabel.layer?.borderWidth = 1
        } else if confidence == "medium" {
            confidenceLabel.layer?.backgroundColor = InsightPalette.surfaceMuted.cgColor
            confidenceLabel.layer?.borderColor = InsightPalette.border.cgColor
            confidenceLabel.layer?.borderWidth = 1
        } else if confidence == "high" {
            confidenceLabel.layer?.backgroundColor = InsightPalette.violetSoft.cgColor
            confidenceLabel.layer?.borderColor = InsightPalette.violetBorder.cgColor
            confidenceLabel.layer?.borderWidth = 1
        } else {
            confidenceLabel.layer?.backgroundColor = InsightPalette.surfaceMuted.cgColor
            confidenceLabel.layer?.borderColor = InsightPalette.border.cgColor
            confidenceLabel.layer?.borderWidth = 1
        }
        spanLabel.stringValue = "\(era.span) · \(era.dayCount) days"
        summaryLabel.stringValue = ListeningErasPresentation.summary(for: era)
        attributionLabel.stringValue = ListeningErasPresentation.attribution(for: era)
        uncertaintyLabel.stringValue = ListeningErasPresentation.uncertainty(for: era)
        boundaryLabel.stringValue = ListeningErasPresentation.boundary(for: era)
        if !era.isDetailed {
            artistDriversLabel.stringValue = "Drivers require the full eras.json report."
            genreDriversLabel.stringValue = "Drivers require the full eras.json report."
        } else if era.isFirstInBlock && era.artists == nil && era.genres == nil {
            artistDriversLabel.stringValue = "First era in its coverage block; no prior era to compare."
            genreDriversLabel.stringValue = "First era in its coverage block; no prior era to compare."
        } else {
            artistDriversLabel.stringValue = ListeningErasPresentation.drivers(era.artists, category: "Artist")
            genreDriversLabel.stringValue = ListeningErasPresentation.drivers(era.genres, category: "Genre")
        }
        tracksLabel.stringValue = ListeningErasPresentation.tracks(for: era)
    }
}

// MARK: - Listening eras surface

final class ListeningErasView: NSView {
    let report: ListeningErasReport
    let scrollView = NSScrollView()
    let document = FlippedView()
    let timeline: EraTimelineView
    let detailView = EraDetailView()
    let coverageLabel = NSTextField(wrappingLabelWithString: "")
    let emptyStateCard = InsightSurfaceView()
    let emptyTitleLabel = NSTextField(labelWithString: "No modeled listening eras")
    let emptyDetailLabel = NSTextField(wrappingLabelWithString: "")

    var onSelectEra: ((ListeningErasReport.Era) -> Void)?
    private(set) var selectedIndex: Int?
    private(set) var lastTransitionAnimated = false
    private var detailContainer: NSView?
    private var timelineCard: InsightSurfaceView?
    private var detailCard: InsightSurfaceView?
    private var reduceMotionOverride: Bool?

    static let transitionSeconds: TimeInterval = 0.16

    static func transitionDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : transitionSeconds
    }

    var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(report: ListeningErasReport) {
        self.report = report
        self.timeline = EraTimelineView(report: report)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = InsightPalette.ivory.cgColor
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening eras")
        build()
        timeline.onSelect = { [weak self] index in
            self?.selectEra(at: index, animated: true, notify: true)
        }
        if !report.eras.isEmpty {
            selectEra(at: report.eras.count - 1, animated: false, notify: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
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

        let title = NSTextField(labelWithString: "Listening eras")
        title.font = InsightType.system(30, .bold)
        title.textColor = InsightPalette.graphite
        let subtitle = NSTextField(wrappingLabelWithString: "Exploratory time segments inferred from changing artist composition. Select an era on the timeline or use the arrow keys to inspect its drivers, boundary evidence and uncertainty.")
        subtitle.font = InsightType.system(13, .regular)
        subtitle.textColor = InsightPalette.secondary
        subtitle.maximumNumberOfLines = 0
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [title, subtitle])
        title.translatesAutoresizingMaskIntoConstraints = false
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(header)

        if report.eras.isEmpty {
            buildEmptyState()
            contentStack.addArrangedSubview(emptyStateCard)
        } else {
            buildTimelineCard()
            buildDetailCard()
            if let timelineCard { contentStack.addArrangedSubview(timelineCard) }
            if let detailCard { contentStack.addArrangedSubview(detailCard) }
        }

        for view in contentStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1020)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyState() {
        emptyStateCard.cornerRadius = 14
        emptyStateCard.fillColor = InsightPalette.surfaceMuted.withAlphaComponent(0.65)
        emptyStateCard.borderColor = InsightPalette.borderSubtle
        emptyStateCard.borderWidth = 1
        emptyStateCard.shadowOpacity = 0
        emptyStateCard.translatesAutoresizingMaskIntoConstraints = false
        emptyTitleLabel.font = InsightType.system(16, .semibold)
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyDetailLabel.font = InsightType.system(12.5, .regular)
        emptyDetailLabel.textColor = InsightPalette.secondary
        emptyDetailLabel.maximumNumberOfLines = 0
        emptyDetailLabel.stringValue = "Generate a matching eras.json beside dashboard.json with the local eras analysis, then reopen the app. This view never invents periods or fills gaps with synthetic data."
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyDetailLabel.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [emptyTitleLabel, emptyDetailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: emptyStateCard.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: emptyStateCard.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: emptyStateCard.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: emptyStateCard.bottomAnchor, constant: -18),
            emptyDetailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func buildTimelineCard() {
        let card = InsightSurfaceView()
        card.cornerRadius = 14
        card.fillColor = InsightPalette.surfaceMuted.withAlphaComponent(0.6)
        card.borderColor = InsightPalette.borderSubtle
        card.borderWidth = 1
        card.shadowOpacity = 0
        card.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: "TIMELINE · SELECT AN ERA")
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.font = InsightType.system(10, .semibold)
        caption.textColor = InsightPalette.tertiary

        timeline.translatesAutoresizingMaskIntoConstraints = false
        coverageLabel.font = InsightType.system(11.5, .regular)
        coverageLabel.textColor = InsightPalette.secondary
        coverageLabel.maximumNumberOfLines = 0
        coverageLabel.stringValue = ListeningErasPresentation.coverage(report: report)
        coverageLabel.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(caption)
        card.addSubview(timeline)
        card.addSubview(coverageLabel)
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            caption.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            caption.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),

            timeline.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            timeline.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            timeline.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 6),
            timeline.heightAnchor.constraint(equalToConstant: EraTimelineView.preferredHeight),

            coverageLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            coverageLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            coverageLabel.topAnchor.constraint(equalTo: timeline.bottomAnchor, constant: 8),
            coverageLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        timelineCard = card
    }

    private func buildDetailCard() {
        let card = InsightSurfaceView()
        card.cornerRadius = 0
        card.fillColor = .clear
        card.borderColor = .clear
        card.borderWidth = 0
        card.shadowOpacity = 0
        card.translatesAutoresizingMaskIntoConstraints = false

        let topRule = HairlineView(axis: .horizontal, color: Theme.hairline)

        let heading = NSTextField(labelWithString: "SELECTED ERA")
        heading.font = InsightType.system(10, .semibold)
        heading.textColor = InsightPalette.tertiary
        heading.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(detailView)
        card.addSubview(topRule)
        card.addSubview(heading)
        card.addSubview(container)
        NSLayoutConstraint.activate([
            topRule.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            topRule.topAnchor.constraint(equalTo: card.topAnchor),

            heading.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            heading.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 18),

            container.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            container.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            container.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),

            detailView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detailView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detailView.topAnchor.constraint(equalTo: container.topAnchor),
            detailView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        detailContainer = container
        detailCard = card
    }

    func selectEra(at index: Int, animated: Bool = true, notify: Bool = true) {
        guard report.eras.indices.contains(index) else { return }
        let changed = selectedIndex != index
        selectedIndex = index
        timeline.selectedIndex = index
        let era = report.eras[index]
        detailView.update(era: era)
        let shouldAnimate = animated && !reduceMotion && changeDuration(for: changed) > 0
        lastTransitionAnimated = shouldAnimate
        guard let detailContainer else { return }
        if shouldAnimate {
            detailContainer.alphaValue = 0.45
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.transitionDuration(reduceMotion: false)
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                detailContainer.animator().alphaValue = 1
            }
        } else {
            detailContainer.layer?.removeAllAnimations()
            detailContainer.alphaValue = 1
        }
        if changed && notify {
            onSelectEra?(era)
        }
    }

    private func changeDuration(for changed: Bool) -> TimeInterval {
        changed ? Self.transitionDuration(reduceMotion: reduceMotion) : 0
    }

    /// Test hook: production follows the system Reduce Motion setting.
    func setReduceMotionOverride(_ value: Bool?) {
        reduceMotionOverride = value
    }

    @discardableResult
    func stepSelection(by delta: Int) -> Bool {
        guard !report.eras.isEmpty else { return false }
        let current = selectedIndex ?? (delta > 0 ? -1 : report.eras.count)
        let next = min(max(current + delta, 0), report.eras.count - 1)
        guard next != selectedIndex else { return false }
        selectEra(at: next, animated: true, notify: true)
        return true
    }
}
