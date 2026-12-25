import AppKit

/// Dedicated top-level destination hosting the all-song explorer.
final class SongsView: NSView {
    var scrollView: NSScrollView { explorer.listScroll }
    let document = FlippedView()
    let titleLabel = NSTextField(labelWithString: "Songs")
    private let metadataDot = NSTextField(labelWithString: "·")
    let explorer: SongExplorerView
    var onOpenSongDetail: ((MusicRoute, MusicOriginState) -> Void)?

    init(archive: SongsArchive?, sourcePath: String?) {
        explorer = SongExplorerView(archive: archive, sourcePath: sourcePath, browser: true)
        super.init(frame: .zero)
        buildContent()
        configureHistoryAction()
    }

    init(prepared: SongExplorerPreparedData?, sourcePath: String?, loadAsync: Bool = false) {
        explorer = SongExplorerView(prepared: prepared, sourcePath: sourcePath, loadAsync: loadAsync, browser: true)
        super.init(frame: .zero)
        buildContent()
        configureHistoryAction()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightPalette.ivory) }
        explorer.refreshAppearance()
        needsDisplay = true
    }

    func cancelPendingLoads() {
        explorer.cancelLoading()
    }

    /// Navigates the embedded explorer to an exact song ID, falling back to a
    /// search query when the ID is nil or absent from `songs.json`.
    func select(songID: String? = nil, query: String? = nil) {
        explorer.select(songID: songID, query: query)
    }

    private func configureHistoryAction() {
        explorer.onOpenSongHistory = { [weak self] song in
            self?.openSelectedSongHistory(song)
        }
        explorer.onMetadataChanged = { [weak self] in
            self?.syncMetadataVisibility()
        }
        syncMetadataVisibility()
    }

    private func syncMetadataVisibility() {
        let hasCount = !explorer.countLabel.stringValue.isEmpty
        let hasSource = !explorer.sourceLabel.stringValue.isEmpty
        explorer.countLabel.isHidden = !hasCount
        explorer.sourceLabel.isHidden = !hasSource
        metadataDot.isHidden = !(hasCount && hasSource)
    }

    /// Opens the selected SongRecord's all-history route, recording the Songs
    /// destination's selection, query, sort and scroll as the Back origin.
    func openSelectedSongHistory(_ song: SongRecord? = nil) {
        guard let selectedID = explorer.selectedSongID,
              let record = song ?? explorer.displayedSongs.first(where: { $0.id == selectedID }),
              record.id == selectedID else { return }
        let origin = MusicOriginState(
            section: .songs,
            selectionID: selectedID,
            searchQuery: explorer.query,
            sortRawValue: explorer.sort.rawValue,
            scrollY: Double(scrollView.contentView.bounds.origin.y)
        )
        onOpenSongDetail?(MusicRoute.songLink(record), origin)
    }

    private func buildContent() {
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityLabel("Songs")

        document.translatesAutoresizingMaskIntoConstraints = false
        addSubview(document)
        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        explorer.countLabel.font = InsightType.system(12, .medium)
        explorer.countLabel.textColor = ExplorerTone.secondaryInk
        explorer.countLabel.setContentHuggingPriority(.required, for: .horizontal)

        metadataDot.font = InsightType.system(12, .medium)
        metadataDot.textColor = ExplorerTone.mutedInk
        metadataDot.setContentHuggingPriority(.required, for: .horizontal)

        explorer.sourceLabel.font = InsightType.system(12, .regular)
        explorer.sourceLabel.textColor = ExplorerTone.mutedInk
        explorer.sourceLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        explorer.sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [titleLabel, explorer.countLabel, metadataDot, explorer.sourceLabel, explorer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(view)
        }
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: leadingAnchor),
            document.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: topAnchor),
            document.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            titleLabel.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 18),
            explorer.countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 12),
            explorer.countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            metadataDot.leadingAnchor.constraint(equalTo: explorer.countLabel.trailingAnchor, constant: 6),
            metadataDot.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            explorer.sourceLabel.leadingAnchor.constraint(equalTo: metadataDot.trailingAnchor, constant: 6),
            explorer.sourceLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            explorer.sourceLabel.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            explorer.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            explorer.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            explorer.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            explorer.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12)
        ])
    }
}
