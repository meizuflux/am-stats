import AppKit
import QuartzCore

private final class PointerPopUpButton: NSPopUpButton {
    override func resetCursorRects() {
        if isEnabled && !isHidden {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { window?.invalidateCursorRects(for: self) }
        }
    }
}

/// Native unified macOS toolbar + matching dark backdrop strip:
/// Traffic lights | [◧] [< | >]   ...   Section Title   ...   [📅 Date ⌄] [🔍 Search songs…]
///
/// Using a real `NSToolbar` with `.unified` style aligns the traffic lights
/// automatically on macOS 14–26 with zero private APIs or fragile frame offsets.
@MainActor
final class UnifiedTopBarView: NSObject, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("ListeningHistory.UnifiedToolbar")
    private static let leftItemID = NSToolbarItem.Identifier("ListeningHistory.LeftCluster")
    private static let titleItemID = NSToolbarItem.Identifier("ListeningHistory.Title")
    private static let rightItemID = NSToolbarItem.Identifier("ListeningHistory.RightCluster")

    let toolbar: NSToolbar
    let backdropView = LayerSurfaceView()
    private let bottomRule = HairlineView(axis: .horizontal, color: Theme.hairline)

    private let leftCluster = NSView()
    private let titleContainer = NSView()
    let sectionTitleLabel = NSTextField(labelWithString: HistorySection.overview.title)
    private let rightCluster = NSStackView()
    private let navPill = NSView()
    private let navDivider = HairlineView(axis: .vertical, color: Theme.borderSubtle)
    private let collapsePill = NSView()
    private let datePill = NSView()
    let dateButton: NSPopUpButton = PointerPopUpButton(frame: .zero, pullsDown: true)
    private let searchPill = NSView()
    private let searchIcon = NSImageView()
    let searchField = NSTextField()

    private weak var hostWindow: NSWindow?
    var onSearchSubmit: ((String) -> Void)?

    var sectionTitleForTesting: String { sectionTitleLabel.stringValue }
    var isDateSelectorVisible: Bool { !datePill.isHidden && !dateButton.isHidden }

    init(backButton: NSButton, forwardButton: NSButton, collapseButton: NSButton) {
        self.toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        super.init()

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.backgroundColorProvider = { Theme.sidebar }
        backdropView.addSubview(bottomRule)
        NSLayoutConstraint.activate([
            bottomRule.leadingAnchor.constraint(equalTo: backdropView.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: backdropView.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: backdropView.bottomAnchor)
        ])

        buildLeftCluster(backButton: backButton, forwardButton: forwardButton, collapseButton: collapseButton)
        buildCenterTitle()
        buildRightCluster()

        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        toolbar.centeredItemIdentifiers = [Self.titleItemID]
    }

    func attach(to window: NSWindow) {
        hostWindow = window
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.toolbar = toolbar
    }

    private func buildLeftCluster(backButton: NSButton, forwardButton: NSButton, collapseButton: NSButton) {
        leftCluster.translatesAutoresizingMaskIntoConstraints = false
        leftCluster.setAccessibilityRole(.group)
        leftCluster.setAccessibilityLabel("Window navigation")

        stylePill(collapsePill)
        collapsePill.addSubview(collapseButton)

        stylePill(navPill)
        navDivider.translatesAutoresizingMaskIntoConstraints = false
        navPill.addSubview(backButton)
        navPill.addSubview(navDivider)
        navPill.addSubview(forwardButton)

        leftCluster.addSubview(collapsePill)
        leftCluster.addSubview(navPill)

        NSLayoutConstraint.activate([
            leftCluster.heightAnchor.constraint(equalToConstant: 32),

            collapsePill.leadingAnchor.constraint(equalTo: leftCluster.leadingAnchor, constant: 4),
            collapsePill.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            collapsePill.widthAnchor.constraint(equalToConstant: 30),
            collapsePill.heightAnchor.constraint(equalToConstant: 28),

            collapseButton.leadingAnchor.constraint(equalTo: collapsePill.leadingAnchor),
            collapseButton.trailingAnchor.constraint(equalTo: collapsePill.trailingAnchor),
            collapseButton.topAnchor.constraint(equalTo: collapsePill.topAnchor),
            collapseButton.bottomAnchor.constraint(equalTo: collapsePill.bottomAnchor),

            navPill.leadingAnchor.constraint(equalTo: collapsePill.trailingAnchor, constant: 8),
            navPill.trailingAnchor.constraint(equalTo: leftCluster.trailingAnchor, constant: -2),
            navPill.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            navPill.heightAnchor.constraint(equalToConstant: 28),

            backButton.leadingAnchor.constraint(equalTo: navPill.leadingAnchor),
            backButton.topAnchor.constraint(equalTo: navPill.topAnchor),
            backButton.bottomAnchor.constraint(equalTo: navPill.bottomAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 28),

            navDivider.leadingAnchor.constraint(equalTo: backButton.trailingAnchor),
            navDivider.topAnchor.constraint(equalTo: navPill.topAnchor, constant: 5),
            navDivider.bottomAnchor.constraint(equalTo: navPill.bottomAnchor, constant: -5),

            forwardButton.leadingAnchor.constraint(equalTo: navDivider.trailingAnchor),
            forwardButton.trailingAnchor.constraint(equalTo: navPill.trailingAnchor),
            forwardButton.topAnchor.constraint(equalTo: navPill.topAnchor),
            forwardButton.bottomAnchor.constraint(equalTo: navPill.bottomAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func buildCenterTitle() {
        titleContainer.translatesAutoresizingMaskIntoConstraints = false
        titleContainer.wantsLayer = true
        titleContainer.setAccessibilityRole(.group)

        sectionTitleLabel.font = FontSupport.system(size: 14, weight: .semibold)
        sectionTitleLabel.textColor = Theme.textPrimary
        sectionTitleLabel.alignment = .center
        sectionTitleLabel.lineBreakMode = .byTruncatingTail
        sectionTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        sectionTitleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        sectionTitleLabel.setAccessibilityRole(.staticText)
        sectionTitleLabel.setAccessibilityLabel(HistorySection.overview.title)
        sectionTitleLabel.wantsLayer = true
        sectionTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        titleContainer.addSubview(sectionTitleLabel)
        NSLayoutConstraint.activate([
            titleContainer.heightAnchor.constraint(equalToConstant: 32),
            sectionTitleLabel.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor, constant: 4),
            sectionTitleLabel.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor, constant: -4),
            sectionTitleLabel.centerYAnchor.constraint(equalTo: titleContainer.centerYAnchor)
        ])
    }

    private func buildRightCluster() {
        rightCluster.orientation = .horizontal
        rightCluster.alignment = .centerY
        rightCluster.spacing = 8
        rightCluster.detachesHiddenViews = true
        rightCluster.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 2)
        rightCluster.translatesAutoresizingMaskIntoConstraints = false
        rightCluster.setAccessibilityRole(.group)
        rightCluster.setAccessibilityLabel("Period and search")

        stylePill(datePill)
        datePill.setContentHuggingPriority(.required, for: .horizontal)
        dateButton.controlSize = .regular
        dateButton.isBordered = false
        dateButton.font = FontSupport.system(size: 12.5, weight: .medium)
        dateButton.contentTintColor = Theme.textPrimary
        dateButton.imagePosition = .imageLeading
        dateButton.setAccessibilityLabel("Listening period")
        dateButton.toolTip = "Choose a year, rolling range, or calendar"
        dateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateButton.translatesAutoresizingMaskIntoConstraints = false
        dateButton.addItem(withTitle: "All Time")
        if let symbol = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) {
            symbol.isTemplate = true
            dateButton.item(at: 0)?.image = symbol
        }
        datePill.addSubview(dateButton)

        stylePill(searchPill)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        searchIcon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        searchIcon.contentTintColor = Theme.textTertiary
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = FontSupport.system(size: 12.5, weight: .regular)
        searchField.textColor = Theme.textPrimary
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Search songs…",
            attributes: [
                .font: FontSupport.system(size: 12.5, weight: .regular),
                .foregroundColor: Theme.textTertiary
            ]
        )
        searchField.lineBreakMode = .byTruncatingTail
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.setAccessibilityLabel("Search songs")
        searchField.toolTip = "Search songs (Return to open)"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchPill.addSubview(searchIcon)
        searchPill.addSubview(searchField)

        rightCluster.addArrangedSubview(datePill)
        rightCluster.addArrangedSubview(searchPill)

        let searchWidth = searchPill.widthAnchor.constraint(equalToConstant: 210)
        searchWidth.priority = .defaultHigh
        searchWidth.isActive = true

        NSLayoutConstraint.activate([
            rightCluster.heightAnchor.constraint(equalToConstant: 32),

            datePill.heightAnchor.constraint(equalToConstant: 28),

            dateButton.leadingAnchor.constraint(equalTo: datePill.leadingAnchor, constant: 6),
            dateButton.trailingAnchor.constraint(equalTo: datePill.trailingAnchor, constant: -4),
            dateButton.centerYAnchor.constraint(equalTo: datePill.centerYAnchor),

            searchPill.heightAnchor.constraint(equalToConstant: 28),
            searchPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),

            searchIcon.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: 9),
            searchIcon.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            searchIcon.heightAnchor.constraint(equalToConstant: 14),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -9),
            searchField.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor)
        ])
    }

    private func stylePill(_ pill: NSView) {
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 8
        pill.layer?.cornerCurve = .continuous
        pill.layer?.borderWidth = 0.75
        pill.setLayerBackground(Theme.surfaceSubtle)
        pill.setLayerBorder(Theme.border)
    }

    func refreshAppearance() {
        backdropView.setLayerBackground(Theme.sidebar)
        sectionTitleLabel.textColor = Theme.textPrimary
        for pill in [navPill, collapsePill, datePill, searchPill] {
            pill.setLayerBackground(Theme.surfaceSubtle)
            pill.setLayerBorder(Theme.border)
        }
        dateButton.contentTintColor = Theme.textPrimary
        searchIcon.contentTintColor = Theme.textTertiary
        searchField.textColor = Theme.textPrimary
    }

    func setSectionTitle(_ title: String, animated: Bool = true) {
        let changed = sectionTitleLabel.stringValue != title
        guard changed else { return }
        if animated, sectionTitleLabel.window != nil, !Motion.systemReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = Motion.quick
            transition.timingFunction = Motion.timingFunction(.enter)
            sectionTitleLabel.layer?.add(transition, forKey: "sectionTitle.fade")
        } else {
            sectionTitleLabel.layer?.removeAnimation(forKey: "sectionTitle.fade")
        }
        sectionTitleLabel.stringValue = title
        sectionTitleLabel.setAccessibilityLabel(title)
        sectionTitleLabel.invalidateIntrinsicContentSize()
        titleContainer.layoutSubtreeIfNeeded()
    }

    func setDateSelectorVisible(_ visible: Bool) {
        datePill.isHidden = !visible
        dateButton.isHidden = !visible
        rightCluster.layoutSubtreeIfNeeded()
    }

    func updateDate(title: String, activeTag: Int) {
        dateButton.item(at: 0)?.title = title
        dateButton.setAccessibilityValue(title)
        for item in dateButton.itemArray.dropFirst() where !item.isSeparatorItem {
            item.state = item.tag == activeTag ? .on : .off
        }
        rightCluster.layoutSubtreeIfNeeded()
    }

    func focusSearch() {
        hostWindow?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItemID, .flexibleSpace, Self.titleItemID, .flexibleSpace, Self.rightItemID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItemID, .flexibleSpace, Self.titleItemID, .flexibleSpace, Self.rightItemID]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.isBordered = false
        switch itemIdentifier {
        case Self.leftItemID:
            item.view = leftCluster
        case Self.titleItemID:
            item.view = titleContainer
        case Self.rightItemID:
            item.view = rightCluster
        default:
            return nil
        }
        return item
    }
}

extension UnifiedTopBarView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty {
                onSearchSubmit?(query)
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
            } else {
                hostWindow?.makeFirstResponder(nil)
            }
            return true
        }
        return false
    }
}
