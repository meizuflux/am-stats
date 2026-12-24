import AppKit
import QuartzCore

// MARK: - Fact row

final class ReplayFactView: FlippedView {
    enum Style { case stacked, inline }

    let fact: ReplayFact
    let style: Style

    init(fact: ReplayFact, style: Style) {
        self.fact = fact
        self.style = style
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(fact.label): \(fact.value)")
        setAccessibilityValue(fact.value)
        toolTip = "\(fact.label): \(fact.value)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .stacked:
            let labelFont = ReplayType.font(10.5, .medium)
            let labelH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            ReplayDraw.drawLine(fact.label.uppercased(), font: labelFont, color: ReplayPalette.muted,
                                in: CGRect(x: 0, y: 0, width: bounds.width, height: labelH + 2),
                                alignment: .left, lineBreak: .byTruncatingTail, tracking: 0.9)
            let valueFont = ReplayType.font(13.5, .semibold)
            let valueTop = labelH + 3
            let attr = ReplayDraw.attributed(fact.value, font: valueFont, color: ReplayPalette.ice,
                                             lineBreak: .byTruncatingTail)
            ReplayDraw.draw(attr, in: CGRect(x: 0, y: valueTop, width: bounds.width, height: max(18, bounds.height - valueTop + 2)), truncates: true)
        case .inline:
            let labelFont = ReplayType.font(11.5, .regular)
            let valueFont = ReplayType.font(12.5, .semibold)
            let lineH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            let rowH = max(lineH, ceil(valueFont.ascender - valueFont.descender + valueFont.leading))
            let y = (bounds.height - rowH) / 2
            let valueW = min(bounds.width * 0.58, max(70, ceil(ReplayDraw.textSize(fact.value, font: valueFont, maxWidth: bounds.width).width) + 4))
            let labelW = max(40, bounds.width - valueW - 12)
            ReplayDraw.drawLine(fact.label, font: labelFont, color: ReplayPalette.lavender,
                                in: CGRect(x: 0, y: y, width: labelW, height: rowH), alignment: .left)
            ReplayDraw.drawLine(fact.value, font: valueFont, color: ReplayPalette.ice,
                                in: CGRect(x: bounds.width - valueW, y: y, width: valueW, height: rowH), alignment: .right)
        }
    }

    static func measuredHeight(fact: ReplayFact, width: CGFloat, style: Style) -> CGFloat {
        switch style {
        case .stacked:
            let labelFont = ReplayType.font(10.5, .medium)
            let labelH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            let valueFont = ReplayType.font(13.5, .semibold)
            let valueH = ReplayTextView.measuredHeight(fact.value, font: valueFont, width: width, maxLines: 1)
            return labelH + 3 + max(18, valueH) + 4
        case .inline:
            return 25
        }
    }
}

// MARK: - Evidence block

final class ReplayEvidenceView: FlippedView {
    let evidence: String

    init(evidence: String) {
        self.evidence = evidence
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Evidence: \(evidence)")
        setAccessibilityValue(evidence)
        toolTip = "Evidence: \(evidence)"
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let labelFont = ReplayType.font(9.5, .semibold)
    private static let textFont = ReplayType.font(12.5, .regular)

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = ReplayDraw.rounded(rect, radius: 14)
        NSColor.white.withAlphaComponent(0.055).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.08).setStroke()
        path.lineWidth = 1
        path.stroke()
        let accent = ReplayDraw.rounded(CGRect(x: 12, y: 14, width: 3, height: max(12, bounds.height - 28)), radius: 1.5)
        ReplayPalette.apricot.withAlphaComponent(0.9).setFill()
        accent.fill()

        let labelH = ceil(Self.labelFont.ascender - Self.labelFont.descender + Self.labelFont.leading)
        let textX: CGFloat = 26
        let textW = bounds.width - textX - 14
        ReplayDraw.drawLine("RECORDED EVIDENCE", font: Self.labelFont, color: ReplayPalette.apricot,
                            in: CGRect(x: textX, y: 11, width: textW, height: labelH + 1),
                            alignment: .left, lineBreak: .byTruncatingTail, tracking: 1.2)
        let attr = ReplayDraw.attributed(evidence, font: Self.textFont, color: ReplayPalette.lavender,
                                         lineSpacing: 2.5, lineBreak: .byWordWrapping)
        ReplayDraw.draw(attr, in: CGRect(x: textX, y: 11 + labelH + 5, width: textW, height: bounds.height - labelH - 26), truncates: true)
    }

    static func measuredHeight(evidence: String, width: CGFloat) -> CGFloat {
        let labelH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
        let textW = width - 40
        let textH = ReplayTextView.measuredHeight(evidence, font: textFont, width: textW, maxLines: 4, lineSpacing: 2.5)
        return 11 + labelH + 5 + min(textH, 4 * lineHeight(textFont) + 12) + 14
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }
}

// MARK: - Comparison pill (Insights chapter)

private final class ReplayComparisonPill: FlippedView {
    let text: String

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Comparison: \(text)")
        setAccessibilityValue(text)
        toolTip = text
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = ReplayDraw.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), radius: bounds.height * 0.5)
        ReplayPalette.violetBright.withAlphaComponent(0.18).setFill()
        path.fill()
        ReplayPalette.violetBright.withAlphaComponent(0.32).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        ReplayDraw.drawLine(text, font: ReplayType.font(11.5, .semibold), color: ReplayPalette.apricot,
                            in: bounds.insetBy(dx: 12, dy: 0), alignment: .center, lineBreak: .byTruncatingTail)
    }

    func measuredSize(maxWidth: CGFloat) -> NSSize {
        let w = ceil(ReplayDraw.textSize(text, font: ReplayType.font(11.5, .semibold), maxWidth: maxWidth - 24).width) + 26
        return NSSize(width: min(maxWidth, w), height: 24)
    }
}

// MARK: - Header

final class ReplayHeaderView: FlippedView {
    let index: ReplayPeriodIndex
    var onSelectPeriod: ((String) -> Void)?

    private let brandLabel = ReplayTextView("LISTENING REPLAY", font: ReplayType.font(10.5, .semibold),
                                            color: ReplayPalette.apricot, maxLines: 1, tracking: 1.9)
    private let titleLabel: ReplayTextView
    private let metaLabel: ReplayTextView
    private let yearPrefix = ReplayTextView("YEAR", font: ReplayType.font(9.5, .semibold),
                                            color: ReplayPalette.lavender, maxLines: 1, tracking: 1.1)
    private let monthPrefix = ReplayTextView("MONTH", font: ReplayType.font(9.5, .semibold),
                                             color: ReplayPalette.lavender, maxLines: 1, tracking: 1.1)
    private let monthEmptyLabel = ReplayTextView("No monthly detail", font: ReplayType.font(10.5, .medium),
                                                  color: ReplayPalette.muted, maxLines: 1, alignment: .right)
    private var yearButtons: [ReplayChipButton] = []
    private var monthButtons: [ReplayChipButton] = []
    private var isPartialPeriod = false

    static func stacksMonthRow(width: CGFloat, monthCount: Int) -> Bool {
        guard monthCount > 0 else { return false }
        let leftW = min(320, max(200, width * 0.32))
        let avail = width - (leftW + 22 + 52)
        let needed = CGFloat(monthCount) * 32 + CGFloat(max(0, monthCount - 1)) * 4
        return avail < needed
    }

    static func requiredHeight(width: CGFloat, monthCount: Int) -> CGFloat {
        stacksMonthRow(width: width, monthCount: monthCount) ? 108 : 82
    }

    init(index: ReplayPeriodIndex, initialTitle: String) {
        self.index = index
        titleLabel = ReplayTextView(initialTitle, font: ReplayType.font(26, .heavy), color: ReplayPalette.ice,
                                    maxLines: 1, tracking: -0.3)
        metaLabel = ReplayTextView("", font: ReplayType.font(11.5, .medium), color: ReplayPalette.lavender, maxLines: 1)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        for view in [brandLabel, titleLabel, metaLabel, yearPrefix, monthPrefix, monthEmptyLabel] as [NSView] {
            addSubview(view)
        }
        monthEmptyLabel.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var displayedTitle: String { titleLabel.text }
    var displayedMeta: String { metaLabel.text }

    func update(story: ReplayStory, selectedYear: Int) {
        isPartialPeriod = story.period.partial
        titleLabel.text = ReplayStoryFormat.periodLabel(for: story.period.key)
        titleLabel.setAccessibilityLabel(titleLabel.text)
        metaLabel.text = "\(story.spanText)  ·  \(story.statusText)"
        metaLabel.setAccessibilityLabel("\(metaLabel.text). Private local archive.")
        metaLabel.toolTip = "\(metaLabel.text)\nLocal Replay archive · stays on this Mac"

        for button in yearButtons { button.removeFromSuperview() }
        for button in monthButtons { button.removeFromSuperview() }
        yearButtons = []
        monthButtons = []

        for option in index.years {
            let key = index.resolvedKey(forYear: option.year) ?? ""
            let button = ReplayChipButton(title: "\(option.year)", key: key, style: .year)
            button.target = self
            button.action = #selector(chipClicked(_:))
            button.selected = key == story.period.key
            button.activeYear = !button.selected && index.year(for: story.period.key) == option.year
            button.setAccessibilitySelected(button.selected)
            addSubview(button)
            yearButtons.append(button)
        }
        let option = index.option(forYear: selectedYear)
        for month in option?.months ?? [] {
            let button = ReplayChipButton(title: month.shortName, key: month.key, style: .month)
            button.target = self
            button.action = #selector(chipClicked(_:))
            button.selected = month.key == story.period.key
            button.setAccessibilityLabel("\(month.fullName), \(selectedYear)")
            button.toolTip = "\(month.fullName) \(selectedYear)"
            button.setAccessibilitySelected(button.selected)
            addSubview(button)
            monthButtons.append(button)
        }
        let hasMonths = !monthButtons.isEmpty
        monthPrefix.isHidden = !hasMonths
        monthEmptyLabel.isHidden = hasMonths
        monthPrefix.setAccessibilityLabel("Month")
        yearPrefix.setAccessibilityLabel("Year")
        needsLayout = true
    }

    @objc private func chipClicked(_ sender: ReplayChipButton) {
        guard !sender.periodKey.isEmpty else { return }
        onSelectPeriod?(sender.periodKey)
    }

    func chip(for key: String) -> ReplayChipButton? {
        yearButtons.first { $0.periodKey == key } ?? monthButtons.first { $0.periodKey == key }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        guard w > 10 else { return }
        let stacked = Self.stacksMonthRow(width: w, monthCount: monthButtons.count)
        let leftW = min(320, max(200, w * (stacked ? 0.44 : 0.32)))
        brandLabel.frame = CGRect(x: 23, y: 2, width: leftW - 23, height: 15)
        titleLabel.frame = CGRect(x: 0, y: 19, width: leftW, height: 34)
        let metaX: CGFloat = isPartialPeriod ? 12 : 0
        let metaW = stacked ? max(80, w - metaX - 12) : max(80, leftW + 12 - metaX)
        metaLabel.frame = CGRect(x: metaX, y: 55, width: metaW, height: 16)

        let prefixW: CGFloat = stacked ? 46 : 52
        let spacing: CGFloat = stacked ? 4 : 5
        let chipH: CGFloat = 25
        let row1Y: CGFloat = 5
        let row2Y: CGFloat = stacked ? 79 : 37
        let chipsLeft = leftW + (stacked ? 12 : 22)

        func layoutRow(_ buttons: [ReplayChipButton], y: CGFloat, minX: CGFloat, fullWidth: Bool) -> CGFloat {
            guard !buttons.isEmpty else { return 0 }
            let avail = max(40, w - minX)
            let count = CGFloat(buttons.count)
            let raw = floor((avail - spacing * (count - 1)) / count)
            let chipW = max(24, min(fullWidth ? 56 : 60, raw))
            let totalW = chipW * count + spacing * (count - 1)
            let startX = fullWidth ? minX + max(0, (avail - totalW) * 0.5) : w - totalW
            for (i, button) in buttons.enumerated() {
                button.frame = CGRect(x: startX + CGFloat(i) * (chipW + spacing), y: y, width: chipW, height: chipH)
                button.chipFont = ReplayType.font(chipW < 36 ? 10 : 11.5, .semibold)
            }
            return startX
        }

        let yearStart = layoutRow(yearButtons, y: row1Y, minX: chipsLeft + prefixW, fullWidth: false)
        yearPrefix.frame = CGRect(x: max(0, yearStart - prefixW), y: row1Y + 6, width: prefixW - 4, height: 13)
        if !monthButtons.isEmpty {
            let monthMinX = stacked ? prefixW : chipsLeft + prefixW
            let monthStart = layoutRow(monthButtons, y: row2Y, minX: monthMinX, fullWidth: stacked)
            monthPrefix.frame = CGRect(x: max(0, monthStart - prefixW), y: row2Y + 6, width: prefixW - 4, height: 13)
        } else {
            monthEmptyLabel.frame = CGRect(x: w - 140, y: 42, width: 140, height: 15)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Brand mark: small violet tile with a waveform glyph.
        let rect = CGRect(x: 0, y: 1, width: 17, height: 17)
        let path = ReplayDraw.rounded(rect, radius: 5.5)
        if let gradient = NSGradient(colors: [ReplayPalette.violetBright, ReplayPalette.violet]) {
            gradient.draw(in: path, angle: -70)
        }
        let heights: [CGFloat] = [5, 9, 6.5]
        for (i, height) in heights.enumerated() {
            let bar = ReplayDraw.rounded(CGRect(x: 4.3 + CGFloat(i) * 3.1, y: rect.midY - height / 2, width: 1.8, height: height), radius: 0.9)
            NSColor.white.withAlphaComponent(0.95).setFill()
            bar.fill()
        }
        if isPartialPeriod {
            let dotRect = CGRect(x: 0, y: metaLabel.frame.midY - 3, width: 6, height: 6)
            ReplayPalette.apricot.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}

// MARK: - Footer

final class ReplayFooterView: FlippedView {
    let progress = ReplayProgressView()
    private let captionLabel = ReplayTextView("", font: ReplayType.font(12, .medium), color: ReplayPalette.lavender, maxLines: 1)
    private let hintLabel = ReplayTextView("← → chapters · ↑ ↓ period", font: ReplayType.font(11, .medium), color: ReplayPalette.muted, maxLines: 1)
    let backButton = ReplayActionButton(glyph: .chevronLeft, look: .circle, label: "Previous chapter")
    let nextButton = ReplayActionButton(glyph: .chevronRight, look: .filled, label: "Next chapter")
    let restartButton = ReplayActionButton(glyph: .restart, look: .plain, label: "Restart story")

    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onRestart: (() -> Void)?
    var onSelectChapter: ((Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        for view in [progress, captionLabel, hintLabel, backButton, nextButton, restartButton] as [NSView] {
            addSubview(view)
        }
        progress.onSelect = { [weak self] index in self?.onSelectChapter?(index) }
        backButton.target = self
        backButton.action = #selector(backTapped)
        nextButton.target = self
        nextButton.action = #selector(nextTapped)
        restartButton.target = self
        restartButton.action = #selector(restartTapped)
        hintLabel.setAccessibilityLabel("Use left and right arrow keys to move between chapters, up and down arrows to change period")
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func backTapped() { onPrevious?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func restartTapped() { onRestart?() }

    func update(current: Int, total: Int, chapterName: String, chapterNames: [String] = [], canPrevious: Bool, canNext: Bool) {
        progress.count = total
        progress.current = current
        progress.chapterNames = chapterNames
        progress.setAccessibilityLabel("Story progress, chapter \(current + 1) of \(total), \(chapterName)")
        captionLabel.text = "Chapter \(String(format: "%02d", current + 1)) of \(String(format: "%02d", total))  ·  \(chapterName)"
        captionLabel.setAccessibilityLabel(captionLabel.text)
        captionLabel.toolTip = captionLabel.text
        backButton.isEnabled = canPrevious
        nextButton.isEnabled = canNext
        backButton.needsDisplay = true
        nextButton.needsDisplay = true
        setAccessibilityLabel("Story controls. \(captionLabel.text)")
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 10 else { return }
        let narrow = w < 700
        let buttonH: CGFloat = narrow ? 38 : 42
        let buttonY = max(6, (h - buttonH) / 2 + 3)
        let restartW: CGFloat = narrow ? 114 : 126
        let nextW: CGFloat = narrow ? 124 : 136
        let backW: CGFloat = narrow ? 38 : 42
        let gap: CGFloat = narrow ? 8 : 10
        let rightPad: CGFloat = 0
        let restartX = w - rightPad - restartW
        let nextX = restartX - gap - nextW
        let backX = nextX - gap - backW
        restartButton.frame = CGRect(x: restartX, y: buttonY, width: restartW, height: buttonH)
        nextButton.frame = CGRect(x: nextX, y: buttonY, width: nextW, height: buttonH)
        backButton.frame = CGRect(x: backX, y: buttonY, width: backW, height: buttonH)

        let progressW = max(140, min(520, backX - 24))
        progress.frame = CGRect(x: 0, y: 8, width: progressW, height: 12)
        let top = max(6, buttonY - 4)
        captionLabel.frame = CGRect(x: 0, y: top + 16, width: progressW, height: 18)
        let captionWidth = min(progressW - 4, ceil(ReplayDraw.textSize(captionLabel.text, font: captionLabel.font, maxWidth: progressW).width) + 4)
        let hintW = ceil(ReplayDraw.textSize(hintLabel.text, font: hintLabel.font, maxWidth: 200).width) + 4
        let hintX = min(progressW - hintW, captionWidth + 16)
        hintLabel.frame = CGRect(x: max(0, hintX), y: top + 17, width: hintW, height: 16)
        hintLabel.isHidden = hintX < captionWidth + 10
    }
}

// MARK: - Chapter view

final class ReplayChapterView: FlippedView {
    let chapter: ReplayChapter
    let story: ReplayStory
    let index: Int
    let total: Int
    private(set) var revealProgress: Double = 0

    private let eyebrowView: ReplayTextView
    private let titleView: ReplayTextView
    private var ledeView: ReplayTextView?
    private var spotlightLabelView: ReplayTextView?
    private var spotlightNameView: ReplayTextView?
    private var metricView: ReplayMetricView?
    private var factViews: [ReplayFactView] = []
    private var detailView: ReplayTextView?
    private var comparisonPill: ReplayComparisonPill?
    private var evidenceView: ReplayEvidenceView?
    private var artworkView: ReplayArtworkView?
    private var rankPanel: ReplayRankPanel?
    private var genrePanel: ReplayGenrePanel?
    private var calendarPanel: ReplayCalendarPanel?
    private var insightsPanel: ReplayInsightsPanel?
    private var recapPanel: ReplayRecapPanel?
    private var rightView: NSView?

    private var revealTimer: Timer?
    private var revealStartedAt: CFTimeInterval = 0
    private let revealDuration: CFTimeInterval = 0.95

    init(chapter: ReplayChapter, story: ReplayStory, index: Int, total: Int) {
        self.chapter = chapter
        self.story = story
        self.index = index
        self.total = total
        let number = String(format: "%02d", index + 1)
        eyebrowView = ReplayTextView("\(number)  ·  \(chapter.kicker.uppercased())",
                                     font: ReplayType.font(10.5, .semibold), color: ReplayPalette.apricot,
                                     maxLines: 1, tracking: 1.7)
        titleView = ReplayTextView(chapter.title, font: ReplayType.font(40, .heavy), color: ReplayPalette.ice,
                                   maxLines: 2, tracking: -0.4)
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Chapter \(index + 1) of \(total): \(chapter.title). \(chapter.lede)")
        addSubview(eyebrowView)
        addSubview(titleView)
        buildBody()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { cancelReveal() }
    }

    private func buildBody() {
        switch chapter.body {
        case .overview(let overview):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(13.5, .regular), color: ReplayPalette.lavender,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let metric = ReplayMetricView(metric: overview.metric, valueSize: 44)
            addSubview(metric); metricView = metric
            factViews = overview.facts.map { ReplayFactView(fact: $0, style: .stacked) }
            for view in factViews { addSubview(view) }
            let month = ReplayStoryFormat.parseKey(story.period.key)?.month
            let centerTitle = month.map { ReplayStoryFormat.monthShortName($0) } ?? story.period.key
            let art = ReplayArtworkView(mode: .orbit(centerTitle: centerTitle, dailyValues: overview.dailyValues,
                                                     plays: overview.plays, activeDays: overview.activeDays,
                                                     artistCount: overview.artistCount, songCount: overview.songCount,
                                                     albumCount: overview.albumCount))
            addSubview(art); artworkView = art; rightView = art
            setAccessibilityLabel("Chapter \(index + 1) of \(total): \(chapter.title). \(MetricSpeech.text(overview.metric)).")
        case .rhythm(let rhythm):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(13.5, .regular), color: ReplayPalette.lavender,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            if let metric = rhythm.metric {
                let view = ReplayMetricView(metric: metric, valueSize: 44)
                addSubview(view); metricView = view
            }
            factViews = rhythm.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let art = ReplayArtworkView(mode: .pulse(buckets: rhythm.buckets))
            addSubview(art); artworkView = art; rightView = art
        case .artists(let ranking), .tracks(let ranking), .albums(let ranking):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(13.5, .regular), color: ReplayPalette.lavender,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let label = ReplayTextView(ranking.spotlightLabel.uppercased(), font: ReplayType.font(10.5, .semibold),
                                       color: ReplayPalette.apricot, maxLines: 1, tracking: 1.5)
            addSubview(label); spotlightLabelView = label
            let name = ReplayTextView(ranking.spotlightName, font: ReplayType.font(32, .heavy), color: ReplayPalette.ice,
                                      maxLines: 2)
            addSubview(name); spotlightNameView = name
            if let metric = ranking.metric {
                let view = ReplayMetricView(metric: metric, valueSize: 42)
                addSubview(view); metricView = view
            }
            factViews = ranking.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let panel = ReplayRankPanel(ranking: ranking, kind: chapter.kind)
            addSubview(panel); rankPanel = panel; rightView = panel
        case .genres(let genres):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(13.5, .regular), color: ReplayPalette.lavender,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let label = ReplayTextView(genres.spotlightLabel.uppercased(), font: ReplayType.font(10.5, .semibold),
                                       color: ReplayPalette.apricot, maxLines: 1, tracking: 1.5)
            addSubview(label); spotlightLabelView = label
            let name = ReplayTextView(genres.spotlightName, font: ReplayType.font(32, .heavy), color: ReplayPalette.ice,
                                      maxLines: 2)
            addSubview(name); spotlightNameView = name
            if let metric = genres.metric {
                let view = ReplayMetricView(metric: metric, valueSize: 42)
                addSubview(view); metricView = view
            }
            factViews = genres.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let panel = ReplayGenrePanel(genres: genres)
            addSubview(panel); genrePanel = panel; rightView = panel
        case .calendar(let info):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(13.5, .regular), color: ReplayPalette.lavender,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let metric = ReplayMetricView(metric: info.metric, valueSize: 46)
            addSubview(metric); metricView = metric
            factViews = info.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let streakDays: Int
            if case .count(let value) = info.metric.value { streakDays = value } else { streakDays = 0 }
            let panel = ReplayCalendarPanel(calendar: info.calendar, streakDays: streakDays, emptyMessage: info.emptyMessage)
            addSubview(panel); calendarPanel = panel; rightView = panel
        case .insights(let body):
            let detail = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.lavender,
                                        maxLines: 6, lineSpacing: 4)
            addSubview(detail); detailView = detail
            if let comparison = body.top.comparison, !comparison.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let pill = ReplayComparisonPill(text: comparison)
                addSubview(pill); comparisonPill = pill
            }
            let evidence = ReplayEvidenceView(evidence: body.top.evidence)
            addSubview(evidence); evidenceView = evidence
            let panel = ReplayInsightsPanel(body: body)
            addSubview(panel); insightsPanel = panel; rightView = panel
        case .recap(let summary, let tiles):
            let summaryView = ReplayTextView(summary, font: ReplayType.font(15, .regular), color: ReplayPalette.lavender,
                                             maxLines: 8, lineSpacing: 5)
            addSubview(summaryView); detailView = summaryView
            let panel = ReplayRecapPanel(tiles: tiles)
            addSubview(panel); recapPanel = panel; rightView = panel
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 20, h > 20 else { return }
        let gap: CGFloat = w >= 950 ? 36 : (w >= 760 ? 28 : 22)
        let leftW = min(w >= 1000 ? 440 : 380, max(230, floor(w * 0.40)))
        let rightX = leftW + gap
        let rightW = max(120, w - rightX)
        rightView?.frame = CGRect(x: rightX, y: 0, width: rightW, height: h)
        if let panel = insightsPanel {
            panel.layoutSubtreeIfNeeded()
        }

        let compact = h < 430
        let displayBase: CGFloat
        if h >= 600 { displayBase = 46 } else if h >= 500 { displayBase = 42 } else if h >= 430 { displayBase = 38 } else { displayBase = 34 }
        let isInsight = chapter.kind == .insights
        let titleLines = isInsight ? 3 : 2
        let titleMax = isInsight ? min(displayBase, 36) : displayBase
        let titleMin: CGFloat = isInsight ? 22 : (w < 720 ? 24 : 28)
        let titleTracking: CGFloat = -0.4
        let titleFont = ReplayType.fitted(chapter.title, maxWidth: leftW, maxLines: titleLines,
                                          maximum: titleMax, minimum: titleMin, weight: .heavy, tracking: titleTracking)
        let titleLineH = ceil(titleFont.pointSize * 1.07)
        titleView.font = titleFont
        titleView.fixedLineHeight = titleLineH
        titleView.maxLines = titleLines
        let titleH = ReplayTextView.measuredHeight(chapter.title, font: titleFont, width: leftW,
                                                   maxLines: titleLines, fixedLineHeight: titleLineH,
                                                   tracking: titleTracking)

        var y: CGFloat = h >= 560 ? 24 : 2
        let eyebrowFont = ReplayType.font(10.5, .semibold)
        let eyebrowH = ReplayTextView.measuredHeight(eyebrowView.text, font: eyebrowFont, width: leftW, maxLines: 1, tracking: 1.7)
        eyebrowView.frame = CGRect(x: 0, y: y, width: leftW, height: eyebrowH + 2)
        y += eyebrowH + 2 + (compact ? 8 : 11)
        titleView.frame = CGRect(x: 0, y: y, width: leftW, height: titleH + 2)
        y += titleH + 2

        let blockGap: CGFloat = compact ? 10 : (h >= 560 ? 16 : 13)
        let maxY = h - 2

        func placeLede(_ view: ReplayTextView, maxLines: Int, gapAfter: CGFloat) {
            let font = view.font
            let height = ReplayTextView.measuredHeight(view.text, font: font, width: leftW, maxLines: maxLines, lineSpacing: view.lineSpacing)
            y += compact ? 7 : 10
            view.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
            y += height + 2 + gapAfter
        }

        func placeMetric(_ view: ReplayMetricView, size: CGFloat, gapAfter: CGFloat) -> CGFloat {
            view.valueSize = size
            let height = ReplayMetricView.measuredHeight(metric: view.metric, width: leftW, valueSize: size)
            view.frame = CGRect(x: 0, y: y, width: leftW, height: height)
            y += height + gapAfter
            return height
        }

        switch chapter.body {
        case .overview(let overview):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 54 : (h >= 470 ? 48 : 42)
                let height = ReplayMetricView.measuredHeight(metric: metric.metric, width: leftW, valueSize: size)
                if y + height + 8 > maxY - 70 {
                    // Keep the metric and facts together on short stages.
                    y = max(y, 2)
                }
                _ = placeMetric(metric, size: size, gapAfter: compact ? 10 : 14)
            }
            let cols = 2
            let gapX: CGFloat = 18
            let cellW = (leftW - gapX) / CGFloat(cols)
            let rows = Int(ceil(Double(factViews.count) / Double(cols)))
            for row in 0..<rows {
                var rowH: CGFloat = 0
                for col in 0..<cols {
                    let idx = row * cols + col
                    guard idx < factViews.count else { continue }
                    rowH = max(rowH, ReplayFactView.measuredHeight(fact: overview.facts[idx], width: cellW, style: .stacked))
                }
                for col in 0..<cols {
                    let idx = row * cols + col
                    guard idx < factViews.count else { continue }
                    factViews[idx].frame = CGRect(x: CGFloat(col) * (cellW + gapX), y: y, width: cellW, height: rowH)
                }
                y += rowH + 2
            }
        case .rhythm(let rhythm):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 50 : (h >= 470 ? 44 : 38)
                _ = placeMetric(metric, size: size, gapAfter: compact ? 10 : 14)
            }
            for fact in factViews {
                fact.frame = CGRect(x: 0, y: y, width: leftW, height: 25)
                y += 25
            }
            _ = rhythm
        case .artists(let ranking), .tracks(let ranking), .albums(let ranking):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: compact ? 8 : 14) }
            if let label = spotlightLabelView {
                y += compact ? 2 : 4
                label.frame = CGRect(x: 0, y: y, width: leftW, height: 15)
                y += 15 + (compact ? 2 : 5)
            }
            if let name = spotlightNameView {
                let maxSize: CGFloat = h >= 560 ? 38 : (h >= 470 ? 33 : 28)
                let font = ReplayType.fitted(ranking.spotlightName, maxWidth: leftW, maxLines: 2,
                                             maximum: maxSize, minimum: 16, weight: .heavy, lineHeightRatio: 1.06)
                let lineH = ceil(font.pointSize * 1.05)
                let height = ReplayTextView.measuredHeight(ranking.spotlightName, font: font, width: leftW,
                                                           maxLines: 2, fixedLineHeight: lineH)
                name.font = font
                name.fixedLineHeight = lineH
                name.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
                y += height + 2 + (compact ? 4 : 8)
            }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 48 : (h >= 470 ? 42 : 36)
                _ = placeMetric(metric, size: size, gapAfter: compact ? 8 : 12)
            }
            for fact in factViews {
                fact.frame = CGRect(x: 0, y: y, width: leftW, height: 25)
                y += 25
            }
        case .genres(let genres):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: compact ? 8 : 14) }
            if let label = spotlightLabelView {
                y += compact ? 2 : 4
                label.frame = CGRect(x: 0, y: y, width: leftW, height: 15)
                y += 15 + (compact ? 2 : 5)
            }
            if let name = spotlightNameView {
                let maxSize: CGFloat = h >= 560 ? 38 : (h >= 470 ? 33 : 28)
                let font = ReplayType.fitted(genres.spotlightName, maxWidth: leftW, maxLines: 2,
                                             maximum: maxSize, minimum: 16, weight: .heavy, lineHeightRatio: 1.06)
                let lineH = ceil(font.pointSize * 1.05)
                let height = ReplayTextView.measuredHeight(genres.spotlightName, font: font, width: leftW,
                                                           maxLines: 2, fixedLineHeight: lineH)
                name.font = font
                name.fixedLineHeight = lineH
                name.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
                y += height + 2 + (compact ? 4 : 8)
            }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 48 : (h >= 470 ? 42 : 36)
                _ = placeMetric(metric, size: size, gapAfter: compact ? 8 : 12)
            }
            for fact in factViews {
                fact.frame = CGRect(x: 0, y: y, width: leftW, height: 25)
                y += 25
            }
        case .calendar:
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 54 : (h >= 470 ? 48 : 42)
                _ = placeMetric(metric, size: size, gapAfter: compact ? 10 : 14)
            }
            for fact in factViews {
                fact.frame = CGRect(x: 0, y: y, width: leftW, height: 25)
                y += 25
            }
        case .insights:
            y += compact ? 8 : 12
            if let detail = detailView {
                let lines = compact ? 4 : 5
                let height = ReplayTextView.measuredHeight(detail.text, font: detail.font, width: leftW, maxLines: lines, lineSpacing: detail.lineSpacing)
                detail.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
                y += height + 2 + (compact ? 10 : 12)
            }
            if let pill = comparisonPill {
                let size = pill.measuredSize(maxWidth: leftW)
                pill.frame = CGRect(x: 0, y: y, width: size.width, height: size.height)
                y += size.height + (compact ? 10 : 12)
            }
            if let evidence = evidenceView {
                let height = ReplayEvidenceView.measuredHeight(evidence: evidence.evidence, width: leftW)
                let fitHeight = min(height, max(56, maxY - y))
                evidence.frame = CGRect(x: 0, y: y, width: leftW, height: fitHeight)
                y += fitHeight
            }
        case .recap:
            y += compact ? 10 : 14
            if let detail = detailView {
                let height = ReplayTextView.measuredHeight(detail.text, font: detail.font, width: leftW, maxLines: 10, lineSpacing: detail.lineSpacing)
                detail.frame = CGRect(x: 0, y: y, width: leftW, height: min(height + 2, maxY - y))
            }
        }
    }

    // MARK: Reveal

    func startReveal(reduceMotion: Bool) {
        cancelReveal()
        if reduceMotion {
            setReveal(1)
            return
        }
        setReveal(0)
        revealStartedAt = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepReveal()
            }
        }
        timer.tolerance = 0.003
        RunLoop.main.add(timer, forMode: .common)
        revealTimer = timer
    }

    func finishReveal() {
        cancelReveal()
        setReveal(1)
    }

    func cancelReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
    }

    private func stepReveal() {
        let elapsed = CACurrentMediaTime() - revealStartedAt
        let raw = min(1, max(0, elapsed / revealDuration))
        setReveal(raw)
        if raw >= 1 {
            cancelReveal()
        }
    }

    private func setReveal(_ raw: Double) {
        revealProgress = raw
        // Always display the exact formatted metric immediately so users never see a fake "0m" frame.
        metricView?.setProgress(1)
        artworkView?.setProgress(raw)
        rankPanel?.setRevealProgress(raw)
        genrePanel?.setRevealProgress(raw)
        calendarPanel?.setRevealProgress(raw)
        insightsPanel?.setRevealProgress(raw)
        recapPanel?.setRevealProgress(raw)
    }
}

enum MetricSpeech {
    static func text(_ metric: ReplayMetric) -> String {
        "\(ReplayMetricFormat.finalText(for: metric)), \(metric.caption)"
    }
}
