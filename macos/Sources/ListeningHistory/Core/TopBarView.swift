import AppKit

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
/// Traffic lights | Brand badge + "Listening History" | [< | >] [◧]   ...   [📅 Date ⌄] [≡] [🔍 Search listening history] [↑ WIP]
///
/// Using a real `NSToolbar` with `.unified` style aligns the traffic lights
/// automatically on macOS 14–26 with zero private APIs or fragile frame offsets.
@MainActor
final class UnifiedTopBarView: NSObject, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("ListeningHistory.UnifiedToolbar")
    private static let leftItemID = NSToolbarItem.Identifier("ListeningHistory.LeftCluster")
    private static let rightItemID = NSToolbarItem.Identifier("ListeningHistory.RightCluster")

    let toolbar: NSToolbar
    let backdropView = LayerSurfaceView()
    private let bottomRule = HairlineView(axis: .horizontal, color: Theme.hairline)

    private let leftCluster = NSView()
    private let rightCluster = NSView()
    private let brandBadge = BrandBadgeView()
    private let brandTitle = NSTextField(labelWithString: MenuContent.appName)
    private let navPill = NSView()
    private let navDivider = HairlineView(axis: .vertical, color: Theme.borderSubtle)
    private let collapsePill = NSView()
    private let datePill = NSView()
    let dateButton: NSPopUpButton = PointerPopUpButton(frame: .zero, pullsDown: true)
    private let filterPill = NSView()
    let filterButton: NSButton = HomeLinkButton()
    private let searchPill = NSView()
    private let searchIcon = NSImageView()
    let searchField = NSTextField()
    private let sharePill = NSView()
    let shareButton: NSButton = HomeLinkButton()

    private weak var hostWindow: NSWindow?
    var onSearchSubmit: ((String) -> Void)?
    var onFilterButtonPressed: ((NSButton) -> Void)?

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
        buildRightCluster()

        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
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

        brandBadge.translatesAutoresizingMaskIntoConstraints = false
        brandTitle.font = FontSupport.system(size: 13.5, weight: .semibold)
        brandTitle.textColor = Theme.textPrimary
        brandTitle.lineBreakMode = .byTruncatingTail
        brandTitle.setContentCompressionResistancePriority(.required, for: .horizontal)
        brandTitle.translatesAutoresizingMaskIntoConstraints = false

        stylePill(navPill)
        navDivider.translatesAutoresizingMaskIntoConstraints = false
        navPill.addSubview(backButton)
        navPill.addSubview(navDivider)
        navPill.addSubview(forwardButton)

        stylePill(collapsePill)
        collapsePill.addSubview(collapseButton)

        leftCluster.addSubview(brandBadge)
        leftCluster.addSubview(brandTitle)
        leftCluster.addSubview(navPill)
        leftCluster.addSubview(collapsePill)

        NSLayoutConstraint.activate([
            leftCluster.heightAnchor.constraint(equalToConstant: 32),

            brandBadge.leadingAnchor.constraint(equalTo: leftCluster.leadingAnchor, constant: 6),
            brandBadge.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            brandBadge.widthAnchor.constraint(equalToConstant: 22),
            brandBadge.heightAnchor.constraint(equalToConstant: 22),

            brandTitle.leadingAnchor.constraint(equalTo: brandBadge.trailingAnchor, constant: 8),
            brandTitle.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),

            navPill.leadingAnchor.constraint(equalTo: brandTitle.trailingAnchor, constant: 16),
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
            forwardButton.widthAnchor.constraint(equalToConstant: 28),

            collapsePill.leadingAnchor.constraint(equalTo: navPill.trailingAnchor, constant: 8),
            collapsePill.trailingAnchor.constraint(equalTo: leftCluster.trailingAnchor, constant: -2),
            collapsePill.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            collapsePill.widthAnchor.constraint(equalToConstant: 30),
            collapsePill.heightAnchor.constraint(equalToConstant: 28),

            collapseButton.leadingAnchor.constraint(equalTo: collapsePill.leadingAnchor),
            collapseButton.trailingAnchor.constraint(equalTo: collapsePill.trailingAnchor),
            collapseButton.topAnchor.constraint(equalTo: collapsePill.topAnchor),
            collapseButton.bottomAnchor.constraint(equalTo: collapsePill.bottomAnchor)
        ])
    }

    private func buildRightCluster() {
        rightCluster.translatesAutoresizingMaskIntoConstraints = false
        rightCluster.setAccessibilityRole(.group)
        rightCluster.setAccessibilityLabel("Period, controls, search and share")

        stylePill(datePill)
        dateButton.controlSize = .regular
        dateButton.isBordered = false
        dateButton.font = FontSupport.system(size: 12.5, weight: .medium)
        dateButton.contentTintColor = Theme.textPrimary
        dateButton.imagePosition = .imageLeading
        dateButton.setAccessibilityLabel("Listening period")
        dateButton.toolTip = "Choose a year, rolling range, or calendar"
        dateButton.translatesAutoresizingMaskIntoConstraints = false
        dateButton.addItem(withTitle: "All Time")
        if let symbol = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) {
            symbol.isTemplate = true
            dateButton.item(at: 0)?.image = symbol
        }
        datePill.addSubview(dateButton)

        stylePill(filterPill)
        filterButton.isBordered = false
        filterButton.title = ""
        filterButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "View controls")
        filterButton.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        filterButton.contentTintColor = Theme.textSecondary
        filterButton.focusRingType = .exterior
        filterButton.toolTip = "Filters and view options"
        filterButton.setAccessibilityLabel("Filters and view options")
        filterButton.target = self
        filterButton.action = #selector(filterPressed)
        filterButton.translatesAutoresizingMaskIntoConstraints = false
        filterPill.addSubview(filterButton)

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
            string: "Search listening history",
            attributes: [
                .font: FontSupport.system(size: 12.5, weight: .regular),
                .foregroundColor: Theme.textTertiary
            ]
        )
        searchField.lineBreakMode = .byTruncatingTail
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.setAccessibilityLabel("Search listening history")
        searchField.toolTip = "Search songs and artists across your history (Return to open)"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchPill.addSubview(searchIcon)
        searchPill.addSubview(searchField)

        stylePill(sharePill)
        sharePill.toolTip = "Share (WIP)"
        shareButton.isBordered = false
        shareButton.title = ""
        shareButton.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share (WIP)")
        shareButton.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        shareButton.contentTintColor = Theme.textTertiary
        shareButton.isEnabled = false
        shareButton.toolTip = "Share (WIP)"
        shareButton.setAccessibilityRole(.button)
        shareButton.setAccessibilityLabel("Share (WIP)")
        shareButton.setAccessibilityHelp("Export and share are work in progress.")
        shareButton.translatesAutoresizingMaskIntoConstraints = false
        sharePill.addSubview(shareButton)

        rightCluster.addSubview(datePill)
        rightCluster.addSubview(filterPill)
        rightCluster.addSubview(searchPill)
        rightCluster.addSubview(sharePill)

        let searchWidth = searchPill.widthAnchor.constraint(equalToConstant: 210)
        searchWidth.priority = .defaultHigh
        searchWidth.isActive = true

        NSLayoutConstraint.activate([
            rightCluster.heightAnchor.constraint(equalToConstant: 32),

            datePill.leadingAnchor.constraint(equalTo: rightCluster.leadingAnchor),
            datePill.centerYAnchor.constraint(equalTo: rightCluster.centerYAnchor),
            datePill.heightAnchor.constraint(equalToConstant: 28),
            datePill.trailingAnchor.constraint(equalTo: filterPill.leadingAnchor, constant: -8),

            dateButton.leadingAnchor.constraint(equalTo: datePill.leadingAnchor, constant: 6),
            dateButton.trailingAnchor.constraint(equalTo: datePill.trailingAnchor, constant: -4),
            dateButton.centerYAnchor.constraint(equalTo: datePill.centerYAnchor),

            filterPill.centerYAnchor.constraint(equalTo: rightCluster.centerYAnchor),
            filterPill.widthAnchor.constraint(equalToConstant: 32),
            filterPill.heightAnchor.constraint(equalToConstant: 28),
            filterPill.trailingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: -8),

            filterButton.leadingAnchor.constraint(equalTo: filterPill.leadingAnchor),
            filterButton.trailingAnchor.constraint(equalTo: filterPill.trailingAnchor),
            filterButton.topAnchor.constraint(equalTo: filterPill.topAnchor),
            filterButton.bottomAnchor.constraint(equalTo: filterPill.bottomAnchor),

            searchPill.centerYAnchor.constraint(equalTo: rightCluster.centerYAnchor),
            searchPill.heightAnchor.constraint(equalToConstant: 28),
            searchPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            searchPill.trailingAnchor.constraint(equalTo: sharePill.leadingAnchor, constant: -8),

            searchIcon.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: 9),
            searchIcon.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            searchIcon.heightAnchor.constraint(equalToConstant: 14),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -9),
            searchField.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),

            sharePill.trailingAnchor.constraint(equalTo: rightCluster.trailingAnchor, constant: -2),
            sharePill.centerYAnchor.constraint(equalTo: rightCluster.centerYAnchor),
            sharePill.widthAnchor.constraint(equalToConstant: 30),
            sharePill.heightAnchor.constraint(equalToConstant: 28),

            shareButton.leadingAnchor.constraint(equalTo: sharePill.leadingAnchor),
            shareButton.trailingAnchor.constraint(equalTo: sharePill.trailingAnchor),
            shareButton.topAnchor.constraint(equalTo: sharePill.topAnchor),
            shareButton.bottomAnchor.constraint(equalTo: sharePill.bottomAnchor)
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
        brandTitle.textColor = Theme.textPrimary
        for pill in [navPill, collapsePill, datePill, filterPill, searchPill, sharePill] {
            pill.setLayerBackground(Theme.surfaceSubtle)
            pill.setLayerBorder(Theme.border)
        }
        dateButton.contentTintColor = Theme.textPrimary
        filterButton.contentTintColor = Theme.textSecondary
        searchIcon.contentTintColor = Theme.textTertiary
        searchField.textColor = Theme.textPrimary
        shareButton.contentTintColor = Theme.textTertiary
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

    @objc private func filterPressed() {
        onFilterButtonPressed?(filterButton)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItemID, .flexibleSpace, Self.rightItemID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItemID, .flexibleSpace, Self.rightItemID]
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
