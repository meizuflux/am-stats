import AppKit
import QuartzCore

/// Per-controller memo of built Replay stories keyed by period key so
/// re-entering Replay or stepping back to a period avoids rebuilding models.
final class ReplayStoryMemo {
    private var stories: [String: ReplayStory] = [:]

    func story(for period: ReplayPeriod, insights: [ListeningInsight]) -> ReplayStory {
        if let cached = stories[period.key] { return cached }
        let built = ReplayStoryBuilder.build(period: period, insights: insights)
        stories[period.key] = built
        return built
    }
}

/// Immersive, chaptered listening-history story deck.
/// Owns only its own surface; the host controls placement and outer navigation.
final class ReplayView: NSView {
    let archive: ReplayArchive
    let insights: [ListeningInsight]
    let periodIndex: ReplayPeriodIndex
    private let storyMemo: ReplayStoryMemo?

    private(set) var selectedPeriodKey = ""
    private(set) var selectedYear = 0
    private(set) var story: ReplayStory?
    private(set) var periodInsights: [ListeningInsight] = []
    private(set) var chapterIndex = 0
    private(set) var chapterView: ReplayChapterView?

    /// Test hook; production always follows the system Reduce Motion setting.
    var reduceMotionOverride: Bool?
    var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    let backdrop = ReplayBackdropView()
    let header: ReplayHeaderView
    let footer = ReplayFooterView()

    private var transitionToken = 0
    private var transitionTask: Task<Void, Never>?

    init(archive: ReplayArchive, insights: [ListeningInsight], initialPeriod: String? = nil, storyMemo: ReplayStoryMemo? = nil) {
        self.archive = archive
        self.insights = insights
        self.storyMemo = storyMemo
        let index = ReplayPeriodIndex(periods: archive.periods)
        self.periodIndex = index
        let initialKey = index.resolveInitial(initialPeriod) ?? archive.periods.first?.key ?? ""
        self.header = ReplayHeaderView(index: index, initialTitle: ReplayStoryFormat.periodLabel(for: initialKey))
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening Replay story deck")

        addSubview(backdrop)
        addSubview(header)
        addSubview(footer)

        header.onSelectPeriod = { [weak self] key in
            guard let self else { return }
            self.selectPeriod(key)
            self.refocus()
        }
        footer.onPrevious = { [weak self] in
            self?.previousChapter()
            self?.refocus()
        }
        footer.onNext = { [weak self] in
            self?.nextChapter()
            self?.refocus()
        }
        footer.onRestart = { [weak self] in
            self?.restart()
            self?.refocus()
        }
        footer.onSelectChapter = { [weak self] index in
            self?.jumpToChapter(index)
            self?.refocus()
        }

        if !initialKey.isEmpty {
            selectPeriod(initialKey, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelAnimations()
        } else if window?.firstResponder === window || window?.firstResponder == nil {
            window?.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        refocus()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(blocked).isEmpty {
            switch event.keyCode {
            case 123: // Left arrow
                previousChapter()
                return
            case 124: // Right arrow
                nextChapter()
                return
            case 126: // Up arrow -> older period
                stepPeriod(-1)
                return
            case 125: // Down arrow -> newer period
                stepPeriod(1)
                return
            case 115: // Home -> first chapter
                jumpToChapter(0)
                return
            case 119: // End -> last chapter
                if chapterCount > 0 { jumpToChapter(chapterCount - 1) }
                return
            default:
                if event.charactersIgnoringModifiers?.lowercased() == "r" {
                    restart()
                    return
                }
            }
        }
        super.keyDown(with: event)
    }

    @discardableResult
    func stepPeriod(_ delta: Int) -> Bool {
        let keys = periodIndex.periodKeys
        guard let index = keys.firstIndex(of: selectedPeriodKey) else { return false }
        let target = index + delta
        guard keys.indices.contains(target) else { return false }
        selectPeriod(keys[target], animated: true)
        return true
    }

    private func refocus() {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    // MARK: Geometry

    private struct Layout {
        let margin: CGFloat
        let header: CGRect
        let footer: CGRect
        let stage: CGRect
    }

    private var computedLayout: Layout {
        let w = bounds.width, h = bounds.height
        let margin: CGFloat = w >= 1040 ? 44 : (w >= 760 ? 30 : 24)
        let top: CGFloat = h >= 700 ? 24 : 16
        let contentW = max(100, w - margin * 2)
        let monthCount = periodIndex.option(forYear: selectedYear)?.months.count ?? 0
        let headerH = ReplayHeaderView.requiredHeight(width: contentW, monthCount: monthCount)
        let footerH: CGFloat = 68
        let bottom: CGFloat = h >= 700 ? 22 : 14
        let headerRect = CGRect(x: margin, y: top, width: contentW, height: headerH)
        let footerRect = CGRect(x: margin, y: h - bottom - footerH, width: contentW, height: footerH)
        let stageY = headerRect.maxY + 6
        let stageH = max(120, h - stageY - footerH - bottom - 4)
        let stageRect = CGRect(x: margin, y: stageY, width: contentW, height: stageH)
        return Layout(margin: margin, header: headerRect, footer: footerRect, stage: stageRect)
    }

    private var stageRect: CGRect { computedLayout.stage }

    override func layout() {
        super.layout()
        let info = computedLayout
        backdrop.frame = bounds
        header.frame = info.header
        footer.frame = info.footer
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView, chapter !== chapterView {
                chapter.frame = info.stage
            }
        }
        chapterView?.frame = info.stage
    }

    // MARK: Period and chapters

    var chapterCount: Int { story?.chapters.count ?? 0 }
    var currentChapter: ReplayChapter? {
        guard let story, story.chapters.indices.contains(chapterIndex) else { return nil }
        return story.chapters[chapterIndex]
    }

    func selectPeriod(_ key: String, animated: Bool = true) {
        guard let period = archive.periods.first(where: { $0.key == key }) else { return }
        let wasAnimated = animated && !selectedPeriodKey.isEmpty && !reduceMotion
        selectedPeriodKey = key
        selectedYear = periodIndex.year(for: key) ?? selectedYear
        periodInsights = insights.filter { $0.period == key }.sorted { $0.score > $1.score }
        let built = storyMemo?.story(for: period, insights: insights)
            ?? ReplayStoryBuilder.build(period: period, insights: insights)
        story = built
        header.update(story: built, selectedYear: selectedYear)
        needsLayout = true
        layoutSubtreeIfNeeded()
        chapterIndex = 0
        installCurrentChapter(animated: wasAnimated)
    }

    func nextChapter() {
        setChapter(chapterIndex + 1, animated: true)
    }

    func previousChapter() {
        setChapter(chapterIndex - 1, animated: true)
    }

    func jumpToChapter(_ index: Int) {
        guard index != chapterIndex else {
            replayCurrentChapter()
            return
        }
        setChapter(index, animated: true)
    }

    func restart() {
        if chapterIndex == 0 {
            replayCurrentChapter()
        } else {
            setChapter(0, animated: true)
        }
    }

    private func setChapter(_ index: Int, animated: Bool) {
        guard let story, story.chapters.indices.contains(index) else { return }
        chapterIndex = index
        installCurrentChapter(animated: animated && !reduceMotion)
    }

    private func replayCurrentChapter() {
        settlePendingTransition()
        chapterView?.frame = stageRect
        chapterView?.startReveal(reduceMotion: reduceMotion)
    }

    private func installCurrentChapter(animated: Bool) {
        guard let story, story.chapters.indices.contains(chapterIndex) else { return }
        let chapter = story.chapters[chapterIndex]
        settlePendingTransition()
        let previous = chapterView
        previous?.cancelReveal()

        let newView = ReplayChapterView(chapter: chapter, story: story, index: chapterIndex, total: story.chapters.count)
        newView.wantsLayer = true
        newView.frame = stageRect
        addSubview(newView, positioned: .below, relativeTo: footer)
        chapterView = newView
        updateFooter()

        if animated, let previous {
            newView.alphaValue = 0
            newView.frame = stageRect.offsetBy(dx: 24, dy: 0)
            newView.startReveal(reduceMotion: false)
            let token = transitionToken
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.44
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                newView.animator().alphaValue = 1
                newView.animator().frame = self.stageRect
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    self?.finishTransitionIfCurrent(token: token, previous: previous)
                }
            }
            transitionTask?.cancel()
            let fallback = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 520_000_000)
                guard !Task.isCancelled, let self, self.transitionToken == token else { return }
                self.finishTransitionIfCurrent(token: token, previous: previous)
            }
            transitionTask = fallback
        } else {
            previous?.removeFromSuperview()
            newView.alphaValue = 1
            newView.frame = stageRect
            // Non-animated installation (initial entry / period reset) renders immediately at full reveal.
            newView.finishReveal()
        }
    }

    private func finishTransitionIfCurrent(token: Int, previous: ReplayChapterView?) {
        guard token == transitionToken, let current = chapterView else { return }
        transitionTask?.cancel()
        transitionTask = nil
        current.layer?.removeAllAnimations()
        current.alphaValue = 1
        current.frame = stageRect
        if let previous, previous !== current {
            previous.removeFromSuperview()
        }
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView, chapter !== current {
                chapter.cancelReveal()
                chapter.removeFromSuperview()
            }
        }
    }

    private func settlePendingTransition() {
        transitionToken += 1
        transitionTask?.cancel()
        transitionTask = nil
        guard let current = chapterView else { return }
        current.layer?.removeAllAnimations()
        current.alphaValue = 1
        current.frame = stageRect
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView, chapter !== current {
                chapter.cancelReveal()
                chapter.removeFromSuperview()
            }
        }
    }

    private func updateFooter() {
        guard let story else { return }
        let chapter = story.chapters[chapterIndex]
        footer.update(current: chapterIndex, total: story.chapters.count, chapterName: chapter.kicker,
                      chapterNames: story.chapters.map(\.kicker),
                      canPrevious: chapterIndex > 0, canNext: chapterIndex < story.chapters.count - 1)
    }

    // MARK: Test and lifecycle support

    /// Completes any in-flight transition, number reveal and artwork reveal immediately.
    func finishAnimations() {
        settlePendingTransition()
        chapterView?.finishReveal()
        chapterView?.frame = stageRect
        needsLayout = true
        layoutSubtreeIfNeeded()
        chapterView?.layoutSubtreeIfNeeded()
    }

    private func cancelAnimations() {
        transitionToken += 1
        transitionTask?.cancel()
        transitionTask = nil
        chapterView?.cancelReveal()
        chapterView?.layer?.removeAllAnimations()
        chapterView?.alphaValue = 1
        if chapterView != nil { chapterView?.frame = stageRect }
    }

    deinit {
        transitionTask?.cancel()
    }
}
