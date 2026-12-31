import AppKit

@MainActor
final class GenreBreakdownView: NSView {
    private let genreSubtitleLabel = NSTextField(labelWithString: "")
    private let genreRowsStack = NSStackView()
    private let genreNoteBox = LayerSurfaceView()
    private let genreNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var genreRowViews: [GenreRowView] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Genres")
        title.font = Typography.system(14.5, .semibold)
        title.textColor = Theme.textPrimary
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        genreSubtitleLabel.font = Typography.system(11.5, .regular)
        genreSubtitleLabel.textColor = Theme.textTertiary
        genreSubtitleLabel.lineBreakMode = .byTruncatingTail
        genreSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [title, genreSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        genreRowsStack.orientation = .vertical
        genreRowsStack.alignment = .width
        genreRowsStack.spacing = 2
        genreRowsStack.translatesAutoresizingMaskIntoConstraints = false

        genreNoteBox.backgroundColorProvider = {
            Theme.surfaceSubtle.withAlphaComponent(0.75)
        }
        genreNoteBox.cornerRadius = Radius.r8
        genreNoteBox.isHidden = true
        genreNoteBox.translatesAutoresizingMaskIntoConstraints = false

        genreNoteLabel.font = Typography.system(11, .regular)
        genreNoteLabel.textColor = Theme.textSecondary
        genreNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        genreNoteBox.addSubview(genreNoteLabel)

        let genreRowsContainer = NSView()
        genreRowsContainer.translatesAutoresizingMaskIntoConstraints = false
        genreRowsContainer.addSubview(genreRowsStack)
        NSLayoutConstraint.activate([
            genreRowsStack.leadingAnchor.constraint(equalTo: genreRowsContainer.leadingAnchor, constant: -6),
            genreRowsStack.trailingAnchor.constraint(equalTo: genreRowsContainer.trailingAnchor, constant: 6),
            genreRowsStack.topAnchor.constraint(equalTo: genreRowsContainer.topAnchor),
            genreRowsStack.bottomAnchor.constraint(equalTo: genreRowsContainer.bottomAnchor)
        ])

        let detailsStack = NSStackView(views: [genreRowsContainer, genreNoteBox])
        detailsStack.orientation = .vertical
        detailsStack.alignment = .width
        detailsStack.spacing = 10
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            genreNoteLabel.leadingAnchor.constraint(equalTo: genreNoteBox.leadingAnchor, constant: 10),
            genreNoteLabel.trailingAnchor.constraint(equalTo: genreNoteBox.trailingAnchor, constant: -10),
            genreNoteLabel.topAnchor.constraint(equalTo: genreNoteBox.topAnchor, constant: 8),
            genreNoteLabel.bottomAnchor.constraint(equalTo: genreNoteBox.bottomAnchor, constant: -8)
        ])

        addSubview(titleStack)
        addSubview(detailsStack)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: topAnchor),

            detailsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailsStack.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 10),
            detailsStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(snapshot: DashboardSnapshot, genres: HomeGenreBreakdown?, partial: Bool = false,
                genresUnavailable: Bool = false) {
        let total = genres?.totalMilliseconds ?? snapshot.totalMilliseconds
        let otherCount = genres?.otherMemberCount ?? snapshot.otherGenreMemberCount
        // Genre Breakdown (normalize aliases BEFORE computing subtitle count so totals always reconcile!)
        let displayedGenres = HomeMetricsBuilder.normalizedGenreBreakdown(genres?.items ?? snapshot.genreBreakdown, totalMilliseconds: total)
        let namedGenreCount = displayedGenres.filter { !$0.isOther }.count
        let reconciledGenreTotal = namedGenreCount + otherCount
        let genreSubtitle: String
        if let selected = snapshot.selectedArtist {
            genreSubtitle = otherCount > 0
                ? "Filtered to \(selected) · \(otherCount) in Other"
                : "Filtered to \(selected)"
        } else if otherCount > 0 && reconciledGenreTotal > namedGenreCount {
            genreSubtitle = "Top \(namedGenreCount) of \(reconciledGenreTotal) · \(otherCount) in Other"
        } else {
            genreSubtitle = "Share of recorded time"
        }
        if genreSubtitleLabel.stringValue != genreSubtitle { genreSubtitleLabel.stringValue = genreSubtitle }
        let genreHelp: String? = genresUnavailable
            ? "Genre breakdown unavailable — showing snapshot totals."
            : (partial ? "Partial Play Activity coverage in this selection." : nil)
        genreSubtitleLabel.toolTip = genreHelp
        genreSubtitleLabel.setAccessibilityHelp(genreHelp)

        while genreRowViews.count < displayedGenres.count {
            let row = GenreRowView()
            genreRowsStack.addArrangedSubview(row)
            genreRowViews.append(row)
        }
        for (i, row) in genreRowViews.enumerated() {
            if i < displayedGenres.count {
                let genre = displayedGenres[i]
                row.isHidden = false
                row.configure(genre: genre)
                row.setHighlighted(false)
            } else {
                row.isHidden = true
            }
        }

        if let artist = snapshot.selectedArtist, let primary = displayedGenres.first, !primary.isOther {
            let subject = snapshot.selectedArtistIsUnknown ? "Unassigned time" : artist
            let genreNote = "\(subject) accounts for \(FormatSupport.formatPercent(primary.shareOfWindowGenre)) of \(primary.name) time (\(FormatSupport.formatMinutes(milliseconds: primary.milliseconds)) of \(FormatSupport.formatMinutes(milliseconds: primary.windowMilliseconds))) in this window."
            if genreNoteLabel.stringValue != genreNote { genreNoteLabel.stringValue = genreNote }
            if genreNoteBox.isHidden { genreNoteBox.isHidden = false }
        } else if !genreNoteBox.isHidden {
            genreNoteBox.isHidden = true
        }
    }

    func refreshAppearance() {
        if genreNoteBox.layer != nil {
            genreNoteBox.setLayerBackground(Theme.surfaceSubtle.withAlphaComponent(0.75))
        }
    }

    func beginScrolling() {
        for row in genreRowViews {
            row.suspendHover = true
            row.setHighlighted(false)
        }
    }

    func endScrolling() {
        for row in genreRowViews { row.suspendHover = false }
    }

    var subtitleTextForTesting: String { genreSubtitleLabel.stringValue }
    var subtitleToolTipForTesting: String? { genreSubtitleLabel.toolTip }
    var subtitleAccessibilityHelpForTesting: String? { genreSubtitleLabel.accessibilityHelp() }
    var genreRowViewsForTesting: [GenreRowView] { genreRowViews }
    var isGenreNoteVisibleForTesting: Bool { !genreNoteBox.isHidden }
    var genreNoteTextForTesting: String { genreNoteLabel.stringValue }
}
