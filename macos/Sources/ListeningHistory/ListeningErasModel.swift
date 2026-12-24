import Foundation

// MARK: - Reading the optional eras report

/// Structured subset of `eras.json`. Every optional value is preserved as
/// optional so compact reports and older analyses never cause the UI to invent
/// a confidence reason, driver, interval or gap that the source did not report.
struct ListeningErasReport: Equatable {
    struct Share: Equatable {
        let name: String
        let fraction: Double
    }

    struct Interval: Equatable {
        let low: Double
        let high: Double
    }

    struct Driver: Equatable {
        let name: String
        let deltaPP: Double
        let lowPP: Double?
        let highPP: Double?
        let qValue: Double?
        let previousPlays: Int?
        let currentPlays: Int?
        let chronologicalSignConsistent: Bool?
    }

    struct DriverFamily: Equatable {
        let rising: [Driver]
        let falling: [Driver]
        let candidatesTested: Int?
        let significantCount: Int?
        let minAbsoluteDeltaPP: Double?
        let unknownShareDeltaPP: Double?

        var maxAbsDeltaPP: Double {
            let maxRising = rising.map { abs($0.deltaPP) }.max() ?? 0
            let maxFalling = falling.map { abs($0.deltaPP) }.max() ?? 0
            return max(maxRising, maxFalling)
        }

        var isEmpty: Bool {
            rising.isEmpty && falling.isEmpty
        }
    }

    struct BoundaryEvidence: Equatable {
        let startMonday: String
        let hellingerArtist: Double?
        let hellingerGenre: Double?
        let recoveryExact: Double?
        let recoveryNear: Double?
    }

    struct Track: Equatable {
        let reference: String
        let linkedArtist: String?
        let plays: Int?
        let durationMs: Int64?
    }

    struct Era: Equatable {
        let index: Int
        let title: String
        let blockStartMonday: String?
        let start: CivilDate
        let end: CivilDate
        let supportedWeeks: Int?
        let plays: Int?
        let durationMs: Int64?
        let confidence: String?
        let confidenceReasons: [String]
        let topArtist: Share?
        let topGenre: Share?
        let artistHHI: Double?
        let effectiveArtists: Double?
        let topOneArtistShare: Double?
        let unknownArtistShare: Double?
        let unknownGenreShare: Double?
        let uncertainty: [String: Interval]
        let boundary: BoundaryEvidence?
        let artists: DriverFamily?
        let genres: DriverFamily?
        let tracks: [Track]
        let isDetailed: Bool
        let isFirstInBlock: Bool

        var span: String {
            TimeRange.rangeLabel(start: start, end: end)
        }

        var dayCount: Int {
            end.dayNumber - start.dayNumber + 1
        }

        var calendarWeeks: Int? {
            dayCount >= 7 && dayCount % 7 == 0 ? dayCount / 7 : nil
        }

        var weekCoverageFraction: Double? {
            guard let supportedWeeks, let calendarWeeks, calendarWeeks > 0 else { return nil }
            return min(max(Double(supportedWeeks) / Double(calendarWeeks), 0), 1)
        }

        var confidenceTitle: String {
            guard let confidence, !confidence.isEmpty else { return "Confidence not reported" }
            return "\(confidence.capitalized) confidence"
        }
    }

    struct DisplayInterval: Equatable {
        let key: String
        let label: String
        let low: Double
        let high: Double
        let isPercent: Bool
        let places: Int
    }

    static let uncertaintyOrder: [(key: String, label: String, isPercent: Bool, places: Int)] = [
        ("effective_artists", "Effective artists", false, 1),
        ("top1_artist_share", "Top-1 artist share", true, 1),
        ("top5_artist_share", "Top-5 artist share", true, 1),
        ("unknown_artist_share", "Unknown artist share", true, 1),
        ("artist_hhi_known", "Artist HHI", false, 3),
        ("concentration", "Concentration", false, 3),
        ("unknown_genre_share", "Unknown genre share", true, 1),
        ("genre_hhi_known", "Genre HHI", false, 3)
    ]

    static func orderedIntervals(for era: Era) -> [DisplayInterval] {
        var result: [DisplayInterval] = []
        var seen = Set<String>()
        for spec in uncertaintyOrder where !seen.contains(spec.key) {
            guard let interval = era.uncertainty[spec.key] else { continue }
            seen.insert(spec.key)
            result.append(DisplayInterval(
                key: spec.key,
                label: spec.label,
                low: interval.low,
                high: interval.high,
                isPercent: spec.isPercent,
                places: spec.places
            ))
        }
        return result
    }

    struct Gap: Equatable {
        let start: CivilDate
        let end: CivilDate

        var dayCount: Int {
            end.dayNumber - start.dayNumber + 1
        }

        var span: String {
            TimeRange.rangeLabel(start: start, end: end)
        }
    }

    struct SuppressedBlock: Equatable {
        let start: CivilDate
        let end: CivilDate
        let supportedWeeks: Int?
        let plays: Int?
        let durationMs: Int64?

        var span: String {
            TimeRange.rangeLabel(start: start, end: end)
        }
    }

    let eras: [Era]
    let gaps: [Gap]
    let suppressedBlocks: [SuppressedBlock]
    let observedWeeks: Int?
    let supportedWeeks: Int?
    let unsupportedWeeks: Int?

    var isDetailed: Bool { eras.contains(where: \.isDetailed) }

    /// Reads `eras.json` beside `dashboard.json`. When
    /// `expectedRecordedMilliseconds` is supplied, a mismatched validation
    /// total rejects the report exactly like `ListeningPeriod.eras`.
    static func load(beside dashboardPath: String, expectedRecordedMilliseconds: Int64? = nil) -> Self? {
        let url = URL(fileURLWithPath: dashboardPath)
        guard url.lastPathComponent == "dashboard.json" else { return nil }
        let erasURL = url.deletingLastPathComponent().appendingPathComponent("eras.json")
        return load(from: erasURL, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
    }

    static func load(from url: URL, expectedRecordedMilliseconds: Int64? = nil) -> Self? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, expectedRecordedMilliseconds: expectedRecordedMilliseconds)
    }

    static func decode(_ data: Data, expectedRecordedMilliseconds: Int64? = nil) -> Self? {
        guard let raw = try? JSONDecoder().decode(RawReport.self, from: data) else { return nil }
        if let expectedRecordedMilliseconds,
           raw.validation?.actual_recorded_ms != expectedRecordedMilliseconds {
            return nil
        }
        if let actual = raw.validation?.actual_recorded_ms, actual < 0 { return nil }
        guard let primary = raw.primary else { return nil }
        if let coverage = primary.coverage {
            guard isValidCount(coverage.observed_weeks),
                  isValidCount(coverage.supported_weeks),
                  isValidCount(coverage.unsupported_weeks) else { return nil }
        }
        if let suppressed = primary.coverage?.suppressed_blocks {
            for block in suppressed {
                guard let startText = block.start_monday,
                      let endText = block.end_sunday,
                      let start = CivilDate.parseISO(startText),
                      let end = CivilDate.parseISO(endText),
                      CivilDate.isSupported(start), CivilDate.isSupported(end),
                      start.dayNumber <= end.dayNumber,
                      isValidCount(block.supported_weeks),
                      isValidCount(block.plays),
                      isValidNonNegative(block.duration_ms) else { return nil }
            }
        }
        let sourceEras: [RawEra]
        if let blocks = primary.blocks, !blocks.isEmpty {
            sourceEras = blocks.flatMap { block in
                (block.eras ?? []).map { era in
                    var copy = era
                    if copy.block_start_monday == nil { copy.block_start_monday = block.start_monday }
                    return copy
                }
            }
        } else {
            sourceEras = primary.eras_compact ?? []
        }
        let eras = sourceEras.enumerated().compactMap { offset, era -> Era? in
            era.makeEra(index: offset, titleIndex: offset)
        }
        guard eras.count == sourceEras.count else { return nil }
        return Self(
            eras: eras,
            gaps: gaps(between: eras),
            suppressedBlocks: (primary.coverage?.suppressed_blocks ?? []).compactMap { block in
                guard let start = block.start_monday.flatMap(CivilDate.parseISO),
                      let end = block.end_sunday.flatMap(CivilDate.parseISO),
                      start.dayNumber <= end.dayNumber else { return nil }
                return SuppressedBlock(
                    start: start, end: end, supportedWeeks: block.supported_weeks,
                    plays: block.plays, durationMs: block.duration_ms
                )
            },
            observedWeeks: primary.coverage?.observed_weeks,
            supportedWeeks: primary.coverage?.supported_weeks,
            unsupportedWeeks: primary.coverage?.unsupported_weeks
        )
    }

    /// Unobserved calendar days strictly between consecutive modeled eras.
    /// Suppressed sparse blocks remain listed separately rather than being
    /// counted as eras or bridged.
    static func gaps(between eras: [Era]) -> [Gap] {
        let ordered = eras.sorted {
            $0.start.dayNumber == $1.start.dayNumber
                ? $0.end.dayNumber < $1.end.dayNumber
                : $0.start.dayNumber < $1.start.dayNumber
        }
        var result: [Gap] = []
        var furthestEnd: Int?
        for era in ordered {
            if let previousEnd = furthestEnd, era.start.dayNumber > previousEnd + 1 {
                result.append(Gap(
                    start: CivilDate.fromDayNumber(previousEnd + 1),
                    end: CivilDate.fromDayNumber(era.start.dayNumber - 1)
                ))
            }
            furthestEnd = max(furthestEnd ?? era.end.dayNumber, era.end.dayNumber)
        }
        return result
    }
}

// MARK: - Decoding

private struct RawReport: Decodable {
    struct Validation: Decodable {
        let actual_recorded_ms: Int64?
    }
    let validation: Validation?
    let primary: RawPrimary?
}

private struct RawPrimary: Decodable {
    let eras_compact: [RawEra]?
    let blocks: [RawBlock]?
    let coverage: RawCoverage?
}

private struct RawBlock: Decodable {
    let start_monday: String?
    let eras: [RawEra]?
}

private struct RawCoverage: Decodable {
    let observed_weeks: Int?
    let supported_weeks: Int?
    let unsupported_weeks: Int?
    let suppressed_blocks: [RawSuppressed]?
}

private struct RawSuppressed: Decodable {
    let start_monday: String?
    let end_sunday: String?
    let supported_weeks: Int?
    let plays: Int?
    let duration_ms: Int64?
}

private struct RawInterval: Decodable {
    let low: Double?
    let high: Double?
}

private struct RawBoundary: Decodable {
    let start_monday: String?
    let recovery_exact: Double?
    let recovery_near: Double?
}

private struct RawDriver: Decodable {
    let name: String?
    let delta_pp: Double?
    let ci_low_pp: Double?
    let ci_high_pp: Double?
    let q_value: Double?
    let prev_plays: Int?
    let cur_plays: Int?
    let chronological_sign_consistent: Bool?
}

private struct RawDriverFamily: Decodable {
    let candidates_tested: Int?
    let significant_q_0_1: Int?
    let min_abs_delta_pp: Double?
    let unknown_share_delta_pp: Double?
    let rising: [RawDriver]?
    let falling: [RawDriver]?
}

private struct RawTrack: Decodable {
    let track_ref: String?
    let linked_artist: String?
    let plays: Int?
    let duration_ms: Int64?
}

private struct RawConcentration: Decodable {
    let hhi_known: Double?
    let effective_known: Double?
    let top1_known_share: Double?
    let unknown_share: Double?
    let top_known_artist: String?
    let top_known_artist_share: Double?
    let top_known_genre: String?
    let top_known_genre_share: Double?
}

private struct RawUncertainty: Decodable {
    let metrics: [String: RawInterval]?
}

private struct RawEvidence: Decodable {
    let prior_boundary: RawBoundary?
    let hellinger_artist_vs_prior: Double?
    let hellinger_genre_vs_prior: Double?
}

private struct RawEra: Decodable {
    let era_index: Int?
    var block_start_monday: String?
    let start_monday: String?
    let end_sunday: String?
    let supported_weeks: Int?
    let plays: Int?
    let duration_ms: Int64?
    let confidence: String?
    let confidence_reasons: [String]?
    let artist_concentration: RawConcentration?
    let genre_concentration: RawConcentration?
    let uncertainty: RawUncertainty?
    let evidence: RawEvidence?
    let artist_drivers: RawDriverFamily?
    let genre_drivers: RawDriverFamily?
    let drivers_vs_prior: RawDrivers?
    let representative_tracks: [RawTrack]?

    struct RawDrivers: Decodable {
        let artist_drivers: RawDriverFamily?
        let genre_drivers: RawDriverFamily?
    }

    func makeEra(index: Int, titleIndex: Int) -> ListeningErasReport.Era? {
        guard let start = start_monday.flatMap(CivilDate.parseISO),
              let end = end_sunday.flatMap(CivilDate.parseISO),
              CivilDate.isSupported(start), CivilDate.isSupported(end),
              start.dayNumber <= end.dayNumber,
              end.dayNumber - start.dayNumber <= CivilDate.maximumSupportedSpanDays,
              isValidCount(supported_weeks),
              isValidCount(plays),
              isValidNonNegative(duration_ms),
              isValidConcentration(artist_concentration),
              isValidConcentration(genre_concentration),
              isValidUncertainty(uncertainty),
              isValidEvidence(evidence),
              Self.validDriverFamily(artist_drivers),
              Self.validDriverFamily(genre_drivers),
              Self.validDriverFamily(drivers_vs_prior?.artist_drivers),
              Self.validDriverFamily(drivers_vs_prior?.genre_drivers),
              (representative_tracks ?? []).allSatisfy({ isValidCount($0.plays) && isValidNonNegative($0.duration_ms) }) else {
            return nil
        }
        let artistFamily = drivers_vs_prior?.artist_drivers ?? artist_drivers
        let genreFamily = drivers_vs_prior?.genre_drivers ?? genre_drivers
        let metrics = uncertainty?.metrics?.compactMapValues { raw -> ListeningErasReport.Interval? in
            guard let low = raw.low, let high = raw.high else { return nil }
            return .init(low: low, high: high)
        } ?? [:]
        let boundary: ListeningErasReport.BoundaryEvidence?
        if let evidence, !(evidence.prior_boundary == nil) {
            let prior = evidence.prior_boundary
            boundary = .init(
                startMonday: prior?.start_monday ?? "",
                hellingerArtist: evidence.hellinger_artist_vs_prior,
                hellingerGenre: evidence.hellinger_genre_vs_prior,
                recoveryExact: prior?.recovery_exact,
                recoveryNear: prior?.recovery_near
            )
        } else if let evidence {
            boundary = .init(
                startMonday: "",
                hellingerArtist: evidence.hellinger_artist_vs_prior,
                hellingerGenre: evidence.hellinger_genre_vs_prior,
                recoveryExact: nil,
                recoveryNear: nil
            )
        } else {
            boundary = nil
        }
        let detailed = confidence_reasons != nil || artist_concentration != nil
            || genre_concentration != nil || uncertainty != nil || evidence != nil
            || drivers_vs_prior != nil || representative_tracks != nil
        return .init(
            index: index,
            title: "Era \(titleIndex + 1)",
            blockStartMonday: block_start_monday,
            start: start,
            end: end,
            supportedWeeks: supported_weeks,
            plays: plays,
            durationMs: duration_ms,
            confidence: confidence,
            confidenceReasons: confidence_reasons ?? [],
            topArtist: Self.share(artist_concentration?.top_known_artist,
                                  artist_concentration?.top_known_artist_share),
            topGenre: Self.share(genre_concentration?.top_known_genre,
                                 genre_concentration?.top_known_genre_share),
            artistHHI: artist_concentration?.hhi_known,
            effectiveArtists: artist_concentration?.effective_known,
            topOneArtistShare: artist_concentration?.top1_known_share,
            unknownArtistShare: artist_concentration?.unknown_share,
            unknownGenreShare: genre_concentration?.unknown_share,
            uncertainty: metrics,
            boundary: boundary,
            artists: artistFamily.map { Self.family($0) },
            genres: genreFamily.map { Self.family($0) },
            tracks: (representative_tracks ?? []).compactMap { track in
                guard let reference = track.track_ref, !reference.isEmpty else { return nil }
                return .init(reference: reference, linkedArtist: track.linked_artist,
                             plays: track.plays, durationMs: track.duration_ms)
            },
            isDetailed: detailed,
            isFirstInBlock: evidence?.prior_boundary == nil
        )
    }

    private static func validDriverFamily(_ raw: RawDriverFamily?) -> Bool {
        guard let raw else { return true }
        guard isValidCount(raw.candidates_tested),
              isValidCount(raw.significant_q_0_1),
              isValidFinite(raw.min_abs_delta_pp),
              isValidFinite(raw.unknown_share_delta_pp) else { return false }
        for row in (raw.rising ?? []) + (raw.falling ?? []) {
            guard let name = row.name,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  HandoffContract.isCleanText(name),
                  let delta = row.delta_pp, delta.isFinite,
                  isValidFinite(row.ci_low_pp),
                  isValidFinite(row.ci_high_pp),
                  isValidCount(row.prev_plays),
                  isValidCount(row.cur_plays) else { return false }
            if let q = row.q_value, !q.isFinite || q < 0 || q > 1 { return false }
            if let low = row.ci_low_pp, let high = row.ci_high_pp, low > high { return false }
        }
        return true
    }

    private static func share(_ name: String?, _ fraction: Double?) -> ListeningErasReport.Share? {
        guard let name, !name.isEmpty, let fraction, fraction.isFinite else { return nil }
        return .init(name: name, fraction: fraction)
    }

    private static func family(_ raw: RawDriverFamily) -> ListeningErasReport.DriverFamily {
        func rows(_ source: [RawDriver]?) -> [ListeningErasReport.Driver] {
            (source ?? []).compactMap { row in
                guard let name = row.name, !name.isEmpty, let delta = row.delta_pp else { return nil }
                return .init(
                    name: name, deltaPP: delta, lowPP: row.ci_low_pp, highPP: row.ci_high_pp,
                    qValue: row.q_value, previousPlays: row.prev_plays,
                    currentPlays: row.cur_plays,
                    chronologicalSignConsistent: row.chronological_sign_consistent
                )
            }
        }
        return .init(
            rising: rows(raw.rising), falling: rows(raw.falling),
            candidatesTested: raw.candidates_tested,
            significantCount: raw.significant_q_0_1,
            minAbsoluteDeltaPP: raw.min_abs_delta_pp,
            unknownShareDeltaPP: raw.unknown_share_delta_pp
        )
    }
}

private func isValidCount(_ value: Int?) -> Bool {
    value.map { $0 >= 0 } ?? true
}

private func isValidNonNegative(_ value: Int64?) -> Bool {
    value.map { $0 >= 0 } ?? true
}

private func isValidFinite(_ value: Double?) -> Bool {
    value.map { $0.isFinite } ?? true
}

private func isValidNonNegative(_ value: Double?) -> Bool {
    value.map { $0.isFinite && $0 >= 0 } ?? true
}

private func isValidShare(_ value: Double?) -> Bool {
    value.map { $0.isFinite && $0 >= 0 && $0 <= 1 } ?? true
}

private func isValidConcentration(_ raw: RawConcentration?) -> Bool {
    guard let raw else { return true }
    return isValidShare(raw.top1_known_share)
        && isValidShare(raw.unknown_share)
        && isValidShare(raw.top_known_artist_share)
        && isValidShare(raw.top_known_genre_share)
        && isValidNonNegative(raw.hhi_known)
        && isValidNonNegative(raw.effective_known)
}

private func isValidUncertainty(_ raw: RawUncertainty?) -> Bool {
    guard let metrics = raw?.metrics else { return true }
    for interval in metrics.values {
        guard let low = interval.low, let high = interval.high,
              low.isFinite, high.isFinite, low <= high else { return false }
    }
    return true
}

private func isValidEvidence(_ raw: RawEvidence?) -> Bool {
    guard let raw else { return true }
    guard isValidNonNegative(raw.hellinger_artist_vs_prior),
          isValidNonNegative(raw.hellinger_genre_vs_prior),
          isValidFinite(raw.prior_boundary?.recovery_exact),
          isValidFinite(raw.prior_boundary?.recovery_near) else { return false }
    if let start = raw.prior_boundary?.start_monday,
       let parsed = CivilDate.parseISO(start), CivilDate.isSupported(parsed) {
        return true
    }
    return raw.prior_boundary?.start_monday == nil
}
