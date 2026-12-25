import AppKit
import QuartzCore
import simd

// MARK: - Comparison hero canvas

@MainActor
final class InsightComparisonCanvasView: InsightMetalCanvasView {
    private(set) var model: InsightComparisonModel
    private(set) var displayedPose: InsightComparisonPose
    private(set) var transition: InsightComparisonTransition?
    private(set) var transitionStartCount = 0
    private var lastAdvanceTime: TimeInterval?
    private var pausedForVisibility = false

    init(model: InsightComparisonModel) {
        self.model = model
        self.displayedPose = InsightComparisonPose(model.fractions)
        super.init(frame: .zero, background: InsightMetalPalette.surface)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("InsightComparisonCanvasView does not support NSCoder")
    }

    override var needsAnimationFrame: Bool {
        transition != nil && !pausedForVisibility
    }

    var isAnimating: Bool { transition != nil }

    var displayedFractions: InsightComparisonFractions {
        InsightComparisonFractions(current: displayedPose.current, prior: displayedPose.prior)
    }

    func setModel(_ model: InsightComparisonModel, pose: InsightComparisonPose) {
        self.model = model
        self.displayedPose = pose
        setNeedsDisplay(bounds)
    }

    func snap(model: InsightComparisonModel, pose: InsightComparisonPose) {
        if transition != nil {
            InsightMetalCoordinator.shared.removeDriver(self)
        }
        transition = nil
        pausedForVisibility = false
        lastAdvanceTime = nil
        self.model = model
        self.displayedPose = pose
        requestRedraw()
    }

    func startTransition(
        from: InsightComparisonPose,
        to: InsightComparisonPose,
        at time: TimeInterval = CACurrentMediaTime()
    ) {
        let transition = InsightComparisonTransition(from: from, to: to, startTime: time)
        guard !transition.isUnchanged else {
            snap(model: model, pose: to)
            return
        }
        self.transition = transition
        self.displayedPose = from
        self.lastAdvanceTime = time
        self.pausedForVisibility = false
        transitionStartCount += 1
        InsightMetalCoordinator.shared.addDriver(self)
        requestRedraw()
    }

    override func advanceFrame(to time: TimeInterval) {
        guard let transition else { return }
        lastAdvanceTime = time
        displayedPose = transition.pose(at: time)
        if transition.isFinished(at: time) {
            displayedPose = transition.to
            self.transition = nil
            pausedForVisibility = false
            InsightMetalCoordinator.shared.removeDriver(self)
        }
        requestRedraw()
    }

    override func pauseAnimationForVisibility() {
        guard transition != nil, !pausedForVisibility else { return }
        if let transition {
            displayedPose = transition.pose(at: lastAdvanceTime ?? transition.startTime)
        }
        pausedForVisibility = true
        InsightMetalCoordinator.shared.removeDriver(self)
    }

    override func visibilityBecameHidden() {
        pauseAnimationForVisibility()
    }

    override func visibilityBecameVisible() {
        guard pausedForVisibility, let transition else { return }
        pausedForVisibility = false
        let now = CACurrentMediaTime()
        // Resume from the frozen display pose to the truthful target.
        let resumed = InsightComparisonTransition(from: displayedPose, to: transition.to, startTime: now)
        self.transition = resumed
        self.lastAdvanceTime = now
        transitionStartCount += 1
        InsightMetalCoordinator.shared.addDriver(self)
        requestRedraw()
    }

    func geometry(size: CGSize? = nil, time: TimeInterval? = nil) -> InsightComparisonBarGeometry {
        let width = size?.width ?? bounds.width
        let pose: InsightComparisonPose
        if let time, let transition {
            pose = transition.pose(at: time)
        } else {
            pose = displayedPose
        }
        let fractions = InsightComparisonFractions(current: pose.current, prior: pose.prior)
        return InsightComparisonGeometry.barGeometry(model: model, pose: fractions, width: width)
    }

    override func makeScene(time: TimeInterval) -> InsightMetalScene {
        let pose: InsightComparisonPose
        if let transition {
            pose = transition.pose(at: time)
        } else {
            pose = displayedPose
        }
        let fractions = InsightComparisonFractions(current: pose.current, prior: pose.prior)
        let rects = InsightComparisonGeometry.makeRectInstances(
            model: model, pose: fractions, width: bounds.width
        )
        return InsightMetalScene(rects: rects, ribbons: [], busy: false)
    }
}

// MARK: - Comparison hero view (native labels + Metal bars)

@MainActor
final class InsightMetalComparisonView: NSView {
    let canvas: InsightComparisonCanvasView
    private let currentLabelField = NSTextField(labelWithString: "")
    private let currentValueField = NSTextField(labelWithString: "")
    private let priorLabelField = NSTextField(labelWithString: "")
    private let priorValueField = NSTextField(labelWithString: "")

    private(set) var comparison: InsightComparison
    private(set) var model: InsightComparisonModel
    private(set) var pendingMorph: (from: InsightComparisonPose, to: InsightComparisonPose)?
    private(set) var morphRequestCount = 0
    private(set) var snapCount = 0

    override var isFlipped: Bool { true }

    init(comparison: InsightComparison, model: InsightComparisonModel) {
        self.comparison = comparison
        self.model = model
        let canvas = InsightComparisonCanvasView(model: model)
        self.canvas = canvas
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = resolvedCGColor(InsightPalette.surface)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.topAnchor.constraint(equalTo: topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        configureLabels()
        apply(comparison: comparison)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.spokenLabel(for: comparison))
    }

    required init?(coder: NSCoder) {
        fatalError("InsightMetalComparisonView does not support NSCoder")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: InsightComparisonMetrics.panelHeight)
    }

    static func spokenLabel(for comparison: InsightComparison) -> String {
        let current = comparison.current
        let prior = comparison.prior
        return "\(current?.label ?? "Current") \(current?.valueText ?? "") compared with \(prior?.label ?? "prior") \(prior?.valueText ?? "")"
    }

    private func configureLabels() {
        let setup: (NSTextField, NSFont, NSColor, NSTextAlignment) -> Void = { field, font, color, alignment in
            field.font = font
            field.textColor = color
            field.alignment = alignment
            field.lineBreakMode = .byTruncatingTail
            field.drawsBackground = false
            field.isBezeled = false
            field.isEditable = false
            field.isSelectable = false
            field.setAccessibilityElement(false)
            field.translatesAutoresizingMaskIntoConstraints = true
            self.addSubview(field)
        }
        setup(currentLabelField, InsightType.system(11.5, .medium), InsightCardTone.secondary, .left)
        setup(currentValueField, InsightType.digits(12, .semibold), InsightCardTone.ink, .right)
        setup(priorLabelField, InsightType.system(11, .medium), InsightCardTone.tertiary, .left)
        setup(priorValueField, InsightType.digits(11, .semibold), InsightCardTone.secondary, .right)
    }

    private func apply(comparison: InsightComparison) {
        currentLabelField.stringValue = comparison.current?.label ?? "Current"
        currentValueField.stringValue = comparison.current?.valueText ?? ""
        priorLabelField.stringValue = comparison.prior?.label ?? "Prior"
        priorValueField.stringValue = comparison.prior?.valueText ?? ""
        setAccessibilityLabel(Self.spokenLabel(for: comparison))
    }

    /// Updates the rendered comparison, optionally springing from a previously
    /// visible encoded pose. When Reduce Motion is on, or the card is not on
    /// screen, the pose snaps directly to the new truthful fractions.
    func update(
        comparison: InsightComparison,
        model: InsightComparisonModel,
        morphFrom: InsightComparisonFractions?,
        animated: Bool
    ) {
        self.comparison = comparison
        self.model = model
        apply(comparison: comparison)
        let target = InsightComparisonPose(model.fractions)
        guard animated, !InsightMetalRuntime.reduceMotion,
              let morphFrom else {
            snap(to: target, model: model)
            return
        }
        let from = Self.pose(from: morphFrom)
        guard from != target else {
            snap(to: target, model: model)
            return
        }
        pendingMorph = (from, target)
        morphRequestCount += 1
        needsLayout = true
        resolvePendingMorph()
    }

    private static func pose(from fractions: InsightComparisonFractions) -> InsightComparisonPose {
        guard fractions.current.isFinite, fractions.prior.isFinite else { return .zero }
        return InsightComparisonPose(
            current: min(1, max(0, fractions.current)),
            prior: min(1, max(0, fractions.prior))
        )
    }

    private func snap(to pose: InsightComparisonPose, model: InsightComparisonModel) {
        pendingMorph = nil
        snapCount += 1
        canvas.snap(model: model, pose: pose)
    }

    private var canResolvePending: Bool {
        window != nil && bounds.width > 0.5 && bounds.height > 0.5
    }

    private var isEffectivelyVisible: Bool {
        guard window != nil, !isHiddenOrHasHiddenAncestor,
              bounds.width > 0.5, bounds.height > 0.5 else { return false }
        if let scroll = enclosingScrollView {
            let rect = convert(bounds, to: scroll.contentView)
            if !rect.intersects(scroll.contentView.bounds.insetBy(dx: 0, dy: -0.5)) { return false }
        }
        return true
    }

    private func resolvePendingMorph() {
        guard let pending = pendingMorph, canResolvePending else { return }
        pendingMorph = nil
        if isEffectivelyVisible && !InsightMetalRuntime.reduceMotion {
            canvas.setModel(model, pose: pending.from)
            canvas.startTransition(from: pending.from, to: pending.to)
        } else {
            snap(to: pending.to, model: model)
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        let m = InsightComparisonMetrics.self
        layoutLabelRow(
            label: currentLabelField, value: currentValueField, width: width, y: m.currentLabelY
        )
        layoutLabelRow(
            label: priorLabelField, value: priorValueField, width: width, y: m.priorLabelY
        )
        resolvePendingMorph()
    }

    private func layoutLabelRow(label: NSTextField, value: NSTextField, width: CGFloat, y: CGFloat) {
        // Measure with the actual font + string so the value never truncates
        // to "9…" when AppKit's intrinsic width under-reports before layout.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: value.font ?? InsightType.digits(12, .semibold),
        ]
        let valueFit = ceil((value.stringValue as NSString).size(withAttributes: attributes).width) + 8
        let valueW = min(width * 0.45, max(30, valueFit))
        value.frame = NSRect(x: width - valueW, y: y, width: valueW, height: 16)
        label.frame = NSRect(x: 0, y: y, width: max(0, width - valueW - 8), height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resolvePendingMorph()
    }

    var displayedPose: InsightComparisonPose { canvas.displayedPose }

    var currentValueText: String { currentValueField.stringValue }
    var priorValueText: String { priorValueField.stringValue }

    var isVisibleOnScreen: Bool { isEffectivelyVisible }

    var displayedFractions: InsightComparisonFractions { canvas.displayedFractions }

    var isAnimating: Bool { canvas.isAnimating }

    var transition: InsightComparisonTransition? { canvas.transition }

    var barGeometry: InsightComparisonBarGeometry {
        canvas.geometry()
    }

    func barGeometry(width: CGFloat) -> InsightComparisonBarGeometry {
        InsightComparisonGeometry.barGeometry(model: model, pose: InsightComparisonFractions(
            current: canvas.displayedPose.current, prior: canvas.displayedPose.prior
        ), width: width)
    }

    /// Drives one deterministic spring frame for tests.
    func advanceAnimation(to time: TimeInterval) {
        InsightMetalCoordinator.shared.tick(now: time)
    }
}

// MARK: - Artist flow canvas

@MainActor
final class InsightArtistFlowCanvasView: InsightMetalCanvasView {
    let model: InsightArtistFlowModel
    var highlightedIndex: Int? {
        didSet {
            guard oldValue != highlightedIndex else { return }
            requestRedraw()
        }
    }

    var onHoverIndex: ((Int?) -> Void)?
    var onKeyboardHighlight: ((Int?) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private var trackingArea: NSTrackingArea?

    init(model: InsightArtistFlowModel) {
        self.model = model
        super.init(frame: .zero, background: InsightMetalPalette.surface)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("InsightArtistFlowCanvasView does not support NSCoder")
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onFocusChange?(false)
        onKeyboardHighlight?(nil)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let count = model.ribbons.count
        guard count > 0 else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123, 126: // Left / Up
            let current = highlightedIndexForKeyboard() ?? 0
            onKeyboardHighlight?((current - 1 + count) % count)
        case 124, 125: // Right / Down
            let current = highlightedIndexForKeyboard() ?? -1
            onKeyboardHighlight?((current + 1) % count)
        case 53: // Escape
            onKeyboardHighlight?(nil)
        default:
            super.keyDown(with: event)
        }
    }

    private var currentKeyboardIndex: Int?
    private func highlightedIndexForKeyboard() -> Int? { currentKeyboardIndex }

    func setKeyboardIndex(_ index: Int?) {
        currentKeyboardIndex = index
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), bounds.width > 4, bounds.height > 4 else {
            onHoverIndex?(nil)
            return
        }
        let hit = InsightArtistFlowGeometry.hitTest(model: model, size: bounds.size, point: point)
        onHoverIndex?(hit)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverIndex?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let hit = InsightArtistFlowGeometry.hitTest(model: model, size: bounds.size, point: point) {
            onKeyboardHighlight?(hit)
        }
        super.mouseDown(with: event)
    }

    override func layout() {
        super.layout()
        requestRedraw()
    }

    override func makeScene(time: TimeInterval) -> InsightMetalScene {
        let layout = InsightArtistFlowGeometry.layout(model: model, size: bounds.size)
        let rects = InsightArtistFlowGeometry.rectInstances(
            model: model, layout: layout, highlightedIndex: highlightedIndex
        )
        let ribbons = InsightArtistFlowGeometry.ribbonInstances(
            model: model, layout: layout, highlightedIndex: highlightedIndex
        )
        return InsightMetalScene(rects: rects, ribbons: ribbons, busy: false)
    }

    func hitTestRibbon(point: CGPoint) -> Int? {
        InsightArtistFlowGeometry.hitTest(model: model, size: bounds.size, point: point)
    }
}

private func resolvedCGColor(_ color: NSColor) -> CGColor {
    color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor
}

// MARK: - Flow hover labels / tooltip

@MainActor
final class InsightFlowMoverLabelView: NSView {
    let mover: InsightArtistMover
    var onHover: ((Int?, Bool) -> Void)?
    var onOpenArtist: ((MusicRoute) -> Void)? {
        didSet { updateChevronVisibility() }
    }
    let moverIndex: Int
    private let nameField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(mover: InsightArtistMover, index: Int) {
        self.mover = mover
        self.moverIndex = index
        super.init(frame: .zero)
        nameField.stringValue = mover.name ?? ""
        nameField.font = InsightType.system(12.5, .semibold)
        nameField.textColor = InsightCardTone.ink
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setAccessibilityElement(false)
        detailField.stringValue = Self.detailText(for: mover)
        detailField.font = InsightType.digits(10.5, .medium)
        detailField.textColor = Self.detailColor(for: mover)
        detailField.lineBreakMode = .byTruncatingTail
        detailField.setAccessibilityElement(false)
        chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevronView.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevronView.contentTintColor = InsightCardTone.tertiary
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.translatesAutoresizingMaskIntoConstraints = true
        chevronView.frame = .zero
        chevronView.setAccessibilityElement(false)
        addSubview(nameField)
        addSubview(chevronView)
        addSubview(detailField)
        updateChevronVisibility()
        setAccessibilityElement(true)
        let clickable = MusicRoute.artistLink(mover.name) != nil
        setAccessibilityRole(clickable ? .button : .staticText)
        setAccessibilityLabel(InsightArtistMoverRowView.spokenLabel(for: mover))
        if clickable, let name = mover.name {
            toolTip = "Open artist page for \(name)"
        }
    }

    private func updateChevronVisibility() {
        let clickable = onOpenArtist != nil && MusicRoute.artistLink(mover.name) != nil
        chevronView.isHidden = !clickable
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    static func detailText(for mover: InsightArtistMover) -> String {
        var parts: [String] = []
        if let delta = mover.deltaText, !delta.isEmpty {
            parts.append(delta)
        } else if let share = mover.shareText, !share.isEmpty {
            parts.append(share)
        }
        let status = mover.status ?? "steady"
        if let rank = mover.rankText, !rank.isEmpty, status == "new" || status == "dropped" {
            parts.append(rank)
        } else if let share = mover.shareText, !share.isEmpty, !parts.contains(share) {
            parts.append(share)
        }
        if parts.isEmpty, let time = mover.timeText, !time.isEmpty {
            parts.append(time)
        }
        return parts.joined(separator: "  ·  ")
    }

    static func detailColor(for mover: InsightArtistMover) -> NSColor {
        switch mover.status ?? "steady" {
        case "up", "new", "top": return InsightCardTone.positiveInk
        case "down", "dropped": return InsightCardTone.negativeInk
        default: return InsightCardTone.tertiary
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let showChevron = !chevronView.isHidden
        let textWidth = showChevron ? max(0, width - 14) : width
        nameField.frame = NSRect(x: 0, y: 0, width: textWidth, height: 15)
        if showChevron {
            chevronView.frame = NSRect(x: max(0, width - 10), y: 2.5, width: 10, height: 10)
        }
        detailField.frame = NSRect(x: 0, y: 15, width: width, height: 13)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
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
        if onOpenArtist != nil && MusicRoute.artistLink(mover.name) != nil {
            nameField.textColor = InsightCardTone.accentDeep
            chevronView.contentTintColor = InsightCardTone.accentDeep
            NSCursor.pointingHand.push()
        }
        onHover?(moverIndex, true)
    }

    override func mouseExited(with event: NSEvent) {
        if onOpenArtist != nil && MusicRoute.artistLink(mover.name) != nil {
            nameField.textColor = InsightCardTone.ink
            chevronView.contentTintColor = InsightCardTone.tertiary
            NSCursor.pop()
        }
        onHover?(moverIndex, false)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local), let route = MusicRoute.artistLink(mover.name), let onOpenArtist else {
            super.mouseUp(with: event)
            return
        }
        onOpenArtist(route)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let route = MusicRoute.artistLink(mover.name), let onOpenArtist else { return false }
        onOpenArtist(route)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }
}

@MainActor
final class InsightFlowTooltipView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = resolvedCGColor(NSColor(hex: 0x2A2A2E))
        layer?.borderColor = resolvedCGColor(NSColor(hex: 0x454549))
        layer?.borderWidth = 1
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        label.font = InsightType.system(11.5, .medium)
        label.textColor = InsightCardTone.ink
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String { label.stringValue }

    func setText(_ text: String, maxWidth: CGFloat) -> CGSize {
        label.stringValue = text
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: InsightType.system(11.5, .medium),
            .paragraphStyle: style,
        ]
        let singleLine = (text as NSString).size(withAttributes: attributes)
        let width = min(maxWidth, ceil(singleLine.width) + 22)
        let labelWidth = width - 20
        let attr = NSAttributedString(string: text, attributes: attributes)
        let measured = attr.boundingRect(
            with: CGSize(width: labelWidth, height: 200),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        // Add a few points of vertical slack: NSTextField draws at the font's
        // line height (~14 pt), slightly taller than boundingRect's height.
        let height = ceil(measured.height) + 18
        label.frame = NSRect(x: 10, y: 7, width: labelWidth, height: height - 14)
        frame.size = CGSize(width: width, height: height)
        return frame.size
    }
}

final class InsightFlowFocusOutlineView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }
}

// MARK: - Artist flow view

@MainActor
final class InsightArtistFlowView: NSView {
    let model: InsightArtistFlowModel
    let movers: [InsightArtistMover]
    let canvas: InsightArtistFlowCanvasView
    var onOpenArtist: ((MusicRoute) -> Void)? {
        didSet {
            for label in rightLabels { label.onOpenArtist = onOpenArtist }
        }
    }
    private let leftLabels: [NSTextField]
    private let rightLabels: [InsightFlowMoverLabelView]
    private let tooltip = InsightFlowTooltipView(frame: .zero)
    private let focusOutline = InsightFlowFocusOutlineView(frame: .zero)

    private(set) var hoveredIndex: Int?
    private(set) var keyboardIndex: Int?
    private(set) var highlightedIndex: Int?
    private(set) var isKeyboardFocused = false

    override var isFlipped: Bool { true }

    init(model: InsightArtistFlowModel, movers: [InsightArtistMover]) {
        self.model = model
        self.movers = movers
        let canvas = InsightArtistFlowCanvasView(model: model)
        // The flow view positions its canvas manually in -layout; keep auto layout
        // from treating the canvas as an unconstrained arranged subview.
        canvas.translatesAutoresizingMaskIntoConstraints = true
        self.canvas = canvas
        self.leftLabels = model.priorSlots.map { slot in
            let field = NSTextField(labelWithString: slot.label)
            field.font = InsightType.digits(10.5, .semibold)
            field.textColor = slot.role == .entry ? InsightCardTone.apricot : InsightCardTone.secondary
            field.alignment = .right
            field.lineBreakMode = .byTruncatingTail
            field.setAccessibilityElement(false)
            return field
        }
        self.rightLabels = movers.enumerated().map { index, mover in
            InsightFlowMoverLabelView(mover: mover, index: index)
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = resolvedCGColor(InsightPalette.surface)
        addSubview(canvas)
        for field in leftLabels { addSubview(field) }
        for label in rightLabels { addSubview(label) }
        addSubview(tooltip)
        focusOutline.wantsLayer = true
        focusOutline.layer?.borderColor = resolvedCGColor(InsightCardTone.accentBright.withAlphaComponent(0.72))
        focusOutline.layer?.borderWidth = 1.5
        focusOutline.layer?.cornerRadius = 7
        focusOutline.layer?.cornerCurve = .continuous
        focusOutline.isHidden = true
        addSubview(focusOutline)

        canvas.onHoverIndex = { [weak self] index in
            self?.hoveredIndex = index
            self?.refreshHighlight()
        }
        canvas.onKeyboardHighlight = { [weak self] index in
            self?.keyboardIndex = index
            self?.canvas.setKeyboardIndex(index)
            self?.refreshHighlight()
        }
        canvas.onFocusChange = { [weak self] focused in
            self?.setKeyboardFocused(focused)
        }
        for label in rightLabels {
            label.onHover = { [weak self] index, entered in
                guard let self else { return }
                if entered {
                    self.hoveredIndex = index
                } else if self.hoveredIndex == index {
                    self.hoveredIndex = nil
                }
                self.refreshHighlight()
            }
        }
        setAccessibilityElement(false)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("InsightArtistFlowView does not support NSCoder")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: NSView.noIntrinsicMetric,
            height: InsightArtistFlowGeometry.preferredHeight(for: model)
        )
    }

    func setHoveredIndex(_ index: Int?) {
        hoveredIndex = index
        refreshHighlight()
    }

    func setKeyboardIndex(_ index: Int?) {
        keyboardIndex = index
        canvas.setKeyboardIndex(index)
        refreshHighlight()
    }

    func setKeyboardFocused(_ focused: Bool) {
        isKeyboardFocused = focused
        focusOutline.isHidden = !focused
        if !focused { keyboardIndex = nil }
        refreshHighlight()
    }

    private func refreshHighlight() {
        let effective = hoveredIndex ?? keyboardIndex
        highlightedIndex = effective
        canvas.highlightedIndex = effective
        updateTooltip(for: effective)
        updateLabelEmphasis(effective)
    }

    private func updateLabelEmphasis(_ highlighted: Int?) {
        for (index, label) in rightLabels.enumerated() {
            label.alphaValue = (highlighted == nil || highlighted == index) ? 1.0 : 0.62
        }
    }

    private func updateTooltip(for index: Int?) {
        guard let index, movers.indices.contains(index) else {
            tooltip.isHidden = true
            return
        }
        let mover = movers[index]
        let status = mover.status ?? "steady"
        let statusText: String
        switch status {
        case "up": statusText = "moved up"
        case "down": statusText = "moved down"
        case "new": statusText = "new to the top list"
        case "dropped": statusText = "left the top list"
        case "top": statusText = "top artist"
        default: statusText = "held steady"
        }
        var detailParts: [String] = []
        if let rank = mover.rankText, !rank.isEmpty { detailParts.append(rank) }
        if let share = mover.shareText, !share.isEmpty { detailParts.append(share) }
        if let delta = mover.deltaText, !delta.isEmpty { detailParts.append(delta) }
        if let time = mover.timeText, !time.isEmpty { detailParts.append(time) }
        let text = "\(mover.name ?? "") · \(statusText)\n\(detailParts.joined(separator: " · "))"
        let size = tooltip.setText(text, maxWidth: 244)
        tooltip.isHidden = false
        positionTooltip(for: index, size: size)
        tooltip.needsDisplay = true
    }

    private func positionTooltip(for index: Int, size: CGSize) {
        let layout = InsightArtistFlowGeometry.layout(model: model, size: bounds.size)
        let ribbon = model.ribbons[index]
        guard layout.rightYs.indices.contains(ribbon.currentSlot) else { return }
        let rightY = CGFloat(layout.rightYs[ribbon.currentSlot])
        let rightX = CGFloat(layout.rightX)
        var x = rightX - size.width - 34
        if x < 8 { x = rightX + 14 }
        x = min(max(8, x), max(8, bounds.width - size.width - 8))
        var y = rightY - size.height - 8
        if y < 4 { y = rightY + 8 }
        y = min(max(4, y), max(4, bounds.height - size.height - 4))
        tooltip.frame = NSRect(origin: CGPoint(x: x, y: y), size: size)
    }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        let layout = InsightArtistFlowGeometry.layout(model: model, size: bounds.size)
        let leftWidth = max(0, CGFloat(layout.leftX) - 12)
        for (slotIndex, field) in leftLabels.enumerated() where layout.leftYs.indices.contains(slotIndex) {
            let y = CGFloat(layout.leftYs[slotIndex])
            field.frame = NSRect(x: 0, y: y - 7.5, width: leftWidth, height: 15)
        }
        let rightStart = CGFloat(layout.rightX) + 12
        let rightWidth = max(0, bounds.width - rightStart - 4)
        for (index, label) in rightLabels.enumerated() {
            let ribbon = model.ribbons[index]
            guard layout.rightYs.indices.contains(ribbon.currentSlot) else { continue }
            let y = CGFloat(layout.rightYs[ribbon.currentSlot])
            label.frame = NSRect(x: rightStart, y: y - 14, width: rightWidth, height: 28)
        }
        focusOutline.frame = bounds.insetBy(dx: 0.75, dy: 0.75)
        if let highlightedIndex {
            let size = tooltip.frame.size
            positionTooltip(for: highlightedIndex, size: size)
        }
        refreshHighlight()
    }

    func hitTestRibbon(at point: CGPoint) -> Int? {
        InsightArtistFlowGeometry.hitTest(model: model, size: bounds.size, point: point)
    }

    var isTooltipVisible: Bool { !tooltip.isHidden }
    var tooltipText: String { tooltip.text }
    var tooltipFrame: NSRect { tooltip.frame }

    func setHighlightedForTesting(_ index: Int?) {
        hoveredIndex = index
        refreshHighlight()
    }
}
