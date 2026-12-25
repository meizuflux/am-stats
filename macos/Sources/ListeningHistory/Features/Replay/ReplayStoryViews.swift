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
            let labelFont = ReplayType.font(12, .regular)
            let labelH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            ReplayDraw.drawLine(fact.label, font: labelFont, color: ReplayPalette.secondary,
                                in: CGRect(x: 0, y: 0, width: bounds.width, height: labelH + 2),
                                alignment: .left, lineBreak: .byTruncatingTail)
            let valueFont = ReplayType.digits(17, .semibold)
            let valueTop = labelH + 2
            let attr = ReplayDraw.attributed(fact.value, font: valueFont, color: ReplayPalette.ink,
                                             lineBreak: .byTruncatingTail)
            ReplayDraw.draw(attr, in: CGRect(x: 0, y: valueTop, width: bounds.width, height: max(20, bounds.height - valueTop + 2)), truncates: true)
        case .inline:
            let labelFont = ReplayType.font(12.5, .regular)
            let valueFont = ReplayType.digits(13, .semibold)
            let lineH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            let rowH = max(lineH, ceil(valueFont.ascender - valueFont.descender + valueFont.leading))
            let y = (bounds.height - rowH) / 2
            let valueW = min(bounds.width * 0.58, max(70, ceil(ReplayDraw.textSize(fact.value, font: valueFont, maxWidth: bounds.width).width) + 4))
            let labelW = max(40, bounds.width - valueW - 12)
            ReplayDraw.drawLine(fact.label, font: labelFont, color: ReplayPalette.secondary,
                                in: CGRect(x: 0, y: y, width: labelW, height: rowH), alignment: .left)
            ReplayDraw.drawLine(fact.value, font: valueFont, color: ReplayPalette.ink,
                                in: CGRect(x: bounds.width - valueW, y: y, width: valueW, height: rowH), alignment: .right)
            ReplayDraw.rule(in: CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), color: ReplayPalette.ruleSoft)
        }
    }

    static func measuredHeight(fact: ReplayFact, width: CGFloat, style: Style) -> CGFloat {
        switch style {
        case .stacked:
            let labelFont = ReplayType.font(12, .regular)
            let labelH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
            let valueFont = ReplayType.digits(17, .semibold)
            let valueH = ReplayTextView.measuredHeight(fact.value, font: valueFont, width: width, maxLines: 1)
            return labelH + 2 + max(20, valueH) + 8
        case .inline:
            return 30
        }
    }
}

// MARK: - Optional Replay details

final class ReplayEvidenceView: NSButton {
    let evidence: String
    private let popover = NSPopover()

    init(evidence: String) {
        self.evidence = InsightPresentation.humanizedEvidence(evidence)
        super.init(frame: .zero)
        title = "View numbers"
        bezelStyle = .inline
        target = self
        action = #selector(showNumbers)
        setAccessibilityValue(self.evidence)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func showNumbers() {
        if popover.isShown { popover.close(); return }
        let text = NSTextField(wrappingLabelWithString: evidence)
        text.isSelectable = true
        text.font = ReplayType.font(13, .regular)
        let controller = NSViewController()
        controller.view = NSView()
        text.pin(to: controller.view, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        text.widthAnchor.constraint(equalToConstant: 280).isActive = true
        controller.preferredContentSize = controller.view.fittingSize
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }
}

// MARK: - Comparison note (Insights chapter)

private final class ReplayComparisonNote: FlippedView {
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
        let font = ReplayType.digits(12.5, .semibold)
        ReplayDraw.rule(in: CGRect(x: 0, y: 4, width: 14, height: 1.5), color: ReplayPalette.iris, thickness: 1.5)
        ReplayDraw.drawLine(text, font: font, color: ReplayPalette.irisDeep,
                            in: CGRect(x: 20, y: 0, width: max(10, bounds.width - 22), height: bounds.height),
                            alignment: .left, lineBreak: .byTruncatingTail)
    }

    func measuredSize(maxWidth: CGFloat) -> NSSize {
        let w = ceil(ReplayDraw.textSize(text, font: ReplayType.digits(12.5, .semibold), maxWidth: maxWidth - 24).width) + 28
        return NSSize(width: min(maxWidth, w), height: 22)
    }
}

// MARK: - Header

/// Almanac masthead: wordmark, year ledger, period title with span/status, and
/// a twelve-cell month ledger.
final class ReplayHeaderView: FlippedView {
    let index: ReplayPeriodIndex
    var onSelectPeriod: ((String) -> Void)?

    private let brandLabel = ReplayTextView("Listening Replay", font: ReplayType.font(13, .semibold),
                                            color: ReplayPalette.ink, maxLines: 1)
    private let titleLabel: ReplayTextView
    private let metaLabel: ReplayTextView
    private let monthEmptyLabel = ReplayTextView("No monthly detail", font: ReplayType.font(12, .regular),
                                                  color: ReplayPalette.tertiary, maxLines: 1, alignment: .right)
    private var yearButtons: [ReplayChipButton] = []
    private var monthButtons: [ReplayChipButton] = []
    private var isPartialPeriod = false

    static func stacksMonthRow(width: CGFloat, monthCount: Int) -> Bool {
        guard monthCount > 0 else { return false }
        let titleW = min(320, max(220, width * 0.34))
        let avail = width - (titleW + 20)
        let needed = CGFloat(monthCount) * 30 + CGFloat(max(0, monthCount - 1)) * 3
        return avail < needed
    }

    static func requiredHeight(width: CGFloat, monthCount: Int) -> CGFloat {
        if monthCount == 0 { return 76 }
        return stacksMonthRow(width: width, monthCount: monthCount) ? 132 : 98
    }

    init(index: ReplayPeriodIndex, initialTitle: String) {
        self.index = index
        titleLabel = ReplayTextView(initialTitle, font: ReplayType.digits(34, .semibold), color: ReplayPalette.ink,
                                    maxLines: 1, tracking: -0.8)
        metaLabel = ReplayTextView("", font: ReplayType.font(12.5, .regular), color: ReplayPalette.secondary, maxLines: 1)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        for view in [brandLabel, titleLabel, metaLabel, monthEmptyLabel] as [NSView] {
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
        metaLabel.text = "\(story.spanText). \(story.statusText)."
        let coverage = "Replay totals use Daily Tracks and exclude Apple radio stations. Album rankings use Play Activity album time, which can cover different dates; Overview also uses Play Activity."
        metaLabel.setAccessibilityLabel("\(metaLabel.text) \(coverage)")
        metaLabel.toolTip = "\(metaLabel.text)\n\(coverage)"
        brandLabel.setAccessibilityLabel("Listening Replay")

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
        monthEmptyLabel.isHidden = !monthButtons.isEmpty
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
        let titleW = stacked ? min(w, max(220, w * 0.44)) : min(320, max(220, w * 0.34))
        let fittedTitle = ReplayType.fitted(titleLabel.text, maxWidth: titleW, maxLines: 1,
                                            maximum: 34, minimum: 20, weight: .semibold, tracking: -0.8)
        titleLabel.font = ReplayType.digits(fittedTitle.pointSize, .semibold)
        brandLabel.frame = CGRect(x: 0, y: 2, width: 180, height: 18)
        titleLabel.frame = CGRect(x: 0, y: 26, width: titleW, height: 42)
        let metaW = stacked ? w : max(120, min(w - titleW - 20, w * 0.6))
        metaLabel.frame = CGRect(x: 0, y: 72, width: metaW, height: 18)

        // Year ledger on the masthead line, right aligned.
        let yearW: CGFloat = 54
        let yearH: CGFloat = 24
        let yearGap: CGFloat = 2
        let totalYearW = CGFloat(yearButtons.count) * yearW + CGFloat(max(0, yearButtons.count - 1)) * yearGap
        let yearStart = w - totalYearW
        for (i, button) in yearButtons.enumerated() {
            button.frame = CGRect(x: yearStart + CGFloat(i) * (yearW + yearGap), y: 0, width: yearW, height: yearH)
            button.chipFont = ReplayType.digits(13, button.selected ? .semibold : .medium)
        }

        if !monthButtons.isEmpty {
            let rowY: CGFloat = stacked ? 100 : 32
            let monthH: CGFloat = 28
            let minX: CGFloat = stacked ? 0 : titleW + 20
            let avail = max(40, w - minX)
            let n = CGFloat(monthButtons.count)
            let cellW = max(24, min(56, floor(avail / n)))
            let total = cellW * n
            let startX = stacked ? minX + max(0, (avail - total) / 2) : w - total
            for (i, button) in monthButtons.enumerated() {
                button.frame = CGRect(x: startX + CGFloat(i) * cellW, y: rowY, width: cellW, height: monthH)
                button.chipFont = ReplayType.digits(cellW < 34 ? 10 : 11.5, button.selected ? .semibold : .medium)
            }
            monthEmptyLabel.isHidden = true
        } else {
            monthEmptyLabel.frame = CGRect(x: w - 160, y: 46, width: 160, height: 16)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Single rule closing the masthead.
        ReplayDraw.rule(in: CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), color: ReplayPalette.rule)
        if isPartialPeriod && monthButtons.isEmpty {
            let dot = CGRect(x: 0, y: metaLabel.frame.midY - 3, width: 6, height: 6)
            ReplayPalette.iris.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

// MARK: - Footer

final class ReplayFooterView: FlippedView {
    let progress = ReplayProgressView()
    let playButton = NSButton()
    func showPlayback(_ playing: Bool) {
        let label = playing ? "Pause story" : "Play story"
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: label)
        playButton.setAccessibilityLabel(label)
        playButton.toolTip = label + " (Space)"
    }
    private let captionLabel = ReplayTextView("", font: ReplayType.digits(12, .semibold), color: ReplayPalette.ink, maxLines: 1)
    private let chapterLabel = ReplayTextView("", font: ReplayType.font(12, .regular), color: ReplayPalette.secondary, maxLines: 1)
    let backButton = ReplayActionButton(glyph: .chevronLeft, look: .circle, label: "Back")
    let nextButton = ReplayActionButton(glyph: .chevronRight, look: .filled, label: "Next")
    let restartButton = ReplayActionButton(glyph: .restart, look: .plain, label: "Restart")

    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onRestart: (() -> Void)?
    var onSelectChapter: ((Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        playButton.isBordered = false
        playButton.contentTintColor = ReplayPalette.ink
        showPlayback(false)
        for view in [playButton, progress, captionLabel, chapterLabel, backButton, nextButton, restartButton] as [NSView] {
            addSubview(view)
        }
        progress.onSelect = { [weak self] index in self?.onSelectChapter?(index) }
        backButton.target = self
        backButton.action = #selector(backTapped)
        nextButton.target = self
        nextButton.action = #selector(nextTapped)
        restartButton.target = self
        restartButton.action = #selector(restartTapped)
        backButton.setAccessibilityLabel("Previous chapter")
        nextButton.setAccessibilityLabel("Next chapter")
        restartButton.setAccessibilityLabel("Restart story")
        nextButton.toolTip = "Next chapter"
        backButton.toolTip = "Previous chapter"
        restartButton.toolTip = "Restart story"
        chapterLabel.setAccessibilityLabel("Chapter name")
    }

    required init?(coder: NSCoder) { fatalError() }

    func settleProgress() {
        progress.settle()
    }

    @objc private func backTapped() { onPrevious?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func restartTapped() { onRestart?() }

    func update(current: Int, total: Int, chapterName: String, chapterNames: [String] = [], canPrevious: Bool, canNext: Bool,
                animateProgress: Bool = false) {
        progress.count = total
        progress.setCurrent(current, animated: animateProgress)
        progress.chapterNames = chapterNames
        progress.setAccessibilityLabel("Story progress, chapter \(current + 1) of \(total), \(chapterName)")
        captionLabel.text = "Chapter \(String(format: "%02d", current + 1)) of \(String(format: "%02d", total))"
        chapterLabel.text = chapterName
        chapterLabel.setAccessibilityValue(chapterName)
        chapterLabel.toolTip = chapterName
        backButton.isEnabled = canPrevious
        nextButton.isEnabled = canNext
        backButton.needsDisplay = true
        nextButton.needsDisplay = true
        setAccessibilityLabel("Story controls. \(captionLabel.text), \(chapterName)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 10 else { return }
        let narrow = w < 700
        let buttonH: CGFloat = 32
        let buttonY = max(14, floor((h - buttonH) / 2))
        let restartW: CGFloat = narrow ? 78 : 86
        let nextW: CGFloat = narrow ? 82 : 90
        let backW: CGFloat = narrow ? 76 : 84
        let gap: CGFloat = 8
        let restartX = w - restartW
        let nextX = restartX - gap - nextW
        let backX = nextX - gap - backW
        restartButton.frame = CGRect(x: restartX, y: buttonY, width: restartW, height: buttonH)
        nextButton.frame = CGRect(x: nextX, y: buttonY, width: nextW, height: buttonH)
        backButton.frame = CGRect(x: backX, y: buttonY, width: backW, height: buttonH)

        playButton.frame = CGRect(x: backX - 40, y: buttonY, width: 32, height: buttonH)
        let progressW = max(100, min(440, playButton.frame.minX - 18))
        captionLabel.frame = CGRect(x: 0, y: 13, width: 132, height: 16)
        let captionW = ceil(ReplayDraw.textSize(captionLabel.text, font: captionLabel.font, maxWidth: 160).width) + 4
        captionLabel.frame.size.width = max(40, captionW)
        let nameX = captionLabel.frame.maxX + 12
        let nameW = max(0, progressW - nameX)
        chapterLabel.frame = CGRect(x: nameX, y: 13, width: nameW, height: 16)
        chapterLabel.isHidden = nameW < 40
        progress.frame = CGRect(x: 0, y: 34, width: progressW, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        ReplayDraw.rule(in: CGRect(x: 0, y: 0, width: bounds.width, height: 1), color: ReplayPalette.rule)
    }
}

// MARK: - Chapter view

final class ReplayChapterView: FlippedView {
    let chapter: ReplayChapter
    let story: ReplayStory
    let index: Int
    let total: Int
    let sourcePath: String?
    private(set) var revealProgress: Double = 0

    private let folioView: ReplayTextView
    private let kickerView: ReplayTextView
    private let titleView: ReplayTextView
    private var ledeView: ReplayTextView?
    private var spotlightLabelView: ReplayTextView?
    private var spotlightNameView: ReplayTextView?
    private var metricView: ReplayMetricView?
    private var overviewCoverView: AlbumArtView?
    private var overviewCoverLibrary: CoverLibrary?
    private var factViews: [ReplayFactView] = []
    private var detailView: ReplayTextView?
    private var comparisonNote: ReplayComparisonNote?
    private var evidenceView: ReplayEvidenceView?
    private var artworkView: ReplayArtworkView?
    private(set) var rankPanel: ReplayRankPanel?
    private var genrePanel: ReplayGenrePanel?
    private var calendarPanel: ReplayCalendarPanel?
    private var insightsPanel: ReplayInsightsPanel?
    private(set) var timelineView: ReplayArtistTimelineView?
    private var recapPanel: ReplayRecapPanel?
    private var rightView: NSView?
    private let footnoteView = ReplayTextView("Daily Tracks · excludes Apple radio", font: ReplayType.font(11.5, .regular),
                                              color: ReplayPalette.tertiary, maxLines: 1)
    private var folioRuleY: CGFloat = 30

    private var revealTimer: Timer?
    private var revealStartedAt: CFTimeInterval = 0
    private let revealDuration: CFTimeInterval = 0.6

    init(chapter: ReplayChapter, story: ReplayStory, index: Int, total: Int, sourcePath: String? = nil, timeline: ReplayArtistTimeline? = nil) {
        self.chapter = chapter
        self.story = story
        self.index = index
        self.total = total
        self.sourcePath = sourcePath
        folioView = ReplayTextView(String(format: "%02d", index + 1),
                                   font: ReplayType.digits(14, .semibold), color: ReplayPalette.iris, maxLines: 1)
        kickerView = ReplayTextView(chapter.kicker, font: ReplayType.font(13, .semibold),
                                    color: ReplayPalette.ink, maxLines: 1)
        titleView = ReplayTextView(chapter.title, font: ReplayType.font(38, .semibold), color: ReplayPalette.ink,
                                   maxLines: 2, tracking: -0.6)
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Chapter \(index + 1) of \(total): \(chapter.title). \(chapter.lede)")
        if let timeline {
            let view = ReplayArtistTimelineView(timeline: timeline)
            timelineView = view
            addSubview(view)
            setAccessibilityLabel("Monthly artist rankings")
            return
        }
        addSubview(folioView)
        addSubview(kickerView)
        addSubview(titleView)
        addSubview(footnoteView)
        if chapter.kind == .albums {
            footnoteView.text = "Ranked from Play Activity"
        }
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
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.secondary,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let leadSong = story.period.songs.first?.name
            let leadArtist = story.period.artists.first?.name
            let leadAlbum = story.period.albums.first?.name
            if leadSong != nil || leadArtist != nil || leadAlbum != nil {
                let cover = AlbumArtView(cornerStyle: .rounded(radius: 12))
                let library = CoverLibrary(sourcePath: sourcePath)
                overviewCoverLibrary = library
                cover.display(using: library, id: nil, title: leadSong, artist: leadArtist, album: leadAlbum)
                if let label = leadAlbum ?? leadSong ?? leadArtist {
                    cover.accessibilityText = "Featured listening artwork for \(label)"
                }
                addSubview(cover)
                overviewCoverView = cover
            }
            let metric = ReplayMetricView(metric: overview.metric, valueSize: 46)
            addSubview(metric); metricView = metric
            factViews = overview.facts.map { ReplayFactView(fact: $0, style: .stacked) }
            for view in factViews { addSubview(view) }
            let art = ReplayArtworkView(mode: .dailyStrip(values: overview.dailyValues, firstDay: story.period.firstDay, lastDay: story.period.lastDay))
            addSubview(art); artworkView = art; rightView = art
            setAccessibilityLabel("Chapter \(index + 1) of \(total): \(chapter.title). \(MetricSpeech.text(overview.metric)).")
        case .rhythm(let rhythm):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.secondary,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            if let metric = rhythm.metric {
                let view = ReplayMetricView(metric: metric, valueSize: 44)
                addSubview(view); metricView = view
            }
            factViews = rhythm.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let art = ReplayArtworkView(mode: .pulse(buckets: rhythm.buckets, isYear: rhythm.isYear))
            addSubview(art); artworkView = art; rightView = art
        case .artists(let ranking), .tracks(let ranking), .albums(let ranking):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.secondary,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let label = ReplayTextView(ranking.spotlightLabel, font: ReplayType.font(12, .regular),
                                       color: ReplayPalette.secondary, maxLines: 1)
            addSubview(label); spotlightLabelView = label
            let name = ReplayTextView(ranking.spotlightName, font: ReplayType.font(30, .semibold), color: ReplayPalette.ink,
                                      maxLines: 2, tracking: -0.4)
            addSubview(name); spotlightNameView = name
            if let metric = ranking.metric {
                let view = ReplayMetricView(metric: metric, valueSize: 42)
                addSubview(view); metricView = view
            }
            factViews = ranking.facts.map { ReplayFactView(fact: $0, style: .inline) }
            for view in factViews { addSubview(view) }
            let panel = ReplayRankPanel(ranking: ranking, kind: chapter.kind, sourcePath: sourcePath)
            addSubview(panel); rankPanel = panel; rightView = panel
        case .genres(let genres):
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.secondary,
                                      maxLines: 2, lineSpacing: 3)
            addSubview(lede); ledeView = lede
            let label = ReplayTextView(genres.spotlightLabel, font: ReplayType.font(12, .regular),
                                       color: ReplayPalette.secondary, maxLines: 1)
            addSubview(label); spotlightLabelView = label
            let name = ReplayTextView(genres.spotlightName, font: ReplayType.font(30, .semibold), color: ReplayPalette.ink,
                                      maxLines: 2, tracking: -0.4)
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
            let lede = ReplayTextView(chapter.lede, font: ReplayType.font(14, .regular), color: ReplayPalette.secondary,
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
            let detail = ReplayTextView(chapter.lede, font: ReplayType.font(15, .regular), color: ReplayPalette.secondary,
                                        maxLines: 6, lineSpacing: 4)
            addSubview(detail); detailView = detail
            if let comparison = body.top.comparison, !comparison.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let note = ReplayComparisonNote(text: comparison)
                addSubview(note); comparisonNote = note
            }
            let evidence = ReplayEvidenceView(evidence: body.top.evidence)
            addSubview(evidence); evidenceView = evidence
            let panel = ReplayInsightsPanel(body: body)
            addSubview(panel); insightsPanel = panel; rightView = panel
        case .recap(let summary, let tiles):
            let summaryView = ReplayTextView(summary, font: ReplayType.font(15, .regular), color: ReplayPalette.secondary,
                                             maxLines: 10, lineSpacing: 5)
            addSubview(summaryView); detailView = summaryView
            let panel = ReplayRecapPanel(tiles: Array(tiles.dropFirst()))
            addSubview(panel); recapPanel = panel; rightView = panel
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 20, h > 20 else { return }
        if let timelineView {
            timelineView.frame = bounds
            return
        }
        let gap: CGFloat = w >= 950 ? 36 : (w >= 760 ? 28 : 22)
        let leftW = min(w >= 1000 ? 420 : 380, max(230, floor(w * 0.40)))
        let rightX = leftW + gap
        let rightW = max(120, w - rightX)
        rightView?.frame = CGRect(x: rightX, y: 0, width: rightW, height: h)
        if let panel = insightsPanel {
            panel.layoutSubtreeIfNeeded()
        } else if let panel = recapPanel {
            panel.layoutSubtreeIfNeeded()
        }

        let compact = h < 430
        let displayBase: CGFloat
        if h >= 600 { displayBase = 44 } else if h >= 500 { displayBase = 40 } else if h >= 430 { displayBase = 36 } else { displayBase = 32 }
        let isInsight = chapter.kind == .insights
        let titleLines = isInsight ? 3 : 2
        let titleMax = isInsight ? min(displayBase, 34) : displayBase
        let titleMin: CGFloat = isInsight ? 22 : (w < 720 ? 24 : 26)
        let titleTracking: CGFloat = -0.6
        let titleFont = ReplayType.fitted(chapter.title, maxWidth: leftW, maxLines: titleLines,
                                          maximum: titleMax, minimum: titleMin, weight: .semibold, tracking: titleTracking)
        let titleLineH = ceil(titleFont.pointSize * 1.12)
        titleView.font = titleFont
        titleView.fixedLineHeight = titleLineH
        titleView.maxLines = titleLines
        let titleH = ReplayTextView.measuredHeight(chapter.title, font: titleFont, width: leftW,
                                                   maxLines: titleLines, fixedLineHeight: titleLineH,
                                                   tracking: titleTracking)

        // Folio row: index number + kicker, with a rule under it.
        let folioY: CGFloat = h >= 560 ? 4 : 0
        folioRuleY = folioY + 24
        folioView.frame = CGRect(x: 0, y: folioY + 3, width: 26, height: 18)
        kickerView.frame = CGRect(x: 26, y: folioY + 4, width: max(40, leftW - 26), height: 18)

        var y: CGFloat = folioRuleY + (compact ? 12 : 18)
        titleView.frame = CGRect(x: 0, y: y, width: leftW, height: titleH + 2)
        y += titleH + 2

        let blockGap: CGFloat = compact ? 10 : (h >= 560 ? 16 : 13)
        let maxY = h - 2

        func placeLede(_ view: ReplayTextView, maxLines: Int, gapAfter: CGFloat) {
            let font = view.font
            let height = ReplayTextView.measuredHeight(view.text, font: font, width: leftW, maxLines: maxLines, lineSpacing: view.lineSpacing)
            y += compact ? 6 : 9
            view.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
            y += height + 2 + gapAfter
        }

        func placeMetric(_ view: ReplayMetricView, size: CGFloat, gapAfter: CGFloat) {
            view.valueSize = size
            let height = ReplayMetricView.measuredHeight(metric: view.metric, width: leftW, valueSize: size)
            view.frame = CGRect(x: 0, y: y, width: leftW, height: height)
            y += height + gapAfter
        }

        func placeSpotlight(_ nameText: String) {
            if let label = spotlightLabelView {
                y += compact ? 2 : 4
                label.frame = CGRect(x: 0, y: y, width: leftW, height: 16)
                y += 16 + (compact ? 2 : 4)
            }
            if let name = spotlightNameView {
                let maxSize: CGFloat = h >= 560 ? 22 : (h >= 470 ? 20 : 18)
                let font = ReplayType.fitted(nameText, maxWidth: leftW, maxLines: 2,
                                             maximum: maxSize, minimum: 14, weight: .semibold, tracking: -0.2)
                let lineH = ceil(font.pointSize * 1.15)
                let height = ReplayTextView.measuredHeight(nameText, font: font, width: leftW,
                                                           maxLines: 2, fixedLineHeight: lineH)
                name.font = font
                name.fixedLineHeight = lineH
                name.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
                y += height + 2 + (compact ? 4 : 8)
            }
        }

        func placeInlineFacts() {
            for fact in factViews {
                fact.frame = CGRect(x: 0, y: y, width: leftW, height: 30)
                y += 30
            }
        }

        switch chapter.body {
        case .overview(let overview):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let cover = overviewCoverView, let metric = metricView {
                let coverSize: CGFloat = compact ? 52 : (h >= 560 ? 72 : 62)
                let metricSize: CGFloat = h >= 560 ? 50 : (h >= 470 ? 44 : 38)
                let metricX = coverSize + 16
                let metricW = max(80, leftW - metricX)
                metric.valueSize = metricSize
                let metricH = ReplayMetricView.measuredHeight(metric: metric.metric, width: metricW, valueSize: metricSize)
                let rowH = max(coverSize, metricH)
                cover.frame = CGRect(x: 0, y: y + (rowH - coverSize) / 2, width: coverSize, height: coverSize)
                metric.frame = CGRect(x: metricX, y: y + (rowH - metricH) / 2, width: metricW, height: metricH)
                y += rowH + (compact ? 12 : 16)
            } else if let metric = metricView {
                let size: CGFloat = h >= 560 ? 56 : (h >= 470 ? 48 : 42)
                placeMetric(metric, size: size, gapAfter: compact ? 12 : 16)
            }
            let cols = 2
            let gapX: CGFloat = 22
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
                y += rowH
            }
        case .rhythm:
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 52 : (h >= 470 ? 44 : 38)
                placeMetric(metric, size: size, gapAfter: compact ? 8 : 14)
            }
            placeInlineFacts()
        case .artists(let ranking), .tracks(let ranking), .albums(let ranking):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: compact ? 8 : 12) }
            placeSpotlight(ranking.spotlightName)
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 46 : (h >= 470 ? 42 : 36)
                placeMetric(metric, size: size, gapAfter: compact ? 8 : 12)
            }
            placeInlineFacts()
        case .genres(let genres):
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: compact ? 8 : 12) }
            placeSpotlight(genres.spotlightName)
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 46 : (h >= 470 ? 42 : 36)
                placeMetric(metric, size: size, gapAfter: compact ? 8 : 12)
            }
            placeInlineFacts()
        case .calendar:
            if let lede = ledeView { placeLede(lede, maxLines: 2, gapAfter: blockGap) }
            if let metric = metricView {
                let size: CGFloat = h >= 560 ? 54 : (h >= 470 ? 48 : 42)
                placeMetric(metric, size: size, gapAfter: compact ? 10 : 14)
            }
            placeInlineFacts()
        case .insights:
            if let detail = detailView {
                let lines = compact ? 4 : 5
                let height = ReplayTextView.measuredHeight(detail.text, font: detail.font, width: leftW, maxLines: lines, lineSpacing: detail.lineSpacing)
                detail.frame = CGRect(x: 0, y: y, width: leftW, height: height + 2)
                y += height + 2 + (compact ? 10 : 14)
            }
            if let note = comparisonNote {
                let size = note.measuredSize(maxWidth: leftW)
                note.frame = CGRect(x: 0, y: y, width: size.width, height: size.height)
                y += size.height + (compact ? 8 : 12)
            }
            if let evidence = evidenceView {
                let size = evidence.intrinsicContentSize
                evidence.frame = CGRect(x: 0, y: y, width: min(leftW, size.width), height: size.height)
                y += size.height
            }
        case .recap:
            if let detail = detailView {
                let height = ReplayTextView.measuredHeight(detail.text, font: detail.font, width: leftW, maxLines: 12, lineSpacing: detail.lineSpacing)
                detail.frame = CGRect(x: 0, y: y, width: leftW, height: min(height + 2, maxY - y))
                y += min(height + 2, maxY - y)
            }
        }
        // Marginal footnote: provenance sits at the foot of the reading column when there is room.
        let footnoteY = h - 18
        if footnoteY >= y + 14 {
            footnoteView.isHidden = false
            footnoteView.frame = CGRect(x: 0, y: footnoteY, width: leftW, height: 16)
        } else {
            footnoteView.isHidden = true
            footnoteView.frame = CGRect(x: 0, y: footnoteY, width: leftW, height: 16)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ReplayPalette.paper.setFill()
        bounds.fill()
        guard timelineView == nil else { return }
        let w = bounds.width
        let leftW = min(w >= 1000 ? 420 : 380, max(230, floor(w * 0.40)))
        ReplayDraw.rule(in: CGRect(x: 0, y: folioRuleY, width: leftW, height: 1), color: ReplayPalette.rule)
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
        timelineView?.setRevealProgress(raw)
    }
}

enum MetricSpeech {
    static func text(_ metric: ReplayMetric) -> String {
        "\(ReplayMetricFormat.finalText(for: metric)), \(metric.caption)"
    }
}
