import AppKit
import QuartzCore

// MARK: - Insight card

final class InsightCardView: InsightSurfaceView {
    let insight: ListeningInsight
    let rank: Int
    let openButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .secondary)
    var onOpenReplay: ((ListeningInsight) -> Void)?

    private let presentation: InsightPresentationPayload?
    private let rankBadge: InsightBadgeLabel
    private let kindBadge: InsightBadgeLabel
    private let signalBadge: InsightBadgeLabel
    private let accentBar = NSView()
    let titleLabel: NSTextField
    let contextLabel: NSTextField
    let detailLabel: NSTextField
    let evidenceLabel: NSTextField
    let methodologyLabel: NSTextField
    let comparisonView: NSView?
    let comparisonLabel: NSTextField?
    let disclosureButton = InsightDisclosureButton()
    let disclosurePanel = NSView()
    let driversStack = NSStackView()
    private(set) var metricsView: NSView?
    private(set) var heroView: NSView?
    private(set) var visualView: NSView?
    private(set) var metalComparisonView: InsightMetalComparisonView?
    let artistsView: NSView?

    init(insight: ListeningInsight, rank: Int, periodIsPartial: Bool = false) {
        self.insight = insight
        self.rank = rank
        let presentation = insight.presentation
        self.presentation = presentation
        let headline = presentation?.statement ?? insight.title
        let kicker = presentation?.kicker ?? InsightPresentation.kindLabel(insight.kind)

        rankBadge = InsightBadgeLabel(
            text: "#\(rank)",
            textColor: rank == 1 ? .white : InsightCardTone.accentDeep,
            background: rank == 1 ? InsightCardTone.accent : InsightCardTone.accentSoft,
            font: InsightType.digits(10.5, .bold),
            horizontalInset: 8, verticalInset: 3.5
        )
        kindBadge = InsightBadgeLabel(
            text: kicker,
            textColor: InsightCardTone.accentDeep,
            background: InsightCardTone.accentSoft.withAlphaComponent(0.75)
        )
        let signalText = InsightPresentation.signalLabel(for: insight.score)
        signalBadge = InsightBadgeLabel(
            text: "● \(signalText)",
            textColor: insight.score >= 55 ? InsightCardTone.positiveInk : InsightCardTone.secondary,
            background: insight.score >= 55 ? InsightCardTone.positiveFill : InsightCardTone.neutralFill,
            font: InsightType.system(10.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )

        titleLabel = NSTextField(labelWithString: headline)
        contextLabel = NSTextField(labelWithString: presentation?.context ?? "")
        detailLabel = NSTextField(wrappingLabelWithString: insight.detail)
        evidenceLabel = NSTextField(wrappingLabelWithString: InsightPresentation.humanizedEvidence(
            InsightPresentation.displayEvidence(insight.evidence, periodIsPartial: periodIsPartial)
        ))
        methodologyLabel = NSTextField(wrappingLabelWithString: InsightPresentation.methodologyText(for: insight.kind))

        if presentation == nil,
           let comparison = InsightPresentation.displayComparison(insight.comparison, periodIsPartial: periodIsPartial) {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 9
            box.layer?.cornerCurve = .continuous
            box.translatesAutoresizingMaskIntoConstraints = false
            let bar = NSView()
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(wrappingLabelWithString: comparison)
            label.font = InsightType.system(12, .medium)
            label.textColor = InsightCardTone.accentDeep
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(bar)
            box.addSubview(label)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
                bar.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
                bar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
                bar.widthAnchor.constraint(equalToConstant: 3),
                label.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 9),
                label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14)
            ])
            comparisonView = box
            comparisonLabel = label
        } else {
            comparisonView = nil
            comparisonLabel = nil
        }

        let shareLikeArtistRows = presentation?.visual?.type == "share"
            && (presentation?.visual?.segments?.filter { $0.label != "Everyone else" }.count ?? 0) >= 3
        if !shareLikeArtistRows,
           let artists = presentation?.artists, let movers = artists.movers, !movers.isEmpty {
            artistsView = InsightArtistComparisonView(comparison: artists)
        } else {
            artistsView = nil
        }

        super.init(frame: .zero)
        cornerRadius = 16
        borderColor = InsightsTone.cardBorder
        borderWidth = 0.5
        fillColor = InsightsTone.surface
        shadowOpacity = rank == 1 ? 0.05 : 0.03

        if rank == 1 {
            accentBar.wantsLayer = true
            accentBar.layer?.cornerRadius = 1.5
            accentBar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(accentBar)
            NSLayoutConstraint.activate([
                accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
                accentBar.topAnchor.constraint(equalTo: topAnchor, constant: 18),
                accentBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
                accentBar.widthAnchor.constraint(equalToConstant: 3)
            ])
        }

        rankBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        signalBadge.translatesAutoresizingMaskIntoConstraints = false
        signalBadge.setContentHuggingPriority(.required, for: .horizontal)
        signalBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        signalBadge.toolTip = InsightPresentation.signalExplanation(for: insight.score)
        signalBadge.setAccessibilityLabel("Signal strength: \(signalText). \(InsightPresentation.signalExplanation(for: insight.score))")
        signalBadge.setAccessibilityElement(true)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(rankBadge)
        topRow.addSubview(kindBadge)
        topRow.addSubview(signalBadge)

        titleLabel.font = InsightType.system(18, .semibold)
        titleLabel.textColor = InsightCardTone.ink
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        contextLabel.font = InsightType.system(11.5, .medium)
        contextLabel.textColor = InsightCardTone.tertiary
        contextLabel.lineBreakMode = .byWordWrapping
        contextLabel.maximumNumberOfLines = 0
        contextLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contextLabel.isHidden = (presentation?.context ?? "").isEmpty

        detailLabel.font = InsightType.system(11.5, .regular)
        detailLabel.textColor = InsightCardTone.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        methodologyLabel.font = InsightType.system(11.5, .regular)
        methodologyLabel.textColor = InsightCardTone.secondary
        methodologyLabel.maximumNumberOfLines = 0
        methodologyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        evidenceLabel.font = InsightType.system(10.5, .regular)
        evidenceLabel.textColor = InsightCardTone.tertiary
        evidenceLabel.maximumNumberOfLines = 0
        evidenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        driversStack.orientation = .vertical
        driversStack.alignment = .leading
        driversStack.spacing = 6
        driversStack.translatesAutoresizingMaskIntoConstraints = false

        disclosureButton.target = self
        disclosureButton.action = #selector(toggleDisclosure)
        disclosureButton.translatesAutoresizingMaskIntoConstraints = false

        let footerNote = NSTextField(labelWithString: "Inferred from local Replay history")
        footerNote.font = InsightType.system(11, .regular)
        footerNote.textColor = InsightCardTone.tertiary
        footerNote.lineBreakMode = .byTruncatingTail
        footerNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerNote.translatesAutoresizingMaskIntoConstraints = false

        let footerRow = NSView()
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        openButton.target = self
        openButton.action = #selector(openReplay)
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.setAccessibilityLabel("Open Replay for \(InsightPresentation.periodTitle(for: insight.period))")
        openButton.toolTip = "Open Replay at \(InsightPresentation.periodTitle(for: insight.period))"
        footerRow.addSubview(footerNote)
        footerRow.addSubview(disclosureButton)
        footerRow.addSubview(openButton)
        NSLayoutConstraint.activate([
            footerNote.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor),
            footerNote.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            footerNote.trailingAnchor.constraint(lessThanOrEqualTo: disclosureButton.leadingAnchor, constant: -10),
            disclosureButton.leadingAnchor.constraint(greaterThanOrEqualTo: footerNote.trailingAnchor, constant: 10),
            disclosureButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -10),
            disclosureButton.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            openButton.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            openButton.topAnchor.constraint(equalTo: footerRow.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: footerRow.bottomAnchor)
        ])

        configureDisclosurePanel(includeDetail: presentation != nil)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        var arranged: [NSView] = [topRow, titleLabel]
        if presentation?.context?.isEmpty == false { arranged.append(contextLabel) }
        if let hero = buildHero(presentation) { arranged.append(hero) }
        if let comparisonView { arranged.append(comparisonView) }
        if let metrics = buildMetrics(presentation?.metrics ?? []) {
            metricsView = metrics
            arranged.append(metrics)
        }
        if let why = buildWhySection(presentation) { arranged.append(why) }
        if let artistsView {
            let divider = NSView()
            divider.wantsLayer = true
            divider.layer?.backgroundColor = resolvedCGColor(InsightCardTone.hairline)
            divider.translatesAutoresizingMaskIntoConstraints = false
            arranged.append(divider)
            arranged.append(artistsView)
        }
        arranged.append(footerRow)
        arranged.append(disclosurePanel)
        for view in arranged {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let hero = heroView {
            stack.setCustomSpacing(12, after: hero)
        }
        if let metrics = metricsView {
            stack.setCustomSpacing(13, after: metrics)
        }
        stack.setCustomSpacing(12, after: footerRow)
        addSubview(stack)

        let leadInset: CGFloat = rank == 1 ? 24 : 22
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),

            rankBadge.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            rankBadge.topAnchor.constraint(equalTo: topRow.topAnchor),
            rankBadge.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            kindBadge.leadingAnchor.constraint(equalTo: rankBadge.trailingAnchor, constant: 8),
            kindBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            signalBadge.leadingAnchor.constraint(greaterThanOrEqualTo: kindBadge.trailingAnchor, constant: 10),
            signalBadge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            signalBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(buildAccessibilitySummary())
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Section builders

    private func buildHero(_ presentation: InsightPresentationPayload?) -> NSView? {
        guard let presentation else { return nil }
        let lead = makeHeroLead(presentation)
        let visual = presentation.visual
        let usesComparison = visual?.type == "comparison" && presentation.comparison != nil
        if usesComparison, let comparison = presentation.comparison {
            let bars: NSView
            if let model = InsightComparisonModel(comparison: comparison), InsightMetalRuntime.isAvailable {
                let metal = InsightMetalComparisonView(comparison: comparison, model: model)
                metalComparisonView = metal
                bars = metal
            } else {
                bars = InsightComparisonBarsView(comparison: comparison)
            }
            visualView = bars
            if let lead {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 18
                row.translatesAutoresizingMaskIntoConstraints = false
                row.addArrangedSubview(lead)
                row.addArrangedSubview(bars)
                lead.setContentHuggingPriority(.required, for: .horizontal)
                lead.setContentCompressionResistancePriority(.required, for: .horizontal)
                let maxLead = lead.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
                maxLead.priority = .defaultHigh
                maxLead.isActive = true
                NSLayoutConstraint.activate([
                    bars.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
                ])
                heroView = row
                return row
            }
            heroView = bars
            return bars
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let lead {
            stack.addArrangedSubview(lead)
            if lead is InsightStatHeroView {
                lead.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            } else {
                lead.setContentHuggingPriority(.required, for: .horizontal)
                lead.setContentCompressionResistancePriority(.required, for: .horizontal)
                lead.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            }
        }
        if let visual, let content = buildVisualContent(visual, comparison: presentation.comparison) {
            if let caption = visual.caption, !caption.isEmpty {
                let captionLabel = NSTextField(labelWithString: caption)
                captionLabel.font = InsightType.system(11.5, .medium)
                captionLabel.textColor = InsightCardTone.tertiary
                captionLabel.lineBreakMode = .byTruncatingTail
                captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                stack.addArrangedSubview(captionLabel)
                captionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(content)
            content.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            visualView = content
        }
        guard !stack.arrangedSubviews.isEmpty else { return nil }
        heroView = stack
        return stack
    }

    private func makeHeroLead(_ presentation: InsightPresentationPayload) -> NSView? {
        if let delta = presentation.delta, let text = delta.text {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            let pill = InsightDeltaPill(text: text, direction: delta.direction, style: .hero, caption: delta.caption)
            stack.addArrangedSubview(pill)
            if let caption = delta.caption, !caption.isEmpty {
                let captionLabel = NSTextField(labelWithString: caption)
                captionLabel.font = InsightType.system(11.5, .medium)
                captionLabel.textColor = InsightCardTone.secondary
                captionLabel.lineBreakMode = .byTruncatingTail
                captionLabel.setContentHuggingPriority(.required, for: .horizontal)
                captionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
                stack.addArrangedSubview(captionLabel)
                captionLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            }
            return stack
        }
        if let stat = presentation.stat, let value = stat.value, let label = stat.label {
            return InsightStatHeroView(value: value, label: label, caption: stat.caption)
        }
        return nil
    }

    private func buildVisualContent(_ visual: InsightVisual, comparison: InsightComparison?) -> NSView? {
        switch visual.type {
        case "comparison":
            guard let comparison else { return nil }
            if let model = InsightComparisonModel(comparison: comparison), InsightMetalRuntime.isAvailable {
                let metal = InsightMetalComparisonView(comparison: comparison, model: model)
                metalComparisonView = metal
                return metal
            }
            return InsightComparisonBarsView(comparison: comparison)
        case "bars":
            let bars = visual.bars ?? []
            return bars.isEmpty ? nil : InsightBarsView(bars: bars)
        case "share":
            let segments = visual.segments ?? []
            return segments.isEmpty ? nil : InsightShareView(segments: segments)
        case "day_strip":
            let days = visual.days ?? []
            return days.isEmpty ? nil : InsightDayStripView(days: days, caption: visual.caption)
        case "movement":
            let rows = visual.rows ?? []
            return rows.isEmpty ? nil : InsightMovementRowsView(rows: rows)
        default:
            return nil
        }
    }

    private func buildMetrics(_ metrics: [InsightMetric]) -> NSView? {
        let rows = InsightPresentation.metricRows(metrics)
        guard !rows.isEmpty else { return nil }
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false
        for rowMetrics in rows {
            let row = NSStackView(views: rowMetrics.map { InsightMetricTile(metric: $0) })
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            container.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        }
        return container
    }

    private func buildWhySection(_ presentation: InsightPresentationPayload?) -> NSView? {
        if let drivers = presentation?.drivers, !drivers.isEmpty {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(InsightSectionLabel(text: "What stands out"))
            for text in drivers {
                let row = InsightDriverRow(text: text)
                row.translatesAutoresizingMaskIntoConstraints = false
                driversStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: driversStack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(driversStack)
            driversStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return stack
        }
        guard presentation == nil else { return nil }
        // Legacy archive fallback: show the recorded detail sentence rather than
        // raw key=value evidence.
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.addArrangedSubview(InsightSectionLabel(text: "What stands out"))
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(detailLabel)
        detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func configureDisclosurePanel(includeDetail: Bool) {
        disclosurePanel.wantsLayer = true
        disclosurePanel.layer?.cornerRadius = 10
        disclosurePanel.layer?.cornerCurve = .continuous
        disclosurePanel.layer?.borderWidth = 0.5
        disclosurePanel.translatesAutoresizingMaskIntoConstraints = false
        disclosurePanel.isHidden = true

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 7
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(InsightSectionLabel(text: "How this is derived"))
        methodologyLabel.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(methodologyLabel)
        methodologyLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        if includeDetail {
            detailLabel.translatesAutoresizingMaskIntoConstraints = false
            inner.addArrangedSubview(detailLabel)
            detailLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }
        let technicalHeader = InsightSectionLabel(text: "Technical details")
        inner.addArrangedSubview(technicalHeader)
        evidenceLabel.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(evidenceLabel)
        evidenceLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        disclosurePanel.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: disclosurePanel.leadingAnchor, constant: 13),
            inner.trailingAnchor.constraint(equalTo: disclosurePanel.trailingAnchor, constant: -13),
            inner.topAnchor.constraint(equalTo: disclosurePanel.topAnchor, constant: 11),
            inner.bottomAnchor.constraint(equalTo: disclosurePanel.bottomAnchor, constant: -12)
        ])
    }

    // MARK: Disclosure + actions

    @objc private func toggleDisclosure() {
        let expanded = !disclosureButton.isExpanded
        disclosureButton.isExpanded = expanded
        disclosurePanel.isHidden = !expanded
        needsLayout = true
        superview?.needsLayout = true
    }

    @objc private func openReplay() {
        onOpenReplay?(insight)
    }

    // MARK: Metal comparison transitions

    var visibleComparisonFractions: InsightComparisonFractions? {
        guard let metalComparisonView, metalComparisonView.isVisibleOnScreen else { return nil }
        return metalComparisonView.displayedFractions
    }

    func applyComparisonMorph(from fractions: InsightComparisonFractions?, animated: Bool) {
        guard let metalComparisonView,
              let comparison = presentation?.comparison,
              let model = InsightComparisonModel(comparison: comparison) else { return }
        metalComparisonView.update(
            comparison: comparison,
            model: model,
            morphFrom: fractions,
            animated: animated
        )
    }

    // MARK: Accessibility

    private func buildAccessibilitySummary() -> String {
        var parts: [String] = ["Insight \(rank)"]
        parts.append(titleLabel.stringValue)
        if let presentation {
            if let context = presentation.context, !context.isEmpty { parts.append(context) }
            parts.append("Signal strength: \(InsightPresentation.signalLabel(for: insight.score))")
            if let delta = presentation.delta, let text = delta.text {
                parts.append("\(InsightPresentation.directionAccessibilityLabel(delta.direction)) \(text)\(delta.caption.map { ", \($0)" } ?? "")")
            }
            if let stat = presentation.stat, let value = stat.value {
                parts.append("\(stat.label ?? ""): \(value)\(stat.caption.map { ", \($0)" } ?? "")")
            }
            if let comparison = presentation.comparison {
                parts.append("\(comparison.current?.label ?? "Current") \(comparison.current?.valueText ?? ""), compared with \(comparison.prior?.label ?? "prior") \(comparison.prior?.valueText ?? "")")
            }
            for metric in presentation.metrics ?? [] {
                var text = "\(metric.label ?? ""): \(metric.value ?? "")"
                if let delta = metric.deltaText, !delta.isEmpty { text += ", \(InsightPresentation.directionAccessibilityLabel(metric.direction)) \(delta)" }
                if let caption = metric.caption, !caption.isEmpty { text += ", \(caption)" }
                parts.append(text)
            }
            if let drivers = presentation.drivers, !drivers.isEmpty {
                parts.append("What stands out: \(drivers.joined(separator: " "))")
            }
            if let artists = presentation.artists, let movers = artists.movers, !movers.isEmpty {
                parts.append("Artist comparison, \(artists.title ?? "artists"): \(movers.map { InsightArtistMoverRowView.spokenLabel(for: $0) }.joined(separator: "; "))")
            }
        } else {
            parts.append(insight.detail)
            if let comparison = comparisonLabel?.stringValue, !comparison.isEmpty { parts.append(comparison) }
            let humanEvidence = InsightPresentation.humanizedEvidence(insight.evidence)
            if humanEvidence != "Recorded from your local Replay archive." {
                parts.append(humanEvidence)
            }
        }
        parts.append("Activate How this is derived for methodology and technical details.")
        return parts.joined(separator: ". ")
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        accentBar.layer?.backgroundColor = resolvedCGColor(InsightCardTone.accent)
        comparisonView?.setLayerBackground(InsightCardTone.accentSoft)
        comparisonView?.subviews.first?.setLayerBackground(InsightCardTone.accent.withAlphaComponent(0.72))
        disclosurePanel.setLayerBackground(NSColor(hex: 0x1F1F27))
        disclosurePanel.setLayerBorder(NSColor(hex: 0x2E2E38))
        for row in driversStack.arrangedSubviews {
            (row as? InsightDriverRow)?.refreshAppearance()
        }
    }
}

// MARK: - Coverage card

final class InsightMetricView: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let barView: InsightCoverageBarView?

    init(caption: String, value: String, showBar: Bool = false) {
        self.barView = showBar ? InsightCoverageBarView() : nil
        super.init(frame: .zero)
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.75
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = InsightType.digits(19, .semibold)
        valueLabel.textColor = InsightsTone.ink
        valueLabel.stringValue = value
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var views: [NSView] = [captionLabel, valueLabel]
        if let barView {
            barView.translatesAutoresizingMaskIntoConstraints = false
            views.append(barView)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
        if let barView {
            barView.setAccessibilityLabel("\(caption) coverage")
            // The bar's width tracks the tile proportionally; its intrinsic 80pt
            // width must not impose a minimum width on the whole metrics row.
            barView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            barView.setContentHuggingPriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                barView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.72),
                barView.heightAnchor.constraint(equalToConstant: 4)
            ])
        }
        setAccessibilityLabel("\(caption), \(value)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(caption: String, value: String, barFraction: Double? = nil, isPartial: Bool = false) {
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.75
        ])
        valueLabel.stringValue = value
        if let barFraction, let barView {
            barView.setAccessibilityLabel("\(caption) coverage")
            barView.fraction = barFraction
            barView.isPartial = isPartial
        }
        setAccessibilityLabel("\(caption), \(value)")
    }
}

final class InsightCoverageCard: InsightSurfaceView {
    let periodLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    private let eyebrowLabel = NSTextField(labelWithString: "")
    private let partialBadge = InsightBadgeLabel(
        text: "Partial",
        textColor: InsightsTone.partialText,
        background: InsightsTone.partialBg
    )
    private let recordedMetric = InsightMetricView(caption: "Recorded", value: "0m")
    private let activeMetric = InsightMetricView(caption: "Active days", value: "0 / 0", showBar: true)
    private let playsMetric = InsightMetricView(caption: "Plays", value: "0")
    private let artistsMetric = InsightMetricView(caption: "Artists", value: "0")
    private let songsMetric = InsightMetricView(caption: "Songs", value: "0")
    private let gapNoteLabel = NSTextField(labelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private let sourceRow = NSView()
    private var compactMode = false
    private var stackTopConstraint: NSLayoutConstraint?
    private var stackBottomConstraint: NSLayoutConstraint?
    private let stack = NSStackView()
    private(set) var coverage: InsightCoverage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightsTone.surface
        borderColor = InsightsTone.cardBorder
        borderWidth = 0.5
        shadowOpacity = 0.03

        eyebrowLabel.attributedStringValue = NSAttributedString(string: "RECORDED COVERAGE · DAILY TRACKS", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.85
        ])

        periodLabel.font = InsightType.system(18, .semibold)
        periodLabel.textColor = InsightsTone.ink
        periodLabel.setContentHuggingPriority(.required, for: .horizontal)
        periodLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        partialBadge.translatesAutoresizingMaskIntoConstraints = false
        partialBadge.setContentHuggingPriority(.required, for: .horizontal)
        partialBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        rangeLabel.font = InsightType.system(12.5, .medium)
        rangeLabel.textColor = InsightsTone.secondary
        rangeLabel.alignment = .right
        rangeLabel.lineBreakMode = .byTruncatingTail
        rangeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(periodLabel)
        topRow.addSubview(partialBadge)
        topRow.addSubview(rangeLabel)

        let metricsRow = NSStackView(views: [recordedMetric, activeMetric, playsMetric, artistsMetric, songsMetric])
        metricsRow.orientation = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.alignment = .top
        metricsRow.spacing = 14
        metricsRow.translatesAutoresizingMaskIntoConstraints = false

        gapNoteLabel.font = InsightType.system(11.5, .medium)
        gapNoteLabel.textColor = InsightsTone.secondary
        gapNoteLabel.lineBreakMode = .byTruncatingTail
        gapNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "lock.doc", accessibilityDescription: nil) ?? NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)!)
        sourceIcon.contentTintColor = InsightsTone.tertiary
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = InsightsTone.tertiary
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        sourceRow.translatesAutoresizingMaskIntoConstraints = false
        sourceRow.addSubview(sourceIcon)
        sourceRow.addSubview(sourceLabel)

        let headGroup = NSStackView(views: [eyebrowLabel, topRow])
        headGroup.orientation = .vertical
        headGroup.alignment = .leading
        headGroup.spacing = 3
        headGroup.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(headGroup)
        stack.addArrangedSubview(metricsRow)
        stack.addArrangedSubview(gapNoteLabel)
        stack.addArrangedSubview(divider)
        stack.addArrangedSubview(sourceRow)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.setCustomSpacing(13, after: headGroup)
        stack.setCustomSpacing(9, after: metricsRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let topConstraint = stack.topAnchor.constraint(equalTo: topAnchor, constant: 15)
        let bottomConstraint = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        stackTopConstraint = topConstraint
        stackBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            topConstraint,
            bottomConstraint,

            headGroup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            topRow.widthAnchor.constraint(equalTo: headGroup.widthAnchor),
            metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            gapNoteLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            sourceRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            periodLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            periodLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            periodLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            partialBadge.leadingAnchor.constraint(equalTo: periodLabel.trailingAnchor, constant: 9),
            partialBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rangeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: partialBadge.trailingAnchor, constant: 12),
            rangeLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            rangeLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),

            sourceIcon.leadingAnchor.constraint(equalTo: sourceRow.leadingAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceIcon.trailingAnchor, constant: 6),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceRow.trailingAnchor),
            sourceLabel.topAnchor.constraint(equalTo: sourceRow.topAnchor),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceRow.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCompact(_ compact: Bool) {
        guard compactMode != compact else { return }
        compactMode = compact
        eyebrowLabel.isHidden = compact
        divider.isHidden = compact
        sourceRow.isHidden = compact
        stackTopConstraint?.constant = compact ? 11 : 15
        stackBottomConstraint?.constant = compact ? -10 : -14
        stack.spacing = compact ? 7 : 11
        if let headGroup = stack.arrangedSubviews.first {
            stack.setCustomSpacing(compact ? 8 : 13, after: headGroup)
        }
        if stack.arrangedSubviews.count > 1 {
            stack.setCustomSpacing(compact ? 6 : 9, after: stack.arrangedSubviews[1])
        }
        needsLayout = true
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        divider.layer?.backgroundColor = resolvedCGColor(InsightsTone.hairline)
    }

    func update(period: ReplayPeriod, sourceSummary: String, sourceToolTip: String?) {
        let coverage = InsightCoverage(period: period)
        self.coverage = coverage
        periodLabel.stringValue = coverage.periodTitle
        rangeLabel.stringValue = coverage.rangeText
        rangeLabel.toolTip = sourceToolTip.map { "Recorded coverage · Daily Tracks\n\($0)" } ?? "Recorded coverage · Daily Tracks"
        partialBadge.isHidden = !coverage.isPartial
        partialBadge.toolTip = coverage.isPartial ? "Partial period: totals reflect recorded active days so far." : nil
        recordedMetric.update(caption: "Recorded", value: coverage.recordedText)
        activeMetric.update(caption: "Active days", value: coverage.activeDaysText, barFraction: coverage.activeFraction, isPartial: coverage.isPartial)
        playsMetric.update(caption: "Plays", value: coverage.playsText)
        artistsMetric.update(caption: "Artists", value: coverage.artistsText)
        songsMetric.update(caption: "Songs", value: coverage.songsText)
        gapNoteLabel.stringValue = coverage.coverageNote
        gapNoteLabel.textColor = coverage.activeFraction < 0.5 ? InsightsTone.partialText : InsightsTone.secondary
        sourceLabel.stringValue = sourceSummary
        sourceLabel.toolTip = sourceToolTip
        toolTip = sourceToolTip ?? sourceSummary
        let partialSpeech = coverage.isPartial ? " (partial)" : ""
        let sourceDetail = sourceToolTip ?? sourceSummary
        setAccessibilityLabel("Recorded coverage for \(coverage.periodTitle)\(partialSpeech): \(coverage.rangeText), \(coverage.recordedText) recorded, \(coverage.activeDaysText) active days, \(coverage.coverageNote), \(coverage.playsText) plays. Source: \(sourceDetail)")
    }
}
