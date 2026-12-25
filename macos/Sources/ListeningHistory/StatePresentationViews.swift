import AppKit

/// Shared visual grammar for empty, missing-data, corrupt, error and loading
/// states. Every section presents these states with the same card surface,
/// spacing, icon treatment, typography, privacy badge and command block so the
/// app reads as one designed product.
enum StatePresentation {
    // Card surface grammar
    static let cardRadius: CGFloat = 20
    static let cardBorderWidth: CGFloat = 0.5
    static let cardShadowOpacity: Float = 0.04
    static let cardPreferredWidth: CGFloat = 480
    static let cardMaxWidth: CGFloat = 520
    static let cardHorizontalMargin: CGFloat = 32
    static let cardVerticalMargin: CGFloat = 24
    static let cardPadding: CGFloat = 28
    static let stackSpacing: CGFloat = 12
    static let commandSpacing: CGFloat = 16

    // Icon grammar
    static let iconWellSize: CGFloat = 44
    static let iconWellRadius: CGFloat = 12
    static let iconPointSize: CGFloat = 20

    // Command / path block grammar
    static let commandHeight: CGFloat = 44
    static let commandRadius: CGFloat = 12
    static let commandInset: CGFloat = 14
    static let commandCopyInset: CGFloat = 10
    static let pathCaption = "EXPECTED PRIVATE HANDOFF"
    static let privacyBadge = "LOCAL · PRIVATE"

    // Shared dark tokens (resolved from existing palette)
    static let canvas = InsightPalette.ivory
    static let surface = InsightPalette.surface
    static let border = InsightPalette.border
    static let ink = InsightPalette.graphite
    static let secondary = InsightPalette.secondary
    static let tertiary = InsightPalette.tertiary
    static let accent = InsightPalette.violetDeep
    static let accentSoft = InsightPalette.violetSoft
    static let accentBorder = InsightPalette.violetBorder
    static let badgeBackground = InsightPalette.surfaceMuted
    static let success = NSColor(hex: 0x7BD69F)
    static let successFill = NSColor(hex: 0x1C3226)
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
    private(set) var isShowingCopied = false

    init(title: String = "Copy", textToCopy: String, accessibilityLabel: String) {
        self.idleTitle = title
        self.textToCopy = textToCopy
        self.accessibilityText = accessibilityLabel
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        setAccessibilityLabel(accessibilityLabel)
        target = self
        action = #selector(copyText)
        applyState(copied: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(68, base.width + 18), height: 26)
    }

    private func applyState(copied: Bool) {
        isShowingCopied = copied
        let color = copied ? StatePresentation.success : StatePresentation.accent
        let symbol = copied ? "checkmark" : "doc.on.doc"
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        contentTintColor = color
        attributedTitle = NSAttributedString(string: copied ? "Copied" : idleTitle, attributes: [
            .font: InsightType.system(11.5, .semibold),
            .foregroundColor: color
        ])
        setLayerBackground(copied ? StatePresentation.successFill : StatePresentation.surface)
        setLayerBorder(InsightPalette.border)
        setAccessibilityLabel(copied ? "Copied" : accessibilityText)
        setAccessibilityValue(copied ? "Copied" : "")
        invalidateIntrinsicContentSize()
    }

    @objc func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textToCopy, forType: .string)
        applyState(copied: true)
        resetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.applyState(copied: false)
        }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    func resetCopyFeedback() {
        resetWorkItem?.cancel()
        resetWorkItem = nil
        applyState(copied: false)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

struct StatePanelAction {
    let title: String
    let symbolName: String?
    let style: InsightActionButton.Style
    let accessibilityLabel: String?
    let handler: () -> Void

    init(title: String, symbolName: String? = nil, style: InsightActionButton.Style = .primary,
         accessibilityLabel: String? = nil, handler: @escaping () -> Void) {
        self.title = title
        self.symbolName = symbolName
        self.style = style
        self.accessibilityLabel = accessibilityLabel
        self.handler = handler
    }
}

/// Unified state card. Hosts that only need the card (inline empty periods,
/// embedded notices) can use `StatePanelView(presentation: .inline)`; full
/// section states center the same card in a scroll-safe viewport.
final class StatePanelView: NSView {
    enum Presentation {
        case page
        case inline
    }

    let configurationTitle: String
    let configurationMessage: String
    let symbolName: String
    let commandText: String
    let isPathPresentation: Bool

    let scrollView = NSScrollView()
    let documentView = FlippedView()
    let card = InsightSurfaceView()
    let iconWell = NSView()
    let badge: InsightBadgeLabel
    let titleLabel: NSTextField
    let detailLabel: NSTextField
    let commandLabel: NSTextField
    let promptLabel: NSTextField
    let commandBox = NSView()
    let copyButton: StateCopyButton?
    private(set) var actionButtons: [InsightActionButton] = []
    private var actionHandlers: [() -> Void] = []
    private let captionLabel: NSTextField?
    private let presentation: Presentation

    init(title: String,
         message: String,
         symbolName: String,
         commandText: String = "",
         prompt: String? = "$",
         caption: String? = nil,
         copyAccessibilityLabel: String? = nil,
         actions: [StatePanelAction] = [],
         presentation: Presentation = .page) {
        self.configurationTitle = title
        self.configurationMessage = message
        self.symbolName = symbolName
        self.commandText = commandText
        self.isPathPresentation = prompt == nil
        self.presentation = presentation

        badge = InsightBadgeLabel(
            text: StatePresentation.privacyBadge,
            textColor: StatePresentation.secondary,
            background: StatePresentation.badgeBackground,
            font: InsightType.system(9.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(wrappingLabelWithString: message)
        commandLabel = NSTextField(labelWithString: commandText)
        promptLabel = NSTextField(labelWithString: prompt ?? "")
        if let copyAccessibilityLabel, !commandText.isEmpty {
            copyButton = StateCopyButton(title: "Copy", textToCopy: commandText, accessibilityLabel: copyAccessibilityLabel)
        } else {
            copyButton = nil
        }
        if let caption {
            let label = NSTextField(labelWithString: "")
            label.attributedStringValue = NSAttributedString(string: caption, attributes: [
                .font: InsightType.system(9.5, .semibold),
                .foregroundColor: StatePresentation.tertiary,
                .kern: 0.75
            ])
            label.lineBreakMode = .byTruncatingTail
            captionLabel = label
        } else {
            captionLabel = nil
        }
        super.init(frame: .zero)
        build(actions: actions)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build(actions: [StatePanelAction]) {
        wantsLayer = true
        setLayerBackground(StatePresentation.canvas)
        setAccessibilityElement(false)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.cornerRadius = StatePresentation.cardRadius
        card.fillColor = StatePresentation.surface
        card.borderColor = StatePresentation.border
        card.borderWidth = StatePresentation.cardBorderWidth
        card.shadowOpacity = StatePresentation.cardShadowOpacity

        // Icon well
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(StatePresentation.accentSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!
        let icon = StateSymbolView(image: symbol)
        icon.contentTintColor = StatePresentation.accent
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        badge.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(iconWell)
        topRow.addSubview(badge)

        // Typography
        titleLabel.font = InsightType.system(21, .bold)
        titleLabel.textColor = StatePresentation.ink
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = InsightType.system(13, .regular)
        detailLabel.textColor = StatePresentation.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var stackViews: [NSView] = [topRow, titleLabel, detailLabel]

        // Command / path block
        if !commandText.isEmpty {
            commandBox.wantsLayer = true
            commandBox.layer?.cornerRadius = StatePresentation.commandRadius
            commandBox.layer?.cornerCurve = .continuous
            commandBox.layer?.borderWidth = 0.75
            commandBox.setLayerBackground(StatePresentation.accentSoft)
            commandBox.setLayerBorder(StatePresentation.accentBorder)
            commandBox.translatesAutoresizingMaskIntoConstraints = false

            commandLabel.font = InsightType.digits(13, .semibold)
            commandLabel.textColor = StatePresentation.ink
            commandLabel.isSelectable = true
            commandLabel.lineBreakMode = .byTruncatingMiddle
            commandLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            commandLabel.setAccessibilityLabel(isPathPresentation ? "Expected path \(commandText)" : "Run \(commandText)")
            commandLabel.translatesAutoresizingMaskIntoConstraints = false
            commandBox.addSubview(commandLabel)

            let trailingView: NSView
            if let copyButton {
                copyButton.translatesAutoresizingMaskIntoConstraints = false
                commandBox.addSubview(copyButton)
                trailingView = copyButton
            } else {
                let spacer = NSView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                commandBox.addSubview(spacer)
                trailingView = spacer
            }

            if isPathPresentation {
                if let captionLabel {
                    captionLabel.translatesAutoresizingMaskIntoConstraints = false
                    commandBox.addSubview(captionLabel)
                    NSLayoutConstraint.activate([
                        captionLabel.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: StatePresentation.commandInset),
                        captionLabel.topAnchor.constraint(equalTo: commandBox.topAnchor, constant: 8),
                        captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingView.leadingAnchor, constant: -10),
                        commandLabel.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: StatePresentation.commandInset),
                        commandLabel.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 3),
                        commandLabel.bottomAnchor.constraint(equalTo: commandBox.bottomAnchor, constant: -9),
                        commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingView.leadingAnchor, constant: -10),
                        trailingView.trailingAnchor.constraint(equalTo: commandBox.trailingAnchor, constant: -StatePresentation.commandCopyInset),
                        trailingView.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor)
                    ])
                } else {
                    NSLayoutConstraint.activate([
                        commandLabel.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: StatePresentation.commandInset),
                        commandLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
                        commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingView.leadingAnchor, constant: -10),
                        trailingView.trailingAnchor.constraint(equalTo: commandBox.trailingAnchor, constant: -StatePresentation.commandCopyInset),
                        trailingView.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor)
                    ])
                }
                commandBox.heightAnchor.constraint(greaterThanOrEqualToConstant: StatePresentation.commandHeight).isActive = true
            } else {
                promptLabel.font = InsightType.digits(13, .semibold)
                promptLabel.textColor = StatePresentation.accent
                promptLabel.translatesAutoresizingMaskIntoConstraints = false
                promptLabel.setAccessibilityElement(false)
                commandBox.addSubview(promptLabel)
                NSLayoutConstraint.activate([
                    promptLabel.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor, constant: StatePresentation.commandInset),
                    promptLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
                    commandLabel.leadingAnchor.constraint(equalTo: promptLabel.trailingAnchor, constant: 9),
                    commandLabel.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor),
                    commandLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingView.leadingAnchor, constant: -10),
                    trailingView.trailingAnchor.constraint(equalTo: commandBox.trailingAnchor, constant: -StatePresentation.commandCopyInset),
                    trailingView.centerYAnchor.constraint(equalTo: commandBox.centerYAnchor)
                ])
                commandBox.heightAnchor.constraint(equalToConstant: StatePresentation.commandHeight).isActive = true
            }
            stackViews.append(commandBox)
        }

        var actionsRow: NSStackView?
        if !actions.isEmpty {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            for (index, action) in actions.enumerated() {
                let button = InsightActionButton(title: action.title, symbolName: action.symbolName, style: action.style)
                if let label = action.accessibilityLabel {
                    button.setAccessibilityLabel(label)
                }
                button.tag = index
                button.target = self
                button.action = #selector(runAction(_:))
                row.addArrangedSubview(button)
                actionButtons.append(button)
                actionHandlers.append(action.handler)
            }
            actionsRow = row
            stackViews.append(row)
        }

        let stack = NSStackView(views: stackViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = StatePresentation.stackSpacing
        if !commandText.isEmpty {
            stack.setCustomSpacing(StatePresentation.commandSpacing, after: detailLabel)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            iconWell.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            iconWell.topAnchor.constraint(equalTo: topRow.topAnchor),
            iconWell.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            iconWell.widthAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            iconWell.heightAnchor.constraint(equalToConstant: StatePresentation.iconWellSize),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            icon.widthAnchor.constraint(lessThanOrEqualToConstant: 26),
            icon.heightAnchor.constraint(lessThanOrEqualToConstant: 26),
            badge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: iconWell.trailingAnchor, constant: 12),

            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: StatePresentation.cardPadding),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -StatePresentation.cardPadding),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: StatePresentation.cardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -StatePresentation.cardPadding)
        ])
        if !commandText.isEmpty {
            commandBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let actionsRow {
            actionsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        switch presentation {
        case .page:
            buildPageLayout()
        case .inline:
            buildInlineLayout()
        }
    }

    private func buildPageLayout() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
        documentView.addSubview(card)

        let preferred = card.widthAnchor.constraint(equalToConstant: StatePresentation.cardPreferredWidth)
        preferred.priority = .defaultHigh
        let viewportHeight = documentView.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        viewportHeight.priority = NSLayoutConstraint.Priority(250)

        NSLayoutConstraint.activate([
            viewportHeight,
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            card.centerXAnchor.constraint(equalTo: documentView.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: documentView.centerYAnchor),
            preferred,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: StatePresentation.cardMaxWidth),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: documentView.leadingAnchor, constant: StatePresentation.cardHorizontalMargin),
            card.trailingAnchor.constraint(lessThanOrEqualTo: documentView.trailingAnchor, constant: -StatePresentation.cardHorizontalMargin),
            card.topAnchor.constraint(greaterThanOrEqualTo: documentView.topAnchor, constant: StatePresentation.cardVerticalMargin),
            card.bottomAnchor.constraint(lessThanOrEqualTo: documentView.bottomAnchor, constant: -StatePresentation.cardVerticalMargin)
        ])
    }

    private func buildInlineLayout() {
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @objc private func runAction(_ sender: NSButton) {
        guard actionHandlers.indices.contains(sender.tag) else { return }
        actionHandlers[sender.tag]()
    }

    func refreshAppearance() {
        setLayerBackground(StatePresentation.canvas)
        card.fillColor = StatePresentation.surface
        card.borderColor = StatePresentation.border
        card.refreshAppearance()
        iconWell.setLayerBackground(StatePresentation.accentSoft)
        badge.refreshAppearance()
        titleLabel.textColor = StatePresentation.ink
        detailLabel.textColor = StatePresentation.secondary
        if commandBox.layer != nil {
            commandBox.setLayerBackground(StatePresentation.accentSoft)
            commandBox.setLayerBorder(StatePresentation.accentBorder)
        }
        promptLabel.textColor = StatePresentation.accent
        commandLabel.textColor = StatePresentation.ink
        copyButton?.needsLayout = true
        for button in actionButtons { button.refreshAppearance() }
        needsDisplay = true
    }
}

/// Base wrapper shared by section missing/invalid handoff views.
@MainActor
class MissingStateHostView: NSView {
    let titleText: String
    let messageText: String
    let commandLabel: NSTextField
    let panel: StatePanelView

    init(
        title: String,
        message: String,
        symbolName: String,
        commandText: String,
        prompt: String? = "$",
        caption: String? = nil,
        copyAccessibilityLabel: String,
        accessibilityLabel: String? = nil,
        accessibilityHelp: String? = nil
    ) {
        titleText = title
        messageText = message
        let panel = StatePanelView(
            title: title,
            message: message,
            symbolName: symbolName,
            commandText: commandText,
            prompt: prompt,
            caption: caption,
            copyAccessibilityLabel: copyAccessibilityLabel
        )
        self.panel = panel
        self.commandLabel = panel.commandLabel
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(StatePresentation.canvas)
        panel.pin(to: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(accessibilityLabel ?? "\(title). \(message)")
        if let accessibilityHelp {
            setAccessibilityHelp(accessibilityHelp)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        setLayerBackground(StatePresentation.canvas)
        panel.refreshAppearance()
    }
}
