import AppKit
import QuartzCore

// MARK: - Onboarding palette (dark-only)

/// Fixed dark palette for onboarding surfaces.
enum OnboardingPalette {
    static let errorBackground = NSColor(hex: 0x3B211E)
    static let errorBorder = NSColor(hex: 0x7A3E36)
    static let errorText = NSColor(hex: 0xFFB4A8)
    static let errorDetailText = NSColor(hex: 0xE8B7AE)
    static let successText = NSColor(hex: 0x6FD69A)
    static let failureText = NSColor(hex: 0xFF8A7A)
}

// MARK: - Recent sources

enum RecentSourceKind: String, Codable, Sendable {
    case exportFolder
    case snapshot
}

struct RecentSource: Codable, Equatable, Sendable {
    let path: String
    let kind: RecentSourceKind
    let dataDir: String?
    let date: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }

    var displayName: String {
        switch kind {
        case .exportFolder:
            return "\(name) (export folder)"
        case .snapshot:
            return name
        }
    }

    var detail: String {
        let parent = url.deletingLastPathComponent().path
        if let dataDir, kind == .exportFolder {
            return "\(parent) → \((dataDir as NSString).abbreviatingWithTildeInPath)"
        }
        return (parent as NSString).abbreviatingWithTildeInPath
    }
}

final class RecentSourcesStore {
    static let maxCount = 8
    private let defaults: UserDefaults
    private let key = "amstats.recentSources.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [RecentSource] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RecentSource].self, from: data)
        else { return [] }
        let fm = FileManager.default
        return decoded.filter { fm.fileExists(atPath: $0.path) }
    }

    @discardableResult
    func add(path: String, kind: RecentSourceKind, dataDir: String? = nil, date: Date = Date()) -> [RecentSource] {
        var sources = load().filter { !($0.path == path && $0.kind == kind) }
        sources.insert(RecentSource(path: path, kind: kind, dataDir: dataDir, date: date), at: 0)
        if sources.count > Self.maxCount {
            sources = Array(sources.prefix(Self.maxCount))
        }
        persist(sources)
        return sources
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func persist(_ sources: [RecentSource]) {
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Welcome view

@MainActor
final class WelcomeView: NSView {
    enum State: Equatable {
        case idle
        case error(String)
        case working(String)
    }

    var onImportFolder: (() -> Void)?
    var onOpenSnapshot: (() -> Void)?
    var onUseExistingLocal: (() -> Void)?
    var onOpenRecent: ((RecentSource) -> Void)?
    var onDropExportFolder: ((URL) -> Void)?
    var onDropSnapshot: ((URL) -> Void)?
    var onToggleFetchArtwork: ((Bool) -> Void)?

    private(set) var state: State = .idle
    private(set) var recentSources: [RecentSource] = []
    private(set) var showsUseExistingLocal = false

    let titleLabel = NSTextField(labelWithString: "Your listening, held locally.")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let privacyLabel = NSTextField(labelWithString: "Private by design  ·  Local-only analysis  ·  No listening data is bundled")
    let dropZone = WelcomeDropZoneView()
    let dropTitleLabel = NSTextField(labelWithString: "Drop an Apple Music export folder or dashboard.json here")
    let dropDetailLabel = NSTextField(wrappingLabelWithString: "Everything is analyzed offline on this Mac. Nothing leaves your computer.")
    let importButton = NSButton(title: "Import Apple Music Export Folder…", target: nil, action: nil)
    let openSnapshotButton = NSButton(title: "Open Dashboard Snapshot…", target: nil, action: nil)
    let existingLocalButton = NSButton(title: "Use existing analysis/local", target: nil, action: nil)
    let fetchArtworkCheckbox = NSButton(checkboxWithTitle: ArtworkPrivacyCopy.toggleTitle, target: nil, action: nil)
    let fetchArtworkDisclosure = NSTextField(wrappingLabelWithString: ArtworkPrivacyCopy.shortDisclosure)
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let recentHeading = NSTextField(labelWithString: "Recent sources")
    let recentStack = NSStackView()
    let recentEmptyLabel = NSTextField(labelWithString: "No recent sources yet.")
    private(set) var recentRowButtons: [NSButton] = []
    let contentStack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyAppearanceColors() {
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        errorBox.layer?.backgroundColor = OnboardingPalette.errorBackground.cgColor
        errorBox.layer?.borderColor = OnboardingPalette.errorBorder.cgColor
        errorBox.layer?.borderWidth = 0.75
        errorLabel.textColor = OnboardingPalette.errorText
        titleLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textSecondary
        privacyLabel.textColor = Theme.textTertiary
        dropTitleLabel.textColor = Theme.textPrimary
        dropDetailLabel.textColor = Theme.textSecondary
        statusLabel.textColor = Theme.textSecondary
        recentHeading.textColor = Theme.textSecondary
        recentEmptyLabel.textColor = Theme.textTertiary
        importButton.bezelColor = Theme.raspberry
        openSnapshotButton.contentTintColor = Theme.textPrimary
        existingLocalButton.contentTintColor = Theme.textPrimary
        dropZone.applyAppearance()
    }

    private func build() {
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = true

        let brandRow = NSStackView()
        brandRow.orientation = .horizontal
        brandRow.alignment = .centerY
        brandRow.spacing = 10
        brandRow.translatesAutoresizingMaskIntoConstraints = false
        let badge = BrandBadgeView(frame: .zero)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.widthAnchor.constraint(equalToConstant: 28).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let eyebrow = NSTextField(labelWithString: "LISTENING HISTORY")
        eyebrow.font = FontSupport.system(size: 11, weight: .semibold)
        eyebrow.textColor = Theme.raspberryDeep
        brandRow.addArrangedSubview(badge)
        brandRow.addArrangedSubview(eyebrow)

        titleLabel.font = FontSupport.system(size: 34, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.maximumNumberOfLines = 2

        subtitleLabel.stringValue = "A private listening observatory for your own Apple Music history. Explore time, artists, eras, and discovery — all computed on this Mac."
        subtitleLabel.font = FontSupport.system(size: 14.5)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.maximumNumberOfLines = 0

        privacyLabel.font = FontSupport.system(size: 11.5, weight: .medium)
        privacyLabel.textColor = Theme.textTertiary
        privacyLabel.maximumNumberOfLines = 1

        // Drop zone
        dropZone.translatesAutoresizingMaskIntoConstraints = false
        dropZone.wantsLayer = true
        dropZone.layer?.cornerRadius = 14
        dropZone.layer?.cornerCurve = .continuous
        dropZone.heightAnchor.constraint(greaterThanOrEqualToConstant: 104).isActive = true

        dropTitleLabel.font = FontSupport.system(size: 14, weight: .semibold)
        dropTitleLabel.textColor = Theme.textPrimary
        dropTitleLabel.alignment = .center
        dropDetailLabel.font = FontSupport.system(size: 12)
        dropDetailLabel.textColor = Theme.textSecondary
        dropDetailLabel.alignment = .center
        dropDetailLabel.maximumNumberOfLines = 0

        let dropStack = NSStackView(views: [dropTitleLabel, dropDetailLabel])
        dropStack.orientation = .vertical
        dropStack.alignment = .centerX
        dropStack.spacing = 6
        dropStack.translatesAutoresizingMaskIntoConstraints = false
        dropZone.addSubview(dropStack)
        NSLayoutConstraint.activate([
            dropStack.centerXAnchor.constraint(equalTo: dropZone.centerXAnchor),
            dropStack.centerYAnchor.constraint(equalTo: dropZone.centerYAnchor),
            dropStack.leadingAnchor.constraint(greaterThanOrEqualTo: dropZone.leadingAnchor, constant: 18),
            dropStack.trailingAnchor.constraint(lessThanOrEqualTo: dropZone.trailingAnchor, constant: -18),
            dropStack.topAnchor.constraint(greaterThanOrEqualTo: dropZone.topAnchor, constant: 16),
            dropStack.bottomAnchor.constraint(lessThanOrEqualTo: dropZone.bottomAnchor, constant: -16)
        ])

        // Action buttons
        stylePrimaryButton(importButton)
        importButton.target = self
        importButton.action = #selector(importFolderClicked)
        importButton.setAccessibilityIdentifier("welcome.importFolder")

        styleSecondaryButton(openSnapshotButton)
        openSnapshotButton.target = self
        openSnapshotButton.action = #selector(openSnapshotClicked)
        openSnapshotButton.setAccessibilityIdentifier("welcome.openSnapshot")

        styleSecondaryButton(existingLocalButton)
        existingLocalButton.target = self
        existingLocalButton.action = #selector(useExistingLocalClicked)
        existingLocalButton.setAccessibilityIdentifier("welcome.useExistingLocal")
        existingLocalButton.isHidden = true

        let actions = NSStackView(views: [importButton, openSnapshotButton, existingLocalButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10
        actions.translatesAutoresizingMaskIntoConstraints = false

        fetchArtworkCheckbox.state = .on
        fetchArtworkCheckbox.font = FontSupport.system(size: 12.5, weight: .medium)
        fetchArtworkCheckbox.target = self
        fetchArtworkCheckbox.action = #selector(fetchArtworkToggled(_:))
        fetchArtworkCheckbox.setAccessibilityIdentifier("welcome.fetchArtwork")
        fetchArtworkCheckbox.setAccessibilityHelp(ArtworkPrivacyCopy.disclosure)

        fetchArtworkDisclosure.font = FontSupport.system(size: 11)
        fetchArtworkDisclosure.textColor = Theme.textTertiary
        fetchArtworkDisclosure.maximumNumberOfLines = 2
        fetchArtworkDisclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let artworkOptionStack = NSStackView(views: [fetchArtworkCheckbox, fetchArtworkDisclosure])
        artworkOptionStack.orientation = .vertical
        artworkOptionStack.alignment = .leading
        artworkOptionStack.spacing = 3
        artworkOptionStack.translatesAutoresizingMaskIntoConstraints = false

        // Status / error
        statusLabel.font = FontSupport.system(size: 12, weight: .medium)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.isHidden = true
        statusLabel.maximumNumberOfLines = 0

        errorBox.wantsLayer = true
        errorBox.layer?.cornerRadius = 10
        errorBox.layer?.cornerCurve = .continuous
        errorBox.layer?.borderWidth = 0.75
        errorBox.translatesAutoresizingMaskIntoConstraints = false
        errorBox.isHidden = true
        errorBox.setAccessibilityIdentifier("welcome.errorBox")

        errorLabel.font = FontSupport.system(size: 12.5, weight: .semibold)
        errorLabel.maximumNumberOfLines = 0
        errorLabel.isSelectable = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorBox.addSubview(errorLabel)
        NSLayoutConstraint.activate([
            errorLabel.leadingAnchor.constraint(equalTo: errorBox.leadingAnchor, constant: 12),
            errorLabel.trailingAnchor.constraint(equalTo: errorBox.trailingAnchor, constant: -12),
            errorLabel.topAnchor.constraint(equalTo: errorBox.topAnchor, constant: 10),
            errorLabel.bottomAnchor.constraint(equalTo: errorBox.bottomAnchor, constant: -10)
        ])

        // Recent sources
        recentHeading.font = FontSupport.system(size: 12, weight: .semibold)
        recentHeading.textColor = Theme.textSecondary
        recentEmptyLabel.font = FontSupport.system(size: 12)
        recentEmptyLabel.textColor = Theme.textTertiary
        recentEmptyLabel.isHidden = true
        recentStack.orientation = .vertical
        recentStack.alignment = .leading
        recentStack.spacing = 6
        recentStack.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 15
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(brandRow)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(privacyLabel)
        contentStack.addArrangedSubview(dropZone)
        contentStack.addArrangedSubview(actions)
        contentStack.addArrangedSubview(artworkOptionStack)
        contentStack.addArrangedSubview(statusLabel)
        contentStack.addArrangedSubview(errorBox)
        contentStack.addArrangedSubview(recentHeading)
        contentStack.addArrangedSubview(recentStack)
        contentStack.addArrangedSubview(recentEmptyLabel)
        let footer = NSTextField(labelWithString: "No account. Analysis runs offline; optional Apple artwork lookup applies only to displayed items.")
        footer.font = FontSupport.system(size: 11.5)
        footer.textColor = Theme.textTertiary
        contentStack.addArrangedSubview(footer)

        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 36),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -36),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            dropZone.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            artworkOptionStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            fetchArtworkDisclosure.widthAnchor.constraint(equalTo: artworkOptionStack.widthAnchor),
            errorBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            privacyLabel.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor)
        ])
        contentStack.setCustomSpacing(22, after: privacyLabel)
        contentStack.setCustomSpacing(10, after: dropZone)
        contentStack.setCustomSpacing(10, after: actions)
        contentStack.setCustomSpacing(18, after: artworkOptionStack)
        contentStack.setCustomSpacing(18, after: recentStack)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        applyAppearanceColors()
        applyStateAppearance()
    }

    private func stylePrimaryButton(_ button: NSButton) {
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = FontSupport.system(size: 13, weight: .semibold)
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func styleSecondaryButton(_ button: NSButton) {
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = FontSupport.system(size: 13, weight: .medium)
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    // MARK: State

    func setState(_ newState: State) {
        state = newState
        applyStateAppearance()
    }

    func setRecentSources(_ sources: [RecentSource]) {
        recentSources = sources
        recentRowButtons.forEach { $0.removeFromSuperview() }
        recentRowButtons = []
        for (index, source) in sources.enumerated() {
            let button = NSButton(title: "\(source.displayName)   —   \(source.detail)", target: self, action: #selector(recentClicked(_:)))
            button.tag = index
            button.bezelStyle = .rounded
            button.isBordered = false
            button.alignment = .left
            button.font = FontSupport.system(size: 12.5, weight: .medium)
            button.contentTintColor = Theme.raspberryDeep
            button.toolTip = source.path
            button.setAccessibilityLabel("Open recent \(source.displayName)")
            recentRowButtons.append(button)
            recentStack.addArrangedSubview(button)
        }
        recentStack.isHidden = sources.isEmpty
        recentEmptyLabel.isHidden = !sources.isEmpty
        recentHeading.isHidden = false
    }

    func setFetchArtworkEnabled(_ enabled: Bool) {
        fetchArtworkCheckbox.state = enabled ? .on : .off
    }

    func setUseExistingLocalAvailable(_ available: Bool) {
        showsUseExistingLocal = available
        existingLocalButton.isHidden = !available
        applyStateAppearance()
    }

    private func applyStateAppearance() {
        let enabled: Bool
        switch state {
        case .idle:
            enabled = true
            errorBox.isHidden = true
            errorLabel.stringValue = ""
            statusLabel.isHidden = true
            statusLabel.stringValue = ""
            dropZone.isHighlighted = false
        case .error(let message):
            enabled = true
            errorLabel.stringValue = message
            errorBox.isHidden = message.isEmpty
            statusLabel.isHidden = true
            dropZone.isHighlighted = false
        case .working(let message):
            enabled = false
            errorBox.isHidden = true
            statusLabel.stringValue = message
            statusLabel.isHidden = message.isEmpty
        }
        importButton.isEnabled = enabled
        openSnapshotButton.isEnabled = enabled
        existingLocalButton.isEnabled = enabled
        existingLocalButton.isHidden = !showsUseExistingLocal
    }

    // MARK: Actions

    @objc private func importFolderClicked() { onImportFolder?() }
    @objc private func openSnapshotClicked() { onOpenSnapshot?() }
    @objc private func useExistingLocalClicked() { onUseExistingLocal?() }
    @objc private func fetchArtworkToggled(_ sender: NSButton) {
        onToggleFetchArtwork?(sender.state == .on)
    }
    @objc private func recentClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < recentSources.count else { return }
        onOpenRecent?(recentSources[sender.tag])
    }

    /// Shared drop validation so tests can exercise it without a drag session.
    @discardableResult
    func acceptDroppedURLs(_ urls: [URL]) -> Bool {
        guard let url = urls.first else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            setState(.error("That item could not be found. Choose an Apple Music export folder or a dashboard .json snapshot."))
            return false
        }
        if isDirectory.boolValue {
            onDropExportFolder?(url)
            return true
        }
        if url.pathExtension.lowercased() == "json" {
            onDropSnapshot?(url)
            return true
        }
        setState(.error("That file isn't an Apple Music export folder or a dashboard .json snapshot. Drop a folder or a .json file to continue."))
        return false
    }

    private func droppedFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        let pasteboard = sender.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
        return objects ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let urls = droppedFileURLs(from: sender)
        guard let url = urls.first else { return [] }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let acceptable = exists && (isDirectory.boolValue || url.pathExtension.lowercased() == "json")
        dropZone.isHighlighted = acceptable
        return acceptable ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropZone.isHighlighted = false
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropZone.isHighlighted = false
        return acceptDroppedURLs(droppedFileURLs(from: sender))
    }
}

@MainActor
final class WelcomeDropZoneView: NSView {
    var isHighlighted = false {
        didSet { applyAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyAppearance() {
        wantsLayer = true
        let borderColor = isHighlighted ? Theme.raspberry : Theme.border
        let backgroundColor = isHighlighted ? Theme.raspberryTint : Theme.surface
        layer?.borderColor = borderColor.cgColor
        layer?.backgroundColor = backgroundColor.cgColor
        layer?.borderWidth = isHighlighted ? 2 : 1.5
    }
}
