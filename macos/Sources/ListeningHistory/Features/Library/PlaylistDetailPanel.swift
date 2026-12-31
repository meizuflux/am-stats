import AppKit
import DuckDB
import SwiftUI

/// Identity of a playlist as it appears in Play Activity: `id:<playlist_id>` when
/// the export links the play to a library playlist, else `ref:<playlist_ref>`.
/// Titles are not unique, so everything keys off this.
struct PlaylistDetailRequest: Equatable, Sendable {
    let key: String
    let title: String
    let startDate: String
    let endDate: String
    let periodLabel: String
    /// Artist filter active in the Overview when this row was clicked.
    var artist: String? = nil
    var artistKey: String? = nil
    var artistIsUnknown: Bool = false
}

struct PlaylistDetailSong: Equatable, Sendable, Identifiable {
    let rank: Int
    let title: String
    let artist: String?
    let milliseconds: Int64
    var id: Int { rank }
}

struct PlaylistDetailData: Equatable, Sendable {
    let title: String
    let createdISO: String?
    let trackCount: Int?
    let listenedMs: Int64
    let songsHeard: Int
    let activeDays: Int
    let topSongs: [PlaylistDetailSong]
}

enum PlaylistDetailLoader {
    /// Reads one playlist's listening for the Overview period straight from
    /// `listening.duckdb` (`playlists`, `playlist_items`, Play Activity events).
    /// No plays are inferred from durations; the panel reports time only.
    static func load(at url: URL, request: PlaylistDetailRequest) throws -> PlaylistDetailData {
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let connection = session.connection
            let isID = request.key.hasPrefix("id:")
            let value = String(request.key.dropFirst(request.key.hasPrefix("id:") ? 3 : 4))
            let filter = isID
                ? "e.playlist_id = CAST(? AS BIGINT)"
                : "e.playlist_id IS NULL AND e.playlist_ref = ?"
            let range = "e.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)"
            let binds: [String?] = [value, request.startDate, request.endDate]
            let artistScope = try ListeningDatabase.resolveArtistScope(
                connection: connection,
                artist: request.artist,
                artistKey: request.artistKey,
                artistIsUnknown: request.artistIsUnknown
            )
            let artistSQL = ListeningDatabase.artistJoinClause(
                for: artistScope,
                rowIDColumn: "e.event_id",
                obsJoinAlias: artistScope == .unknown ? "o" : nil
            )
            let obsJoin = artistScope == .unknown ? "LEFT JOIN observations o ON o.row_id = e.event_id" : ""

            var title = request.title
            var created: String?
            var trackCount: Int?
            if isID {
                let head = try ListeningDatabase.statement(connection, """
                    SELECT p.title,
                           CASE WHEN p.added_at > TIMESTAMP '1970-01-02'
                                THEN CAST(CAST(p.added_at AS DATE) AS VARCHAR) END,
                           CAST((SELECT count(*) FROM playlist_items i WHERE i.playlist_id = p.playlist_id) AS BIGINT)
                    FROM playlists p WHERE p.playlist_id = CAST(? AS BIGINT)
                    """, [value])
                if head.rowCount > 0 {
                    let i = DBInt(0)
                    if let t = head[0].cast(to: String.self)[i], !t.isEmpty { title = t }
                    created = head[1].cast(to: String.self)[i]
                    trackCount = head[2].cast(to: Int64.self)[i].map { Int($0) }
                }
            }

            let totals = try ListeningDatabase.statement(connection, """
                SELECT CAST(COALESCE(SUM(e.duration_ms), 0) AS BIGINT),
                       CAST(COUNT(DISTINCT coalesce(CAST(e.recording_id AS VARCHAR), CAST(e.track_id AS VARCHAR), e.title)) AS BIGINT),
                       CAST(COUNT(DISTINCT e.local_day) AS BIGINT)
                FROM v_day_detail_events e
                \(obsJoin)
                WHERE \(filter) AND \(range)
                  \(artistSQL)
                """, binds)
            var listened: Int64 = 0
            var songsHeard = 0
            var days = 0
            if totals.rowCount > 0 {
                let i = DBInt(0)
                listened = totals[0].cast(to: Int64.self)[i] ?? 0
                songsHeard = Int(totals[1].cast(to: Int64.self)[i] ?? 0)
                days = Int(totals[2].cast(to: Int64.self)[i] ?? 0)
            }

            let top = try ListeningDatabase.statement(connection, """
                SELECT any_value(e.title), any_value(e.artist), CAST(SUM(e.duration_ms) AS BIGINT) AS ms
                FROM v_day_detail_events e
                \(obsJoin)
                WHERE \(filter) AND \(range) AND e.title IS NOT NULL
                  \(artistSQL)
                GROUP BY coalesce(CAST(e.recording_id AS VARCHAR), CAST(e.track_id AS VARCHAR), e.title)
                ORDER BY ms DESC, 1
                LIMIT 10
                """, binds)
            let titles = top[0].cast(to: String.self)
            let artists = top[1].cast(to: String.self)
            let ms = top[2].cast(to: Int64.self)
            var songs: [PlaylistDetailSong] = []
            for index in 0..<top.rowCount {
                let i = DBInt(index)
                guard let songTitle = titles[i], let total = ms[i] else { continue }
                songs.append(PlaylistDetailSong(rank: songs.count + 1, title: songTitle, artist: artists[i], milliseconds: total))
            }
            return PlaylistDetailData(
                title: title, createdISO: created, trackCount: trackCount,
                listenedMs: listened, songsHeard: songsHeard, activeDays: days, topSongs: songs
            )
        }
    }
}

@MainActor
final class PlaylistDetailModel: ObservableObject {
    enum Phase: Equatable { case loading, loaded(PlaylistDetailData), failed }
    @Published var title = ""
    @Published var periodLabel = ""
    @Published var phase: Phase = .loading
    var covers: CoverLibrary?
    var onClose: (() -> Void)?
    var onOpenSong: ((PlaylistDetailSong) -> Void)?
}

/// Right-hand panel for one playlist, in the same flat style as the song panel.
@MainActor
final class PlaylistDetailPanel: NSView {
    private let model = PlaylistDetailModel()
    private let hosting: NSHostingView<PlaylistDetailRootView>
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private(set) var currentRequest: PlaylistDetailRequest?
    var onClose: (() -> Void)? { didSet { model.onClose = onClose } }
    var onOpenSong: ((PlaylistDetailSong) -> Void)? { didSet { model.onOpenSong = onOpenSong } }
    var phaseForTesting: PlaylistDetailModel.Phase { model.phase }

    init() {
        hosting = NSHostingView(rootView: PlaylistDetailRootView(model: model))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Playlist detail")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ request: PlaylistDetailRequest, databaseURL: URL?, covers: CoverLibrary?) {
        loadTask?.cancel()
        generation &+= 1
        let token = generation
        currentRequest = request
        model.covers = covers
        model.title = request.title
        model.periodLabel = request.periodLabel
        model.phase = .loading
        isHidden = false
        guard let databaseURL else {
            model.phase = .failed
            return
        }
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                try? PlaylistDetailLoader.load(at: databaseURL, request: request)
            }.value
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.loadTask = nil
            if let result {
                self.model.title = result.title
                self.model.phase = .loaded(result)
            } else {
                self.model.phase = .failed
            }
        }
    }

    func hide() {
        loadTask?.cancel()
        loadTask = nil
        generation &+= 1
        currentRequest = nil
        isHidden = true
    }

    func waitForLoadForTesting() async { await loadTask?.value }
}

private struct PlaylistDetailRootView: View {
    @ObservedObject var model: PlaylistDetailModel

    private func subtitle(_ data: PlaylistDetailData) -> String {
        var parts = ["Playlist"]
        if let count = data.trackCount { parts.append("\(count) \(count == 1 ? "song" : "songs")") }
        if let iso = data.createdISO, let civil = CivilDate.parseISO(iso) {
            parts.append("added \(civil.monthDayYear)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Spacer(minLength: 0)
                    Button { model.onClose?() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .accessibilityLabel("Close")
                }
                Text("Showing \(model.periodLabel)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                HStack(alignment: .center, spacing: 14) {
                    HomeArtworkView(spec: .playlist(title: model.title), covers: model.covers)
                        .frame(width: 88, height: 88)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.title)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                            .lineLimit(3)
                        if case .loaded(let data) = model.phase {
                            Text(subtitle(data))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color(nsColor: Theme.textSecondary))
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                switch model.phase {
                case .loading:
                    Text("Loading playlist…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                case .failed:
                    Text("Playlist activity is unavailable for this selection.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                case .loaded(let data):
                    loaded(data)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func loaded(_ data: PlaylistDetailData) -> some View {
        if data.listenedMs == 0 {
            Text("No plays from this playlist in \(model.periodLabel).")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
        } else {
            HStack(alignment: .top, spacing: 24) {
                stat("LISTENING TIME", FormatSupport.formatDuration(milliseconds: data.listenedMs))
                stat("SONGS HEARD", FormatSupport.groupedInteger(data.songsHeard))
                stat("ACTIVE DAYS", FormatSupport.groupedInteger(data.activeDays))
            }
            Text("Top songs")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
                .padding(.top, 4)
            let maxMs = Double(max(1, data.topSongs.first?.milliseconds ?? 1))
            VStack(spacing: 4) {
                ForEach(data.topSongs) { song in
                    Button { model.onOpenSong?(song) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(song.rank)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                                .frame(width: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(song.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                                            .lineLimit(1)
                                        if let artist = song.artist, !artist.isEmpty {
                                            Text(artist)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Text(FormatSupport.formatDuration(milliseconds: song.milliseconds))
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                                }
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color(nsColor: Theme.surfaceSubtle))
                                        Capsule().fill(Color(nsColor: Theme.raspberry))
                                            .frame(width: max(3, proxy.size.width * Double(song.milliseconds) / maxMs))
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(song.rank), \(song.title), \(FormatSupport.formatDuration(milliseconds: song.milliseconds))")
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .kerning(0.75)
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
                .lineLimit(1)
        }
    }
}
