import AppKit
import DuckDB
import Foundation


struct CalendarHourTrack: Sendable, Equatable {
    let hour: Int
    let title: String?
    let artist: String?
    let milliseconds: Int64
    let artistKey: String?
    let songKey: String?

    init(
        hour: Int,
        title: String?,
        artist: String?,
        milliseconds: Int64,
        artistKey: String? = nil,
        songKey: String? = nil
    ) {
        self.hour = hour
        self.title = title
        self.artist = artist
        self.milliseconds = milliseconds
        self.artistKey = artistKey
        self.songKey = songKey
    }
}

struct CalendarHourBucket: Sendable, Equatable {
    let hour: Int // 0...23
    let milliseconds: Int64
    let distinctTracks: Int
    let topTrack: String?
    let topArtist: String?
    let tracks: [CalendarHourTrack]
}

struct CalendarListeningCluster: Sendable, Equatable, Identifiable {
    let id: Int
    let startHour: Int // inclusive 0...23
    let endHour: Int   // inclusive 0...23
    let totalMilliseconds: Int64
    let peakHour: Int
    let tracks: [CalendarHourTrack]
    let artists: [(name: String, milliseconds: Int64)]

    static func == (lhs: CalendarListeningCluster, rhs: CalendarListeningCluster) -> Bool {
        lhs.id == rhs.id &&
        lhs.startHour == rhs.startHour &&
        lhs.endHour == rhs.endHour &&
        lhs.totalMilliseconds == rhs.totalMilliseconds &&
        lhs.peakHour == rhs.peakHour &&
        lhs.tracks == rhs.tracks &&
        lhs.artists.count == rhs.artists.count &&
        zip(lhs.artists, rhs.artists).allSatisfy { $0.name == $1.name && $0.milliseconds == $1.milliseconds }
    }

    var hourRange: ClosedRange<Int> { startHour...endHour }

    var timeOfDayName: String {
        switch startHour {
        case 0..<5: return "Late Night"
        case 5..<12: return "Morning"
        case 12..<17: return "Afternoon"
        case 17..<21: return "Evening"
        default: return "Night"
        }
    }

    var shortRangeLabel: String {
        if startHour == endHour {
            return CalendarDayTimeline.formatHourShort(startHour)
        }
        return "\(CalendarDayTimeline.formatHourShort(startHour))–\(CalendarDayTimeline.formatHourShort((endHour + 1) % 24))"
    }
}

struct CalendarTrackPlayStats: Sendable, Equatable {
    let plays: Int64
    let skips: Int64
}

struct CalendarDayTimeline: Sendable, Equatable {
    let isoDay: String
    let hours: [CalendarHourBucket] // always 24 entries (0...23)
    let clusters: [CalendarListeningCluster]
    let totalMilliseconds: Int64
    let activeHourCount: Int
    let peakHour: Int?
    let plays: Int64?
    let skips: Int64?
    let trackPlayStats: [String: CalendarTrackPlayStats]

    static func trackLookupKey(artist: String?, title: String?) -> String {
        let a = ListeningDatabase.canonicalArtistKey(artist)
        let t = ListeningDatabase.canonicalArtistKey(title)
        return "\(a)\u{1F}\(t)"
    }

    static func trackLookupKey(for track: CalendarHourTrack) -> String {
        if let s = track.songKey, !s.isEmpty {
            return "\(track.artistKey ?? "")\u{1F}\(s)"
        }
        return trackLookupKey(artist: track.artist, title: track.title)
    }

    func playStats(artist: String?, title: String?) -> CalendarTrackPlayStats? {
        guard let title, !title.isEmpty else { return nil }
        return trackPlayStats[Self.trackLookupKey(artist: artist, title: title)]
    }

    func playStats(for track: CalendarHourTrack) -> CalendarTrackPlayStats? {
        if let s = track.songKey, !s.isEmpty,
           let exact = trackPlayStats["\(track.artistKey ?? "")\u{1F}\(s)"] {
            return exact
        }
        return playStats(artist: track.artist, title: track.title)
    }

    static func formatHourShort(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        switch h {
        case 0: return "12a"
        case 1...11: return "\(h)a"
        case 12: return "12p"
        default: return "\(h - 12)p"
        }
    }

    static func formatHourFull(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        switch h {
        case 0: return "12 AM"
        case 1...11: return "\(h) AM"
        case 12: return "12 PM"
        default: return "\(h - 12) PM"
        }
    }

    static func build(
        isoDay: String,
        hourlyTracks: [CalendarHourTrack],
        plays: Int64? = nil,
        skips: Int64? = nil,
        trackPlayStats: [String: CalendarTrackPlayStats] = [:]
    ) -> CalendarDayTimeline {
        var byHour: [Int: [CalendarHourTrack]] = [:]
        for item in hourlyTracks where (0...23).contains(item.hour) && item.milliseconds > 0 {
            byHour[item.hour, default: []].append(item)
        }

        var buckets: [CalendarHourBucket] = []
        buckets.reserveCapacity(24)
        var totalMs: Int64 = 0
        var activeCount = 0
        var peakHour: Int?
        var peakMs: Int64 = 0

        for hour in 0..<24 {
            let sorted = (byHour[hour] ?? []).sorted {
                if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                return ($0.title ?? "") < ($1.title ?? "")
            }
            let sum = sorted.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
            if sum > 0 {
                totalMs = SafeMath.saturatingAdd(totalMs, sum)
                activeCount += 1
                if sum > peakMs {
                    peakMs = sum
                    peakHour = hour
                }
            }
            let distinct = Set(sorted.compactMap { t -> String? in
                guard let title = t.title, !title.isEmpty else { return nil }
                return Self.trackLookupKey(for: t)
            }).count
            buckets.append(CalendarHourBucket(
                hour: hour,
                milliseconds: sum,
                distinctTracks: distinct,
                topTrack: sorted.first(where: { $0.title != nil })?.title,
                topArtist: sorted.first(where: { $0.artist != nil })?.artist,
                tracks: sorted
            ))
        }

        var clusters: [CalendarListeningCluster] = []
        var runStart: Int?
        func flushCluster(start: Int, end: Int) {
            let slice = buckets[start...end]
            let clusterTotal = slice.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
            let clusterPeak = slice.max(by: { $0.milliseconds < $1.milliseconds })?.hour ?? start

            // Aggregate tracks across the cluster while preserving first/peak hour for "songs when".
            struct TrackAgg {
                var title: String?
                var artist: String?
                var artistKey: String?
                var songKey: String?
                var totalMs: Int64
                var peakHour: Int
                var peakHourMs: Int64
            }
            var trackMap: [String: TrackAgg] = [:]
            var artistMap: [String: Int64] = [:]
            for bucket in slice {
                for t in bucket.tracks {
                    let artistName = t.artist ?? "Unknown artist"
                    artistMap[artistName] = SafeMath.saturatingAdd(artistMap[artistName] ?? 0, t.milliseconds)
                    let key = CalendarDayTimeline.trackLookupKey(for: t)
                    if var existing = trackMap[key] {
                        existing.totalMs = SafeMath.saturatingAdd(existing.totalMs, t.milliseconds)
                        if t.milliseconds > existing.peakHourMs {
                            existing.peakHourMs = t.milliseconds
                            existing.peakHour = bucket.hour
                        }
                        trackMap[key] = existing
                    } else {
                        trackMap[key] = TrackAgg(
                            title: t.title,
                            artist: t.artist,
                            artistKey: t.artistKey,
                            songKey: t.songKey,
                            totalMs: t.milliseconds,
                            peakHour: bucket.hour,
                            peakHourMs: t.milliseconds
                        )
                    }
                }
            }

            let mergedTracks = trackMap.values
                .sorted {
                    if $0.peakHour != $1.peakHour { return $0.peakHour < $1.peakHour }
                    if $0.totalMs != $1.totalMs { return $0.totalMs > $1.totalMs }
                    return ($0.title ?? "") < ($1.title ?? "")
                }
                .map {
                    CalendarHourTrack(
                        hour: $0.peakHour,
                        title: $0.title,
                        artist: $0.artist,
                        milliseconds: $0.totalMs,
                        artistKey: $0.artistKey,
                        songKey: $0.songKey
                    )
                }

            let mergedArtists = artistMap
                .map { (name: $0.key, milliseconds: $0.value) }
                .sorted {
                    if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                    return $0.name < $1.name
                }

            clusters.append(CalendarListeningCluster(
                id: clusters.count,
                startHour: start,
                endHour: end,
                totalMilliseconds: clusterTotal,
                peakHour: clusterPeak,
                tracks: mergedTracks,
                artists: mergedArtists
            ))
        }

        for hour in 0..<24 {
            if buckets[hour].milliseconds > 0 {
                if runStart == nil { runStart = hour }
            } else if let start = runStart {
                flushCluster(start: start, end: hour - 1)
                runStart = nil
            }
        }
        if let start = runStart {
            flushCluster(start: start, end: 23)
        }

        return CalendarDayTimeline(
            isoDay: isoDay,
            hours: buckets,
            clusters: clusters,
            totalMilliseconds: totalMs,
            activeHourCount: activeCount,
            peakHour: peakHour,
            plays: plays,
            skips: skips,
            trackPlayStats: trackPlayStats
        )
    }
}


actor CalendarDayTimelineCache {
    static let shared = CalendarDayTimelineCache()

    enum ArtistFilter: Hashable, Sendable {
        case all
        case named(String)
        case unknown
    }

    private struct CacheKey: Hashable {
        let snapshot: DayDetailSnapshotIdentity
        let isoDay: String
        let artistFilter: ArtistFilter
    }

    private var storage: [CacheKey: CalendarDayTimeline] = [:]
    private var order: [CacheKey] = []
    private let limit = 48

    func clear() {
        storage.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    func cachedEntryCount() -> Int { storage.count }

    func load(
        isoDay: String,
        beside sourcePath: String?,
        artistName: String?,
        artistIsUnknown: Bool = false
    ) async -> CalendarDayTimeline? {
        let filter: ArtistFilter
        if artistIsUnknown {
            filter = .unknown
        } else if let artistName {
            let key = ListeningDatabase.canonicalArtistKey(artistName)
            filter = key.isEmpty ? .all : .named(key)
        } else {
            filter = .all
        }
        return await load(isoDay: isoDay, beside: sourcePath, artistFilter: filter)
    }

    func load(
        isoDay: String,
        beside sourcePath: String?,
        artistFilter: ArtistFilter
    ) async -> CalendarDayTimeline? {
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else { return nil }
        guard let snapshot = DayDetailSnapshotIdentity(fileURL: url) else {
            evict(path: url.path, keeping: nil)
            return nil
        }
        evict(path: snapshot.path, keeping: snapshot)

        let normalizedFilter: ArtistFilter
        if case .named(let raw) = artistFilter {
            normalizedFilter = .named(ListeningDatabase.canonicalArtistKey(raw))
        } else {
            normalizedFilter = artistFilter
        }
        let key = CacheKey(snapshot: snapshot, isoDay: isoDay, artistFilter: normalizedFilter)
        if let cached = storage[key] {
            return cached
        }
        let timeline = await Task.detached(priority: .userInitiated) {
            Self.querySync(at: url, isoDay: isoDay, artistFilter: normalizedFilter)
        }.value
        guard let timeline, DayDetailSnapshotIdentity(fileURL: url) == snapshot else {
            return timeline
        }
        evict(path: snapshot.path, keeping: snapshot)
        storage[key] = timeline
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > limit {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
        }
        return timeline
    }

    private func evict(path: String, keeping snapshot: DayDetailSnapshotIdentity?) {
        storage = storage.filter { key, _ in
            key.snapshot.path != path || (snapshot != nil && key.snapshot == snapshot)
        }
        order.removeAll { key in
            key.snapshot.path == path && (snapshot == nil || key.snapshot != snapshot)
        }
    }

    private static func artistPredicate(for filter: ArtistFilter) -> (sql: String, bind: String?) {
        switch filter {
        case .all:
            return ("", nil)
        case .unknown:
            return (" AND (artist_key IS NULL OR trim(artist_key) = '')", nil)
        case .named(let key):
            return (" AND artist_key = ?", ListeningDatabase.canonicalArtistKey(key))
        }
    }

    static func querySync(at url: URL, isoDay: String, artistKey: String) -> CalendarDayTimeline? {
        let filter: ArtistFilter = artistKey.isEmpty ? .all : .named(artistKey)
        return querySync(at: url, isoDay: isoDay, artistFilter: filter)
    }

    static func querySync(at url: URL, isoDay: String, artistFilter: ArtistFilter) -> CalendarDayTimeline? {
        guard let civil = CivilDate.parseISO(isoDay), CivilDate.isSupported(civil) else { return nil }
        let normalized = civil.isoString
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        do {
            let database = try ListeningDatabase.readOnlyDatabase(at: url)
            let connection = try database.connect()

            let metaRes = try connection.query("SELECT key, value FROM metadata")
            let metaKeys = metaRes[0].cast(to: String.self)
            let metaVals = metaRes[1].cast(to: String.self)
            var metadata: [String: String] = [:]
            for i in 0..<metaRes.rowCount {
                if let k = metaKeys[i], let v = metaVals[i] {
                    metadata[k] = v
                }
            }
            guard let versionStr = metadata["schema_version"],
                  Int(versionStr) == ListeningDatabase.schemaVersion else {
                return nil
            }

            let predicate = artistPredicate(for: artistFilter)
            let sql = """
                SELECT
                    CAST(local_hour AS INTEGER),
                    ANY_VALUE(song_title),
                    ANY_VALUE(artist_name),
                    CAST(SUM(duration_ms) AS BIGINT),
                    ANY_VALUE(artist_key),
                    ANY_VALUE(song_key)
                FROM activity_duration
                WHERE local_date = ?\(predicate.sql)
                GROUP BY local_hour, artist_key, song_key
                ORDER BY local_hour ASC, SUM(duration_ms) DESC
                """
            let prepared = try PreparedStatement(connection: connection, query: sql)
            try prepared.bind(normalized, at: 1)
            if let bind = predicate.bind {
                try prepared.bind(bind, at: 2)
            }

            let result = try prepared.execute()
            let hoursCol = result[0].cast(to: Int32.self)
            let titlesCol = result[1].cast(to: String.self)
            let artistsCol = result[2].cast(to: String.self)
            let durCol = result[3].cast(to: Int64.self)
            let artistKeysCol = result[4].cast(to: String.self)
            let songKeysCol = result[5].cast(to: String.self)

            var items: [CalendarHourTrack] = []
            items.reserveCapacity(Int(result.rowCount))
            for i in 0..<result.rowCount {
                guard let h = hoursCol[i], let ms = durCol[i], ms > 0 else { continue }
                items.append(CalendarHourTrack(
                    hour: Int(h),
                    title: titlesCol[i],
                    artist: artistsCol[i],
                    milliseconds: ms,
                    artistKey: artistKeysCol[i],
                    songKey: songKeysCol[i]
                ))
            }

            // Query exact Daily Tracks plays/skips ONLY when metadata confirms coverage for this date.
            var dayPlays: Int64?
            var daySkips: Int64?
            var trackStats: [String: CalendarTrackPlayStats] = [:]
            if metadata["daily_tracks_available"] == "1",
               let startISO = metadata["daily_tracks_start_date"],
               let throughISO = metadata["daily_tracks_through_date"],
               normalized >= startISO && normalized <= throughISO {
                let playsSQL = """
                    SELECT
                        artist_key,
                        song_key,
                        CAST(SUM(plays) AS BIGINT),
                        CAST(SUM(skips) AS BIGINT)
                    FROM daily_song_plays
                    WHERE local_date = ?\(predicate.sql)
                    GROUP BY artist_key, song_key
                    """
                let playsPrepared = try PreparedStatement(connection: connection, query: playsSQL)
                try playsPrepared.bind(normalized, at: 1)
                if let bind = predicate.bind {
                    try playsPrepared.bind(bind, at: 2)
                }
                let playsResult = try playsPrepared.execute()
                let pArtistCol = playsResult[0].cast(to: String.self)
                let pSongCol = playsResult[1].cast(to: String.self)
                let pPlaysCol = playsResult[2].cast(to: Int64.self)
                let pSkipsCol = playsResult[3].cast(to: Int64.self)
                var totalPlays: Int64 = 0
                var totalSkips: Int64 = 0
                for i in 0..<playsResult.rowCount {
                    let p = max(0, pPlaysCol[i] ?? 0)
                    let s = max(0, pSkipsCol[i] ?? 0)
                    totalPlays = SafeMath.saturatingAdd(totalPlays, p)
                    totalSkips = SafeMath.saturatingAdd(totalSkips, s)
                    if let sKey = pSongCol[i], !sKey.isEmpty {
                        let aKey = pArtistCol[i] ?? ""
                        trackStats["\(aKey)\u{1F}\(sKey)"] = CalendarTrackPlayStats(plays: p, skips: s)
                    }
                }
                dayPlays = totalPlays
                daySkips = totalSkips
            }

            withExtendedLifetime(database) {}
            return CalendarDayTimeline.build(
                isoDay: normalized,
                hourlyTracks: items,
                plays: dayPlays,
                skips: daySkips,
                trackPlayStats: trackStats
            )
        } catch {
            return nil
        }
    }
}


@MainActor
final class DayHourlyTimelineView: NSView {
    enum Selection: Equatable {
        case allDay
        case cluster(Int)
        case hour(Int)
    }

    var onSelect: ((Selection) -> Void)?
    var onHoverHour: ((CalendarHourBucket?) -> Void)?

    private(set) var timeline: CalendarDayTimeline?
    private(set) var selection: Selection = .allDay
    private var hoveredHour: Int?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("24-hour listening timeline")
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(timeline: CalendarDayTimeline?, selection: Selection) {
        self.timeline = timeline
        self.selection = selection
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        HoverTracker.refresh(
            on: self,
            replacing: &trackingArea,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
    }

    private func plotRect() -> NSRect {
        NSRect(x: 4, y: 4, width: max(24, bounds.width - 8), height: max(18, bounds.height - 22))
    }

    private func hourIndex(at point: NSPoint) -> Int? {
        let plot = plotRect()
        guard point.x >= plot.minX, point.x <= plot.maxX, point.y >= 0, point.y <= bounds.height else { return nil }
        let raw = Int(floor((point.x - plot.minX) / (plot.width / 24.0)))
        return min(23, max(0, raw))
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let h = hourIndex(at: local)
        if h != hoveredHour {
            hoveredHour = h
            if let h, let timeline, timeline.hours.indices.contains(h) {
                onHoverHour?(timeline.hours[h])
            } else {
                onHoverHour?(nil)
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredHour != nil {
            hoveredHour = nil
            onHoverHour?(nil)
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let h = hourIndex(at: local),
              let timeline,
              timeline.hours.indices.contains(h),
              timeline.hours[h].milliseconds > 0 else {
            if selection != .allDay {
                selection = .allDay
                onSelect?(.allDay)
                needsDisplay = true
            }
            return
        }
        let next: Selection = (selection == .hour(h)) ? .allDay : .hour(h)
        selection = next
        onSelect?(next)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let plot = plotRect()
        let colW = plot.width / 24.0
        let gap: CGFloat = min(3.5, max(1.5, colW * 0.14))

        // Always render baseline rule and 24-hour axis labels (including while loading) to prevent layout/visual shift.
        Theme.hairline.setFill()
        NSRect(x: plot.minX, y: plot.maxY, width: plot.width, height: 1).fill()

        if let timeline {
            let maxMs = max(Int64(1), timeline.hours.map(\.milliseconds).max() ?? 1)

            // Cluster backdrop bands so contiguous listening sessions stand out visually.
            for cluster in timeline.clusters {
                let x0 = plot.minX + CGFloat(cluster.startHour) * colW
                let x1 = plot.minX + CGFloat(cluster.endHour + 1) * colW
                let band = NSRect(x: x0 + 0.5, y: plot.minY, width: max(4, x1 - x0 - 1), height: plot.height)
                let isSelectedCluster: Bool
                if case .cluster(let cid) = selection {
                    isSelectedCluster = (cid == cluster.id)
                } else {
                    isSelectedCluster = false
                }
                let bg = isSelectedCluster
                    ? Theme.raspberryTint.withAlphaComponent(0.75)
                    : Theme.surfaceSubtle.withAlphaComponent(0.55)
                let path = NSBezierPath(roundedRect: band, xRadius: 5, yRadius: 5)
                bg.setFill()
                path.fill()
                if isSelectedCluster {
                    Theme.raspberryBorder.withAlphaComponent(0.85).setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }

            // 24 hour bars.
            for bucket in timeline.hours {
                let x = plot.minX + CGFloat(bucket.hour) * colW + gap * 0.5
                let w = max(2, colW - gap)
                let isHovered = (hoveredHour == bucket.hour)
                let isInSelection: Bool
                switch selection {
                case .allDay:
                    isInSelection = true
                case .hour(let h):
                    isInSelection = (h == bucket.hour)
                case .cluster(let cid):
                    if let c = timeline.clusters.first(where: { $0.id == cid }) {
                        isInSelection = c.hourRange.contains(bucket.hour)
                    } else {
                        isInSelection = true
                    }
                }

                if bucket.milliseconds <= 0 {
                    let tickRect = NSRect(x: x, y: plot.maxY - 2, width: w, height: 2)
                    Theme.calendarEmptyCell.withAlphaComponent(isHovered ? 0.95 : 0.65).setFill()
                    tickRect.fill()
                    continue
                }

                let ratio = CGFloat(bucket.milliseconds) / CGFloat(maxMs)
                let barH = max(4, (plot.height - 4) * ratio)
                let barRect = NSRect(x: x, y: plot.maxY - barH, width: w, height: barH)
                let heat = Theme.calendarHeatColor(for: Float(0.22 + 0.78 * pow(Double(ratio), 0.72)))
                let fill = isInSelection ? heat : heat.withAlphaComponent(0.28)
                let path = NSBezierPath(roundedRect: barRect, xRadius: min(3, w * 0.35), yRadius: min(3, w * 0.35))
                fill.setFill()
                path.fill()

                if isHovered || selection == .hour(bucket.hour) {
                    NSColor.white.withAlphaComponent(selection == .hour(bucket.hour) ? 0.9 : 0.55).setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        } else {
            // Subtle baseline placeholders while hourly DuckDB query is in flight.
            for hour in 0..<24 {
                let x = plot.minX + CGFloat(hour) * colW + gap * 0.5
                let w = max(2, colW - gap)
                Theme.calendarEmptyCell.withAlphaComponent(0.55).setFill()
                NSRect(x: x, y: plot.maxY - 2, width: w, height: 2).fill()
            }
        }

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 9.5, weight: .medium),
            .foregroundColor: Theme.textTertiary
        ]
        for (hour, text) in [(0, "12 AM"), (6, "6 AM"), (12, "12 PM"), (18, "6 PM"), (24, "12 AM")] {
            let s = text as NSString
            let sz = s.size(withAttributes: labelAttrs)
            let xRaw = plot.minX + plot.width * CGFloat(hour) / 24.0
            let tx: CGFloat
            if hour == 0 {
                tx = plot.minX
            } else if hour == 24 {
                tx = plot.maxX - sz.width
            } else {
                tx = xRaw - sz.width * 0.5
            }
            s.draw(at: NSPoint(x: tx, y: plot.maxY + 4), withAttributes: labelAttrs)
        }
    }
}
