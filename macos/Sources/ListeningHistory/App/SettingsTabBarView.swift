import AppKit

/// Custom dark-only tab selector for the Settings window. Replaces the stock
/// preference toolbar with iris/graphite pills whose entire icon + label frame
/// is the hit target, with hover, pressed, selection and focus-ring states.
final class SettingsTabButton: NSButton {
    let section: SettingsSection
    private(set) var isHovered = false
    private(set) var isPressed = false
    private(set) var showsFocusRing = false
    private var trackingArea: NSTrackingArea?
    var onMoveSelection: ((Int) -> Void)?

    init(section: SettingsSection) {
        self.section = section
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .none
        setButtonType(.momentaryChange)
        title = ""
        image = nil
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel("\(section.title) settings section")
        setAccessibilityHelp("Show \(section.title) settings")
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        applySelectionState(selected: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    var isSelectedTab: Bool {
        state == .on
    }

    func setSelectedTab(_ selected: Bool) {
        guard (state == .on) != selected else { return }
        applySelectionState(selected: selected)
    }

    private func applySelectionState(selected: Bool) {
        state = selected ? .on : .off
        setAccessibilitySelected(selected)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? {
        NSNumber(value: isSelectedTab ? 1 : 0)
    }

    // MARK: Geometry

    private var labelFont: NSFont {
        Typography.system(12.5, isSelectedTab ? .semibold : .medium)
    }

    private var labelAttributes: [NSAttributedString.Key: Any] {
        let ink = isSelectedTab ? Theme.raspberryDeep : Theme.textSecondary
        return [.font: labelFont, .foregroundColor: ink]
    }

    private var labelSize: NSSize {
        let size = (section.title as NSString).size(withAttributes: labelAttributes)
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    private var iconSize: NSSize {
        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        let image = NSImage(systemSymbolName: section.systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        let size = image?.size ?? NSSize(width: 14, height: 14)
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    private let iconLabelGap: CGFloat = 6
    private let horizontalPadding: CGFloat = 13
    private let pillHeight: CGFloat = 32

    override var intrinsicContentSize: NSSize {
        // Width is based on the selected (semibold) font so pills never shift
        // horizontally while switching sections.
        let selectedWidth = ceil((section.title as NSString).size(withAttributes: [
            .font: Typography.system(12.5, .semibold)
        ]).width)
        let width = max(72, horizontalPadding * 2 + 16 + iconLabelGap + selectedWidth)
        return NSSize(width: width, height: pillHeight)
    }

    var labelRectInBounds: NSRect {
        let size = labelSize
        let total = 16 + iconLabelGap + size.width
        let x = (bounds.width - total) / 2
        return NSRect(x: x + 16 + iconLabelGap, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)

        let fill: NSColor?
        if isPressed {
            fill = Theme.controlSurfacePressed
        } else if isSelectedTab {
            fill = Theme.raspberryTint
        } else if isHovered {
            fill = Theme.sidebarHover
        } else {
            fill = nil
        }
        if let fill {
            fill.setFill()
            path.fill()
        }
        if isSelectedTab {
            Theme.raspberryBorder.setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }
        if showsFocusRing {
            let ringRect = bounds.insetBy(dx: 1.25, dy: 1.25)
            let ring = NSBezierPath(roundedRect: ringRect, xRadius: 8.5, yRadius: 8.5)
            Theme.focusRing.setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }

        let ink = isSelectedTab ? Theme.raspberryDeep : Theme.textSecondary
        let label = section.title as NSString
        let attrs = labelAttributes
        let measured = label.size(withAttributes: attrs)
        let textHeight = ceil(measured.height)
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [ink]))
        let iconImage = NSImage(systemSymbolName: section.systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        let iconMeasured = iconImage?.size ?? NSSize(width: 14, height: 14)
        let iconWidth = ceil(iconMeasured.width)
        let iconHeight = ceil(iconMeasured.height)
        let totalWidth = 16 + iconLabelGap + ceil(measured.width)
        let startX = (bounds.width - totalWidth) / 2

        if let iconImage {
            let iconRect = NSRect(
                x: startX + (16 - iconWidth) / 2,
                y: (bounds.height - iconHeight) / 2,
                width: iconWidth,
                height: iconHeight
            )
            iconImage.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let labelRect = NSRect(
            x: startX + 16 + iconLabelGap,
            y: (bounds.height - textHeight) / 2,
            width: ceil(measured.width),
            height: textHeight
        )
        label.draw(in: labelRect, withAttributes: attrs)
    }

    // MARK: Hover / focus / press

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        showsFocusRing = true
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        showsFocusRing = false
        needsDisplay = true
        return true
    }

    override func highlight(_ flag: Bool) {
        isPressed = flag
        needsDisplay = true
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
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow
            onMoveSelection?(-1)
        case 124: // Right arrow
            onMoveSelection?(1)
        case 36, 49: // Return, Space
            performClick(nil)
        default:
            super.keyDown(with: event)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// Top bar hosting the Settings section pills. Exposed as one radio group for
/// accessibility; each pill is a radio button with a selected value.
final class SettingsTabBarView: NSView {
    static let preferredHeight: CGFloat = 56

    let buttons: [SettingsTabButton]
    private let stack = NSStackView()
    private let hairline = NSView()
    private(set) var selectedSection: SettingsSection = .general
    var onSelect: ((SettingsSection) -> Void)?

    init(sections: [SettingsSection] = SettingsSection.allCases) {
        buttons = sections.map { section in
            let button = SettingsTabButton(section: section)
            button.target = nil
            button.action = nil
            return button
        }
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        let glass = LiquidGlassSurfaceView(configuration: .init(
            cornerRadius: 20, fallbackColor: NSColor(white: 0.16, alpha: 1)
        ))
        glass.setAccessibilityElement(false)
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Settings sections")

        hairline.wantsLayer = true
        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.setLayerBackground(Theme.hairline)
        hairline.setAccessibilityElement(false)
        addSubview(hairline)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, button) in buttons.enumerated() {
            button.target = self
            button.action = #selector(buttonClicked(_:))
            button.onMoveSelection = { [weak self] delta in
                self?.moveSelection(from: index, by: delta)
            }
            stack.addArrangedSubview(button)
        }
        addSubview(stack)

        NSLayoutConstraint.activate([
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            glass.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: -5),
            glass.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 5),
            glass.centerYAnchor.constraint(equalTo: stack.centerYAnchor),
            glass.heightAnchor.constraint(equalToConstant: 40),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -9)
        ])
        setSelectedSection(.general)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.preferredHeight)
    }

    override func accessibilityChildren() -> [Any]? {
        buttons
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        buttons.filter { $0.isSelectedTab }
    }

    func setSelectedSection(_ section: SettingsSection) {
        selectedSection = section
        for button in buttons {
            button.setSelectedTab(button.section == section)
        }
    }

    @objc private func buttonClicked(_ sender: SettingsTabButton) {
        activate(sender.section, focus: sender)
    }

    private func moveSelection(from index: Int, by delta: Int) {
        guard !buttons.isEmpty else { return }
        let next = (index + delta + buttons.count) % buttons.count
        let button = buttons[next]
        activate(button.section, focus: button)
    }

    private func activate(_ section: SettingsSection, focus button: SettingsTabButton) {
        selectedSection = section
        setSelectedSection(section)
        window?.makeFirstResponder(button)
        onSelect?(section)
    }
}
