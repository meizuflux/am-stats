import AppKit
import QuartzCore

/// Immersive, chaptered listening-history story deck.
/// Owns only its own surface; the host controls placement and outer navigation.
final class ReplayView: NSView {
    let archive: ReplayArchive
    let insights: [ListeningInsight]
    let periodIndex: ReplayPeriodIndex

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

    /// Direction of the page turn. Forward/back move horizontally with the
    /// reading direction; a period switch settles vertically in place.
    private enum PageTurn { case forward, backward, period }

    init(archive: ReplayArchive, insights: [ListeningInsight], initialPeriod: String? = nil) {
        self.archive = archive
        self.insights = insights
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaintForAppearance(in: self)
    }

    /// Dynamic palette colors resolve at draw time; repaint every custom-drawn
    /// descendant so light/dark switches update the whole deck without rebuilding.
    private func repaintForAppearance(in view: NSView) {
        view.needsDisplay = true
        for subview in view.subviews {
            repaintForAppearance(in: subview)
        }
    }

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
        let top: CGFloat = h >= 700 ? 24 : 14
        let contentW = max(100, w - margin * 2)
        let monthCount = periodIndex.option(forYear: selectedYear)?.months.count ?? 0
        let headerH = ReplayHeaderView.requiredHeight(width: contentW, monthCount: monthCount)
        let footerH: CGFloat = 60
        let bottom: CGFloat = h >= 700 ? 20 : 12
        let headerRect = CGRect(x: margin, y: top, width: contentW, height: headerH)
        let footerRect = CGRect(x: margin, y: h - bottom - footerH, width: contentW, height: footerH)
        let stageY = headerRect.maxY + 6
        let stageH = max(120, h - stageY - footerH - bottom - 2)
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
        let built = ReplayStoryBuilder.build(period: period, insights: insights)
        story = built
        header.update(story: built, selectedYear: selectedYear)
        needsLayout = true
        layoutSubtreeIfNeeded()
        chapterIndex = 0
        installCurrentChapter(animated: wasAnimated, turn: .period)
    }

    func nextChapter() {
        setChapter(chapterIndex + 1, animated: true, turn: .forward)
    }

    func previousChapter() {
        setChapter(chapterIndex - 1, animated: true, turn: .backward)
    }

    func jumpToChapter(_ index: Int) {
        guard index != chapterIndex else {
            replayCurrentChapter()
            return
        }
        setChapter(index, animated: true, turn: index > chapterIndex ? .forward : .backward)
    }

    func restart() {
        if chapterIndex == 0 {
            replayCurrentChapter()
        } else {
            setChapter(0, animated: true, turn: .backward)
        }
    }

    private func setChapter(_ index: Int, animated: Bool, turn: PageTurn) {
        guard let story, story.chapters.indices.contains(index) else { return }
        chapterIndex = index
        installCurrentChapter(animated: animated && !reduceMotion, turn: turn)
    }

    private func replayCurrentChapter() {
        settlePendingTransition()
        chapterView?.frame = stageRect
        chapterView?.startReveal(reduceMotion: reduceMotion)
        footer.settleProgress()
    }

    private func installCurrentChapter(animated: Bool, turn: PageTurn) {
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
        let shouldAnimate = animated && !reduceMotion
        updateFooter(animated: shouldAnimate)

        if shouldAnimate, let previous {
            // Page turn: the incoming page settles from the reading direction while
            // the outgoing page slips away. The data plate draws its marks once.
            newView.alphaValue = 1
            newView.startReveal(reduceMotion: false)
            applyPageTurn(to: newView, turn: turn, incoming: true)
            applyPageTurn(to: previous, turn: turn, incoming: false)
            let token = transitionToken
            let fallback = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 340_000_000)
                guard !Task.isCancelled, let self, self.transitionToken == token else { return }
                self.finishTransitionIfCurrent(token: token, previous: previous)
            }
            transitionTask = fallback
        } else {
            previous?.removeFromSuperview()
            newView.alphaValue = 1
            newView.layer?.removeAllAnimations()
            newView.layer?.transform = CATransform3DIdentity
            newView.layer?.opacity = 1
            newView.frame = stageRect
            // Non-animated installation (initial entry, period reset, Reduce Motion) renders immediately at full reveal.
            newView.finishReveal()
        }
    }

    private func applyPageTurn(to view: ReplayChapterView, turn: PageTurn, incoming: Bool) {
        guard let layer = view.layer else { return }
        let dx: CGFloat
        let dy: CGFloat
        let duration: CFTimeInterval
        switch turn {
        case .forward:
            dx = incoming ? 22 : -16
            dy = 0
            duration = incoming ? 0.26 : 0.18
        case .backward:
            dx = incoming ? -22 : 16
            dy = 0
            duration = incoming ? 0.26 : 0.18
        case .period:
            dx = 0
            dy = incoming ? 10 : 0
            duration = incoming ? 0.24 : 0.14
        }
        let timing = CAMediaTimingFunction(name: .easeOut)
        let group = CAAnimationGroup()
        group.duration = duration
        group.timingFunction = timing
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = incoming ? dx : 0
        move.toValue = incoming ? 0 : dx
        let lift = CABasicAnimation(keyPath: "transform.translation.y")
        lift.fromValue = incoming ? dy : 0
        lift.toValue = incoming ? 0 : dy
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = incoming ? 0 : 1
        fade.toValue = incoming ? 1 : 0
        group.animations = [move, lift, fade]
        group.isRemovedOnCompletion = incoming ? true : false
        group.fillMode = incoming ? .removed : .forwards
        layer.add(group, forKey: incoming ? "replay.page.in" : "replay.page.out")
    }

    private func finishTransitionIfCurrent(token: Int, previous: ReplayChapterView?) {
        guard token == transitionToken, let current = chapterView else { return }
        transitionTask?.cancel()
        transitionTask = nil
        current.layer?.removeAllAnimations()
        current.layer?.transform = CATransform3DIdentity
        current.layer?.opacity = 1
        current.alphaValue = 1
        current.frame = stageRect
        footer.settleProgress()
        if let previous, previous !== current {
            previous.layer?.removeAllAnimations()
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
        footer.settleProgress()
        guard let current = chapterView else { return }
        current.layer?.removeAllAnimations()
        current.layer?.transform = CATransform3DIdentity
        current.layer?.opacity = 1
        current.alphaValue = 1
        current.frame = stageRect
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView, chapter !== current {
                chapter.cancelReveal()
                chapter.removeFromSuperview()
            }
        }
    }

    private func updateFooter(animated: Bool = false) {
        guard let story else { return }
        let chapter = story.chapters[chapterIndex]
        footer.update(current: chapterIndex, total: story.chapters.count, chapterName: chapter.kicker,
                      chapterNames: story.chapters.map(\.kicker),
                      canPrevious: chapterIndex > 0, canNext: chapterIndex < story.chapters.count - 1,
                      animateProgress: animated)
    }

    // MARK: Test and lifecycle support

    /// Completes any in-flight transition, number reveal and artwork reveal immediately.
    func finishAnimations() {
        settlePendingTransition()
        footer.settleProgress()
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
        footer.settleProgress()
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView {
                chapter.cancelReveal()
                chapter.layer?.removeAllAnimations()
                chapter.layer?.transform = CATransform3DIdentity
                chapter.layer?.opacity = 1
                chapter.alphaValue = 1
            }
        }
        chapterView?.cancelReveal()
        chapterView?.layer?.removeAllAnimations()
        chapterView?.alphaValue = 1
        if chapterView != nil { chapterView?.frame = stageRect }
    }

    deinit {
        transitionTask?.cancel()
    }
}
