import AppKit
import QuartzCore

/// Immersive, chaptered listening-history story deck.
/// Owns only its own surface; the host controls placement and outer navigation.
final class ReplayView: NSView {
    var onOpenDetail: ((MusicRoute) -> Void)?
    private var playback: Task<Void, Never>?
    var isPlaying: Bool { playback != nil }

    let archive: ReplayArchive
    let insights: [ListeningInsight]
    let periodIndex: ReplayPeriodIndex
    let sourcePath: String?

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

    init(archive: ReplayArchive, insights: [ListeningInsight], initialPeriod: String? = nil, sourcePath: String? = nil) {
        self.archive = archive
        self.insights = insights
        self.sourcePath = sourcePath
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
        footer.playButton.target = self
        footer.playButton.action = #selector(togglePlayback)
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
            pausePlayback()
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
            case 49:
                if !event.isARepeat { togglePlayback() }
                return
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
        return Layout(header: headerRect, footer: footerRect, stage: stageRect)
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
        pausePlayback()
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

    // Playback is opt-in. A manual change returns control to the reader.
    @objc func togglePlayback() {
        if isPlaying { pausePlayback(); return }
        guard chapterCount > 1 else { return }
        if chapterIndex == chapterCount - 1 { restart() }
        footer.showPlayback(true)
        playback = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(7)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard !isHiddenOrHasHiddenAncestor, window?.isVisible == true else {
                    pausePlayback()
                    return
                }
                setChapter(chapterIndex + 1, animated: true, turn: .forward)
                if chapterIndex == chapterCount - 1 { pausePlayback(); return }
            }
        }
    }

    func pausePlayback() {
        playback?.cancel()
        playback = nil
        footer.showPlayback(false)
    }

    func nextChapter() {
        pausePlayback()
        setChapter(chapterIndex + 1, animated: true, turn: .forward)
    }

    func previousChapter() {
        pausePlayback()
        setChapter(chapterIndex - 1, animated: true, turn: .backward)
    }

    func jumpToChapter(_ index: Int) {
        pausePlayback()
        guard index != chapterIndex else {
            replayCurrentChapter()
            return
        }
        setChapter(index, animated: true, turn: index > chapterIndex ? .forward : .backward)
    }

    func restart() {
        pausePlayback()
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

        let timeline = chapter.kind == .recap
            ? ReplayArtistTimeline(year: selectedPeriodKey, periods: archive.periods) : nil
        let newView = ReplayChapterView(chapter: chapter, story: story, index: chapterIndex,
                                        total: story.chapters.count, sourcePath: sourcePath, timeline: timeline)
        let open: (MusicRoute) -> Void = { [weak self] route in
            self?.pausePlayback()
            self?.onOpenDetail?(route)
        }
        newView.timelineView?.onOpenDetail = open
        newView.rankPanel?.onOpenDetail = open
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
                self.finishTransitionIfCurrent(token: token)
            }
            transitionTask = fallback
        } else {
            previous?.removeFromSuperview()
            // Non-animated installation (initial entry, period reset, Reduce Motion) renders immediately at full reveal.
            resetPresentation(of: newView)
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

    private func resetPresentation(of chapter: ReplayChapterView) {
        chapter.layer?.removeAllAnimations()
        chapter.layer?.transform = CATransform3DIdentity
        chapter.layer?.opacity = 1
        chapter.alphaValue = 1
        chapter.frame = stageRect
    }

    private func removeOtherChapters(keeping current: ReplayChapterView) {
        for subview in subviews {
            if let chapter = subview as? ReplayChapterView, chapter !== current {
                chapter.cancelReveal()
                chapter.removeFromSuperview()
            }
        }
    }

    private func finishTransitionIfCurrent(token: Int) {
        guard token == transitionToken, let current = chapterView else { return }
        transitionTask?.cancel()
        transitionTask = nil
        resetPresentation(of: current)
        footer.settleProgress()
        removeOtherChapters(keeping: current)
    }

    private func settlePendingTransition() {
        transitionToken += 1
        transitionTask?.cancel()
        transitionTask = nil
        footer.settleProgress()
        guard let current = chapterView else { return }
        resetPresentation(of: current)
        removeOtherChapters(keeping: current)
    }

    private func updateFooter(animated: Bool = false) {
        guard let story else { return }
        let chapter = story.chapters[chapterIndex]
        let names = story.chapters.map { $0.kind == .recap ? "Artist timeline" : $0.kicker }
        let currentName = chapterView?.timelineView == nil ? chapter.kicker : "Artist timeline"
        footer.update(current: chapterIndex, total: story.chapters.count, chapterName: currentName,
                      chapterNames: names,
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
        if chapterView != nil { chapterView?.frame = stageRect }
    }

    deinit {
        transitionTask?.cancel()
    }
}
