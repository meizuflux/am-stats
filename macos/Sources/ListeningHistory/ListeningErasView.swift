import AppKit
import QuartzCore

// MARK: - Small layout aids

/// Flat metric readout: a figure, a caption, and an optional quiet note.
final class EraReadoutView: NSView {
    let captionLabel: NSTextField
    let valueLabel: NSTextField
    let noteLabel: NSTextField
    private let captionText: String

    init(caption: String, value: String = "—", note: String = "") {
        self.captionText = caption
        captionLabel = eraLabel(caption, font: EraType.text(11.5, .regular), color: EraPalette.ash)
        valueLabel = eraLabel(value, font: EraType.figures(19, .semibold), color: EraPalette.paper)
        noteLabel = eraLabel(note, font: EraType.text(11, .regular), color: EraPalette.ashDim)
        super.init(frame: .zero)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.toolTip = caption
        noteLabel.isHidden = note.isEmpty
        let stack = NSStackView(views: [valueLabel, captionLabel, noteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setCustomSpacing(3, after: valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            noteLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateAccessibility(caption: caption, value: value, note: note)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String, note: String = "", caption: String? = nil) {
        let resolvedCaption = caption ?? captionText
        valueLabel.stringValue = value
        captionLabel.stringValue = resolvedCaption
        noteLabel.stringValue = note
        noteLabel.isHidden = note.isEmpty
        updateAccessibility(caption: resolvedCaption, value: value, note: note)
    }

    private func updateAccessibility(caption: String, value: String, note: String) {
        let base = "\(caption): \(value)"
        setAccessibilityLabel(note.isEmpty ? base : "\(base), \(note)")
    }
}

/// Responsive flat grid for readouts or key/value rows. No boxes, just spacing.
final class EraResponsiveGridView: NSView {
    private struct ItemConstraints {
        let leading: NSLayoutConstraint
        let top: NSLayoutConstraint
        let width: NSLayoutConstraint
        let height: NSLayoutConstraint
    }

    private var items: [NSView] = []
    private var itemConstraints: [ItemConstraints] = []
    private let maxColumns: Int
    private let minColumnWidth: CGFloat
    private let hSpacing: CGFloat
    private let vSpacing: CGFloat
    private var cachedHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(maxColumns: Int, minColumnWidth: CGFloat, hSpacing: CGFloat = 22, vSpacing: CGFloat = 16) {
        self.maxColumns = maxColumns
        self.minColumnWidth = minColumnWidth
        self.hSpacing = hSpacing
        self.vSpacing = vSpacing
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        if views.count == items.count, zip(views, items).allSatisfy({ $0 === $1 }) { return }
        for existing in items { existing.removeFromSuperview() }
        items = views
        itemConstraints = []
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let leading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
            let top = view.topAnchor.constraint(equalTo: topAnchor, constant: 0)
            let width = view.widthAnchor.constraint(equalToConstant: 0)
            let height = view.heightAnchor.constraint(equalToConstant: 24)
            // Frame placement is driven by layoutItems(forWidth:). Keep the
            // placement constraints below required so a zero-size initial
            // pass never conflicts with the item's own content constraints.
            for constraint in [leading, top, width] {
                constraint.priority = NSLayoutConstraint.Priority(999)
                constraint.isActive = true
            }
            height.priority = NSLayoutConstraint.Priority(250)
            height.isActive = true
            itemConstraints.append(ItemConstraints(leading: leading, top: top, width: width, height: height))
        }
        needsLayout = true
        if bounds.width > 0 { layoutItems(forWidth: bounds.width) }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 { layoutItems(forWidth: bounds.width) }
    }

    private func layoutItems(forWidth width: CGFloat) {
        guard !items.isEmpty else {
            if cachedHeight != 0 {
                cachedHeight = 0
                invalidateIntrinsicContentSize()
            }
            return
        }
        let possibleCols = max(1, Int((width + hSpacing) / (minColumnWidth + hSpacing)))
        let cols: Int
        if possibleCols >= maxColumns {
            cols = maxColumns
        } else if possibleCols >= 2 {
            cols = possibleCols == 3 && maxColumns >= 4 ? 2 : possibleCols
        } else {
            cols = 1
        }
        let effectiveCols = min(cols, items.count)
        let colW = max(40, (width - CGFloat(effectiveCols - 1) * hSpacing) / CGFloat(effectiveCols))
        let rows = (items.count + effectiveCols - 1) / effectiveCols
        var y: CGFloat = 0
        for row in 0..<rows {
            var rowH: CGFloat = 0
            for col in 0..<effectiveCols {
                let idx = row * effectiveCols + col
                guard idx < items.count else { continue }
                let item = items[idx]
                let constraints = itemConstraints[idx]
                constraints.width.constant = colW
                constraints.height.isActive = false
                item.frame = NSRect(x: CGFloat(col) * (colW + hSpacing), y: y, width: colW, height: 24)
                rowH = max(rowH, ceil(item.fittingSize.height))
            }
            rowH = max(rowH, 20)
            for col in 0..<effectiveCols {
                let idx = row * effectiveCols + col
                guard idx < items.count else { continue }
                let item = items[idx]
                let constraints = itemConstraints[idx]
                let frame = NSRect(x: CGFloat(col) * (colW + hSpacing), y: y, width: colW, height: rowH)
                item.frame = frame
                constraints.leading.constant = frame.minX
                constraints.top.constant = frame.minY
                constraints.width.constant = frame.width
                constraints.height.constant = frame.height
                constraints.height.priority = NSLayoutConstraint.Priority(999)
                constraints.height.isActive = true
            }
            y += rowH + (row < rows - 1 ? vSpacing : 0)
        }
        if abs(y - cachedHeight) > 0.5 {
            cachedHeight = y
            invalidateIntrinsicContentSize()
        }
    }
}

/// Wrapping row of quiet inline facts, used in the masthead.
final class EraFlowView: NSView {
    var horizontalSpacing: CGFloat = 22
    var verticalSpacing: CGFloat = 7
    private var cachedHeight: CGFloat = 0
    private var items: [NSView] = []
    private var placements: [(leading: NSLayoutConstraint, top: NSLayoutConstraint, maxWidth: NSLayoutConstraint)] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        if views.count == items.count, zip(views, items).allSatisfy({ $0 === $1 }) { return }
        for existing in items { existing.removeFromSuperview() }
        items = views
        placements = []
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let leading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
            let top = view.topAnchor.constraint(equalTo: topAnchor, constant: 0)
            let maxWidth = view.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
            NSLayoutConstraint.activate([leading, top, maxWidth])
            placements.append((leading, top, maxWidth))
        }
        needsLayout = true
        layoutItems(forWidth: bounds.width > 0 ? bounds.width : 600)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 { layoutItems(forWidth: bounds.width) }
    }

    private func layoutItems(forWidth maxWidth: CGFloat) {
        let usable = max(40, maxWidth)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (index, item) in items.enumerated() where index < placements.count {
            let placement = placements[index]
            placement.maxWidth.constant = usable
            var size = item.fittingSize
            if size.width <= 0 || size.height <= 0 { size = item.intrinsicContentSize }
            let itemWidth = min(max(0, ceil(size.width)), usable)
            let itemHeight = max(16, ceil(size.height))
            if x > 0 && x + itemWidth > usable {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            placement.leading.constant = x
            placement.top.constant = y
            x += itemWidth + horizontalSpacing
            rowHeight = max(rowHeight, itemHeight)
        }
        let total = items.isEmpty ? 0 : y + rowHeight
        if abs(total - cachedHeight) > 0.5 {
            cachedHeight = total
            invalidateIntrinsicContentSize()
        }
    }
}

/// Two columns at wide widths, stacked at narrow widths, with an optional
/// hairline divider. Uses fitting heights so wrapping text never clips.
final class EraColumnsView: NSView {
    private struct ChildConstraints {
        let leading: NSLayoutConstraint
        let top: NSLayoutConstraint
        let width: NSLayoutConstraint?
        let height: NSLayoutConstraint
    }

    private let left: NSView
    private let right: NSView
    private let rule = HairlineView(axis: .vertical, color: EraPalette.hairline)
    private let threshold: CGFloat
    private let gap: CGFloat
    private let showsDivider: Bool
    private var cachedHeight: CGFloat = 0
    private var leftConstraints: ChildConstraints!
    private var rightConstraints: ChildConstraints!
    private var ruleConstraints: ChildConstraints!

    override var isFlipped: Bool { true }

    init(left: NSView, right: NSView, threshold: CGFloat = 560, gap: CGFloat = 36, showsDivider: Bool = false) {
        self.left = left
        self.right = right
        self.threshold = threshold
        self.gap = gap
        self.showsDivider = showsDivider
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        left.translatesAutoresizingMaskIntoConstraints = false
        right.translatesAutoresizingMaskIntoConstraints = false
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(left)
        addSubview(rule)
        addSubview(right)
        leftConstraints = pin(left)
        rightConstraints = pin(right)
        ruleConstraints = pin(rule, fixedWidth: true)
        rule.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func pin(_ child: NSView, fixedWidth: Bool = false) -> ChildConstraints {
        let leading = child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
        let top = child.topAnchor.constraint(equalTo: topAnchor, constant: 0)
        let width: NSLayoutConstraint? = fixedWidth ? nil : child.widthAnchor.constraint(equalToConstant: 0)
        let height = child.heightAnchor.constraint(equalToConstant: 0)
        var active = [leading, top, height]
        if let width { active.append(width) }
        // Frames are assigned in layout(). These constraints mirror those
        // frames below required priority so an initial zero-size pass cannot
        // conflict with the child's own content constraints.
        for constraint in active {
            constraint.priority = NSLayoutConstraint.Priority(999)
            constraint.isActive = true
        }
        height.priority = NSLayoutConstraint.Priority(250)
        return ChildConstraints(leading: leading, top: top, width: width, height: height)
    }

    private func place(_ view: NSView, constraints: ChildConstraints?, frame: NSRect) {
        view.frame = frame
        guard let constraints else { return }
        constraints.leading.constant = frame.minX
        constraints.top.constant = frame.minY
        constraints.width?.constant = frame.width
        constraints.height.constant = frame.height
        constraints.height.priority = NSLayoutConstraint.Priority(999)
        constraints.height.isActive = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    /// Resolves a wrapping stack's real height at a fixed column width.
    private func measuredHeight(of view: NSView, constraints: ChildConstraints?, width: CGFloat) -> CGFloat {
        let provisionalHeight = max(view.frame.height, 20)
        constraints?.leading.constant = 0
        constraints?.top.constant = 0
        constraints?.width?.constant = width
        constraints?.height.isActive = false
        view.frame = NSRect(x: 0, y: 0, width: width, height: provisionalHeight)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let fitted = view.fittingSize.height
        if let grid = view as? EraResponsiveGridView {
            return ceil(max(fitted, grid.fittingSize.height, 18))
        }
        return ceil(max(fitted, 18))
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let showLeft = !left.isHidden
        let showRight = !right.isHidden
        guard showLeft || showRight else {
            if cachedHeight != 0 {
                cachedHeight = 0
                invalidateIntrinsicContentSize()
            }
            return
        }
        rule.isHidden = true
        let newHeight: CGFloat
        if showLeft && showRight && bounds.width >= threshold {
            let colW = (bounds.width - gap) / 2
            let lh = measuredHeight(of: left, constraints: leftConstraints, width: colW)
            let rh = measuredHeight(of: right, constraints: rightConstraints, width: colW)
            place(left, constraints: leftConstraints, frame: NSRect(x: 0, y: 0, width: colW, height: lh))
            place(right, constraints: rightConstraints, frame: NSRect(x: colW + gap, y: 0, width: colW, height: rh))
            left.layoutSubtreeIfNeeded()
            right.layoutSubtreeIfNeeded()
            if showsDivider {
                rule.isHidden = false
                place(rule, constraints: ruleConstraints, frame: NSRect(x: colW + gap / 2, y: 2, width: 1, height: max(12, max(lh, rh) - 4)))
            }
            newHeight = max(lh, rh)
        } else {
            var y: CGFloat = 0
            if showLeft {
                let lh = measuredHeight(of: left, constraints: leftConstraints, width: bounds.width)
                place(left, constraints: leftConstraints, frame: NSRect(x: 0, y: y, width: bounds.width, height: lh))
                left.layoutSubtreeIfNeeded()
                y += lh
                if showRight { y += gap * 0.72 }
            }
            if showRight {
                let rh = measuredHeight(of: right, constraints: rightConstraints, width: bounds.width)
                place(right, constraints: rightConstraints, frame: NSRect(x: 0, y: y, width: bounds.width, height: rh))
                right.layoutSubtreeIfNeeded()
                y += rh
            }
            newHeight = y
        }
        if abs(newHeight - cachedHeight) > 0.5 {
            cachedHeight = newHeight
            invalidateIntrinsicContentSize()
        }
    }
}

// MARK: - Masthead

final class EraMastheadView: NSView {
    let titleLabel = eraLabel("Listening eras", font: EraType.display(40, .semibold), color: EraPalette.paper)
    let subtitleLabel: NSTextField
    let factsFlow = EraFlowView()
    let bottomRule = eraRule()

    init(report: ListeningErasReport) {
        subtitleLabel = eraLabel(Self.subtitle(for: report), font: EraType.text(15, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.lineBreakStrategy = .standard
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        factsFlow.setItems(Self.factLabels(for: report))

        let stack = NSStackView(views: [titleLabel, subtitleLabel, factsFlow, bottomRule])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(2, after: titleLabel)
        stack.setCustomSpacing(18, after: subtitleLabel)
        stack.setCustomSpacing(20, after: factsFlow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            subtitleLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            factsFlow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottomRule.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening eras overview")
    }

    required init?(coder: NSCoder) { fatalError() }

    static func subtitle(for report: ListeningErasReport) -> String {
        guard !report.eras.isEmpty else {
            return "A reading of where your artist mix shifted over time, written from the eras report beside your dashboard."
        }
        let eras = report.eras.count
        let eraText = eras == 1 ? "one era" : "\(eras) eras"
        if let observed = report.observedWeeks, observed > 0 {
            let weeks = ListeningErasPresentation.weekCount(observed)
            return "How your listening changed across \(weeks), cut into \(eraText) where the artist mix shifted."
        }
        return "How your listening changed over time, cut into \(eraText) where the artist mix shifted."
    }

    static func factLabels(for report: ListeningErasReport) -> [NSTextField] {
        var texts: [String] = []
        if !report.eras.isEmpty {
            let count = report.eras.count
            texts.append(count == 1 ? "1 era" : "\(count) eras")
        }
        if let observed = report.observedWeeks, let supported = report.supportedWeeks, observed > 0 {
            texts.append("\(supported) of \(observed) weeks supported")
        }
        if !report.eras.isEmpty {
            if report.gaps.isEmpty {
                texts.append("No gaps between eras")
            } else {
                let days = report.gaps.reduce(0) { $0 + $1.dayCount }
                let count = report.gaps.count
                texts.append("\(count) \(count == 1 ? "gap" : "gaps"), \(ListeningErasPresentation.dayCount(days)) unobserved")
            }
        }
        if !report.suppressedBlocks.isEmpty {
            let count = report.suppressedBlocks.count
            texts.append(count == 1 ? "1 sparse block left unmodeled" : "\(count) sparse blocks left unmodeled")
        }
        return texts.map { text in
            let label = eraLabel(text, font: EraType.text(13, .medium), color: EraPalette.ash)
            label.lineBreakMode = .byClipping
            return label
        }
    }

    func refreshAppearance() {
        titleLabel.textColor = EraPalette.paper
        subtitleLabel.textColor = EraPalette.ash
    }
}

// MARK: - Charts & rows

/// Flat key/value row for bootstrap ranges.
final class EraIntervalRowView: NSView {
    let nameLabel = eraLabel("", font: EraType.text(12.5, .regular), color: EraPalette.ash)
    let rangeLabel = eraLabel("", font: EraType.figures(12.5, .semibold), color: EraPalette.paper)
    let metricKey: String

    init(interval: ListeningErasReport.DisplayInterval) {
        metricKey = interval.key
        super.init(frame: .zero)
        nameLabel.stringValue = interval.label
        rangeLabel.stringValue = ListeningErasPresentation.intervalRange(interval)
        rangeLabel.alignment = .right
        rangeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(nameLabel)
        addSubview(rangeLabel)
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: rangeLabel.leadingAnchor, constant: -10),
            rangeLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            rangeLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(interval.label): \(rangeLabel.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        nameLabel.textColor = EraPalette.ash
        rangeLabel.textColor = EraPalette.paper
    }
}

/// One driver row: name + point change, centered diverging bar with 95%
/// confidence whisker, then a quiet plain-language detail line.
final class EraDriverRowView: NSView {
    let nameLabel = eraLabel("", font: EraType.text(13.5, .semibold), color: EraPalette.paper)
    let deltaLabel = eraLabel("", font: EraType.figures(13, .semibold), color: EraPalette.mint)
    let plotView = EraDriverPlotView()
    let detailLabel: NSTextField
    let isRising: Bool
    let driverName: String
    let deltaPP: Double

    init(driver: ListeningErasReport.Driver, isRising: Bool, maxMagnitude: Double) {
        self.isRising = isRising
        self.driverName = driver.name
        self.deltaPP = driver.deltaPP
        detailLabel = eraLabel(Self.detailText(for: driver), font: EraType.text(12, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        nameLabel.stringValue = driver.name
        nameLabel.toolTip = driver.name
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        deltaLabel.stringValue = String(format: "%+.1f points", driver.deltaPP)
        deltaLabel.textColor = isRising ? EraPalette.mint : EraPalette.coral
        deltaLabel.alignment = .right
        deltaLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        deltaLabel.setContentHuggingPriority(.required, for: .horizontal)

        plotView.delta = driver.deltaPP
        plotView.low = driver.lowPP
        plotView.high = driver.highPP
        plotView.maxMagnitude = max(maxMagnitude, 0.01)
        var plotLabel = "\(driver.name): \(isRising ? "rose" : "fell") \(String(format: "%.1f", abs(driver.deltaPP))) points"
        if let low = driver.lowPP, let high = driver.highPP {
            plotLabel += ", 95% interval \(ListeningErasPresentation.signedNumber(low)) to \(ListeningErasPresentation.signedNumber(high)) points"
        }
        plotView.setAccessibilityLabel(plotLabel)
        plotView.setAccessibilityValue(ListeningErasPresentation.signedPoints(driver.deltaPP))

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(nameLabel)
        topRow.addSubview(deltaLabel)
        addSubview(topRow)
        addSubview(plotView)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            nameLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: deltaLabel.leadingAnchor, constant: -12),
            deltaLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            deltaLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            topRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            topRow.topAnchor.constraint(equalTo: topAnchor),

            plotView.leadingAnchor.constraint(equalTo: leadingAnchor),
            plotView.trailingAnchor.constraint(equalTo: trailingAnchor),
            plotView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 5),
            plotView.heightAnchor.constraint(equalToConstant: 20),

            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: plotView.bottomAnchor, constant: 4),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    static func detailText(for driver: ListeningErasReport.Driver) -> String {
        var parts: [String] = []
        if let previous = driver.previousPlays, let current = driver.currentPlays {
            parts.append("Plays \(ListeningErasPresentation.groupedInteger(previous)) → \(ListeningErasPresentation.groupedInteger(current)).")
        }
        if let low = driver.lowPP, let high = driver.highPP {
            parts.append("95% interval \(ListeningErasPresentation.signedNumber(low)) to \(ListeningErasPresentation.signedNumber(high)) points.")
        }
        if let q = driver.qValue {
            parts.append("q \(ListeningErasPresentation.decimal(q, places: 3)).")
        }
        if let consistent = driver.chronologicalSignConsistent, !consistent {
            parts.append("The weekly sign check disagreed with this direction.")
        }
        return parts.joined(separator: " ")
    }

    func refreshAppearance() {
        nameLabel.textColor = EraPalette.paper
        deltaLabel.textColor = isRising ? EraPalette.mint : EraPalette.coral
        detailLabel.textColor = EraPalette.ash
    }
}

final class EraDriverColumnView: NSView {
    private let heading: String
    let countLabel: NSTextField
    let rowsStack = NSStackView()
    let footerLabel: NSTextField
    let emptyLabel: NSTextField
    private(set) var driverRows: [EraDriverRowView] = []
    private var cachedRows: [Int: [EraDriverRowView]] = [:]

    init(title: String) {
        self.heading = title
        countLabel = eraLabel("", font: EraType.text(12.5, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        footerLabel = eraLabel("", font: EraType.text(12, .regular), color: EraPalette.ashDim, lines: 0, breakMode: .byWordWrapping)
        emptyLabel = eraLabel("", font: EraType.text(13, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = eraLabel(title, font: EraType.text(14, .semibold), color: EraPalette.paper)
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 16
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, countLabel, rowsStack, footerLabel, emptyLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: titleLabel)
        stack.setCustomSpacing(6, after: countLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            countLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era, family: ListeningErasReport.DriverFamily?, category: String) {
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        driverRows = []

        if !era.isDetailed {
            countLabel.stringValue = ""
            countLabel.isHidden = true
            rowsStack.isHidden = true
            footerLabel.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "\(category) changes aren't included in this compact report."
            return
        }
        if era.isFirstInBlock && family == nil {
            countLabel.isHidden = true
            rowsStack.isHidden = true
            footerLabel.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "First era in its coverage block, so there's no earlier era to compare."
            return
        }
        guard let family else {
            countLabel.isHidden = true
            rowsStack.isHidden = true
            footerLabel.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "\(category) changes weren't reported in this file."
            return
        }

        let built: [EraDriverRowView]
        if let cached = cachedRows[era.index] {
            built = cached
        } else {
            let maxMag = max(family.maxAbsDeltaPP, 0.01)
            let rising = family.rising.map { EraDriverRowView(driver: $0, isRising: true, maxMagnitude: maxMag) }
            let falling = family.falling.map { EraDriverRowView(driver: $0, isRising: false, maxMagnitude: maxMag) }
            built = rising + falling
            cachedRows[era.index] = built
        }
        driverRows = built

        let countText = ListeningErasPresentation.driverCountSentence(family, category: category)
        countLabel.stringValue = countText
        countLabel.isHidden = false

        if built.isEmpty {
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = era.isFirstInBlock
                ? "First era in its coverage block, so there's no earlier era to compare."
                : "No \(category.lowercased()) changes cleared the materiality threshold."
        } else {
            rowsStack.isHidden = false
            emptyLabel.isHidden = true
            for row in built {
                rowsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
        }

        let footerText = ListeningErasPresentation.driverFooter(family, category: category)
        footerLabel.stringValue = footerText
        footerLabel.isHidden = footerText.isEmpty
    }

    func refreshAppearance() {
        countLabel.textColor = EraPalette.ash
        footerLabel.textColor = EraPalette.ashDim
        emptyLabel.textColor = EraPalette.ash
        for row in driverRows { row.refreshAppearance() }
    }
}

/// Share row: caption, entity name, percentage, and a flat share meter.
final class EraShareRowView: NSView {
    let captionLabel: NSTextField
    let nameLabel = eraLabel("", font: EraType.text(14, .semibold), color: EraPalette.paper)
    let valueLabel = eraLabel("", font: EraType.figures(13, .semibold), color: EraPalette.paper)
    let meter: EraProgressBarView
    private let caption: String
    private let fillColor: NSColor

    init(caption: String, fillColor: NSColor) {
        self.caption = caption
        self.fillColor = fillColor
        captionLabel = eraLabel(caption, font: EraType.text(11.5, .regular), color: EraPalette.ash)
        meter = EraProgressBarView(height: 5, fillColor: fillColor, trackColor: EraPalette.meterTrack)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.alignment = .right
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let nameRow = NSView()
        nameRow.translatesAutoresizingMaskIntoConstraints = false
        nameRow.addSubview(nameLabel)
        nameRow.addSubview(valueLabel)
        addSubview(captionLabel)
        addSubview(nameRow)
        addSubview(meter)

        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            captionLabel.topAnchor.constraint(equalTo: topAnchor),

            nameRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            nameRow.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 4),

            nameLabel.leadingAnchor.constraint(equalTo: nameRow.leadingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: nameRow.centerYAnchor),
            nameLabel.topAnchor.constraint(greaterThanOrEqualTo: nameRow.topAnchor),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: nameRow.bottomAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: valueLabel.leadingAnchor, constant: -10),
            valueLabel.trailingAnchor.constraint(equalTo: nameRow.trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: nameRow.centerYAnchor),

            meter.leadingAnchor.constraint(equalTo: leadingAnchor),
            meter.trailingAnchor.constraint(equalTo: trailingAnchor),
            meter.topAnchor.constraint(equalTo: nameRow.bottomAnchor, constant: 8),
            meter.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(name: String, fraction: Double) {
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        valueLabel.stringValue = ListeningErasPresentation.percent(fraction)
        meter.fraction = fraction
        meter.setAccessibilityLabel("\(caption): \(name), \(valueLabel.stringValue)")
    }

    func updateUnattributed(fraction: Double, name: String) {
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        valueLabel.stringValue = ListeningErasPresentation.percent(fraction)
        meter.fraction = fraction
        meter.setAccessibilityLabel("\(caption): \(name), \(valueLabel.stringValue)")
    }

    func refreshAppearance() {
        nameLabel.textColor = EraPalette.paper
        valueLabel.textColor = EraPalette.paper
        meter.fillColor = fillColor
    }
}

final class EraTrackRowView: NSView {
    let titleLabel = eraLabel("", font: EraType.text(13.5, .medium), color: EraPalette.paper)
    let detailLabel = eraLabel("", font: EraType.text(11.5, .regular), color: EraPalette.ashDim)
    let statsLabel = eraLabel("", font: EraType.figures(12, .regular), color: EraPalette.ash)
    let reference: String

    init(track: ListeningErasReport.Track) {
        reference = track.reference
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let title = track.linkedArtist ?? track.reference
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var detailParts: [String] = []
        if track.linkedArtist != nil { detailParts.append(track.reference) }
        detailLabel.stringValue = detailParts.joined(separator: " ")
        detailLabel.isHidden = detailParts.isEmpty
        detailLabel.lineBreakMode = .byTruncatingTail

        var stats: [String] = []
        if let plays = track.plays {
            stats.append("\(ListeningErasPresentation.groupedInteger(plays)) \(plays == 1 ? "play" : "plays")")
        }
        if let duration = track.durationMs {
            stats.append(FormatSupport.formatDuration(milliseconds: duration))
        }
        statsLabel.stringValue = stats.joined(separator: ", ")
        statsLabel.alignment = .right
        statsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statsLabel.setContentHuggingPriority(.required, for: .horizontal)

        let leftStack = NSStackView(views: [titleLabel, detailLabel])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 2
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leftStack)
        addSubview(statsLabel)

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftStack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            leftStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: statsLabel.leadingAnchor, constant: -14),
            statsLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            statsLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(title), \(detailLabel.stringValue.isEmpty ? "" : detailLabel.stringValue + ", ")\(statsLabel.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        titleLabel.textColor = EraPalette.paper
        detailLabel.textColor = EraPalette.ashDim
        statsLabel.textColor = EraPalette.ash
    }
}

// MARK: - Detail sheet

final class EraDetailView: NSView {
    let sheet = NSView()
    private let contentStack = NSStackView()

    // Header
    let titleLabel = eraLabel("", font: EraType.display(32, .semibold), color: EraPalette.paper)
    let spanLabel = eraLabel("", font: EraType.text(13.5, .regular), color: EraPalette.ash)
    let confidenceLabel = eraLabel("", font: EraType.text(13.5, .semibold), color: EraPalette.ash)
    let storyLabel: NSTextField
    let weeksReadout = EraReadoutView(caption: "Supported weeks")
    let listenedReadout = EraReadoutView(caption: "Time recorded")
    let playsReadout = EraReadoutView(caption: "Plays")
    let spanReadout = EraReadoutView(caption: "Calendar span")
    private let headerRule = eraRule()

    // What changed
    private let driversSection = NSView()
    let artistDriversColumn = EraDriverColumnView(title: "Artists")
    let genreDriversColumn = EraDriverColumnView(title: "Genres")
    let driversColumns: EraColumnsView
    let driversIntroLabel: NSTextField

    // Who you played
    let mixSection = NSView()
    let artistMixRow = EraShareRowView(caption: "Most played artist", fillColor: EraPalette.iris)
    let genreMixRow = EraShareRowView(caption: "Most played genre", fillColor: EraPalette.teal)
    let unknownArtistRow = EraShareRowView(caption: "Unknown artist share", fillColor: EraPalette.ashDim)
    let unknownGenreRow = EraShareRowView(caption: "Unknown genre share", fillColor: EraPalette.ashDim)
    let mixNotesLabel: NSTextField
    let mixEmptyLabel: NSTextField
    private let mixLeftStack = NSStackView()
    private let mixRightStack = NSStackView()
    private let mixColumns: EraColumnsView

    // Why the break
    let boundarySection = NSView()
    let summaryLabel: NSTextField
    let boundaryReadoutGrid = EraResponsiveGridView(maxColumns: 4, minColumnWidth: 122, hSpacing: 26, vSpacing: 16)
    let intervalsTitleLabel = eraLabel("95% bootstrap ranges", font: EraType.text(12.5, .semibold), color: EraPalette.ash)
    let intervalGrid = EraResponsiveGridView(maxColumns: 2, minColumnWidth: 240, hSpacing: 36, vSpacing: 4)
    let technicalLabel: NSTextField
    private(set) var boundaryReadouts: [EraReadoutView] = []
    private(set) var intervalRows: [EraIntervalRowView] = []

    // Tracks
    let tracksSection = NSView()
    let tracksStack = NSStackView()
    let tracksEmptyLabel: NSTextField
    private(set) var trackRows: [EraTrackRowView] = []

    private let midRuleA = eraRule()
    private let midRuleB = eraRule()
    private let midRuleC = eraRule()

    init() {
        storyLabel = eraLabel("", font: EraType.text(14.5, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        driversIntroLabel = eraLabel("", font: EraType.text(13, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        driversColumns = EraColumnsView(left: artistDriversColumn, right: genreDriversColumn, threshold: 540, gap: 44)
        mixNotesLabel = eraLabel("", font: EraType.text(12.5, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        mixEmptyLabel = eraLabel("", font: EraType.text(13, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        mixColumns = EraColumnsView(left: mixLeftStack, right: mixRightStack, threshold: 560, gap: 52)
        summaryLabel = eraLabel("", font: EraType.text(13.5, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        technicalLabel = eraLabel("", font: EraType.text(11.5, .regular), color: EraPalette.ashDim, lines: 0, breakMode: .byWordWrapping)
        tracksEmptyLabel = eraLabel("", font: EraType.text(13, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        sheet.wantsLayer = true
        sheet.setLayerBackground(EraPalette.sheet)
        sheet.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: trailingAnchor),
            sheet.topAnchor.constraint(equalTo: topAnchor),
            sheet.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        buildHeader()
        buildDriversSection()
        buildMixSection()
        buildBoundarySection()
        buildTracksSection()
        assemble()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func sectionTitle(_ text: String) -> NSTextField {
        let label = eraLabel(text, font: EraType.display(22, .semibold), color: EraPalette.paper)
        label.lineBreakMode = .byClipping
        return label
    }

    private func buildHeader() {
        titleLabel.toolTip = "Selected era"
        spanLabel.lineBreakMode = .byTruncatingTail
        confidenceLabel.lineBreakMode = .byTruncatingTail
        confidenceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let metaRow = NSStackView(views: [spanLabel, confidenceLabel])
        metaRow.orientation = .horizontal
        metaRow.alignment = .firstBaseline
        metaRow.spacing = 14
        metaRow.translatesAutoresizingMaskIntoConstraints = false

        let left = NSStackView(views: [titleLabel, metaRow, storyLabel])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 8
        left.setCustomSpacing(4, after: titleLabel)
        left.setCustomSpacing(12, after: metaRow)
        left.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.widthAnchor.constraint(lessThanOrEqualTo: left.widthAnchor).isActive = true
        metaRow.widthAnchor.constraint(lessThanOrEqualTo: left.widthAnchor).isActive = true
        storyLabel.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true

        let grid = EraResponsiveGridView(maxColumns: 4, minColumnWidth: 92, hSpacing: 20, vSpacing: 12)
        grid.setItems([weeksReadout, listenedReadout, playsReadout, spanReadout])
        headerReadoutGrid = grid

        let columns = EraColumnsView(left: left, right: grid, threshold: 680, gap: 40)
        headerColumns = columns
    }

    private var headerReadoutGrid: EraResponsiveGridView?
    private var headerColumns: EraColumnsView?

    private func buildDriversSection() {
        let title = sectionTitle("What changed")
        let wrap = NSStackView(views: [title, driversIntroLabel, driversColumns])
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 8
        wrap.setCustomSpacing(4, after: title)
        wrap.setCustomSpacing(20, after: driversIntroLabel)
        wrap.translatesAutoresizingMaskIntoConstraints = false
        driversSection.translatesAutoresizingMaskIntoConstraints = false
        driversSection.addSubview(wrap)
        NSLayoutConstraint.activate([
            wrap.leadingAnchor.constraint(equalTo: driversSection.leadingAnchor),
            wrap.trailingAnchor.constraint(equalTo: driversSection.trailingAnchor),
            wrap.topAnchor.constraint(equalTo: driversSection.topAnchor),
            wrap.bottomAnchor.constraint(equalTo: driversSection.bottomAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor),
            driversIntroLabel.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            driversColumns.widthAnchor.constraint(equalTo: wrap.widthAnchor)
        ])
    }

    private func buildMixSection() {
        let title = sectionTitle("Who you played")

        mixLeftStack.orientation = .vertical
        mixLeftStack.alignment = .leading
        mixLeftStack.spacing = 20
        mixLeftStack.translatesAutoresizingMaskIntoConstraints = false
        mixLeftStack.addArrangedSubview(artistMixRow)
        mixLeftStack.addArrangedSubview(genreMixRow)
        artistMixRow.widthAnchor.constraint(equalTo: mixLeftStack.widthAnchor).isActive = true
        genreMixRow.widthAnchor.constraint(equalTo: mixLeftStack.widthAnchor).isActive = true

        mixRightStack.orientation = .vertical
        mixRightStack.alignment = .leading
        mixRightStack.spacing = 20
        mixRightStack.translatesAutoresizingMaskIntoConstraints = false
        mixRightStack.addArrangedSubview(unknownArtistRow)
        mixRightStack.addArrangedSubview(unknownGenreRow)
        mixRightStack.addArrangedSubview(mixNotesLabel)
        mixRightStack.setCustomSpacing(16, after: unknownGenreRow)
        unknownArtistRow.widthAnchor.constraint(equalTo: mixRightStack.widthAnchor).isActive = true
        unknownGenreRow.widthAnchor.constraint(equalTo: mixRightStack.widthAnchor).isActive = true
        mixNotesLabel.widthAnchor.constraint(equalTo: mixRightStack.widthAnchor).isActive = true

        mixEmptyLabel.isHidden = true
        let wrap = NSStackView(views: [title, mixColumns, mixEmptyLabel])
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 8
        wrap.setCustomSpacing(20, after: title)
        wrap.setCustomSpacing(10, after: mixColumns)
        wrap.translatesAutoresizingMaskIntoConstraints = false
        mixSection.translatesAutoresizingMaskIntoConstraints = false
        mixSection.addSubview(wrap)
        NSLayoutConstraint.activate([
            wrap.leadingAnchor.constraint(equalTo: mixSection.leadingAnchor),
            wrap.trailingAnchor.constraint(equalTo: mixSection.trailingAnchor),
            wrap.topAnchor.constraint(equalTo: mixSection.topAnchor),
            wrap.bottomAnchor.constraint(equalTo: mixSection.bottomAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor),
            mixColumns.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            mixEmptyLabel.widthAnchor.constraint(equalTo: wrap.widthAnchor)
        ])
    }

    private func buildBoundarySection() {
        let title = sectionTitle("Why the break sits here")
        let wrap = NSStackView(views: [title, summaryLabel, boundaryReadoutGrid, intervalsTitleLabel, intervalGrid, technicalLabel])
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 10
        wrap.setCustomSpacing(6, after: title)
        wrap.setCustomSpacing(20, after: summaryLabel)
        wrap.setCustomSpacing(20, after: boundaryReadoutGrid)
        wrap.setCustomSpacing(10, after: intervalsTitleLabel)
        wrap.setCustomSpacing(18, after: intervalGrid)
        wrap.translatesAutoresizingMaskIntoConstraints = false
        boundarySection.translatesAutoresizingMaskIntoConstraints = false
        boundarySection.addSubview(wrap)
        NSLayoutConstraint.activate([
            wrap.leadingAnchor.constraint(equalTo: boundarySection.leadingAnchor),
            wrap.trailingAnchor.constraint(equalTo: boundarySection.trailingAnchor),
            wrap.topAnchor.constraint(equalTo: boundarySection.topAnchor),
            wrap.bottomAnchor.constraint(equalTo: boundarySection.bottomAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor),
            summaryLabel.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            boundaryReadoutGrid.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            intervalsTitleLabel.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor),
            intervalGrid.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            technicalLabel.widthAnchor.constraint(equalTo: wrap.widthAnchor)
        ])
    }

    private func buildTracksSection() {
        let title = sectionTitle("Tracks that anchor this era")
        tracksStack.orientation = .vertical
        tracksStack.alignment = .leading
        tracksStack.spacing = 12
        tracksStack.translatesAutoresizingMaskIntoConstraints = false
        let wrap = NSStackView(views: [title, tracksStack, tracksEmptyLabel])
        wrap.orientation = .vertical
        wrap.alignment = .leading
        wrap.spacing = 8
        wrap.setCustomSpacing(16, after: title)
        wrap.setCustomSpacing(10, after: tracksStack)
        wrap.translatesAutoresizingMaskIntoConstraints = false
        tracksSection.translatesAutoresizingMaskIntoConstraints = false
        tracksSection.addSubview(wrap)
        NSLayoutConstraint.activate([
            wrap.leadingAnchor.constraint(equalTo: tracksSection.leadingAnchor),
            wrap.trailingAnchor.constraint(equalTo: tracksSection.trailingAnchor),
            wrap.topAnchor.constraint(equalTo: tracksSection.topAnchor),
            wrap.bottomAnchor.constraint(equalTo: tracksSection.bottomAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: wrap.widthAnchor),
            tracksStack.widthAnchor.constraint(equalTo: wrap.widthAnchor),
            tracksEmptyLabel.widthAnchor.constraint(equalTo: wrap.widthAnchor)
        ])
    }

    private func assemble() {
        let headerContainer = NSView()
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        if let headerColumns {
            headerContainer.addSubview(headerColumns)
            NSLayoutConstraint.activate([
                headerColumns.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
                headerColumns.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
                headerColumns.topAnchor.constraint(equalTo: headerContainer.topAnchor),
                headerColumns.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor)
            ])
        }

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 26
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerContainer, headerRule, driversSection, midRuleA, mixSection, midRuleB, boundarySection, midRuleC, tracksSection] {
            contentStack.addArrangedSubview(view)
        }
        contentStack.setCustomSpacing(24, after: headerContainer)
        contentStack.setCustomSpacing(26, after: headerRule)
        contentStack.setCustomSpacing(26, after: driversSection)
        contentStack.setCustomSpacing(26, after: midRuleA)
        contentStack.setCustomSpacing(26, after: mixSection)
        contentStack.setCustomSpacing(26, after: midRuleB)
        contentStack.setCustomSpacing(26, after: boundarySection)
        contentStack.setCustomSpacing(26, after: midRuleC)
        sheet.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 30),
            contentStack.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -30),
            contentStack.topAnchor.constraint(equalTo: sheet.topAnchor, constant: 30),
            contentStack.bottomAnchor.constraint(equalTo: sheet.bottomAnchor, constant: -32)
        ])
        for view in contentStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        headerRule.heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    func update(era: ListeningErasReport.Era, previousTitle: String?) {
        titleLabel.stringValue = era.title
        titleLabel.toolTip = "\(era.title), \(era.span)"
        spanLabel.stringValue = "\(era.span)"
        spanLabel.toolTip = "\(era.span), \(ListeningErasPresentation.dayCount(era.dayCount))"
        confidenceLabel.stringValue = era.confidenceTitle
        confidenceLabel.textColor = EraPalette.confidenceInk(for: era.confidence)

        storyLabel.stringValue = Self.storyLine(for: era, previousTitle: previousTitle)

        weeksReadout.update(
            value: ListeningErasPresentation.supportedWeeksText(era),
            note: era.weekCoverageFraction.map { "\(String(format: "%.0f%%", $0 * 100)) of the span" } ?? "",
            caption: "Supported weeks"
        )
        listenedReadout.update(
            value: era.durationMs.map { FormatSupport.formatDuration(milliseconds: $0) } ?? "—",
            note: era.durationMs == nil ? "Not reported" : "",
            caption: "Time recorded"
        )
        playsReadout.update(
            value: era.plays.map { ListeningErasPresentation.groupedInteger($0) } ?? "—",
            note: era.plays == nil ? "Not reported" : "",
            caption: "Plays"
        )
        spanReadout.update(value: ListeningErasPresentation.dayCount(era.dayCount), note: "", caption: "Calendar span")

        // What changed
        artistDriversColumn.update(era: era, family: era.artists, category: "Artist")
        genreDriversColumn.update(era: era, family: era.genres, category: "Genre")
        if !era.isDetailed {
            driversIntroLabel.stringValue = "A compact report only carries dates, coverage and confidence."
        } else if era.isFirstInBlock && era.artists == nil && era.genres == nil {
            driversIntroLabel.stringValue = "There's no earlier era in this coverage block to compare against."
        } else {
            driversIntroLabel.stringValue = "Artist and genre share compared with the era before this one. Bars point to the change; the thin whisker is the 95% range."
        }

        // Who you played
        let hasLeft = era.topArtist != nil || era.topGenre != nil
        let hasRight = era.unknownArtistShare != nil || era.unknownGenreShare != nil
        artistMixRow.isHidden = era.topArtist == nil
        genreMixRow.isHidden = era.topGenre == nil
        if let artist = era.topArtist { artistMixRow.update(name: artist.name, fraction: artist.fraction) }
        if let genre = era.topGenre { genreMixRow.update(name: genre.name, fraction: genre.fraction) }
        unknownArtistRow.isHidden = era.unknownArtistShare == nil
        unknownGenreRow.isHidden = era.unknownGenreShare == nil
        if let share = era.unknownArtistShare {
            unknownArtistRow.updateUnattributed(fraction: share, name: "Not linked to a known artist")
        }
        if let share = era.unknownGenreShare {
            unknownGenreRow.updateUnattributed(fraction: share, name: "Not linked to a known genre")
        }
        let notes = ListeningErasPresentation.mixNotes(for: era)
        mixNotesLabel.stringValue = notes
        mixNotesLabel.isHidden = notes.isEmpty
        mixLeftStack.isHidden = !hasLeft
        mixRightStack.isHidden = !hasRight && notes.isEmpty
        mixColumns.isHidden = !hasLeft && !hasRight && notes.isEmpty
        let hasMix = hasLeft || hasRight || !notes.isEmpty
        mixEmptyLabel.isHidden = hasMix
        mixEmptyLabel.stringValue = "Artist and genre mix isn't included in this report."
        mixColumns.needsLayout = true

        // Why the break
        let confidenceText = ListeningErasPresentation.confidenceSentence(for: era)
        let boundaryText = ListeningErasPresentation.boundarySentence(for: era, previousTitle: previousTitle)
        let combined = NSMutableAttributedString()
        combined.append(NSAttributedString(string: confidenceText + "\n\n", attributes: [
            .font: EraType.text(14, .medium), .foregroundColor: EraPalette.paper
        ]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.lineBreakMode = .byWordWrapping
        combined.append(NSAttributedString(string: boundaryText, attributes: [
            .font: EraType.text(13.5, .regular), .foregroundColor: EraPalette.ash, .paragraphStyle: paragraph
        ]))
        summaryLabel.attributedStringValue = combined

        var readouts: [EraReadoutView] = []
        if era.isDetailed, !era.isFirstInBlock, let boundary = era.boundary {
            if let exact = boundary.recoveryExact {
                readouts.append(EraReadoutView(caption: "Break in exact week", value: ListeningErasPresentation.percent(exact)))
            }
            if let near = boundary.recoveryNear {
                readouts.append(EraReadoutView(caption: "Within one week", value: ListeningErasPresentation.percent(near)))
            }
            if let artist = boundary.hellingerArtist {
                readouts.append(EraReadoutView(caption: "Artist mix distance", value: ListeningErasPresentation.decimal(artist, places: 4), note: "0 identical, 1 nothing shared"))
            }
            if let genre = boundary.hellingerGenre {
                readouts.append(EraReadoutView(caption: "Genre mix distance", value: ListeningErasPresentation.decimal(genre, places: 4)))
            }
        }
        boundaryReadouts = readouts
        boundaryReadoutGrid.setItems(readouts)
        boundaryReadoutGrid.isHidden = readouts.isEmpty

        let intervals = ListeningErasReport.orderedIntervals(for: era)
        intervalRows = intervals.map { EraIntervalRowView(interval: $0) }
        intervalGrid.setItems(intervalRows)
        intervalsTitleLabel.isHidden = intervals.isEmpty
        intervalGrid.isHidden = intervals.isEmpty

        let technical = ListeningErasPresentation.technicalBoundaryNote(for: era)
        technicalLabel.stringValue = technical
        technicalLabel.isHidden = technical.isEmpty

        // Tracks
        for view in tracksStack.arrangedSubviews {
            tracksStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let builtTracks = era.tracks.map { EraTrackRowView(track: $0) }
        trackRows = builtTracks
        tracksStack.isHidden = builtTracks.isEmpty
        if builtTracks.isEmpty {
            tracksEmptyLabel.isHidden = false
            if !era.isDetailed {
                tracksEmptyLabel.stringValue = "Representative tracks aren't included in this compact report."
            } else {
                tracksEmptyLabel.stringValue = "No safely artist-linked tracks were reported for this era."
            }
        } else {
            tracksEmptyLabel.isHidden = true
            for (index, row) in builtTracks.enumerated() {
                tracksStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: tracksStack.widthAnchor).isActive = true
                if index < builtTracks.count - 1 {
                    let rule = eraRule(color: EraPalette.hairlineSoft)
                    rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                    tracksStack.addArrangedSubview(rule)
                    rule.widthAnchor.constraint(equalTo: tracksStack.widthAnchor).isActive = true
                }
            }
        }

        midRuleA.isHidden = !hasMix
        midRuleB.isHidden = !hasMix
        midRuleC.isHidden = false
        headerRule.isHidden = false
    }

    static func storyLine(for era: ListeningErasReport.Era, previousTitle: String?) -> String {
        let previous = previousTitle ?? "the previous era"
        let rising = (era.artists?.rising ?? []).max(by: { abs($0.deltaPP) < abs($1.deltaPP) })
        let falling = (era.artists?.falling ?? []).max(by: { abs($0.deltaPP) < abs($1.deltaPP) })
        let bigMove: (name: String, delta: Double)? = {
            if let rising, abs(rising.deltaPP) >= abs(falling?.deltaPP ?? 0) {
                return (rising.name, rising.deltaPP)
            }
            if let falling { return (falling.name, falling.deltaPP) }
            return nil
        }()

        var sentence = ""
        if let artist = era.topArtist {
            sentence = "\(artist.name) led known exposure at \(ListeningErasPresentation.percent(artist.fraction))"
            if let move = bigMove, move.name == artist.name {
                sentence += ", \(move.delta >= 0 ? "up" : "down") \(String(format: "%.1f", abs(move.delta))) points from \(previous)"
            } else if let move = bigMove {
                sentence += ", while \(move.name) \(move.delta >= 0 ? "rose" : "fell") \(String(format: "%.1f", abs(move.delta))) points from \(previous)"
            } else if let genre = era.topGenre {
                sentence += ", and \(genre.name) was the most played genre at \(ListeningErasPresentation.percent(genre.fraction))"
            }
            sentence += "."
        } else if let genre = era.topGenre {
            sentence = "\(genre.name) was the most played genre at \(ListeningErasPresentation.percent(genre.fraction))."
        } else if let move = bigMove {
            sentence = "\(move.name) \(move.delta >= 0 ? "rose" : "fell") \(String(format: "%.1f", abs(move.delta))) points from \(previous)."
        }
        if !sentence.isEmpty { return sentence }
        if !era.isDetailed {
            return "This compact report gives the span, coverage and confidence for this era."
        }
        if era.isFirstInBlock {
            return "The first modeled era in this coverage block."
        }
        return "No artist mix details were reported for this era."
    }

    func refreshAppearance() {
        sheet.setLayerBackground(EraPalette.sheet)
        titleLabel.textColor = EraPalette.paper
        spanLabel.textColor = EraPalette.ash
        storyLabel.textColor = EraPalette.ash
        driversIntroLabel.textColor = EraPalette.ash
        mixNotesLabel.textColor = EraPalette.ash
        mixEmptyLabel.textColor = EraPalette.ash
        summaryLabel.textColor = EraPalette.paper
        technicalLabel.textColor = EraPalette.ashDim
        tracksEmptyLabel.textColor = EraPalette.ash
        artistDriversColumn.refreshAppearance()
        genreDriversColumn.refreshAppearance()
        artistMixRow.refreshAppearance()
        genreMixRow.refreshAppearance()
        unknownArtistRow.refreshAppearance()
        unknownGenreRow.refreshAppearance()
        for row in intervalRows { row.refreshAppearance() }
        for row in trackRows { row.refreshAppearance() }
        needsLayout = true
    }
}

// MARK: - Coverage footer

final class EraCoverageSectionView: NSView {
    let titleLabel = eraLabel("Coverage", font: EraType.display(22, .semibold), color: EraPalette.paper)
    let sentencesLabel: NSTextField
    let keyboardHintLabel: NSTextField
    let exploratoryLabel: NSTextField

    init(report: ListeningErasReport) {
        sentencesLabel = eraLabel("", font: EraType.text(14, .regular), color: EraPalette.paper, lines: 0, breakMode: .byWordWrapping)
        keyboardHintLabel = eraLabel(ListeningErasPresentation.keyboardHint(hasEras: !report.eras.isEmpty), font: EraType.text(12.5, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        exploratoryLabel = eraLabel(ListeningErasPresentation.exploratoryNote, font: EraType.text(12.5, .regular), color: EraPalette.ashDim, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let sentenceStyle = NSMutableParagraphStyle()
        sentenceStyle.lineSpacing = 4
        sentenceStyle.lineBreakMode = .byWordWrapping
        sentencesLabel.attributedStringValue = NSAttributedString(
            string: ListeningErasPresentation.coverageSentences(for: report).joined(separator: " "),
            attributes: [.font: EraType.text(14, .regular), .foregroundColor: EraPalette.paper, .paragraphStyle: sentenceStyle]
        )
        keyboardHintLabel.isHidden = report.eras.isEmpty

        let stack = NSStackView(views: [titleLabel, sentencesLabel, keyboardHintLabel, exploratoryLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(10, after: titleLabel)
        stack.setCustomSpacing(22, after: sentencesLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            sentencesLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            keyboardHintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            exploratoryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        let fill = stack.widthAnchor.constraint(equalTo: widthAnchor)
        // Below NSLayoutPriorityWindowSizeStayPut so the 760pt reading cap
        // can never pull a wider window narrower when Eras is selected.
        fill.priority = NSLayoutConstraint.Priority(499)
        fill.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Coverage summary")
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        titleLabel.textColor = EraPalette.paper
        sentencesLabel.textColor = EraPalette.paper
        keyboardHintLabel.textColor = EraPalette.ash
        exploratoryLabel.textColor = EraPalette.ashDim
    }
}

// MARK: - Page surface

final class ListeningErasView: NSView {
    let report: ListeningErasReport
    let scrollView = NSScrollView()
    let document = FlippedView()
    let timeline: EraTimelineView
    let mastheadView: EraMastheadView
    let detailView = EraDetailView()
    let coverageSection: EraCoverageSectionView
    let emptyStateCard = NSView()
    let emptyTitleLabel = eraLabel("", font: EraType.display(28, .semibold), color: EraPalette.paper)
    let emptyDetailLabel: NSTextField

    var onSelectEra: ((ListeningErasReport.Era) -> Void)?
    private(set) var selectedIndex: Int?
    private(set) var lastTransitionAnimated = false
    private var reduceMotionOverride: Bool?
    let siblingUnreadable: Bool

    static let transitionSeconds: TimeInterval = 0.16

    static func transitionDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : transitionSeconds
    }

    var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(report: ListeningErasReport, siblingUnreadable: Bool = false) {
        self.report = report
        self.siblingUnreadable = siblingUnreadable
        self.timeline = EraTimelineView(report: report)
        self.mastheadView = EraMastheadView(report: report)
        self.coverageSection = EraCoverageSectionView(report: report)
        self.emptyDetailLabel = eraLabel("", font: EraType.text(14, .regular), color: EraPalette.ash, lines: 0, breakMode: .byWordWrapping)
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(EraPalette.night)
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

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(mastheadView)

        if report.eras.isEmpty {
            buildEmptyState()
            contentStack.addArrangedSubview(emptyStateCard)
            contentStack.setCustomSpacing(8, after: mastheadView)
        } else {
            timeline.translatesAutoresizingMaskIntoConstraints = false
            timeline.setAccessibilityHelp("Use the left and right arrow keys to move between eras.")
            contentStack.addArrangedSubview(timeline)
            contentStack.setCustomSpacing(4, after: mastheadView)
            contentStack.addArrangedSubview(detailView)
            contentStack.setCustomSpacing(0, after: timeline)
            contentStack.addArrangedSubview(coverageSection)
            contentStack.setCustomSpacing(36, after: detailView)
        }

        for view in contentStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        if !report.eras.isEmpty {
            timeline.heightAnchor.constraint(equalToConstant: EraTimelineView.preferredHeight).isActive = true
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
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -34),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1020)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = NSLayoutConstraint.Priority(999)
        fill.isActive = true
    }

    private func buildEmptyState() {
        emptyStateCard.wantsLayer = true
        emptyStateCard.translatesAutoresizingMaskIntoConstraints = false
        emptyStateCard.setAccessibilityElement(true)
        emptyStateCard.setAccessibilityRole(.group)

        let missing = report.observedWeeks == nil
        if siblingUnreadable {
            emptyTitleLabel.stringValue = "Listening eras unavailable"
            emptyDetailLabel.stringValue = "eras.json beside dashboard.json could not be read as schema version 1. Rebuild it with a matching recorded-time validation total, then reopen the app. Nothing here is estimated or filled in for you."
        } else {
            emptyTitleLabel.stringValue = missing ? "No eras report yet" : "No modeled listening eras"
            emptyDetailLabel.stringValue = missing
                ? "This dashboard doesn't have an eras.json beside it yet. Run the local eras analysis to write one, then reopen the window. Nothing here is estimated or filled in for you."
                : "The eras report has no modeled periods yet. Eras appear once the analysis finds a stretch with enough supported weeks and a clear shift in artist mix. Nothing here is filled in by guesswork."
        }
        emptyDetailLabel.maximumNumberOfLines = 0
        emptyDetailLabel.lineBreakMode = .byWordWrapping
        emptyDetailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let rule = eraRule()
        let stack = NSStackView(views: [emptyTitleLabel, emptyDetailLabel, rule])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(22, after: emptyDetailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: emptyStateCard.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: emptyStateCard.trailingAnchor),
            stack.topAnchor.constraint(equalTo: emptyStateCard.topAnchor, constant: 30),
            stack.bottomAnchor.constraint(equalTo: emptyStateCard.bottomAnchor, constant: -10),
            emptyTitleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            emptyDetailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            emptyDetailLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            rule.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    func selectEra(at index: Int, animated: Bool = true, notify: Bool = true) {
        guard report.eras.indices.contains(index) else { return }
        let changed = selectedIndex != index
        selectedIndex = index
        timeline.selectedIndex = index
        let era = report.eras[index]
        let previous = index > 0 ? report.eras[index - 1].title : nil
        detailView.update(era: era, previousTitle: previous)

        let shouldAnimate = animated && changed && Self.transitionDuration(reduceMotion: reduceMotion) > 0
        lastTransitionAnimated = shouldAnimate
        detailView.layer?.removeAnimation(forKey: "eraSelectionFade")
        detailView.alphaValue = 1
        if shouldAnimate, window != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.55
            fade.toValue = 1
            fade.duration = Self.transitionSeconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            detailView.layer?.add(fade, forKey: "eraSelectionFade")
        }
        detailView.needsLayout = true
        needsLayout = true
        if changed && notify {
            onSelectEra?(era)
        }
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

extension ListeningErasView {
    func refreshAppearance() {
        setLayerBackground(EraPalette.night)
        mastheadView.refreshAppearance()
        detailView.refreshAppearance()
        coverageSection.refreshAppearance()
        emptyTitleLabel.textColor = EraPalette.paper
        emptyDetailLabel.textColor = EraPalette.ash
        timeline.needsDisplay = true
        needsDisplay = true
    }
}
