import AppKit

/// Dedicated top-level destination hosting the all-song explorer.
final class SongsView: NSView {
    let scrollView = NSScrollView()
    let document = FlippedView()
    let titleLabel = NSTextField(labelWithString: "Songs")
    let subtitleLabel = NSTextField(labelWithString: "Search every song and see month-by-month plays, skips and listening patterns.")
    let explorer: SongExplorerView
    var onOpenSongDetail: ((MusicRoute, MusicOriginState) -> Void)?

    init(archive: SongsArchive?, sourcePath: String?) {
        explorer = SongExplorerView(archive: archive, sourcePath: sourcePath)
        super.init(frame: .zero)
        buildContent()
        configureHistoryAction()
    }

    init(prepared: SongExplorerPreparedData?, sourcePath: String?, loadAsync: Bool = false) {
        explorer = SongExplorerView(prepared: prepared, sourcePath: sourcePath, loadAsync: loadAsync)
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
    }

    /// Opens the selected SongRecord's all-history route, recording the Songs
    /// destination's selection, query, sort and scroll as the Back origin.
    func openSelectedSongHistory(_ song: SongRecord? = nil) {
        guard let selectedID = explorer.selectedSongID,
              let record = song ?? explorer.detailView.song,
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

        titleLabel.font = InsightType.system(28, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = InsightPalette.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerStack = NSStackView(views: [titleLabel, subtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        let contentStack = NSStackView(views: [headerStack, explorer])
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.setContentHuggingPriority(.required, for: .vertical)
        explorer.setContentHuggingPriority(.required, for: .vertical)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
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
            document.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -28),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1080),

            headerStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            explorer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
        let docFill = document.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        docFill.priority = .init(200)
        docFill.isActive = true
    }
}
