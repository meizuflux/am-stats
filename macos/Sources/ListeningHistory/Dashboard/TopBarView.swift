import AppKit
import QuartzCore

/// Native unified macOS toolbar + matching dark backdrop strip:
/// Traffic lights | [◧] [< | >]   ...   Section Title   ...   [🔍 Search songs…]
///
/// Using a real `NSToolbar` with `.unified` style aligns the traffic lights
/// automatically on macOS 26+ with zero private APIs or fragile frame offsets.
@MainActor
final class UnifiedTopBarView: NSObject, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("ListeningHistory.UnifiedToolbar")
    private static let leftItemID = NSToolbarItem.Identifier("ListeningHistory.LeftCluster")
    private static let titleItemID = NSToolbarItem.Identifier("ListeningHistory.Title")
    private static let rightItemID = NSToolbarItem.Identifier("ListeningHistory.RightCluster")

    let toolbar: NSToolbar
    let backdropView: LayerSurfaceView = {
        let view = LayerSurfaceView()
        view.backgroundColorProvider = { Theme.sidebar }
        return view
    }()
    private let bottomRule = HairlineView(axis: .horizontal, color: Theme.hairline)

    private let leftCluster = NSView()
    private let titleContainer = NSView()
    let sectionTitleLabel = NSTextField(labelWithString: HistorySection.overview.title)
    private let rightCluster = NSView()
    private let navPill = NSView()
    private let navDivider = HairlineView(axis: .vertical, color: Theme.borderSubtle)
    private let collapsePill = NSView()
    private let searchPill = NSView()
    private var pillBackings: [LiquidGlassSurfaceView] = []
    private let searchIcon = NSImageView()
    let searchField = NSTextField()
    let searchClearButton = NSButton()
    private var searchFieldTrailingToContent: NSLayoutConstraint?
    private var searchFieldTrailingToClear: NSLayoutConstraint?

    private weak var hostWindow: NSWindow?
    var onSearchSubmit: ((String) -> Void)?

    var sectionTitleForTesting: String { sectionTitleLabel.stringValue }

    init(backButton: NSButton, forwardButton: NSButton, collapseButton: NSButton) {
        self.toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        super.init()

        backdropView.translatesAutoresizingMaskIntoConstraints = false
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

        let collapseContent = NSView()
        collapseContent.translatesAutoresizingMaskIntoConstraints = false
        collapseContent.addSubview(collapseButton)
        let collapseGlass = stylePill(collapsePill)
        collapseGlass.setContentView(collapseContent)

        let navContent = NSView()
        navContent.translatesAutoresizingMaskIntoConstraints = false
        navDivider.translatesAutoresizingMaskIntoConstraints = false
        navContent.addSubview(backButton)
        navContent.addSubview(navDivider)
        navContent.addSubview(forwardButton)
        let navGlass = stylePill(navPill)
        navGlass.setContentView(navContent)

        leftCluster.addSubview(collapsePill)
        leftCluster.addSubview(navPill)

        NSLayoutConstraint.activate([
            leftCluster.heightAnchor.constraint(equalToConstant: 32),

            collapsePill.leadingAnchor.constraint(equalTo: leftCluster.leadingAnchor, constant: 4),
            collapsePill.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            collapsePill.widthAnchor.constraint(equalToConstant: 30),
            collapsePill.heightAnchor.constraint(equalToConstant: 28),

            collapseButton.leadingAnchor.constraint(equalTo: collapseContent.leadingAnchor),
            collapseButton.trailingAnchor.constraint(equalTo: collapseContent.trailingAnchor),
            collapseButton.topAnchor.constraint(equalTo: collapseContent.topAnchor),
            collapseButton.bottomAnchor.constraint(equalTo: collapseContent.bottomAnchor),

            navPill.leadingAnchor.constraint(equalTo: collapsePill.trailingAnchor, constant: 8),
            navPill.trailingAnchor.constraint(equalTo: leftCluster.trailingAnchor, constant: -2),
            navPill.centerYAnchor.constraint(equalTo: leftCluster.centerYAnchor),
            navPill.heightAnchor.constraint(equalToConstant: 28),

            backButton.leadingAnchor.constraint(equalTo: navContent.leadingAnchor),
            backButton.topAnchor.constraint(equalTo: navContent.topAnchor),
            backButton.bottomAnchor.constraint(equalTo: navContent.bottomAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 28),

            navDivider.leadingAnchor.constraint(equalTo: backButton.trailingAnchor),
            navDivider.topAnchor.constraint(equalTo: navContent.topAnchor, constant: 5),
            navDivider.bottomAnchor.constraint(equalTo: navContent.bottomAnchor, constant: -5),

            forwardButton.leadingAnchor.constraint(equalTo: navDivider.trailingAnchor),
            forwardButton.trailingAnchor.constraint(equalTo: navContent.trailingAnchor),
            forwardButton.topAnchor.constraint(equalTo: navContent.topAnchor),
            forwardButton.bottomAnchor.constraint(equalTo: navContent.bottomAnchor),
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
        rightCluster.translatesAutoresizingMaskIntoConstraints = false
        rightCluster.setAccessibilityRole(.group)
        rightCluster.setAccessibilityLabel("Search")

        let searchGlass = stylePill(searchPill)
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

        searchClearButton.translatesAutoresizingMaskIntoConstraints = false
        searchClearButton.isBordered = false
        searchClearButton.bezelStyle = .inline
        searchClearButton.title = ""
        searchClearButton.imagePosition = .imageOnly
        searchClearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        searchClearButton.contentTintColor = Theme.textTertiary
        searchClearButton.focusRingType = .exterior
        searchClearButton.setAccessibilityLabel("Clear search")
        searchClearButton.toolTip = "Clear search"
        searchClearButton.target = self
        searchClearButton.action = #selector(clearSearchAction(_:))
        searchClearButton.isHidden = true

        let searchContent = NSView()
        searchContent.translatesAutoresizingMaskIntoConstraints = false
        searchContent.addSubview(searchIcon)
        searchContent.addSubview(searchField)
        searchContent.addSubview(searchClearButton)
        searchGlass.setContentView(searchContent)

        rightCluster.addSubview(searchPill)

        let searchWidth = searchPill.widthAnchor.constraint(equalToConstant: 210)
        searchWidth.priority = .defaultHigh
        searchWidth.isActive = true

        let fieldTrailingToContent = searchField.trailingAnchor.constraint(
            equalTo: searchContent.trailingAnchor,
            constant: -9
        )
        let fieldTrailingToClear = searchField.trailingAnchor.constraint(
            equalTo: searchClearButton.leadingAnchor,
            constant: -4
        )
        searchFieldTrailingToContent = fieldTrailingToContent
        searchFieldTrailingToClear = fieldTrailingToClear

        NSLayoutConstraint.activate([
            rightCluster.heightAnchor.constraint(equalToConstant: 32),

            searchPill.leadingAnchor.constraint(equalTo: rightCluster.leadingAnchor),
            searchPill.trailingAnchor.constraint(equalTo: rightCluster.trailingAnchor, constant: -2),
            searchPill.centerYAnchor.constraint(equalTo: rightCluster.centerYAnchor),
            searchPill.heightAnchor.constraint(equalToConstant: 28),
            searchPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),

            searchIcon.leadingAnchor.constraint(equalTo: searchContent.leadingAnchor, constant: 9),
            searchIcon.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            searchIcon.heightAnchor.constraint(equalToConstant: 14),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            searchField.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),

            searchClearButton.trailingAnchor.constraint(equalTo: searchContent.trailingAnchor, constant: -9),
            searchClearButton.centerYAnchor.constraint(equalTo: searchContent.centerYAnchor),
            searchClearButton.widthAnchor.constraint(equalToConstant: 16),
            searchClearButton.heightAnchor.constraint(equalToConstant: 16),

            fieldTrailingToContent
        ])
    }

    @discardableResult
    private func stylePill(_ pill: NSView) -> LiquidGlassSurfaceView {
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        let glass = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 8,
            tintColor: Theme.controlGlassTint,
            interactive: true,
            fallbackColor: Theme.surfaceSubtle,
            fallbackBorderColor: Theme.border,
            fallbackBorderWidth: 0.75,
            groupingSpacing: nil
        ))
        glass.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: pill.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: pill.trailingAnchor),
            glass.topAnchor.constraint(equalTo: pill.topAnchor),
            glass.bottomAnchor.constraint(equalTo: pill.bottomAnchor)
        ])
        pillBackings.append(glass)
        return glass
    }

    func refreshAppearance() {
        backdropView.applyAppearance()
        sectionTitleLabel.textColor = Theme.textPrimary
        for glass in pillBackings { glass.refreshSurface() }
        searchIcon.contentTintColor = Theme.textTertiary
        searchField.textColor = Theme.textPrimary
        searchClearButton.contentTintColor = Theme.textTertiary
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

    func focusSearch() {
        hostWindow?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    @objc private func clearSearchAction(_ sender: Any?) {
        clearSearchText()
        hostWindow?.makeFirstResponder(searchField)
    }

    private func clearSearchText() {
        searchField.stringValue = ""
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.string = ""
        }
        updateClearButtonVisibility(text: "")
    }

    private func updateClearButtonVisibility(text: String? = nil) {
        let currentText = text
            ?? (searchField.currentEditor() as? NSTextView)?.string
            ?? searchField.stringValue
        let hasText = !currentText.isEmpty
        searchClearButton.isHidden = !hasText
        if hasText {
            searchFieldTrailingToContent?.isActive = false
            searchFieldTrailingToClear?.isActive = true
        } else {
            searchFieldTrailingToClear?.isActive = false
            searchFieldTrailingToContent?.isActive = true
        }
    }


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
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSControl) === searchField else { return }
        updateClearButtonVisibility()
    }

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
            if !textView.string.isEmpty || !searchField.stringValue.isEmpty {
                textView.string = ""
                clearSearchText()
            } else {
                hostWindow?.makeFirstResponder(nil)
            }
            return true
        }
        return false
    }
}
