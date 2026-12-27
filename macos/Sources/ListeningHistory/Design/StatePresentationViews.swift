import AppKit
import SwiftUI

/// Shared visual grammar for empty, missing-data, corrupt, error and loading states.
enum StatePresentation {
    // Card surface grammar
    static let cardRadius: CGFloat = 20, cardBorderWidth: CGFloat = 0.5, cardShadowOpacity: Float = 0.04
    static let cardPreferredWidth: CGFloat = 480, cardMaxWidth: CGFloat = 520
    static let cardHorizontalMargin: CGFloat = 32, cardVerticalMargin: CGFloat = 24, cardPadding: CGFloat = 28
    static let stackSpacing: CGFloat = 12, commandSpacing: CGFloat = 16
    // Icon grammar
    static let iconWellSize: CGFloat = 44, iconWellRadius: CGFloat = 12, iconPointSize: CGFloat = 20
    // Command / path block grammar
    static let commandHeight: CGFloat = 44, commandRadius: CGFloat = 12, commandInset: CGFloat = 14, commandCopyInset: CGFloat = 10
    static let privacyBadge = "LOCAL · PRIVATE"
    // Shared dark tokens (resolved from existing palette)
    static let canvas = Theme.canvas, surface = Theme.surface, border = Theme.border
    static let ink = Theme.textPrimary, secondary = Theme.textSecondary, tertiary = Theme.textTertiary
    static let accent = Theme.raspberryDeep, accentSoft = Theme.raspberryTint, accentBorder = Theme.raspberryBorder
    static let badgeBackground = Theme.surfaceSubtle
    static let success = NSColor(hex: 0x7BD69F), successFill = NSColor(hex: 0x1C3226)
}

/// Symbol view whose frame matches its layout alignment rect so SF Symbol
/// alignment insets cannot push the rendered glyph outside its bounds.
final class StateSymbolView: NSImageView {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

/// Copy button with shared feedback for command and path blocks.
final class StateCopyButton: NSButton {
    let textToCopy: String
    private let idleTitle: String
    private let accessibilityText: String
    private var resetWorkItem: DispatchWorkItem?
    init(title: String = "Copy", textToCopy: String, accessibilityLabel: String) {
        self.idleTitle = title; self.textToCopy = textToCopy; self.accessibilityText = accessibilityLabel
        super.init(frame: .zero)
        wantsLayer = true; isBordered = false; bezelStyle = .inline; focusRingType = .default
        setButtonType(.momentaryChange)
        layer?.cornerRadius = 8; layer?.cornerCurve = .continuous; layer?.borderWidth = 0.5
        imagePosition = .imageLeading; imageHugsTitle = true; imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        setAccessibilityLabel(accessibilityLabel); target = self; action = #selector(copyText)
        applyState(copied: false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        NSSize(width: max(68, super.intrinsicContentSize.width + 18), height: 26)
    }
    private func applyState(copied: Bool) {
        let color = copied ? StatePresentation.success : StatePresentation.accent
        image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
        contentTintColor = color
        attributedTitle = NSAttributedString(string: copied ? "Copied" : idleTitle, attributes: [
            .font: Typography.system(11.5, .semibold), .foregroundColor: color
        ])
        setLayerBackground(copied ? StatePresentation.successFill : StatePresentation.surface)
        setLayerBorder(Theme.border)
        setAccessibilityLabel(copied ? "Copied" : accessibilityText); setAccessibilityValue(copied ? "Copied" : "")
        invalidateIntrinsicContentSize()
    }
    @objc func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents(); pasteboard.setString(textToCopy, forType: .string)
        applyState(copied: true)
        resetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.applyState(copied: false) }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

struct StatePanelAction {
    let title: String, symbolName: String?, accessibilityLabel: String?
    let style: InsightActionButton.Style
    let handler: () -> Void
    init(title: String, symbolName: String? = nil, style: InsightActionButton.Style = .primary,
         accessibilityLabel: String? = nil, handler: @escaping () -> Void) {
        self.title = title; self.symbolName = symbolName; self.style = style
        self.accessibilityLabel = accessibilityLabel; self.handler = handler
    }
}

@MainActor
final class StatePanelStore: ObservableObject {
    @Published private(set) var revision = 0
    func refresh() { revision &+= 1 }
}

/// Unified state card; page presentation centers it in a scroll-safe viewport, inline presentation fills its host.
@MainActor
final class StatePanelView: NSView {
    enum Presentation { case page, inline }
    let configurationTitle: String, configurationMessage: String, symbolName: String, commandText: String
    let isPathPresentation: Bool
    let scrollView = NSScrollView(), documentView = FlippedView()
    let card = AppSurfaceView(), iconWell = NSView(), commandBox = NSView()
    let badge: InsightBadgeLabel; let titleLabel: NSTextField
    let detailLabel: NSTextField; let commandLabel: NSTextField
    let promptLabel: NSTextField; let copyButton: StateCopyButton?; let captionLabel: NSTextField?
    private(set) var actionButtons: [InsightActionButton] = []
    private var actionHandlers: [() -> Void] = []; private let presentation: Presentation
    private let store = StatePanelStore(); private var hostingView: NSHostingView<StatePanelContentView>!
    init(title: String, message: String, symbolName: String, commandText: String = "", prompt: String? = "$",
         caption: String? = nil, copyAccessibilityLabel: String? = nil, actions: [StatePanelAction] = [],
         presentation: Presentation = .page) {
        self.configurationTitle = title; self.configurationMessage = message; self.symbolName = symbolName
        self.commandText = commandText; self.isPathPresentation = prompt == nil; self.presentation = presentation
        badge = InsightBadgeLabel(text: StatePresentation.privacyBadge, textColor: StatePresentation.secondary,
            background: StatePresentation.badgeBackground, font: Typography.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5)
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(wrappingLabelWithString: message)
        commandLabel = NSTextField(labelWithString: commandText)
        promptLabel = NSTextField(labelWithString: prompt ?? "")
        if let copyAccessibilityLabel, !commandText.isEmpty { copyButton = StateCopyButton(title: "Copy", textToCopy: commandText, accessibilityLabel: copyAccessibilityLabel) } else { copyButton = nil }
        if let caption {
            let label = NSTextField(labelWithString: "")
            label.attributedStringValue = NSAttributedString(string: caption, attributes: [
                .font: Typography.system(9.5, .semibold), .foregroundColor: StatePresentation.tertiary, .kern: 0.75
            ])
            label.lineBreakMode = .byTruncatingTail
            captionLabel = label
        } else { captionLabel = nil }
        super.init(frame: .zero); build(actions: actions)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func build(actions: [StatePanelAction]) {
        wantsLayer = true; setLayerBackground(StatePresentation.canvas); setAccessibilityElement(false)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = StatePresentation.cardRadius; card.fillColor = StatePresentation.surface
        card.borderColor = StatePresentation.border; card.borderWidth = StatePresentation.cardBorderWidth
        card.shadowOpacity = StatePresentation.cardShadowOpacity
        iconWell.wantsLayer = true; iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous; iconWell.setLayerBackground(StatePresentation.accentSoft)
        let fallback = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!
        let icon = StateSymbolView(image: NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) ?? fallback)
        icon.contentTintColor = StatePresentation.accent; icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown; icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor), icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            icon.widthAnchor.constraint(lessThanOrEqualToConstant: 26), icon.heightAnchor.constraint(lessThanOrEqualToConstant: 26)
        ])
        titleLabel.font = Typography.system(21, .bold); titleLabel.textColor = StatePresentation.ink
        titleLabel.lineBreakMode = .byWordWrapping; titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.font = Typography.system(13, .regular); detailLabel.textColor = StatePresentation.secondary
        detailLabel.maximumNumberOfLines = 0; detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if !commandText.isEmpty {
            commandLabel.font = Typography.digits(13, .semibold); commandLabel.textColor = StatePresentation.ink
            commandLabel.isSelectable = true; commandLabel.lineBreakMode = .byTruncatingMiddle
            commandLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            commandLabel.setAccessibilityLabel(isPathPresentation ? "Expected path \(commandText)" : "Run \(commandText)")
            if !isPathPresentation {
                promptLabel.font = Typography.digits(13, .semibold); promptLabel.textColor = StatePresentation.accent
                promptLabel.setAccessibilityElement(false)
            }
        }
        for (index, action) in actions.enumerated() {
            let button = InsightActionButton(title: action.title, symbolName: action.symbolName, style: action.style)
            if let label = action.accessibilityLabel { button.setAccessibilityLabel(label) }
            button.tag = index; button.target = self; button.action = #selector(runAction(_:))
            actionButtons.append(button); actionHandlers.append(action.handler)
        }
        let host = NSHostingView(rootView: StatePanelContentView(store: store, owner: self))
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentHuggingPriority(.defaultLow, for: .horizontal); host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.setContentHuggingPriority(.defaultHigh, for: .vertical); host.setContentCompressionResistancePriority(.required, for: .vertical)
        host.pin(to: card); hostingView = host
        switch presentation { case .page: buildPageLayout(); case .inline: buildInlineLayout() }
    }
    private func buildPageLayout() {
        scrollView.hasVerticalScroller = true; scrollView.autohidesScrollers = true; scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false; scrollView.borderType = .noBorder; scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false; addSubview(scrollView)
        documentView.translatesAutoresizingMaskIntoConstraints = false; scrollView.documentView = documentView; documentView.addSubview(card)
        let preferred = card.widthAnchor.constraint(equalToConstant: StatePresentation.cardPreferredWidth); preferred.priority = .defaultHigh
        let viewportHeight = documentView.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor); viewportHeight.priority = NSLayoutConstraint.Priority(250)
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            viewportHeight,
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor), scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor), scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor), documentView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: clip.topAnchor), documentView.widthAnchor.constraint(equalTo: clip.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            card.centerXAnchor.constraint(equalTo: documentView.centerXAnchor), card.centerYAnchor.constraint(equalTo: documentView.centerYAnchor),
            preferred, card.widthAnchor.constraint(lessThanOrEqualToConstant: StatePresentation.cardMaxWidth),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: documentView.leadingAnchor, constant: StatePresentation.cardHorizontalMargin),
            card.trailingAnchor.constraint(lessThanOrEqualTo: documentView.trailingAnchor, constant: -StatePresentation.cardHorizontalMargin),
            card.topAnchor.constraint(greaterThanOrEqualTo: documentView.topAnchor, constant: StatePresentation.cardVerticalMargin),
            card.bottomAnchor.constraint(lessThanOrEqualTo: documentView.bottomAnchor, constant: -StatePresentation.cardVerticalMargin)
        ])
    }
    private func buildInlineLayout() {
        addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor), card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor), card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    @objc private func runAction(_ sender: NSButton) {
        guard actionHandlers.indices.contains(sender.tag) else { return }; actionHandlers[sender.tag]()
    }
    func refreshAppearance() {
        setLayerBackground(StatePresentation.canvas); card.fillColor = StatePresentation.surface
        card.borderColor = StatePresentation.border; card.refreshAppearance()
        iconWell.setLayerBackground(StatePresentation.accentSoft); badge.refreshAppearance()
        titleLabel.textColor = StatePresentation.ink; detailLabel.textColor = StatePresentation.secondary
        promptLabel.textColor = StatePresentation.accent; commandLabel.textColor = StatePresentation.ink
        copyButton?.needsLayout = true; for button in actionButtons { button.refreshAppearance() }
        store.refresh(); hostingView?.needsDisplay = true; needsDisplay = true
    }
}

// MARK: - SwiftUI card content
@MainActor private struct StateHostedView<V: NSView>: NSViewRepresentable {
    let view: V
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? fitting.width,
                      height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? fitting.height)
    }
}

@MainActor private struct StateWrappingLabel: NSViewRepresentable {
    let label: NSTextField
    func makeNSView(context: Context) -> NSTextField { label }
    func updateNSView(_ nsView: NSTextField, context: Context) { nsView.needsLayout = true }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.preferredMaxLayoutWidth = width
        let attrHeight = ceil(nsView.attributedStringValue.boundingRect(
            with: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
        let cellHeight = nsView.cell.map {
            ceil($0.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        } ?? 0
        return CGSize(width: width, height: max(attrHeight, cellHeight))
    }
}

@MainActor private struct StateLineLabel: NSViewRepresentable {
    let label: NSTextField
    func makeNSView(context: Context) -> NSTextField { label }
    func updateNSView(_ nsView: NSTextField, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? min($0, fitting.width) : nil } ?? fitting.width
        return CGSize(width: width, height: fitting.height)
    }
}

@MainActor private struct StateCommandBlock: View {
    weak var owner: StatePanelView?
    private var copyWidth: CGFloat { max(owner?.copyButton?.intrinsicContentSize.width ?? 0, 80) }
    var body: some View {
        if let owner {
            let path = owner.isPathPresentation
            VStack(alignment: .leading, spacing: 3) {
                if path, let caption = owner.captionLabel { StateLineLabel(label: caption).fixedSize() }
                HStack(spacing: 9) {
                    if !path { StateLineLabel(label: owner.promptLabel).fixedSize() }
                    StateLineLabel(label: owner.commandLabel).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(EdgeInsets(top: path ? 8 : 0, leading: StatePresentation.commandInset, bottom: path ? 9 : 0,
                trailing: StatePresentation.commandCopyInset + (owner.copyButton == nil ? 0 : copyWidth + 10)))
            .frame(maxWidth: .infinity, minHeight: StatePresentation.commandHeight, alignment: .leading)
            .overlay(alignment: .trailing) {
                if let copyButton = owner.copyButton {
                    StateHostedView(view: copyButton).frame(width: copyWidth, height: 26)
                        .padding(.trailing, StatePresentation.commandCopyInset)
                }
            }
            .background(RoundedRectangle(cornerRadius: StatePresentation.commandRadius, style: .continuous)
                .fill(Color(nsColor: StatePresentation.accentSoft))
                .overlay(RoundedRectangle(cornerRadius: StatePresentation.commandRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: StatePresentation.accentBorder), lineWidth: 0.75)))
            .background(StateHostedView(view: owner.commandBox).frame(maxWidth: .infinity, maxHeight: .infinity))
        }
    }
}

@MainActor private struct StatePanelContentView: View {
    @ObservedObject var store: StatePanelStore
    weak var owner: StatePanelView?
    var body: some View {
        if let owner {
            VStack(alignment: .leading, spacing: StatePresentation.stackSpacing) {
                HStack(alignment: .center, spacing: 12) {
                    StateHostedView(view: owner.iconWell).frame(width: StatePresentation.iconWellSize, height: StatePresentation.iconWellSize)
                    Spacer(minLength: 0)
                    StateHostedView(view: owner.badge).fixedSize()
                }.frame(maxWidth: .infinity)
                StateWrappingLabel(label: owner.titleLabel).frame(maxWidth: .infinity, alignment: .leading)
                StateWrappingLabel(label: owner.detailLabel).frame(maxWidth: .infinity, alignment: .leading)
                if !owner.commandText.isEmpty {
                    StateCommandBlock(owner: owner).padding(.top, StatePresentation.commandSpacing - StatePresentation.stackSpacing)
                }
                if !owner.actionButtons.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(Array(owner.actionButtons.enumerated()), id: \.offset) { _, button in StateHostedView(view: button).fixedSize() }
                    }
                }
            }
            .padding(StatePresentation.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Obsidian `.loading` shimmer wells

/// One rounded skeleton shape inside an obsidian loading well, in top-left coordinates.
struct ObsidianLoadingShape: Equatable, Sendable {
    let frame: CGRect
    let cornerRadius: CGFloat
}

/// Skeleton geometry shared by Home loading states. Pure layout so it can be tested.
enum ObsidianLoadingPattern: Equatable, Sendable {
    case heatmapGrid
    case activityChart
    case rankingRows(count: Int, artworkCircular: Bool)
    case playlistRows(count: Int)

    var preferredHeight: CGFloat {
        switch self {
        case .rankingRows(let count, _):
            return CGFloat(max(0, count)) * HomeLayout.rankingRowHeight
        case .playlistRows(let count):
            let n = max(0, count)
            return n == 0 ? 0 : CGFloat(n) * 42 + CGFloat(n - 1) * 2
        case .heatmapGrid, .activityChart:
            return -1
        }
    }

    func shapes(in size: CGSize) -> [ObsidianLoadingShape] {
        let width = max(0, size.width)
        let height = max(0, size.height)
        guard width > 0, height > 0 else { return [] }
        switch self {
        case .heatmapGrid:
            return Self.heatmapShapes(width: width, height: height)
        case .activityChart:
            return Self.activityShapes(width: width, height: height)
        case .rankingRows(let count, let artworkCircular):
            return Self.rankingShapes(count: count, width: width, artworkCircular: artworkCircular)
        case .playlistRows(let count):
            return Self.playlistShapes(count: count, width: width)
        }
    }

    private static func heatmapShapes(width: CGFloat, height: CGFloat) -> [ObsidianLoadingShape] {
        let columns = 24, rows = 7
        let gap: CGFloat = width < 300 ? 1.5 : 2.2
        let cellWidth = max(2, (width - gap * CGFloat(columns - 1)) / CGFloat(columns))
        let cellHeight = max(4, (height - gap * CGFloat(rows - 1)) / CGFloat(rows))
        let radius = min(3, min(cellWidth, cellHeight) * 0.26)
        var shapes: [ObsidianLoadingShape] = []
        shapes.reserveCapacity(rows * columns)
        for day in 0..<rows {
            for hour in 0..<columns {
                let x = CGFloat(hour) * (cellWidth + gap)
                let y = CGFloat(day) * (cellHeight + gap)
                shapes.append(ObsidianLoadingShape(
                    frame: CGRect(x: x, y: y, width: cellWidth, height: cellHeight),
                    cornerRadius: radius
                ))
            }
        }
        return shapes
    }

    private static func activityShapes(width: CGFloat, height: CGFloat) -> [ObsidianLoadingShape] {
        var shapes: [ObsidianLoadingShape] = []
        for line in 1...3 {
            let y = height * CGFloat(line) / 4.0
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: 0, y: y, width: width, height: 1), cornerRadius: 0.5))
        }
        let bars = 12
        let gap = max(4, width * 0.025)
        let barWidth = max(6, (width - gap * CGFloat(bars - 1)) / CGFloat(bars))
        let fractions: [CGFloat] = [0.34, 0.56, 0.42, 0.72, 0.60, 0.46, 0.82, 0.58, 0.44, 0.66, 0.50, 0.36]
        let baseline = height - 1
        for index in 0..<bars {
            let fraction = fractions[index % fractions.count]
            let barHeight = max(8, height * 0.74 * fraction)
            let x = CGFloat(index) * (barWidth + gap)
            shapes.append(ObsidianLoadingShape(
                frame: CGRect(x: x, y: baseline - barHeight, width: barWidth, height: barHeight),
                cornerRadius: min(4, barWidth * 0.5)
            ))
        }
        return shapes
    }

    private static func rankingShapes(count: Int, width: CGFloat, artworkCircular: Bool) -> [ObsidianLoadingShape] {
        let rules = max(0, min(count, 8))
        guard rules > 0 else { return [] }
        let rowHeight = HomeLayout.rankingRowHeight
        let artwork = HomeLayout.rankingArtworkSize
        let coverX: CGFloat = 28
        let labelsX = coverX + artwork + 10
        let valueWidth: CGFloat = 44
        let valueX = max(labelsX + 24, width - 4 - valueWidth)
        let labelsWidth = max(16, valueX - 10 - labelsX)
        let titleWidth = min(labelsWidth, max(28, labelsWidth * 0.72))
        let subtitleWidth = min(labelsWidth, max(20, labelsWidth * 0.46))
        let shareWidth = max(10, width - 4 - labelsX)
        var shapes: [ObsidianLoadingShape] = []
        shapes.reserveCapacity(rules * 6)
        for index in 0..<rules {
            let top = CGFloat(index) * rowHeight
            let midY = top + rowHeight * 0.5
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: 2, y: midY - 5, width: 10, height: 10), cornerRadius: 3))
            shapes.append(ObsidianLoadingShape(
                frame: CGRect(x: coverX, y: midY - artwork * 0.5, width: artwork, height: artwork),
                cornerRadius: artworkCircular ? artwork * 0.5 : 6
            ))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: labelsX, y: midY - 13, width: titleWidth, height: 10), cornerRadius: 4))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: labelsX, y: midY + 3, width: subtitleWidth, height: 8), cornerRadius: 4))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: valueX, y: midY - 5, width: valueWidth, height: 10), cornerRadius: 4))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: labelsX, y: top + rowHeight - 7, width: shareWidth, height: 2), cornerRadius: 1))
        }
        return shapes
    }

    private static func playlistShapes(count: Int, width: CGFloat) -> [ObsidianLoadingShape] {
        let rules = max(0, min(count, 8))
        guard rules > 0 else { return [] }
        let rowHeight: CGFloat = 42
        let gap: CGFloat = 2
        let coverX: CGFloat = 28
        let coverSize: CGFloat = 32
        let labelsX: CGFloat = 70
        let durationWidth: CGFloat = 38
        let durationX = max(labelsX + 28, width - 6 - durationWidth)
        let titleWidth = min(max(20, durationX - 10 - labelsX), max(20, (durationX - 10 - labelsX) * 0.62))
        let trackWidth = max(10, width - 6 - labelsX)
        var shapes: [ObsidianLoadingShape] = []
        shapes.reserveCapacity(rules * 5)
        for index in 0..<rules {
            let top = CGFloat(index) * (rowHeight + gap)
            let midY = top + rowHeight * 0.5 - 1
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: 4, y: midY - 5, width: 12, height: 10), cornerRadius: 3))
            shapes.append(ObsidianLoadingShape(
                frame: CGRect(x: coverX, y: midY - coverSize * 0.5, width: coverSize, height: coverSize),
                cornerRadius: 6
            ))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: labelsX, y: midY - 6, width: titleWidth, height: 11), cornerRadius: 4))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: durationX, y: midY - 5, width: durationWidth, height: 10), cornerRadius: 4))
            shapes.append(ObsidianLoadingShape(frame: CGRect(x: labelsX, y: top + rowHeight - 4, width: trackWidth, height: 2), cornerRadius: 1))
        }
        return shapes
    }
}

/// Obsidian loading well: a subtle dark skeleton with a single lightweight GPU shimmer.
/// It only animates when loading in a visible window and Reduce Motion is off; otherwise
/// it renders a static well. No timers or Metal frame loops are created.
@MainActor
final class ObsidianLoadingWellView: NSView {
    static let shimmerAnimationKey = "state.loading.shimmer"

    let pattern: ObsidianLoadingPattern
    private let baseLayer = CAShapeLayer()
    private let highlightClip = CALayer()
    private let highlightMask = CAShapeLayer()
    private let highlightGradient = CAGradientLayer()
    private var isLoading = false
    private var reduceMotionOverride: Bool?
    var windowVisibleOverrideForTesting: Bool?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(pattern: ObsidianLoadingPattern, accessibilityLabel: String) {
        self.pattern = pattern
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityElement(false)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityValue("Loading")
        setAccessibilityIdentifier("state.loadingWell")

        baseLayer.fillColor = resolvedCGColor(Theme.loadingWell)
        baseLayer.strokeColor = resolvedCGColor(Theme.loadingWellBorder)
        baseLayer.lineWidth = 0.5
        baseLayer.isHidden = true

        highlightClip.masksToBounds = true
        highlightClip.isHidden = true
        highlightMask.fillColor = NSColor.white.cgColor
        highlightClip.mask = highlightMask

        highlightGradient.colors = [
            NSColor.clear.cgColor,
            Theme.loadingShimmer.cgColor,
            NSColor.clear.cgColor
        ]
        highlightGradient.locations = [0, 0.5, 1]
        highlightGradient.startPoint = CGPoint(x: 0, y: 0.5)
        highlightGradient.endPoint = CGPoint(x: 1, y: 0.5)
        highlightClip.addSublayer(highlightGradient)

        layer?.addSublayer(baseLayer)
        layer?.addSublayer(highlightClip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: pattern.preferredHeight)
    }

    override var isHidden: Bool {
        didSet { syncShimmer() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(
                self,
                selector: #selector(environmentDidChange),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.removeObserver(self, name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        workspace.addObserver(
            self,
            selector: #selector(environmentDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        syncShimmer()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { removeEnvironmentObservers() }
    }

    override func viewDidHide() { super.viewDidHide(); syncShimmer() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncShimmer() }

    private func removeEnvironmentObservers() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    @objc private func environmentDidChange() { syncShimmer() }

    /// Starts or stops the loading shimmer. Owners must only pass `true` for genuine loading.
    func setLoading(_ loading: Bool) {
        guard isLoading != loading else { return }
        isLoading = loading
        baseLayer.isHidden = !loading
        setAccessibilityElement(loading)
        syncShimmer()
    }

    /// Overrides system Reduce Motion for deterministic tests or previews.
    func setReduceMotionOverride(_ override: Bool?) {
        reduceMotionOverride = override
        syncShimmer()
    }

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? Motion.systemReduceMotion
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        for shape in pattern.shapes(in: bounds.size) {
            let rect = shape.frame
            let radius = min(shape.cornerRadius, min(rect.width, rect.height) * 0.5)
            path.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        baseLayer.frame = bounds
        baseLayer.path = path
        highlightClip.frame = bounds
        highlightMask.frame = bounds
        highlightMask.path = path
        let bandWidth = max(48, bounds.width * 0.55)
        highlightGradient.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bounds.height)
        highlightGradient.position = CGPoint(x: -bandWidth * 0.5, y: bounds.midY)
        highlightGradient.removeAnimation(forKey: Self.shimmerAnimationKey)
        CATransaction.commit()
        syncShimmer()
    }

    private func syncShimmer() {
        guard !isLoading else {
            let visibleWindow = windowVisibleOverrideForTesting
                ?? (window?.isVisible == true
                    && window?.occlusionState.contains(.visible) == true
                    && !isHiddenOrHasHiddenAncestor
                    && window?.isMiniaturized != true)
            let animate = visibleWindow && !effectiveReduceMotion && bounds.width > 0 && bounds.height > 0
            highlightClip.isHidden = !animate
            if animate {
                if highlightGradient.animation(forKey: Self.shimmerAnimationKey) == nil {
                    let bandWidth = max(48, bounds.width * 0.55)
                    let animation = CABasicAnimation(keyPath: "position.x")
                    animation.fromValue = -bandWidth * 0.5
                    animation.toValue = bounds.width + bandWidth * 0.5
                    animation.duration = 1.35
                    animation.timingFunction = CAMediaTimingFunction(name: .linear)
                    animation.repeatCount = .infinity
                    animation.isRemovedOnCompletion = false
                    highlightGradient.add(animation, forKey: Self.shimmerAnimationKey)
                }
            } else {
                highlightGradient.removeAnimation(forKey: Self.shimmerAnimationKey)
            }
            return
        }
        highlightClip.isHidden = true
        highlightGradient.removeAnimation(forKey: Self.shimmerAnimationKey)
    }

    var isLoadingForTesting: Bool { isLoading }
    var isShimmerAnimatingForTesting: Bool {
        highlightGradient.animation(forKey: Self.shimmerAnimationKey) != nil
    }
    var shimmerAnimationForTesting: CAAnimation? {
        highlightGradient.animation(forKey: Self.shimmerAnimationKey)
    }
    var baseHiddenForTesting: Bool { baseLayer.isHidden }
    var highlightHiddenForTesting: Bool { highlightClip.isHidden }
    var shapesForTesting: [ObsidianLoadingShape] { pattern.shapes(in: bounds.size) }
}

/// Base wrapper shared by section missing/invalid handoff views.
@MainActor
class MissingStateHostView: NSView {
    let titleText: String
    let messageText: String
    let commandLabel: NSTextField
    let panel: StatePanelView
    init(title: String, message: String, symbolName: String, commandText: String, prompt: String? = "$", caption: String? = nil,
         copyAccessibilityLabel: String, accessibilityLabel: String? = nil, accessibilityHelp: String? = nil) {
        titleText = title; messageText = message
        let panel = StatePanelView(title: title, message: message, symbolName: symbolName, commandText: commandText,
            prompt: prompt, caption: caption, copyAccessibilityLabel: copyAccessibilityLabel)
        self.panel = panel; self.commandLabel = panel.commandLabel
        super.init(frame: .zero)
        wantsLayer = true; setLayerBackground(StatePresentation.canvas)
        panel.pin(to: self)
        setAccessibilityElement(true); setAccessibilityRole(.group)
        setAccessibilityLabel(accessibilityLabel ?? "\(title). \(message)")
        if let accessibilityHelp { setAccessibilityHelp(accessibilityHelp) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func refreshAppearance() { setLayerBackground(StatePresentation.canvas); panel.refreshAppearance() }
}
