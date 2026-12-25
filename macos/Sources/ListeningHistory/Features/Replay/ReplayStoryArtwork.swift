import AppKit

// MARK: - Data artwork

enum ReplayArtworkMode {
    case dailyStrip(values: [Int64], firstDay: String, lastDay: String)
    case pulse(buckets: [ReplayBucket], isYear: Bool)
}

/// Right-hand data plate for Overview (daily strip) and Rhythm (month/week bars).
/// Everything is drawn directly on paper: no glass, no glow, no abstract ornament.
final class ReplayArtworkView: FlippedView {
    let mode: ReplayArtworkMode
    private(set) var progress: Double = 1

    init(mode: ReplayArtworkMode) {
        self.mode = mode
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        switch mode {
        case .dailyStrip(let values, _, _):
            setAccessibilityLabel("Daily listening chart across \(values.count) recorded days")
        case .pulse(let buckets, _):
            setAccessibilityLabel("Listening time chart across \(buckets.count) periods")
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - progress) > 0.0004 || (clamped == 1 && progress != 1) else { return }
        progress = clamped
        needsDisplay = true
    }

    private var eased: CGFloat {
        let t = CGFloat(min(1, max(0, progress)))
        return 1 - pow(1 - t, 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        ReplayPlate.draw(in: bounds)
        switch mode {
        case .dailyStrip(let values, let firstDay, let lastDay):
            drawDailyStrip(values: values, firstDay: firstDay, lastDay: lastDay)
        case .pulse(let buckets, let isYear):
            drawPulse(buckets: buckets, isYear: isYear)
        }
    }

    // MARK: Daily strip (Overview)

    private func drawDailyStrip(values: [Int64], firstDay: String, lastDay: String) {
        let w = bounds.width, h = bounds.height
        let padX = ReplayPlate.padX
        let maxValue = values.max() ?? 0
        let detail = maxValue > 0 ? "Peak \(ReplayStoryFormat.duration(milliseconds: maxValue))" : ""
        let chartTop = ReplayPlate.drawHeading("Daily listening", detail: detail, in: bounds, y: 20)
        let bottomLabelH: CGFloat = 24
        let chart = CGRect(x: padX, y: chartTop + 22, width: max(20, w - padX * 2), height: max(40, h - chartTop - 22 - ReplayPlate.padBottom - bottomLabelH))
        guard chart.height > 20 else { return }
        let ease = eased
        let baselineY = chart.maxY

        // Quiet grid at 50% and 100% of peak.
        if maxValue > 0 {
            for step in [0.5, 1.0] {
                let y = baselineY - chart.height * CGFloat(step)
                ReplayDraw.rule(in: CGRect(x: chart.minX, y: y, width: chart.width, height: 1), color: ReplayPalette.ruleSoft)
            }
        }
        ReplayDraw.rule(in: CGRect(x: chart.minX, y: baselineY, width: chart.width, height: 1), color: ReplayPalette.rule)

        guard !values.isEmpty, maxValue > 0 else {
            ReplayDraw.drawLine("No daily listening was recorded for this period.",
                                font: ReplayType.font(13, .regular), color: ReplayPalette.secondary,
                                in: CGRect(x: padX, y: chart.midY - 10, width: w - padX * 2, height: 20), alignment: .center)
            return
        }

        let count = values.count
        let slot = chart.width / CGFloat(count)
        let barW = max(1.2, min(10, slot * 0.58))
        let peakIndex = values.firstIndex(of: maxValue) ?? 0
        var peakRect = CGRect.zero

        for (index, value) in values.enumerated() {
            let x = chart.minX + slot * (CGFloat(index) + 0.5) - barW / 2
            if value <= 0 {
                ReplayPalette.rule.setFill()
                CGRect(x: x, y: baselineY - 1, width: barW, height: 1).fill()
                continue
            }
            let raw = CGFloat(value) / CGFloat(maxValue)
            let barH = max(2, raw * chart.height * ease)
            let rect = CGRect(x: x, y: baselineY - barH, width: barW, height: barH)
            let color = index == peakIndex ? ReplayPalette.irisDeep : ReplayPalette.iris.withAlphaComponent(0.88)
            color.setFill()
            let radius = min(barW / 2, 1.5)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            if index == peakIndex { peakRect = rect }
        }

        // Peak value label just above the peak bar, kept inside the chart.
        if ease > 0.25, peakRect.height > 4 {
            let label = ReplayStoryFormat.duration(milliseconds: maxValue)
            let font = ReplayType.digits(11.5, .semibold)
            let tw = ceil(ReplayDraw.textSize(label, font: font, maxWidth: w).width)
            let lx = min(max(chart.minX, peakRect.midX - tw / 2), chart.maxX - tw)
            let labelRect = CGRect(x: lx, y: peakRect.minY - 18, width: tw + 2, height: 16)
            if labelRect.minY >= chart.minY - 16 {
                ReplayDraw.drawLine(label, font: font, color: ReplayPalette.irisDeep, in: labelRect, alignment: .left, lineBreak: .byClipping)
            }
        }

        // X labels derived from the true calendar span of `values`.
        let labelFont = ReplayType.font(11, .regular)
        let labelY = baselineY + 8
        let firstDate = CivilDate.parseISO(firstDay)
        let lastDate = CivilDate.parseISO(lastDay)
        let sameYear = firstDate?.year == lastDate?.year
        let appearsMonthly = sameYear && firstDate?.month == 1 && lastDate?.month == 12 && values.count >= 300
        if appearsMonthly {
            let compact = chart.width < 400
            for month in 1...12 {
                if compact && month % 2 == 0 { continue }
                let x = chart.minX + chart.width * (CGFloat(month) - 0.5) / 12
                let text = ReplayStoryFormat.monthShortName(month)
                let tw: CGFloat = 30
                ReplayDraw.drawLine(text, font: labelFont, color: ReplayPalette.tertiary,
                                    in: CGRect(x: x - tw / 2, y: labelY, width: tw, height: 14), alignment: .center, lineBreak: .byClipping)
            }
        } else if let firstDate, let lastDate, values.count > 0 {
            let totalDays = max(1, values.count)
            let sameMonth = firstDate.year == lastDate.year && firstDate.month == lastDate.month
            let tickCount = min(5, totalDays)
            let indices: [Int] = tickCount <= 1
                ? [0]
                : (0..<tickCount).map { Int((Double($0) * Double(totalDays - 1) / Double(tickCount - 1)).rounded()) }
            var used = Set<Int>()
            for idx in indices where used.insert(idx).inserted {
                let date = CivilDate.fromDayNumber(firstDate.dayNumber + idx)
                let text = sameMonth ? "\(date.day)" : "\(ReplayStoryFormat.monthShortName(date.month)) \(date.day)"
                let tw: CGFloat = sameMonth ? 26 : 44
                let x = chart.minX + slot * (CGFloat(idx) + 0.5)
                let clampedX = min(max(chart.minX, x - tw / 2), chart.maxX - tw)
                ReplayDraw.drawLine(text, font: labelFont, color: ReplayPalette.tertiary,
                                    in: CGRect(x: clampedX, y: labelY, width: tw, height: 14), alignment: .center, lineBreak: .byClipping)
            }
        }
    }

    // MARK: Pulse (Rhythm)

    private func drawPulse(buckets: [ReplayBucket], isYear: Bool) {
        let w = bounds.width, h = bounds.height
        let padX = ReplayPlate.padX
        let maxValue = buckets.map(\.milliseconds).max() ?? 0
        let peakBucket = buckets.first(where: { $0.isPeak }) ?? buckets.max { $0.milliseconds < $1.milliseconds }
        let detail: String
        if let peakBucket, peakBucket.milliseconds > 0 {
            detail = "Peak \(peakBucket.label), \(ReplayStoryFormat.duration(milliseconds: peakBucket.milliseconds))"
        } else {
            detail = ""
        }
        let heading = isYear ? "Listening by month" : "Listening by week"
        let chartTop = ReplayPlate.drawHeading(heading, detail: detail, in: bounds, y: 20)
        let bottomLabelH: CGFloat = 24
        let chart = CGRect(x: padX, y: chartTop + 22, width: max(20, w - padX * 2), height: max(40, h - chartTop - 22 - ReplayPlate.padBottom - bottomLabelH))
        guard chart.height > 20 else { return }

        let ease = eased
        let baselineY = chart.maxY

        if maxValue > 0 {
            for step in [0.5, 1.0] {
                let y = baselineY - chart.height * CGFloat(step)
                ReplayDraw.rule(in: CGRect(x: chart.minX, y: y, width: chart.width, height: 1), color: ReplayPalette.ruleSoft)
            }
        }
        ReplayDraw.rule(in: CGRect(x: chart.minX, y: baselineY, width: chart.width, height: 1), color: ReplayPalette.rule)

        guard !buckets.isEmpty, maxValue > 0 else {
            ReplayDraw.drawLine("No listening time was recorded for this period.",
                                font: ReplayType.font(13, .regular), color: ReplayPalette.secondary,
                                in: CGRect(x: padX, y: chart.midY - 10, width: w - padX * 2, height: 20), alignment: .center)
            return
        }

        let count = CGFloat(buckets.count)
        let slot = chart.width / count
        let barW = max(4, min(isYear ? 26 : 44, slot * 0.54))
        let peakIndex = peakBucket.flatMap { p in buckets.firstIndex(where: { $0.label == p.label && $0.milliseconds == p.milliseconds }) }
        let labelFont = ReplayType.font(11, buckets.count > 8 ? .regular : .medium)

        for (index, bucket) in buckets.enumerated() {
            let centerX = chart.minX + slot * (CGFloat(index) + 0.5)
            let x = centerX - barW / 2
            let isPeak = index == peakIndex
            if bucket.milliseconds > 0 {
                let raw = CGFloat(bucket.milliseconds) / CGFloat(maxValue)
                let barH = max(2, raw * chart.height * ease)
                let rect = CGRect(x: x, y: baselineY - barH, width: barW, height: barH)
                (isPeak ? ReplayPalette.irisDeep : ReplayPalette.iris).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()

            } else {
                ReplayPalette.rule.setFill()
                CGRect(x: x, y: baselineY - 1, width: barW, height: 1).fill()
            }
            let labelColor = isPeak ? ReplayPalette.ink : ReplayPalette.tertiary
            let tw = min(slot, 46)
            ReplayDraw.drawLine(bucket.label, font: labelFont, color: labelColor,
                                in: CGRect(x: centerX - tw / 2, y: baselineY + 8, width: tw, height: 14),
                                alignment: .center, lineBreak: .byTruncatingTail)
        }
    }
}

// MARK: - Ranked ledger panel

final class ReplayRankPanel: ReplayPanelView {
    let ranking: ReplayRanking
    let kind: ReplayChapterKind
    private var albumImages: [Int: NSImage] = [:]
    private var artworkTask: Task<Void, Never>?

    init(ranking: ReplayRanking, kind: ReplayChapterKind, sourcePath: String? = nil) {
        self.ranking = ranking
        self.kind = kind
        super.init(frame: .zero)
        let heading: String
        switch kind {
        case .artists: heading = "Top artists"
        case .tracks: heading = "Top tracks"
        default: heading = "Top albums"
        }
        let isAlbums = kind == .albums
        let summary = ranking.items.map { item in
            isAlbums
                ? "\(item.rank), \(item.name), \(item.albumContextRowAccessibilityText)"
                : "\(item.rank), \(item.name), \(item.durationText)"
        }.joined(separator: "; ")
        if isAlbums {
            setAccessibilityLabel("\(heading). \(summary). \(ReplayRanking.albumContextNote)")
            let lines = ranking.items.map { item -> String in
                var line = "\(item.rank). \(item.name) — all contexts \(item.durationText), \(item.albumContextAccessibilityText)"
                if let unknown = item.unknownContextAccessibilityText { line += ", \(unknown)" }
                return line
            }
            toolTip = (lines + ["", ReplayRanking.albumContextNote]).joined(separator: "\n")
        } else {
            setAccessibilityLabel("\(heading). \(summary)")
            toolTip = ranking.items.map { "\($0.rank). \($0.name) — \($0.durationText)" }.joined(separator: "\n")
        }
        for (index, item) in ranking.items.prefix(8).enumerated() {
            let button = NSButton(title: "", target: self, action: #selector(openRow(_:)))
            button.tag = index
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.setAccessibilityLabel("\(item.rank). \(item.name), \(isAlbums ? item.albumContextRowAccessibilityText : item.durationText)")
            button.toolTip = "Open " + item.name
            button.focusRingType = .exterior
            addSubview(button)
            rowButtons.append(button)
        }
        setAccessibilityChildren(rowButtons)
        if isAlbums, let sourcePath {
            loadAlbumArtwork(sourcePath: sourcePath)
        }
    }

    var onOpenDetail: ((MusicRoute) -> Void)?
    private(set) var rowButtons: [NSButton] = []

    @objc private func openRow(_ sender: NSButton) {
        guard ranking.items.indices.contains(sender.tag) else { return }
        let name = ranking.items[sender.tag].name
        let route: MusicRoute?
        switch kind {
        case .artists: route = .artistLink(name)
        case .tracks: route = .songLink(id: nil, title: name, artist: nil)
        case .albums: route = .titleOnlyAlbum(name)
        default: return
        }
        if let route { onOpenDetail?(route) }
    }

    private var rowHeight: CGFloat {
        let available = max(40, bounds.height - ReplayPlate.contentTop() - (kind == .albums ? 48 : 16))
        return min(66, available / CGFloat(max(1, rowButtons.count)))
    }

    override func layout() {
        super.layout()
        for (index, button) in rowButtons.enumerated() {
            button.frame = NSRect(x: 12, y: ReplayPlate.contentTop() + CGFloat(index) * rowHeight,
                                  width: max(0, bounds.width - 24), height: rowHeight)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for button in rowButtons { addCursorRect(button.frame, cursor: .pointingHand) }
    }

    deinit {
        artworkTask?.cancel()
    }

    private func loadAlbumArtwork(sourcePath: String) {
        let items = Array(ranking.items.prefix(8))
        guard !items.isEmpty else { return }
        artworkTask = Task { @MainActor [weak self] in
            guard let covers = CoverLibrary(sourcePath: sourcePath) else { return }
            let catalog = await ArtworkCatalogIndex.load(beside: sourcePath)
            // Build a lightweight album -> first matching title/artist map from days.json if present.
            let albumLookup: [String: (title: String, artist: String?)] = await Task.detached(priority: .utility) {
                let dashURL = URL(fileURLWithPath: sourcePath)
                let daysURL = dashURL.deletingLastPathComponent().appendingPathComponent("days.json")
                guard let data = try? Data(contentsOf: daysURL, options: [.mappedIfSafe]),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let days = root["days"] as? [String: [[String: Any]]] else {
                    return [:]
                }
                var best: [String: (title: String, artist: String?, ms: Int64)] = [:]
                for rows in days.values {
                    for row in rows {
                        guard let album = row["album"] as? String, !album.isEmpty,
                              let title = row["title"] as? String, !title.isEmpty else { continue }
                        let key = FormatSupport.fold(album)
                        let ms = (row["milliseconds"] as? NSNumber)?.int64Value ?? 0
                        if let existing = best[key], existing.ms >= ms { continue }
                        best[key] = (title, row["artist"] as? String, ms)
                    }
                }
                return best.mapValues { ($0.title, $0.artist) }
            }.value
            guard !Task.isCancelled else { return }
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled, let self else { return }
                let rep = albumLookup[FormatSupport.fold(item.name)]
                let resolvedID = catalog?.resolveCatalogID(title: rep?.title ?? item.name, artist: rep?.artist)
                var image = await covers.localImage(id: resolvedID, title: rep?.title ?? item.name, artist: rep?.artist, album: item.name)
                if image == nil, let resolvedID {
                    image = await covers.cachedRemoteImage(catalogID: resolvedID)
                }
                if image == nil, let resolvedID, covers.canFetchRemotely {
                    image = await covers.fetchRemoteImage(catalogID: resolvedID, priority: index * 60)
                }
                guard !Task.isCancelled else { return }
                if let image {
                    self.albumImages[index] = image
                    self.needsDisplay = true
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    static func albumTrailingWidth(panelWidth: CGFloat) -> CGFloat {
        min(180, max(150, panelWidth * 0.42))
    }

    static func albumContextLine(for item: ReplayRankItem, stacked: Bool) -> String? {
        guard item.albumContextDisplayText.isEmpty == false else { return nil }
        if stacked, item.unknownContextDisplayText != nil {
            return nil
        }
        if let unknown = item.unknownContextDisplayText {
            return "\(item.albumContextDisplayText) · \(unknown)"
        }
        return item.albumContextDisplayText
    }

    /// Shrinks the combined album/unknown line just enough to stay fully
    /// visible inside the trailing column at compact panel widths.
    static func fittedAlbumFont(_ text: String, maxWidth: CGFloat, maximum: CGFloat, weight: NSFont.Weight) -> NSFont {
        let minimum: CGFloat = 8
        var size = maximum
        while size > minimum {
            let font = ReplayType.font(size, weight)
            if ReplayDraw.textSize(text, font: font, maxWidth: maxWidth).width <= maxWidth { return font }
            size -= 0.5
        }
        return ReplayType.font(minimum, weight)
    }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad = ReplayPlate.padX
        let isAlbums = kind == .albums
        let heading: String
        let detail: String
        switch kind {
        case .artists: heading = "Top artists"; detail = "by listening time"
        case .tracks: heading = "Top tracks"; detail = "by listening time"
        default: heading = "Top albums"; detail = "by listening time"
        }
        let listTop = ReplayPlate.drawHeading(heading, detail: detail, in: bounds, y: 20)

        let items = Array(ranking.items.prefix(8))
        guard !items.isEmpty else {
            ReplayDraw.draw(ReplayDraw.attributed(ranking.emptyMessage, font: ReplayType.font(13.5, .regular),
                                                  color: ReplayPalette.secondary, alignment: .center),
                            in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }

        let rowH = rowHeight
        let maxMs = max(1, items[0].milliseconds)
        let trailingW: CGFloat = isAlbums ? Self.albumTrailingWidth(panelWidth: w) : min(108, max(78, w * 0.22))
        let rankW: CGFloat = 26
        let showThumb = isAlbums && w >= 360
        let thumbSize: CGFloat = showThumb ? min(32, max(22, rowH - 16)) : 0
        let thumbGap: CGFloat = showThumb ? 10 : 0
        let nameX = pad + rankW + thumbSize + thumbGap
        let nameW = max(60, w - nameX - trailingW - pad - 12)
        let ease = 1 - pow(1 - CGFloat(revealProgress), 3)
        let albumLineFont = ReplayType.font(10.5, .medium)
        let unknownLineFont = ReplayType.font(10, .regular)
        let albumLineH = ceil(albumLineFont.ascender - albumLineFont.descender + albumLineFont.leading)
        let unknownLineH = ceil(unknownLineFont.ascender - unknownLineFont.descender + unknownLineFont.leading)

        for (index, item) in items.enumerated() {
            let rowY = listTop + CGFloat(index) * rowH
            let isTop = index == 0
            let dividerY = rowY + rowH - 1

            let baseSize: CGFloat = rowH >= 54 ? 14 : (rowH >= 40 ? 13 : 12)
            let nameFont = ReplayType.font(baseSize, isTop ? .semibold : .medium)
            let lineH = ceil(nameFont.ascender - nameFont.descender + nameFont.leading)
            let barH: CGFloat = 3
            let nameBarGap: CGFloat = 6
            let nameAttrs = ReplayDraw.attributed(item.name, font: nameFont,
                                                  color: ReplayPalette.ink,
                                                  lineBreak: .byWordWrapping)
            let maxNameH = max(lineH, min(lineH * 2 + 2, rowH - 8 - nameBarGap - barH))
            let measuredName = nameAttrs.boundingRect(with: CGSize(width: nameW, height: maxNameH),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading])
            let usedNameH = min(maxNameH, max(lineH, ceil(measuredName.height)))
            let pairH = usedNameH + nameBarGap + barH
            let contentTop = rowY + max(2, floor((rowH - 1 - pairH) * 0.5))
            let barY = min(dividerY - 8, contentTop + usedNameH + nameBarGap)

            // Rank numeral.
            ReplayDraw.drawLine(String(format: "%02d", item.rank), font: ReplayType.digits(11.5, .medium),
                                color: isTop ? ReplayPalette.iris : ReplayPalette.tertiary,
                                in: CGRect(x: pad, y: contentTop + 1, width: rankW, height: 16), alignment: .left)

            if showThumb {
                let thumbRect = CGRect(
                    x: pad + rankW,
                    y: rowY + floor((rowH - 1 - thumbSize) * 0.5),
                    width: thumbSize,
                    height: thumbSize
                )
                let clip = NSBezierPath(roundedRect: thumbRect, xRadius: 5, yRadius: 5)
                if let image = albumImages[index] {
                    NSGraphicsContext.saveGraphicsState()
                    clip.addClip()
                    image.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    ReplayPalette.irisTint.setFill()
                    clip.fill()
                    let monogram = item.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
                    let monoFont = ReplayType.font(max(9, thumbSize * 0.36), .semibold)
                    let monoSize = ReplayDraw.textSize(monogram, font: monoFont, maxWidth: thumbSize)
                    ReplayDraw.drawLine(
                        monogram,
                        font: monoFont,
                        color: ReplayPalette.irisDeep,
                        in: CGRect(x: thumbRect.minX, y: thumbRect.midY - monoSize.height / 2, width: thumbSize, height: monoSize.height),
                        alignment: .center
                    )
                }
            }

            ReplayDraw.draw(nameAttrs, in: CGRect(x: nameX, y: contentTop, width: nameW, height: usedNameH + 2), truncates: true)

            // Share bar on a hairline track.
            let trackRect = CGRect(x: nameX, y: barY, width: nameW, height: barH)
            ReplayPalette.ruleSoft.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: barH / 2, yRadius: barH / 2).fill()
            let fraction = max(0, min(1, CGFloat(item.milliseconds) / CGFloat(maxMs))) * ease
            let fillW = max(item.milliseconds > 0 ? 3 : 0, nameW * fraction)
            if fillW > 0.5 {
                let fillRect = CGRect(x: nameX, y: barY, width: min(nameW, fillW), height: barH)
                let color = isTop ? ReplayPalette.irisDeep : ReplayPalette.iris.withAlphaComponent(0.72)
                color.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: barH / 2, yRadius: barH / 2).fill()
            }

            // Trailing duration and plays (or album context), right aligned.
            let trailingX = w - pad - trailingW
            let durationFont = ReplayType.digits(13, isTop ? .semibold : .medium)
            let durH = ceil(durationFont.ascender - durationFont.descender + durationFont.leading)
            let unknownLine = isAlbums ? item.unknownContextDisplayText : nil
            let stackUnknown = unknownLine != nil && rowH >= 48
            let albumLine = isAlbums ? item.albumContextDisplayText : nil
            var trailingBlockH: CGFloat
            if isAlbums {
                trailingBlockH = durH + 1 + albumLineH
                if stackUnknown { trailingBlockH += 1 + unknownLineH }
            } else {
                trailingBlockH = (ranking.showsPlays && item.playsText != nil) ? durH + 15 : durH
            }
            let trailingTop = rowY + max(3, floor((rowH - 1 - trailingBlockH) / 2))
            ReplayDraw.draw(ReplayDraw.attributed(item.durationText, font: durationFont,
                                                  color: ReplayPalette.ink, alignment: .right),
                            in: CGRect(x: trailingX, y: trailingTop, width: trailingW, height: durH + 2))
            if isAlbums, let albumLine {
                let albumY = trailingTop + durH + 1
                if stackUnknown, let unknownLine {
                    ReplayDraw.draw(ReplayDraw.attributed(albumLine, font: albumLineFont,
                                                          color: ReplayPalette.secondary, alignment: .right),
                                    in: CGRect(x: trailingX, y: albumY, width: trailingW, height: albumLineH + 2))
                    ReplayDraw.draw(ReplayDraw.attributed(unknownLine, font: unknownLineFont,
                                                          color: ReplayPalette.tertiary, alignment: .right),
                                    in: CGRect(x: trailingX, y: albumY + albumLineH + 1, width: trailingW, height: unknownLineH + 2))
                } else {
                    let text = Self.albumContextLine(for: item, stacked: false) ?? albumLine
                    let fitted = Self.fittedAlbumFont(text, maxWidth: trailingW, maximum: 10.5, weight: .medium)
                    let fittedH = ceil(fitted.ascender - fitted.descender + fitted.leading)
                    ReplayDraw.draw(ReplayDraw.attributed(text, font: fitted,
                                                          color: ReplayPalette.secondary, alignment: .right,
                                                          lineBreak: .byClipping),
                                    in: CGRect(x: trailingX, y: albumY, width: trailingW, height: fittedH + 2))
                }
            } else if ranking.showsPlays, let playsText = item.playsText {
                ReplayDraw.draw(ReplayDraw.attributed(playsText, font: ReplayType.font(11, .regular),
                                                      color: ReplayPalette.tertiary, alignment: .right),
                                in: CGRect(x: trailingX, y: trailingTop + durH + 1, width: trailingW, height: 15))
            }

            if index < items.count - 1 {
                ReplayDraw.rule(in: CGRect(x: pad, y: dividerY, width: w - pad * 2, height: 1), color: ReplayPalette.ruleSoft)
            }
        }

        if isAlbums {
            let footLines = [
                "Includes songs played from playlists or albums. Matched by title."
            ]
            let footWidth = max(60, w - pad * 2)
            let fitted = footLines.map { Self.fittedAlbumFont($0, maxWidth: footWidth, maximum: 10.5, weight: .regular) }
            let footH = ceil((fitted.map { $0.ascender - $0.descender + $0.leading }.max() ?? 12))
            let footY = h - ReplayPlate.padBottom - footH - 1
            for (lineIndex, line) in footLines.enumerated() {
                ReplayDraw.drawLine(line, font: fitted[lineIndex], color: ReplayPalette.tertiary,
                                    in: CGRect(x: pad, y: footY + CGFloat(lineIndex) * footH, width: footWidth, height: footH + 1),
                                    alignment: .left, lineBreak: .byClipping)
            }
        }
    }
}

// MARK: - Genre ledger panel

final class ReplayGenrePanel: ReplayPanelView {
    let genres: ReplayGenres

    init(genres: ReplayGenres) {
        self.genres = genres
        super.init(frame: .zero)
        let summary = genres.genres.map { "\($0.name), \(ReplayStoryFormat.percent($0.shareOfTagged))" }.joined(separator: "; ")
        let gapNote = (genres.coverage > 0 && genres.coverage < 0.995)
            ? " (\(ReplayStoryFormat.percent(1 - genres.coverage)) untagged)"
            : ""
        setAccessibilityLabel("Genre coverage \(ReplayStoryFormat.percent(genres.coverage))\(gapNote). \(summary)")
        toolTip = genres.genres.map { "\($0.name) — \(ReplayStoryFormat.duration(milliseconds: $0.milliseconds)) · \(ReplayStoryFormat.percent($0.shareOfTagged)) of tagged time" }.joined(separator: "\n") + (gapNote.isEmpty ? "" : "\nCoverage gap:\(gapNote)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad = ReplayPlate.padX
        guard !genres.genres.isEmpty, genres.taggedMilliseconds > 0 else {
            ReplayDraw.draw(ReplayDraw.attributed(genres.emptyMessage, font: ReplayType.font(13.5, .regular),
                                                  color: ReplayPalette.secondary, alignment: .center),
                            in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }
        let listTop = ReplayPlate.drawHeading("Genres by share", detail: "of tagged listening", in: bounds, y: 20)
        let ease = 1 - pow(1 - CGFloat(revealProgress), 3)
        let items = genres.genres
        let footerH: CGFloat = 26
        let available = max(60, h - listTop - ReplayPlate.padBottom - footerH)
        let rowH = min(74, available / CGFloat(items.count))
        let total = Double(genres.taggedMilliseconds)
        let labelW: CGFloat = 82

        for (index, item) in items.enumerated() {
            let rowY = listTop + CGFloat(index) * rowH
            let isTop = index == 0
            let color = ReplayPalette.genreColor(for: item.name)
            let swatch = CGRect(x: pad, y: rowY + 4, width: 9, height: 9)
            color.setFill()
            NSBezierPath(roundedRect: swatch, xRadius: 2, yRadius: 2).fill()
            let nameY = rowY + (isTop ? 0 : 1)
            ReplayDraw.drawLine(item.name, font: ReplayType.font(13.5, isTop ? .semibold : .medium),
                                color: ReplayPalette.ink,
                                in: CGRect(x: pad + 17, y: nameY, width: w - pad * 2 - 17 - labelW, height: 18))
            ReplayDraw.drawLine(ReplayStoryFormat.percent(item.shareOfTagged),
                                font: ReplayType.digits(13, isTop ? .semibold : .medium),
                                color: ReplayPalette.ink,
                                in: CGRect(x: w - pad - labelW, y: nameY, width: labelW, height: 18), alignment: .right)
            let barY = rowY + (rowH >= 34 ? 23 : 18)
            let barRect = CGRect(x: pad + 17, y: barY, width: max(20, w - pad * 2 - 17), height: 5)
            ReplayPalette.ruleSoft.setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 2.5, yRadius: 2.5).fill()
            let share = total > 0 ? min(1, max(0, Double(item.milliseconds) / total)) : 0
            let fillW = max(3, barRect.width * CGFloat(share) * ease)
            color.setFill()
            NSBezierPath(roundedRect: CGRect(x: barRect.minX, y: barY, width: fillW, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            if rowH >= 34, index < items.count - 1 {
                let ruleY = rowY + rowH - 6
                if ruleY > barY + 10 {
                    ReplayDraw.rule(in: CGRect(x: pad, y: ruleY, width: w - pad * 2, height: 1), color: ReplayPalette.ruleSoft)
                }
            }
        }

        // Coverage footnote: what the tagged shares cover and what is missing.
        let footY = h - ReplayPlate.padBottom - 14
        var foot = "Tagged \(ReplayStoryFormat.percent(genres.coverage)) of listening"
        if genres.coverage > 0 && genres.coverage < 0.995 {
            foot += ", \(ReplayStoryFormat.percent(1 - genres.coverage)) untagged"
        }
        foot += "."
        ReplayDraw.drawLine(foot, font: ReplayType.font(11.5, .regular), color: ReplayPalette.secondary,
                            in: CGRect(x: pad, y: footY, width: w - pad * 2, height: 16))
    }
}

// MARK: - Calendar heat panel

final class ReplayCalendarPanel: ReplayPanelView {
    let calendar: ReplayCalendarData?
    let streakDays: Int
    let emptyMessage: String

    init(calendar: ReplayCalendarData?, streakDays: Int, emptyMessage: String) {
        self.calendar = calendar
        self.streakDays = streakDays
        self.emptyMessage = emptyMessage
        super.init(frame: .zero)
        if let calendar {
            setAccessibilityLabel("Calendar of active listening from \(calendar.firstDay) to \(calendar.lastDay), longest streak \(streakDays) days")
            toolTip = "Active listening days from \(calendar.firstDay) to \(calendar.lastDay).\nLongest streak: \(streakDays) days."
        } else {
            setAccessibilityLabel(emptyMessage)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad = ReplayPlate.padX
        guard let calendar, let first = CivilDate.parseISO(calendar.firstDay),
              let last = CivilDate.parseISO(calendar.lastDay), last.dayNumber >= first.dayNumber,
              !calendar.days.isEmpty else {
            ReplayDraw.draw(ReplayDraw.attributed(emptyMessage, font: ReplayType.font(13.5, .regular),
                                                  color: ReplayPalette.secondary, alignment: .center),
                            in: CGRect(x: pad, y: h / 2 - 24, width: w - pad * 2, height: 48))
            return
        }

        let detail = "\(ReplayStoryFormat.shortRange(firstISO: calendar.firstDay, lastISO: calendar.lastDay))"
        let gridTop = ReplayPlate.drawHeading("Activity by day", detail: detail, in: bounds, y: 20)

        var months: [(year: Int, month: Int)] = []
        var cursor = (year: first.year, month: first.month)
        var guardCount = 0
        while (cursor.year < last.year || (cursor.year == last.year && cursor.month <= last.month)) && guardCount < 36 {
            months.append(cursor)
            guardCount += 1
            if cursor.month == 12 { cursor = (cursor.year + 1, 1) } else { cursor.month += 1 }
        }
        guard !months.isEmpty else { return }

        var dayValues: [Int: Int64] = [:]
        var maxValue: Int64 = 0
        for day in calendar.days {
            guard let date = CivilDate.parseISO(day.date) else { continue }
            dayValues[date.dayNumber] = max(dayValues[date.dayNumber] ?? 0, day.milliseconds)
            maxValue = max(maxValue, day.milliseconds)
        }
        let streakStart = calendar.streakStart.flatMap(CivilDate.parseISO)?.dayNumber
        let streakEnd = calendar.streakEnd.flatMap(CivilDate.parseISO)?.dayNumber

        let n = months.count
        let cols: Int
        if n == 1 { cols = 1 } else if n <= 4 { cols = 2 } else if n <= 6 { cols = 3 } else { cols = 4 }
        let rows = Int(ceil(Double(n) / Double(cols)))
        let legendH: CGFloat = 24
        let gridRect = CGRect(x: pad, y: gridTop, width: w - pad * 2, height: max(60, h - gridTop - ReplayPlate.padBottom - legendH))
        let monthW = gridRect.width / CGFloat(cols)
        let monthH = gridRect.height / CGFloat(rows)
        let ease = min(1, max(0, revealProgress))

        let weekdayFont = ReplayType.font(n == 1 ? 10 : 9, .medium)
        let labelFont = ReplayType.font(n == 1 ? 12.5 : 11, .semibold)
        let multiYear = first.year != last.year
        let weekdayLetters = ["M", "T", "W", "T", "F", "S", "S"]

        for (index, month) in months.enumerated() {
            let col = index % cols
            let row = index / cols
            let cellArea = CGRect(x: gridRect.minX + CGFloat(col) * monthW,
                                  y: gridRect.minY + CGFloat(row) * monthH,
                                  width: monthW, height: monthH)
            let insetX: CGFloat = n == 1 ? 8 : 6
            let insetY: CGFloat = n == 1 ? 6 : 4
            let area = cellArea.insetBy(dx: insetX, dy: insetY)
            let labelH: CGFloat = n == 1 ? 18 : 15
            let weekdayH: CGFloat = n == 1 ? 16 : 12
            let usableW = area.width
            let usableH = area.height - labelH - weekdayH
            let raw = min(usableW / 7, usableH / 6)
            let spacing = max(1.5, raw * 0.16)
            let cell = max(3, raw - spacing)
            let gridW = cell * 7 + spacing * 6
            let gridH = cell * 6 + spacing * 5
            let startX = area.midX - gridW / 2
            let startY = area.minY + labelH + weekdayH + max(0, (usableH - gridH) / 2)

            let label = ReplayStoryFormat.monthShortName(month.month) + (multiYear ? " \(month.year)" : "")
            ReplayDraw.drawLine(label, font: labelFont, color: ReplayPalette.ink,
                                in: CGRect(x: area.minX, y: area.minY, width: area.width, height: labelH),
                                alignment: .left, lineBreak: .byClipping)

            for weekday in 0..<7 {
                let cx = startX + (cell + spacing) * CGFloat(weekday) + cell / 2
                ReplayDraw.drawLine(weekdayLetters[weekday], font: weekdayFont, color: ReplayPalette.tertiary,
                                    in: CGRect(x: cx - cell / 2 - 3, y: area.minY + labelH, width: cell + 6, height: weekdayH),
                                    alignment: .center, lineBreak: .byClipping)
            }

            let monthFirst = CivilDate(year: month.year, month: month.month, day: 1)
            let nextMonth = month.month == 12
                ? CivilDate(year: month.year + 1, month: 1, day: 1)
                : CivilDate(year: month.year, month: month.month + 1, day: 1)
            let dayCount = nextMonth.dayNumber - monthFirst.dayNumber
            let offset = ReplayStoryBuilder.mondayFirstWeekday(monthFirst)
            let radius = min(cell * 0.24, 5)
            let numberFont = ReplayType.digits(max(9, min(12.5, cell * 0.38)), .medium)

            for day in 1...dayCount {
                let slot = offset + day - 1
                let c = slot % 7
                let r = slot / 7
                let dayNumber = monthFirst.dayNumber + day - 1
                let x = startX + CGFloat(c) * (cell + spacing)
                let y = startY + CGFloat(r) * (cell + spacing)
                let rect = CGRect(x: x, y: y, width: cell, height: cell)
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                let value = dayValues[dayNumber] ?? 0
                let color: NSColor
                var darkStep = false
                if value > 0, maxValue > 0 {
                    let intensity = pow(CGFloat(value) / CGFloat(maxValue), 0.65) * ease
                    let ramp = ReplayPalette.heatRamp
                    let scaled = min(0.999, max(0, intensity)) * CGFloat(ramp.count - 1)
                    let lo = Int(scaled)
                    let hi = min(ramp.count - 1, lo + 1)
                    color = ramp[lo].mixed(with: ramp[hi], fraction: scaled - CGFloat(lo))
                    darkStep = intensity > 0.62
                } else {
                    color = ReplayPalette.emptyCell
                }
                color.setFill()
                path.fill()

                if let streakStart, let streakEnd, dayNumber >= streakStart, dayNumber <= streakEnd {
                    let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: max(1, radius - 0.75), yRadius: max(1, radius - 0.75))
                    ReplayPalette.irisDeep.withAlphaComponent(0.9 * ease).setStroke()
                    ring.lineWidth = max(1.1, min(1.8, cell * 0.08))
                    ring.stroke()
                }

                if cell >= 19 {
                    let textColor: NSColor
                    if value > 0 {
                        textColor = darkStep ? ReplayPalette.onStrongFill : ReplayPalette.irisDeep
                    } else {
                        textColor = ReplayPalette.tertiary.withAlphaComponent(0.7)
                    }
                    ReplayDraw.drawLine("\(day)", font: numberFont, color: textColor.withAlphaComponent(min(1, 0.55 + ease * 0.45)),
                                        in: rect, alignment: .center, lineBreak: .byClipping)
                }
            }
        }

        // Legend along the bottom edge of the plate.
        let legendY = h - ReplayPlate.padBottom - 12
        let legendFont = ReplayType.font(11, .regular)
        var lx = pad
        let renderedMonthDays = months.reduce(0) { sum, m in
            let mf = CivilDate(year: m.year, month: m.month, day: 1)
            let nm = m.month == 12 ? CivilDate(year: m.year + 1, month: 1, day: 1) : CivilDate(year: m.year, month: m.month + 1, day: 1)
            return sum + (nm.dayNumber - mf.dayNumber)
        }
        let hasGapDays = max(renderedMonthDays, last.dayNumber - first.dayNumber + 1) > dayValues.values.filter({ $0 > 0 }).count
        if hasGapDays {
            ReplayPalette.emptyCell.setFill()
            NSBezierPath(roundedRect: CGRect(x: lx, y: legendY + 3, width: 9, height: 9), xRadius: 2, yRadius: 2).fill()
            lx += 13
            let noDataW = ceil(ReplayDraw.textSize("No data", font: legendFont, maxWidth: 70).width) + 2
            ReplayDraw.drawLine("No data", font: legendFont, color: ReplayPalette.secondary,
                                in: CGRect(x: lx, y: legendY, width: noDataW, height: 15))
            lx += noDataW + 14
        }
        let lessW = ceil(ReplayDraw.textSize("Less", font: legendFont, maxWidth: 60).width) + 2
        ReplayDraw.drawLine("Less", font: legendFont, color: ReplayPalette.secondary,
                            in: CGRect(x: lx, y: legendY, width: lessW, height: 15))
        lx += lessW + 8
        let swatches: [NSColor] = [ReplayPalette.emptyCell] + ReplayPalette.heatRamp
        for swatch in swatches {
            swatch.setFill()
            NSBezierPath(roundedRect: CGRect(x: lx, y: legendY + 3, width: 9, height: 9), xRadius: 2, yRadius: 2).fill()
            lx += 12
        }
        let moreW = ceil(ReplayDraw.textSize("More", font: legendFont, maxWidth: 60).width) + 2
        ReplayDraw.drawLine("More", font: legendFont, color: ReplayPalette.secondary,
                            in: CGRect(x: lx, y: legendY, width: moreW, height: 15))
        if streakStart != nil, streakEnd != nil {
            let label = "Streak"
            let labelW = ceil(ReplayDraw.textSize(label, font: legendFont, maxWidth: 70).width) + 2
            let rx = w - pad - labelW
            if rx > lx + moreW + 10 {
                ReplayDraw.drawLine(label, font: legendFont, color: ReplayPalette.secondary,
                                    in: CGRect(x: rx, y: legendY, width: labelW, height: 15), alignment: .right)
                let ring = NSBezierPath(roundedRect: CGRect(x: rx - 15, y: legendY + 2.5, width: 10, height: 10), xRadius: 3, yRadius: 3)
                ReplayPalette.irisDeep.setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
            }
        }
    }
}

// MARK: - Insights ledger panel

final class ReplayInsightsPanel: ReplayPanelView {
    let body: ReplayInsightsBody

    init(body: ReplayInsightsBody) {
        self.body = body
        super.init(frame: .zero)
        let summary = ([body.top] + body.others).map { "\($0.title): \($0.detail)" }.joined(separator: " ")
        setAccessibilityLabel("Insights. \(summary)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawPanelContent() {
        let w = bounds.width, h = bounds.height
        let pad = ReplayPlate.padX
        let countText = "\(body.totalCount) \(body.totalCount == 1 ? "insight" : "insights")"
        let listTop = ReplayPlate.drawHeading("Insights in this period", detail: countText, in: bounds, y: 20)

        let items = [body.top] + body.others
        guard !items.isEmpty else { return }

        let available = max(60, h - listTop - ReplayPlate.padBottom)
        let rowH = min(168, available / CGFloat(items.count))
        for (index, insight) in items.enumerated() {
            let rowY = listTop + CGFloat(index) * rowH
            let number = String(format: "%02d", index + 1)
            let isLead = index == 0
            ReplayDraw.drawLine(number, font: ReplayType.digits(12, .semibold), color: isLead ? ReplayPalette.irisDeep : ReplayPalette.iris,
                                in: CGRect(x: pad, y: rowY + 2, width: 26, height: 16))
            let textX = pad + 28
            let textW = max(60, w - pad - textX)
            let titleFont = ReplayType.font(15.5, .semibold)
            let titleH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
            let titleAttr = ReplayDraw.attributed(insight.title, font: titleFont, color: ReplayPalette.ink, lineBreak: .byWordWrapping)
            let titleMeasured = min(titleH * 2 + 2, ceil(titleAttr.boundingRect(with: CGSize(width: textW, height: .greatestFiniteMagnitude),
                                                                                 options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
            ReplayDraw.draw(titleAttr, in: CGRect(x: textX, y: rowY, width: textW, height: titleMeasured + 2), truncates: true)
            let y = rowY + titleMeasured + 6
            let detailFont = ReplayType.font(12.5, .regular)
            let detailAttr = ReplayDraw.attributed(insight.detail, font: detailFont, color: ReplayPalette.secondary,
                                                   lineSpacing: 1.5, lineBreak: .byWordWrapping)
            let maxDetailLines = rowH >= 120 ? 3 : 2
            let detailCap = ceil(ReplayDraw.lineHeight(detailFont) * CGFloat(maxDetailLines) + 3)
            let detailMeasured = min(detailCap, ceil(detailAttr.boundingRect(with: CGSize(width: textW, height: .greatestFiniteMagnitude),
                                                                              options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
            if rowY + titleMeasured + 6 + detailMeasured <= rowY + rowH - 8 {
                ReplayDraw.draw(detailAttr, in: CGRect(x: textX, y: y, width: textW, height: detailMeasured + 2), truncates: true)
            }
            if index < items.count - 1 {
                ReplayDraw.rule(in: CGRect(x: pad, y: rowY + rowH - 6, width: w - pad * 2, height: 1), color: ReplayPalette.ruleSoft)
            }
        }
    }
}

// MARK: - Recap ledger panel

final class ReplayRecapPanel: ReplayPanelView {
    let tiles: [ReplayRecapTile]

    init(tiles: [ReplayRecapTile]) {
        self.tiles = tiles
        super.init(frame: .zero)
        setAccessibilityLabel("Period recap. " + tiles.map { "\($0.label): \($0.value), \($0.detail)" }.joined(separator: "; "))
        toolTip = tiles.map { "\($0.label): \($0.value) (\($0.detail))" }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawPanelContent() {
        guard !tiles.isEmpty else { return }
        let w = bounds.width, h = bounds.height
        let pad = ReplayPlate.padX
        let listTop = ReplayPlate.drawHeading("Summary", detail: "\(tiles.count) figures", in: bounds, y: 20)
        let available = max(60, h - listTop - ReplayPlate.padBottom)
        let rowH = available / CGFloat(tiles.count)
        let isNumeric: (ReplayRecapTile) -> Bool = { $0.label == "Listening time" || $0.label == "Longest streak" }
        let ease = min(1, max(0, revealProgress))

        for (index, tile) in tiles.enumerated() {
            let rowY = listTop + CGFloat(index) * rowH
            let labelFont = ReplayType.font(12, .regular)
            ReplayDraw.drawLine(tile.label, font: labelFont, color: ReplayPalette.secondary,
                                in: CGRect(x: pad, y: rowY + 2, width: w * 0.5, height: 16))
            let detailFont = ReplayType.font(11.5, .regular)
            ReplayDraw.drawLine(tile.detail, font: detailFont, color: ReplayPalette.tertiary,
                                in: CGRect(x: w * 0.42, y: rowY + 2, width: w - pad - w * 0.42, height: 16), alignment: .right)
            let valueTop = rowY + 20
            let valueH = max(16, rowH - 30)
            let valueW = w - pad * 2
            let maxFont: CGFloat = min(24, max(16, valueH))
            let valueFont = fittedValueFont(tile.value, numeric: isNumeric(tile), width: valueW, height: valueH, maximum: maxFont)
            let lineH = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
            let attrs = ReplayDraw.attributed(tile.value, font: valueFont, color: ReplayPalette.ink.withAlphaComponent(0.35 + 0.65 * ease),
                                              lineBreak: .byWordWrapping)
            let measured = attrs.boundingRect(with: CGSize(width: valueW, height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading])
            let shownH = min(valueH, max(lineH, ceil(measured.height) + 2))
            ReplayDraw.draw(attrs, in: CGRect(x: pad, y: valueTop, width: valueW, height: shownH), truncates: true)
            if index < tiles.count - 1 {
                ReplayDraw.rule(in: CGRect(x: pad, y: rowY + rowH - 5, width: w - pad * 2, height: 1), color: ReplayPalette.ruleSoft)
            }
        }
    }

    private func fittedValueFont(_ text: String, numeric: Bool, width: CGFloat, height: CGFloat, maximum: CGFloat) -> NSFont {
        let maxLines = height >= 48 ? 2 : 1
        var size = maximum
        while size > 12 {
            let font = numeric ? ReplayType.digits(size, .semibold) : ReplayType.font(size, .semibold)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let rect = attr.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            let lineH = ceil(font.ascender - font.descender + font.leading)
            if rect.height <= height + 1, rect.height <= lineH * CGFloat(maxLines) + 3 {
                return font
            }
            size -= 0.5
        }
        return numeric ? ReplayType.digits(12, .semibold) : ReplayType.font(12, .semibold)
    }
}
