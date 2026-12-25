import AppKit
import XCTest
@testable import ListeningHistory

final class EraViewTests: XCTestCase {
    // MARK: - Synthetic reports

    private static let fullReport = """
    {
      "schema_version": 1,
      "validation": {"actual_recorded_ms": 1234567},
      "primary": {
        "coverage": {
          "observed_weeks": 20,
          "supported_weeks": 16,
          "unsupported_weeks": 4,
          "suppressed_blocks": [
            {"start_monday":"2024-03-25","end_sunday":"2024-03-31","supported_weeks":1,"plays":3,"duration_ms":60000}
          ]
        },
        "blocks": [
          {
            "block_index": 0,
            "start_monday": "2024-01-01",
            "eras": [
              {
                "era_index": 0,
                "start_monday": "2024-01-01",
                "end_sunday": "2024-02-11",
                "supported_weeks": 6,
                "plays": 120,
                "duration_ms": 3600000,
                "confidence": "high",
                "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                "artist_concentration": {
                  "unknown_share": 0.05,
                  "hhi_known": 0.18,
                  "effective_known": 5.5,
                  "top1_known_share": 0.42,
                  "top_known_artist": "Artist A",
                  "top_known_artist_share": 0.42
                },
                "genre_concentration": {
                  "unknown_share": 0.02,
                  "hhi_known": 0.25,
                  "top_known_genre": "Genre A",
                  "top_known_genre_share": 0.50
                },
                "uncertainty": {"metrics": {
                  "effective_artists": {"low": 4.2, "high": 6.8},
                  "top1_artist_share": {"low": 0.31, "high": 0.52}
                }},
                "evidence": {
                  "prior_boundary": null,
                  "note": "first era in block"
                },
                "drivers_vs_prior": null,
                "representative_tracks": [
                  {"track_ref": "track-001", "linked_artist": "Artist A", "plays": 12, "duration_ms": 180000}
                ]
              },
              {
                "era_index": 1,
                "start_monday": "2024-02-12",
                "end_sunday": "2024-03-24",
                "supported_weeks": 6,
                "plays": 90,
                "duration_ms": 2700000,
                "confidence": "medium",
                "confidence_reasons": ["support=yes", "boundary_stability=no"],
                "artist_concentration": {
                  "unknown_share": 0.08,
                  "hhi_known": 0.26,
                  "effective_known": 3.8,
                  "top1_known_share": 0.55,
                  "top_known_artist": "Artist B",
                  "top_known_artist_share": 0.55
                },
                "genre_concentration": {
                  "unknown_share": 0.03,
                  "hhi_known": 0.22,
                  "top_known_genre": "Genre B",
                  "top_known_genre_share": 0.44
                },
                "uncertainty": {"metrics": {
                  "effective_artists": {"low": 2.9, "high": 4.9},
                  "unknown_artist_share": {"low": 0.04, "high": 0.12}
                }},
                "evidence": {
                  "prior_boundary": {
                    "start_monday": "2024-02-12",
                    "recovery_exact": 0.75,
                    "recovery_near": 0.9
                  },
                  "hellinger_artist_vs_prior": 0.1234,
                  "hellinger_genre_vs_prior": 0.0567
                },
                "drivers_vs_prior": {
                  "hellinger_artist": 0.1234,
                  "hellinger_genre": 0.0567,
                  "artist_drivers": {
                    "candidates_tested": 12,
                    "significant_q_0_1": 2,
                    "min_abs_delta_pp": 0.5,
                    "unknown_share_delta_pp": 0.30,
                    "rising": [
                      {"name":"Artist B","delta_pp":8.2,"ci_low_pp":2.1,"ci_high_pp":14.3,"q_value":0.031,"prev_plays":14,"cur_plays":44,"chronological_sign_consistent":true}
                    ],
                    "falling": [
                      {"name":"Artist A","delta_pp":-6.5,"ci_low_pp":-11.0,"ci_high_pp":-2.0,"q_value":0.045,"prev_plays":50,"cur_plays":18,"chronological_sign_consistent":true}
                    ]
                  },
                  "genre_drivers": {
                    "candidates_tested": 6,
                    "significant_q_0_1": 1,
                    "min_abs_delta_pp": 0.5,
                    "unknown_share_delta_pp": 0.10,
                    "rising": [
                      {"name":"Genre B","delta_pp":5.0,"ci_low_pp":1.0,"ci_high_pp":9.0,"q_value":0.08,"prev_plays":8,"cur_plays":28,"chronological_sign_consistent":false}
                    ],
                    "falling": []
                  }
                },
                "representative_tracks": []
              }
            ]
          },
          {
            "block_index": 1,
            "start_monday": "2024-04-01",
            "eras": [
              {
                "era_index": 0,
                "start_monday": "2024-04-01",
                "end_sunday": "2024-04-28",
                "supported_weeks": 4,
                "plays": 30,
                "duration_ms": 900000,
                "confidence": "low",
                "confidence_reasons": ["support=no"],
                "artist_concentration": {
                  "unknown_share": 0.1,
                  "top_known_artist": "Artist C",
                  "top_known_artist_share": 0.30
                },
                "genre_concentration": {
                  "unknown_share": 0.1,
                  "top_known_genre": "Genre C",
                  "top_known_genre_share": 0.35
                },
                "uncertainty": {"metrics": {}},
                "evidence": {"prior_boundary": null},
                "drivers_vs_prior": null,
                "representative_tracks": []
              }
            ]
          }
        ]
      }
    }
    """

    private static let compactReport = """
    {
      "validation": {"actual_recorded_ms": 7409000},
      "primary": {"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7,"duration_ms":1200000,"plays":20},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7,"duration_ms":1800000,"plays":30}
      ]}
    }
    """

    private static let emptyReport = """
    {"validation":{"actual_recorded_ms":0},"primary":{"eras_compact":[],"coverage":{"observed_weeks":0}}}
    """

    private func makeReport(_ json: String? = nil, expected: Int64? = 1234567) throws -> ListeningErasReport {
        let source = json ?? Self.fullReport
        return try XCTUnwrap(ListeningErasReport.decode(Data(source.utf8), expectedRecordedMilliseconds: expected))
    }

    private static func iso(_ dayNumber: Int) -> String {
        CivilDate.fromDayNumber(dayNumber).isoString
    }

    /// Builds a realistic ~154-week report with long and very short eras,
    /// coverage gaps, sparse suppressed blocks, detailed drivers and uncertainty.
    private static func realisticJSON() -> String {
        struct Draft {
            var days: Int
            var gapAfter: Int = 0
            var confidence: String
            var reasons: [String]
            var plays: Int
            var durationMs: Int64
            var confidenceDetail: Bool = true
            var artist: (String, Double)?
            var genre: (String, Double)?
            var unknownArtist: Double?
            var unknownGenre: Double?
            var effective: Double?
            var hhi: Double?
            var top1: Double?
            var intervals: [(String, Double, Double)] = []
            var recoveryExact: Double = 0.8
            var recoveryNear: Double = 0.92
            var hellingerArtist: Double = 0.2
            var hellingerGenre: Double = 0.12
            var artistsFamily: [String: Any]? = nil
            var genresFamily: [String: Any]? = nil
            var suppressedInGap: [(offset: Int, days: Int, weeks: Int, plays: Int, durationMs: Int64)] = []
            var tracks: [(String, String?, Int, Int64)] = []
            var first: Bool = false
        }
        func driverFamily(testing: Int, significant: Int, unknownDelta: Double?, rising: [[String: Any]], falling: [[String: Any]]) -> [String: Any] {
            var d: [String: Any] = [
                "candidates_tested": testing,
                "significant_q_0_1": significant,
                "min_abs_delta_pp": 0.5,
                "rising": rising,
                "falling": falling
            ]
            if let unknownDelta { d["unknown_share_delta_pp"] = unknownDelta }
            return d
        }
        func row(_ name: String, _ delta: Double, _ low: Double, _ high: Double, _ q: Double, _ prev: Int, _ cur: Int, _ consistent: Bool = true) -> [String: Any] {
            ["name": name, "delta_pp": delta, "ci_low_pp": low, "ci_high_pp": high, "q_value": q,
             "prev_plays": prev, "cur_plays": cur, "chronological_sign_consistent": consistent]
        }

        var drafts: [Draft] = []
        drafts.append(Draft(
            days: 224, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 1480, durationMs: 48_600_000, artist: ("Mira Solace", 0.52), genre: ("Dream Pop", 0.48),
            unknownArtist: 0.03, unknownGenre: 0.02, effective: 3.1, hhi: 0.34, top1: 0.52,
            intervals: [("effective_artists", 2.6, 3.8), ("top1_artist_share", 0.46, 0.58), ("unknown_artist_share", 0.02, 0.05)],
            tracks: [("mira-solace-hold-the-light", "Mira Solace", 84, 25_200_000)],
            first: true
        ))
        drafts.append(Draft(
            days: 63, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 610, durationMs: 21_300_000, artist: ("Mira Solace", 0.41), genre: ("Dream Pop", 0.39),
            unknownArtist: 0.04, unknownGenre: 0.03, effective: 3.6, hhi: 0.28, top1: 0.41,
            intervals: [("effective_artists", 2.9, 4.4), ("top1_artist_share", 0.35, 0.47), ("unknown_artist_share", 0.02, 0.06)],
            recoveryExact: 0.86, recoveryNear: 0.95, hellingerArtist: 0.1684, hellingerGenre: 0.0921,
            artistsFamily: driverFamily(testing: 14, significant: 2, unknownDelta: 0.4,
                rising: [row("Golden Hour Choir", 7.8, 2.4, 13.2, 0.018, 12, 71)],
                falling: [row("Mira Solace", -5.2, -9.6, -0.8, 0.041, 122, 74)]),
            genresFamily: driverFamily(testing: 7, significant: 1, unknownDelta: 0.1,
                rising: [row("Indie Folk", 4.1, 0.3, 7.9, 0.072, 8, 39)],
                falling: [row("Dream Pop", -3.7, -7.0, -0.4, 0.078, 54, 31)]),
            tracks: [("golden-hour-choir-lantern", "Golden Hour Choir", 22, 6_600_000)]
        ))
        drafts.append(Draft(
            days: 35, confidence: "medium", reasons: ["support=yes", "boundary_stability=no"],
            plays: 290, durationMs: 9_900_000, artist: ("Kaya & The Tide", 0.33), genre: ("Indie Folk", 0.37),
            unknownArtist: 0.06, unknownGenre: 0.04, effective: 4.2, hhi: 0.22, top1: 0.33,
            intervals: [("effective_artists", 3.3, 5.1), ("top1_artist_share", 0.27, 0.40)],
            recoveryExact: 0.64, recoveryNear: 0.81, hellingerArtist: 0.2143, hellingerGenre: 0.1302,
            artistsFamily: driverFamily(testing: 11, significant: 2, unknownDelta: 0.2,
                rising: [row("Kaya & The Tide", 6.1, 0.9, 11.3, 0.052, 14, 57)],
                falling: [row("Mira Solace", -4.8, -9.1, -0.5, 0.077, 41, 19)]),
            genresFamily: driverFamily(testing: 5, significant: 1, unknownDelta: 0.1,
                rising: [row("Indie Folk", 4.9, 0.4, 9.4, 0.083, 9, 40, false)], falling: [])
        ))
        drafts.append(Draft(
            days: 14, gapAfter: 63, confidence: "low", reasons: ["support=no", "boundary_stability=no"],
            plays: 132, durationMs: 4_300_000, artist: ("Golden Hour Choir", 0.29), genre: ("Indie Folk", 0.31),
            unknownArtist: 0.12, unknownGenre: 0.05, effective: 2.8, hhi: 0.30, top1: 0.29,
            intervals: [("effective_artists", 2.1, 3.8), ("unknown_artist_share", 0.06, 0.19)],
            recoveryExact: 0.41, recoveryNear: 0.62, hellingerArtist: 0.3012, hellingerGenre: 0.1555,
            artistsFamily: driverFamily(testing: 9, significant: 2, unknownDelta: 0.9,
                rising: [row("Golden Hour Choir", 11.2, 3.0, 19.4, 0.004, 9, 52)],
                falling: [row("Kaya & The Tide", -7.3, -13.6, -1.0, 0.037, 38, 11)]),
            genresFamily: driverFamily(testing: 4, significant: 1, unknownDelta: nil,
                rising: [row("Indie Folk", 5.6, 0.6, 10.6, 0.049, 6, 29)], falling: []),
            suppressedInGap: [(offset: 21, days: 7, weeks: 1, plays: 4, durationMs: 240_000)]
        ))
        drafts.append(Draft(
            days: 112, gapAfter: 28, confidence: "medium", reasons: ["support=yes", "boundary_stability=yes", "sample_size=moderate"],
            plays: 420, durationMs: 20_100_000, artist: ("Nia Okafor", 0.38), genre: ("Neo Soul", 0.41),
            unknownArtist: 0.07, unknownGenre: 0.04, effective: 5.2, hhi: 0.19, top1: 0.38,
            intervals: [
                ("effective_artists", 4.1, 6.4), ("top1_artist_share", 0.29, 0.47),
                ("unknown_artist_share", 0.04, 0.10), ("artist_hhi_known", 0.14, 0.25)
            ],
            recoveryExact: 0.78, recoveryNear: 0.91, hellingerArtist: 0.2912, hellingerGenre: 0.1846,
            artistsFamily: driverFamily(testing: 16, significant: 3, unknownDelta: 0.3,
                rising: [
                    row("Nia Okafor", 10.4, 4.2, 16.6, 0.012, 22, 138),
                    row("Kaya & The Tide", 5.8, 1.1, 10.5, 0.041, 18, 61)
                ],
                falling: [row("Mira Solace", -8.7, -14.9, -2.5, 0.023, 96, 34)]),
            genresFamily: driverFamily(testing: 8, significant: 2, unknownDelta: 0.2,
                rising: [row("Neo Soul", 7.2, 2.0, 12.4, 0.028, 30, 104)],
                falling: [row("Dream Pop", -5.1, -9.8, -0.4, 0.061, 88, 41, false)]),
            tracks: [
                ("nia-okafor-after-rain", "Nia Okafor", 67, 20_100_000),
                ("kaya-tide-harbor", "Kaya & The Tide", 31, 9_300_000)
            ]
        ))
        drafts.append(Draft(
            days: 84, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 520, durationMs: 15_600_000, artist: ("Nia Okafor", 0.35), genre: ("Neo Soul", 0.44),
            unknownArtist: 0.05, unknownGenre: 0.03, effective: 4.8, hhi: 0.21, top1: 0.35,
            intervals: [("effective_artists", 3.9, 5.9), ("top1_artist_share", 0.28, 0.43)],
            recoveryExact: 0.88, recoveryNear: 0.96, hellingerArtist: 0.1421, hellingerGenre: 0.0784,
            artistsFamily: driverFamily(testing: 13, significant: 2, unknownDelta: 0.1,
                rising: [row("Kaya & The Tide", 4.6, 0.8, 8.4, 0.064, 19, 46)],
                falling: [row("Golden Hour Choir", -5.9, -10.7, -1.1, 0.032, 58, 21)]),
            genresFamily: driverFamily(testing: 6, significant: 1, unknownDelta: 0.1,
                rising: [row("Neo Soul", 3.2, 0.3, 6.1, 0.081, 44, 79)], falling: [])
        ))
        drafts.append(Draft(
            days: 21, gapAfter: 14, confidence: "low", reasons: ["support=no", "sample_size=small"],
            plays: 96, durationMs: 3_100_000, artist: ("Kaya & The Tide", 0.27), genre: ("Indie Folk", 0.28),
            unknownArtist: 0.15, unknownGenre: 0.06, effective: 2.6, hhi: 0.31, top1: 0.27,
            intervals: [("effective_artists", 1.9, 3.5), ("unknown_artist_share", 0.09, 0.23)],
            recoveryExact: 0.52, recoveryNear: 0.70, hellingerArtist: 0.3310, hellingerGenre: 0.1712,
            artistsFamily: driverFamily(testing: 8, significant: 1, unknownDelta: 1.1,
                rising: [row("Kaya & The Tide", 5.5, -0.6, 11.6, 0.089, 22, 36)], falling: []),
            genresFamily: nil,
            suppressedInGap: [(offset: 7, days: 7, weeks: 1, plays: 3, durationMs: 180_000)]
        ))
        drafts.append(Draft(
            days: 154, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 980, durationMs: 31_200_000, artist: ("The Quiet Archive", 0.44), genre: ("Ambient", 0.46),
            unknownArtist: 0.02, unknownGenre: 0.02, effective: 3.7, hhi: 0.27, top1: 0.44,
            intervals: [("effective_artists", 3.0, 4.6), ("top1_artist_share", 0.38, 0.50)],
            recoveryExact: 0.91, recoveryNear: 0.97, hellingerArtist: 0.2034, hellingerGenre: 0.1130,
            artistsFamily: driverFamily(testing: 15, significant: 2, unknownDelta: -0.2,
                rising: [row("The Quiet Archive", 9.4, 3.8, 15.0, 0.011, 16, 96)],
                falling: [row("Kaya & The Tide", -6.2, -11.4, -1.0, 0.035, 64, 26)]),
            genresFamily: driverFamily(testing: 6, significant: 2, unknownDelta: 0.0,
                rising: [row("Ambient", 7.8, 2.6, 13.0, 0.020, 18, 88)],
                falling: [row("Indie Folk", -5.5, -10.2, -0.8, 0.044, 61, 25)]),
            tracks: [("quiet-archive-blue-hour", "The Quiet Archive", 104, 31_200_000)]
        ))
        drafts.append(Draft(
            days: 77, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 470, durationMs: 14_100_000, artist: ("The Quiet Archive", 0.40), genre: ("Ambient", 0.42),
            unknownArtist: 0.03, unknownGenre: 0.02, effective: 3.5, hhi: 0.25, top1: 0.40,
            intervals: [("effective_artists", 2.9, 4.4), ("top1_artist_share", 0.34, 0.47)],
            recoveryExact: 0.75, recoveryNear: 0.89, hellingerArtist: 0.1548, hellingerGenre: 0.0892,
            artistsFamily: driverFamily(testing: 12, significant: 2, unknownDelta: 0.1,
                rising: [row("Mira Solace", 5.1, 0.6, 9.6, 0.071, 11, 44)],
                falling: [row("The Quiet Archive", -3.9, -7.8, 0.0, 0.095, 88, 48)]),
            genresFamily: nil
        ))
        drafts.append(Draft(
            days: 10, gapAfter: 5, confidence: "medium", reasons: ["support=yes", "boundary_stability=no"],
            plays: 74, durationMs: 2_400_000, artist: ("Mira Solace", 0.31), genre: ("Dream Pop", 0.33),
            unknownArtist: 0.09, unknownGenre: 0.04, effective: 3.0, hhi: 0.23, top1: 0.31,
            intervals: [("effective_artists", 2.2, 3.9)],
            recoveryExact: 0.48, recoveryNear: 0.74, hellingerArtist: 0.2642, hellingerGenre: 0.1670,
            artistsFamily: driverFamily(testing: 7, significant: 1, unknownDelta: 0.2,
                rising: [row("Mira Solace", 8.0, 1.2, 14.8, 0.043, 8, 31)], falling: []),
            genresFamily: nil
        ))
        drafts.append(Draft(
            days: 4, gapAfter: 56, confidence: "low", reasons: ["support=no"],
            plays: 21, durationMs: 700_000, artist: ("Golden Hour Choir", 0.22), genre: ("Indie Folk", 0.24),
            unknownArtist: 0.21, unknownGenre: 0.08, effective: 2.1, hhi: 0.36, top1: 0.22,
            intervals: [],
            recoveryExact: 0.33, recoveryNear: 0.51, hellingerArtist: 0.3910, hellingerGenre: 0.2015,
            artistsFamily: driverFamily(testing: 10, significant: 0, unknownDelta: 0.6, rising: [], falling: []),
            genresFamily: nil,
            suppressedInGap: [(offset: 22, days: 7, weeks: 1, plays: 5, durationMs: 300_000)]
        ))
        drafts.append(Draft(
            days: 112, confidence: "high", reasons: ["support=yes", "boundary_stability=yes"],
            plays: 740, durationMs: 24_000_000, artist: ("Nia Okafor", 0.49), genre: ("Neo Soul", 0.51),
            unknownArtist: 0.04, unknownGenre: 0.03, effective: 2.9, hhi: 0.30, top1: 0.49,
            intervals: [("effective_artists", 2.4, 3.9), ("top1_artist_share", 0.43, 0.55)],
            recoveryExact: 0.84, recoveryNear: 0.94, hellingerArtist: 0.2215, hellingerGenre: 0.1408,
            artistsFamily: driverFamily(testing: 14, significant: 2, unknownDelta: 0.1,
                rising: [row("Nia Okafor", 12.3, 5.4, 19.2, 0.006, 13, 120)],
                falling: [row("The Quiet Archive", -7.7, -13.4, -2.0, 0.024, 72, 24)]),
            genresFamily: driverFamily(testing: 6, significant: 1, unknownDelta: 0.0,
                rising: [row("Neo Soul", 6.4, 1.4, 11.4, 0.039, 22, 96)], falling: []),
            tracks: [("nia-okafor-night-ferry", "Nia Okafor", 55, 16_500_000)]
        ))

        var eras: [[String: Any]] = []
        var suppressed: [[String: Any]] = []
        var cursor = CivilDate(year: 2022, month: 6, day: 6).dayNumber
        var observedDays = 0
        for (index, draft) in drafts.enumerated() {
            let startDay = cursor
            let endDay = cursor + draft.days - 1
            let startISO = Self.iso(startDay)
            let endISO = Self.iso(endDay)
            var era: [String: Any] = [
                "era_index": index,
                "start_monday": startISO,
                "end_sunday": endISO,
                "supported_weeks": max(1, draft.days / 7),
                "plays": draft.plays,
                "duration_ms": draft.durationMs,
                "confidence": draft.confidence,
                "confidence_reasons": draft.reasons
            ]
            var artistConc: [String: Any] = ["unknown_share": draft.unknownArtist ?? 0.0]
            if let a = draft.artist {
                artistConc["top_known_artist"] = a.0
                artistConc["top_known_artist_share"] = a.1
            }
            if let v = draft.hhi { artistConc["hhi_known"] = v }
            if let v = draft.effective { artistConc["effective_known"] = v }
            if let v = draft.top1 { artistConc["top1_known_share"] = v }
            era["artist_concentration"] = artistConc
            var genreConc: [String: Any] = ["unknown_share": draft.unknownGenre ?? 0.0]
            if let g = draft.genre {
                genreConc["top_known_genre"] = g.0
                genreConc["top_known_genre_share"] = g.1
            }
            era["genre_concentration"] = genreConc
            if !draft.intervals.isEmpty {
                var metrics: [String: Any] = [:]
                for (key, low, high) in draft.intervals {
                    metrics[key] = ["low": low, "high": high]
                }
                era["uncertainty"] = ["metrics": metrics]
            }
            if draft.first {
                era["evidence"] = ["prior_boundary": NSNull(), "note": "first era in block"]
            } else {
                era["evidence"] = [
                    "prior_boundary": ["start_monday": startISO, "recovery_exact": draft.recoveryExact, "recovery_near": draft.recoveryNear],
                    "hellinger_artist_vs_prior": draft.hellingerArtist,
                    "hellinger_genre_vs_prior": draft.hellingerGenre
                ]
            }
            if draft.artistsFamily != nil || draft.genresFamily != nil {
                var drivers: [String: Any] = [:]
                if let af = draft.artistsFamily { drivers["artist_drivers"] = af }
                if let gf = draft.genresFamily { drivers["genre_drivers"] = gf }
                era["drivers_vs_prior"] = drivers
            }
            era["representative_tracks"] = draft.tracks.map { track in
                var t: [String: Any] = ["track_ref": track.0, "plays": track.2, "duration_ms": track.3]
                if let artist = track.1 { t["linked_artist"] = artist }
                return t
            }
            eras.append(era)
            observedDays += draft.days
            if draft.gapAfter > 0 {
                let gapStart = endDay + 1
                for block in draft.suppressedInGap {
                    let s = gapStart + block.offset
                    suppressed.append([
                        "start_monday": Self.iso(s), "end_sunday": Self.iso(s + block.days - 1),
                        "supported_weeks": block.weeks, "plays": block.plays, "duration_ms": block.durationMs
                    ])
                }
            }
            cursor = endDay + 1 + draft.gapAfter
        }

        let firstDay = CivilDate(year: 2022, month: 6, day: 6).dayNumber
        let spanDays = cursor - firstDay
        let observedWeeks = Int(ceil(Double(spanDays) / 7.0))
        let supportedWeeks = min(observedWeeks, max(1, observedDays / 7))
        let payload: [String: Any] = [
            "schema_version": 1,
            "validation": ["actual_recorded_ms": 999_999],
            "primary": [
                "coverage": [
                    "observed_weeks": observedWeeks,
                    "supported_weeks": supportedWeeks,
                    "unsupported_weeks": observedWeeks - supportedWeeks,
                    "suppressed_blocks": suppressed
                ],
                "blocks": [[
                    "block_index": 0,
                    "start_monday": Self.iso(CivilDate(year: 2022, month: 6, day: 6).dayNumber),
                    "eras": eras
                ]]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    private static func shortErasJSON() -> String {
        // Twelve short eras across ~60 days to stress label collision handling.
        var eras: [[String: Any]] = []
        let lengths = [2, 1, 3, 2, 1, 4, 2, 3, 1, 2, 5, 2]
        let gapsAfter = [11, 7, 13, 5, 17, 9, 6, 15, 8, 12, 10, 0]
        var cursor = CivilDate(year: 2024, month: 1, day: 1).dayNumber
        for (index, days) in lengths.enumerated() {
            let start = cursor
            let end = cursor + days - 1
            let confidence: String = index % 3 == 0 ? "low" : "medium"
            let evidence: [String: Any] = index == 0
                ? ["prior_boundary": NSNull()]
                : [
                    "prior_boundary": ["start_monday": Self.iso(start), "recovery_exact": 0.5, "recovery_near": 0.7],
                    "hellinger_artist_vs_prior": 0.2,
                    "hellinger_genre_vs_prior": 0.1
                ]
            let artistShare: [String: Any] = [
                "unknown_share": 0.05,
                "top_known_artist": "Tiny Era Artist \(index + 1)",
                "top_known_artist_share": 0.3
            ]
            let metrics: [String: Any] = [:]
            var era: [String: Any] = [
                "era_index": index,
                "start_monday": Self.iso(start),
                "end_sunday": Self.iso(end),
                "supported_weeks": 1,
                "plays": 10 + index,
                "duration_ms": 300_000,
                "confidence": confidence,
                "confidence_reasons": ["support=yes"],
                "artist_concentration": artistShare,
                "uncertainty": ["metrics": metrics],
                "evidence": evidence,
                "representative_tracks": []
            ]
            if index > 0 {
                era["drivers_vs_prior"] = [
                    "artist_drivers": [
                        "candidates_tested": 5,
                        "significant_q_0_1": 1,
                        "min_abs_delta_pp": 0.5,
                        "unknown_share_delta_pp": 0.0,
                        "rising": [["name": "Tiny Era Artist \(index + 1)", "delta_pp": 4.0, "ci_low_pp": 0.5, "ci_high_pp": 7.5, "q_value": 0.04, "prev_plays": 2, "cur_plays": 9, "chronological_sign_consistent": true]],
                        "falling": []
                    ]
                ]
            }
            eras.append(era)
            cursor = end + 1 + gapsAfter[index]
        }
        let payload: [String: Any] = [
            "validation": ["actual_recorded_ms": 1000],
            "primary": [
                "coverage": ["observed_weeks": 18, "supported_weeks": 18, "unsupported_weeks": 0, "suppressed_blocks": []],
                "blocks": [[
                    "block_index": 0,
                    "start_monday": Self.iso(CivilDate(year: 2024, month: 1, day: 1).dayNumber),
                    "eras": eras
                ]]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    private static func singleEraJSON() -> String {
        let payload: [String: Any] = [
            "validation": ["actual_recorded_ms": 5000],
            "primary": ["blocks": [[
                "block_index": 0,
                "start_monday": "2024-03-04",
                "eras": [[
                    "era_index": 0,
                    "start_monday": "2024-03-04",
                    "end_sunday": "2024-05-26",
                    "supported_weeks": 12,
                    "plays": 640,
                    "duration_ms": 18_000_000,
                    "confidence": "high",
                    "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                    "artist_concentration": [
                        "unknown_share": 0.04,
                        "hhi_known": 0.22,
                        "effective_known": 4.4,
                        "top1_known_share": 0.39,
                        "top_known_artist": "Solo Season Artist",
                        "top_known_artist_share": 0.39
                    ],
                    "genre_concentration": [
                        "unknown_share": 0.03,
                        "top_known_genre": "Synth Pop",
                        "top_known_genre_share": 0.47
                    ],
                    "uncertainty": ["metrics": ["effective_artists": ["low": 3.4, "high": 5.6]]],
                    "evidence": ["prior_boundary": NSNull()],
                    "representative_tracks": [
                        ["track_ref": "solo-01", "linked_artist": "Solo Season Artist", "plays": 41, "duration_ms": 12_300_000]
                    ]
                ]]
            ]]]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Model & presentation

    func testFullReportDecodesTimelineGapsDriversAndUncertainty() throws {
        let report = try makeReport()
        XCTAssertEqual(report.eras.map(\.title), ["Era 1", "Era 2", "Era 3"])
        XCTAssertEqual(report.eras.map(\.index), [0, 1, 2])
        XCTAssertEqual(report.eras.map(\.isFirstInBlock), [true, false, true])
        XCTAssertTrue(report.isDetailed)
        XCTAssertEqual(report.eras[1].topArtist?.name, "Artist B")
        XCTAssertEqual(report.eras[1].topArtist?.fraction ?? 0, 0.55, accuracy: 0.0001)
        let drivers = try XCTUnwrap(report.eras[1].artists)
        XCTAssertEqual(drivers.rising.first?.name, "Artist B")
        XCTAssertEqual(drivers.falling.first?.deltaPP ?? 0, -6.5, accuracy: 0.001)
        XCTAssertEqual(report.eras[1].boundary?.hellingerArtist ?? 0, 0.1234, accuracy: 0.0001)
        XCTAssertEqual(report.gaps.count, 1)
        XCTAssertEqual(report.gaps[0].dayCount, 7)
        XCTAssertEqual(report.suppressedBlocks.first?.plays, 3)
        XCTAssertNotNil(ListeningErasReport.decode(Data(Self.fullReport.utf8), expectedRecordedMilliseconds: 1234567))
        XCTAssertNil(ListeningErasReport.decode(Data(Self.fullReport.utf8), expectedRecordedMilliseconds: 999))
        XCTAssertNil(ListeningErasReport.decode(Data("not json".utf8)))
        XCTAssertNil(ListeningErasReport.decode(Data("""
        {"primary":{"eras_compact":[{"start_monday":"not-a-date","end_sunday":"2024-01-01"}]}}
        """.utf8)))
    }

    func testCompactReportRetainsOnlyReportedFacts() throws {
        let report = try makeReport(Self.compactReport, expected: 7409000)
        XCTAssertEqual(report.eras.count, 2)
        XCTAssertFalse(report.isDetailed)
        XCTAssertEqual(report.eras[0].supportedWeeks, 7)
        let era = report.eras[1]
        let summary = ListeningErasPresentation.summary(for: era)
        XCTAssertTrue(summary.contains("7 weeks supported"))
        XCTAssertTrue(summary.contains("30 plays"))
        XCTAssertTrue(ListeningErasPresentation.attribution(for: era).contains("not included"))
        XCTAssertTrue(ListeningErasPresentation.uncertainty(for: era).contains("No confidence basis or bootstrap intervals"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: era).contains("requires the full eras.json report"))
        XCTAssertTrue(ListeningErasPresentation.drivers(nil, category: "Artist").contains("not reported"))
        XCTAssertTrue(ListeningErasPresentation.tracks(for: era).contains("require the full eras.json report"))
        XCTAssertFalse(summary.contains("Artist"))
    }

    func testPresentationUsesReportedDriversAndUncertainty() throws {
        let report = try makeReport()
        let first = report.eras[0]
        XCTAssertEqual(ListeningErasPresentation.summary(for: first), "6 weeks supported, 1h recorded, 120 plays")
        XCTAssertTrue(ListeningErasPresentation.attribution(for: first).contains("Artist A"))
        XCTAssertTrue(ListeningErasPresentation.attribution(for: first).contains("42.0%"))
        let second = report.eras[1]
        let artist = ListeningErasPresentation.drivers(second.artists, category: "Artist")
        XCTAssertTrue(artist.contains("Rising: Artist B +8.20 pp"))
        XCTAssertTrue(artist.contains("q=0.031"))
        XCTAssertTrue(artist.contains("plays 14 → 44"))
        XCTAssertTrue(artist.contains("Falling: Artist A -6.50 pp"))
        XCTAssertTrue(artist.contains("Unknown share change: +0.30 pp"))
        let genre = ListeningErasPresentation.drivers(second.genres, category: "Genre")
        XCTAssertTrue(genre.contains("chronological sign check inconsistent"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: second).contains("Hellinger artist 0.1234"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: second).contains("exact bootstrap recovery 75.0%"))
        let coverage = ListeningErasPresentation.coverage(report: report)
        XCTAssertTrue(coverage.contains("7 days unobserved"))
        XCTAssertTrue(coverage.contains("Suppressed sparse blocks"))
        XCTAssertTrue(coverage.contains("16 supported of 20 observed weeks"))

        // Human-language copy contains no all-caps eyebrows or middle-dot meta joins.
        let sentences = [
            ListeningErasPresentation.confidenceSentence(for: second),
            ListeningErasPresentation.boundarySentence(for: second, previousTitle: "Era 1"),
            ListeningErasPresentation.coverageSentences(for: report).joined(separator: " "),
            ListeningErasPresentation.mixNotes(for: second)
        ]
        for sentence in sentences {
            XCTAssertFalse(sentence.contains("·"), sentence)
            XCTAssertFalse(sentence.isEmpty)
        }
        XCTAssertTrue(ListeningErasPresentation.confidenceSentence(for: second).contains("Medium confidence"))
        XCTAssertTrue(ListeningErasPresentation.boundarySentence(for: second, previousTitle: "Era 1").contains("75.0% of the time"))
    }

    // MARK: - Hosting helper

    @MainActor
    private func host(_ view: NSView, size: NSSize = NSSize(width: 1040, height: 820)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = container
        window.setContentSize(size)
        container.frame = NSRect(origin: .zero, size: size)
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        let width = view.widthAnchor.constraint(equalToConstant: size.width)
        width.identifier = "hostWidth"
        let height = view.heightAnchor.constraint(equalToConstant: size.height)
        height.identifier = "hostHeight"
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            width,
            height
        ])
        container.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor
    private func resize(_ view: NSView, in window: NSWindow, to size: NSSize) {
        window.setContentSize(size)
        window.contentView?.frame = NSRect(origin: .zero, size: size)
        view.constraints.first(where: { $0.identifier == "hostWidth" })?.constant = size.width
        view.constraints.first(where: { $0.identifier == "hostHeight" })?.constant = size.height
        view.superview?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
    }

    private func realisticReport() throws -> ListeningErasReport {
        try makeReport(Self.realisticJSON(), expected: 999_999)
    }

    // MARK: - Timeline geometry & labels

    @MainActor
    func testTimelineGeometryProportionalityGapsSuppressedAndLabels() throws {
        let report = try realisticReport()
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        let timeline = view.timeline
        let bounds = timeline.bounds
        XCTAssertGreaterThan(timeline.frame.width, 900)
        let eras = timeline.eras
        let rects = timeline.eraRects(in: bounds)
        XCTAssertEqual(rects.count, eras.count)
        XCTAssertEqual(timeline.gapRects(in: bounds).count, report.gaps.count)
        XCTAssertEqual(timeline.suppressedRects(in: bounds).count, report.suppressedBlocks.count)

        // Widths follow calendar-day proportions (1pt seam aside).
        for i in 0..<rects.count where eras[i].dayCount >= 30 {
            for j in (i + 1)..<rects.count where eras[j].dayCount >= 30 {
                let widthRatio = rects[i].width / rects[j].width
                let dayRatio = CGFloat(eras[i].dayCount) / CGFloat(eras[j].dayCount)
                XCTAssertEqual(widthRatio, dayRatio, accuracy: max(0.06, dayRatio * 0.045), "Era \(i + 1) vs Era \(j + 1) width ratio")
            }
        }
        // Longer eras are always wider than shorter ones (tiny eras keep a visible sliver).
        for i in 0..<rects.count {
            for j in 0..<rects.count where eras[i].dayCount > eras[j].dayCount {
                XCTAssertGreaterThanOrEqual(rects[i].width, rects[j].width, "Era \(i + 1) should not be narrower than Era \(j + 1)")
            }
        }
        // Chronology is monotonic with no overlap.
        for i in 1..<rects.count {
            XCTAssertGreaterThanOrEqual(rects[i].minX, rects[i - 1].maxX)
        }

        // Gaps are empty band space, not clickable eras.
        let gapRects = timeline.gapRects(in: bounds)
        // Breaks have a fixed visual cost even when the day counts differ.
        XCTAssertGreaterThan(Set(report.gaps.map(\.dayCount)).count, 1)
        for gapRect in gapRects {
            XCTAssertEqual(gapRect.width, 42, accuracy: 0.01)
            let mid = NSPoint(x: gapRect.midX, y: gapRect.midY)
            XCTAssertNil(timeline.eraIndex(at: mid))
            for rect in rects { XCTAssertFalse(rect.intersects(gapRect)) }
        }

        // Suppressed sparse blocks sit outside the modeled band.
        let band = timeline.bandRect(in: bounds)
        for rect in timeline.suppressedRects(in: bounds) {
            XCTAssertGreaterThan(rect.minY, band.maxY)
            XCTAssertGreaterThanOrEqual(rect.width, 2)
        }

        // Label placements: no clipping, no collisions, selected always labeled.
        for width in [CGFloat(1140), 900, 708] {
            let testBounds = NSRect(x: 0, y: 0, width: width - 56, height: timeline.bounds.height)
            for selected in [0, 4, eras.count - 2, eras.count - 1] {
                view.selectEra(at: selected, animated: false, notify: false)
                let placements = timeline.labelPlacements(in: testBounds)
                XCTAssertTrue(placements.contains(where: { $0.eraIndex == selected }), "selected era must always carry a label at width \(width)")
                for placement in placements {
                    XCTAssertGreaterThanOrEqual(placement.rect.minX, testBounds.minX - 0.5)
                    XCTAssertLessThanOrEqual(placement.rect.maxX, testBounds.maxX + 0.5)
                    XCTAssertGreaterThanOrEqual(placement.rect.minY, testBounds.minY - 0.5)
                    XCTAssertLessThanOrEqual(placement.rect.maxY, testBounds.maxY + 0.5)
                    let font = placement.isInside
                        ? EraType.text(12.5, .semibold)
                        : EraType.text(12, .medium)
                    let measured = ceil((placement.text as NSString).size(withAttributes: [.font: font]).width)
                    XCTAssertLessThanOrEqual(measured, placement.rect.width + 1, "label text must fit its rect: \(placement.text)")
                    for other in placements where other.eraIndex != placement.eraIndex {
                        XCTAssertFalse(placement.rect.intersects(other.rect), "labels collide: \(placement.text) / \(other.text)")
                    }
                }
            }
        }
    }

    @MainActor
    func testShortErasGetCollisionFreeExternalLabels() throws {
        let report = try makeReport(Self.shortErasJSON(), expected: 1000)
        XCTAssertEqual(report.eras.count, 12)
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let timeline = view.timeline
        view.selectEra(at: 1, animated: false, notify: false)
        for width in [CGFloat(844), CGFloat(652)] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: timeline.bounds.height)
            let placements = timeline.labelPlacements(in: bounds)
            let selectedPlacement = placements.first(where: { $0.eraIndex == 1 })
            XCTAssertNotNil(selectedPlacement)
            XCTAssertEqual(selectedPlacement?.isInside, false)
            // The one-day era still needs an external target after gap compression.
            XCTAssertTrue(placements.contains { $0.isInside })
            let plates = timeline.eraRects(in: bounds)
            for placement in placements where placement.isInside {
                XCTAssertTrue(plates[placement.eraIndex].contains(placement.rect))
            }
            XCTAssertEqual(placements.count, 12)
            for p in placements {
                XCTAssertGreaterThanOrEqual(p.rect.minX, -0.5)
                XCTAssertLessThanOrEqual(p.rect.maxX, width + 0.5)
                for q in placements where q.eraIndex != p.eraIndex {
                    XCTAssertFalse(p.rect.intersects(q.rect))
                }
            }
            // Even narrow eras can be selected by clicking their external label.
            if abs(width - timeline.bounds.width) < 1, let placement = placements.first(where: { $0.eraIndex == 1 }) {
                XCTAssertEqual(timeline.eraIndex(at: NSPoint(x: placement.rect.midX, y: placement.rect.midY)), 1)
                let before = view.selectedIndex
                timeline.selectFromPointer(NSPoint(x: placement.rect.midX, y: placement.rect.midY))
                XCTAssertEqual(view.selectedIndex, before)
            }
        }
    }

    // MARK: - Selection, keyboard & accessibility

    @MainActor
    func testSelectionKeyboardPointerAndAccessibility() throws {
        let report = try realisticReport()
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.selectedIndex, report.eras.count - 1)
        XCTAssertEqual(view.timeline.selectedIndex, view.selectedIndex)
        window.makeFirstResponder(view.timeline)
        XCTAssertTrue(window.firstResponder === view.timeline)

        var callbacks: [Int] = []
        view.onSelectEra = { callbacks.append($0.index) }

        // Pointer click on an era plate selects it.
        let rects = view.timeline.eraRects(in: view.timeline.bounds)
        view.timeline.selectFromPointer(NSPoint(x: rects[4].midX, y: rects[4].midY))
        XCTAssertEqual(view.selectedIndex, 4)
        XCTAssertEqual(callbacks, [4])

        // Clicking a gap changes nothing.
        let gapRect = view.timeline.gapRects(in: view.timeline.bounds)[0]
        view.timeline.selectFromPointer(NSPoint(x: gapRect.midX, y: gapRect.midY))
        XCTAssertEqual(view.selectedIndex, 4)

        // Keyboard stepping: left/right plus Home/End.
        XCTAssertTrue(view.timeline.handleKey(code: 123))
        XCTAssertEqual(view.selectedIndex, 3)
        XCTAssertTrue(view.timeline.handleKey(code: 124))
        XCTAssertEqual(view.selectedIndex, 4)
        XCTAssertTrue(view.timeline.handleKey(code: 115))
        XCTAssertEqual(view.selectedIndex, 0)
        XCTAssertFalse(view.timeline.handleKey(code: 123))
        XCTAssertTrue(view.timeline.handleKey(code: 119))
        XCTAssertEqual(view.selectedIndex, report.eras.count - 1)
        XCTAssertFalse(view.timeline.handleKey(code: 36))
        XCTAssertFalse(view.timeline.handleKey(code: 49))
        XCTAssertEqual(view.selectedIndex, report.eras.count - 1)
        XCTAssertFalse(view.timeline.handleKey(code: 124))
        XCTAssertTrue(view.timeline.handleKey(code: 123))
        XCTAssertEqual(view.selectedIndex, report.eras.count - 2)
        XCTAssertTrue(view.stepSelection(by: 1))
        XCTAssertEqual(view.selectedIndex, report.eras.count - 1)
        XCTAssertFalse(view.stepSelection(by: 1))

        // Focus ring metadata stays on the band.
        XCTAssertTrue(view.timeline.acceptsFirstResponder)
        XCTAssertGreaterThan(view.timeline.focusRingMaskBounds.width, 500)

        // Accessibility tree: radio group with one radio button per era.
        let timeline = view.timeline
        XCTAssertTrue(timeline.isAccessibilityElement())
        XCTAssertEqual(timeline.accessibilityRole(), .radioGroup)
        let children = try XCTUnwrap(timeline.accessibilityChildren()).compactMap { $0 as? EraTimelineAccessibilityElement }
        XCTAssertEqual(children.count, report.eras.count)
        for (index, element) in children.enumerated() {
            XCTAssertEqual(element.accessibilityRole(), .radioButton)
            let label = try XCTUnwrap(element.accessibilityLabel())
            XCTAssertTrue(label.contains(report.eras[index].title))
            XCTAssertTrue(label.contains(report.eras[index].span))
            XCTAssertTrue(label.contains(report.eras[index].confidenceTitle))
            XCTAssertEqual(element.isAccessibilitySelected(), index == view.selectedIndex)
            XCTAssertEqual((element.accessibilityValue() as? NSNumber)?.boolValue, index == view.selectedIndex)
            let frame = element.accessibilityFrame()
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
        }
        let selectedChildren = try XCTUnwrap(timeline.accessibilitySelectedChildren()).compactMap { $0 as? EraTimelineAccessibilityElement }
        XCTAssertEqual(selectedChildren.count, 1)
        XCTAssertTrue(selectedChildren[0] === children[view.selectedIndex!])
        XCTAssertTrue((timeline.accessibilityValue() as? String ?? "").contains(report.eras[view.selectedIndex!].title))

        // AX press selects an era and updates selected state.
        XCTAssertTrue(children[4].accessibilityPerformPress())
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.selectedIndex, 4)
        XCTAssertEqual(children[4].isAccessibilitySelected(), true)
        XCTAssertEqual(children[view.selectedIndex!].isAccessibilitySelected(), true)

        // AX hit testing maps a band point to its era element.
        let rectInWindow = timeline.convert(timeline.eraRects(in: timeline.bounds)[4], to: nil)
        let screenRect = try XCTUnwrap(timeline.window).convertToScreen(rectInWindow)
        let hit = timeline.accessibilityHitTest(NSPoint(x: screenRect.midX, y: screenRect.midY))
        XCTAssertTrue(hit as AnyObject? === children[4])

        // Selecting invalid index is ignored.
        view.selectEra(at: 999, animated: false, notify: true)
        XCTAssertEqual(view.selectedIndex, 4)
    }

    // MARK: - Selected era story

    @MainActor
    func testSelectedMiddleEraStoryDriversMixBoundaryAndTracks() throws {
        let report = try realisticReport()
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.selectEra(at: 4, animated: false, notify: false)
        view.layoutSubtreeIfNeeded()

        let era = report.eras[4]
        XCTAssertEqual(view.store.selectedIndex, 4)
        XCTAssertEqual(era.title, "Era 5")
        XCTAssertEqual(era.confidenceTitle, "Medium confidence")
        XCTAssertEqual(era.supportedWeeks, 16)
        XCTAssertEqual(era.plays, 420)
        XCTAssertEqual(era.dayCount, 112)
        let attribution = ListeningErasPresentation.attribution(for: era)
        XCTAssertTrue(attribution.contains("Nia Okafor"))
        XCTAssertTrue(attribution.contains("38.0%"))

        // Drivers, mix, boundary evidence, intervals, and anchor artists stay intact in the model.
        let artistDrivers = try XCTUnwrap(era.artists)
        XCTAssertEqual(artistDrivers.rising.count + artistDrivers.falling.count, 3)
        XCTAssertEqual(artistDrivers.rising.first?.name, "Nia Okafor")
        XCTAssertEqual(artistDrivers.rising.first?.deltaPP ?? 0, 10.4, accuracy: 0.001)
        XCTAssertEqual(artistDrivers.rising.first?.lowPP ?? 0, 4.2, accuracy: 0.001)
        XCTAssertEqual(artistDrivers.rising.first?.highPP ?? 0, 16.6, accuracy: 0.001)
        XCTAssertEqual(artistDrivers.falling.first?.deltaPP ?? 0, -8.7, accuracy: 0.001)
        XCTAssertEqual(artistDrivers.candidatesTested, 16)
        XCTAssertEqual(artistDrivers.significantCount, 3)

        let genreDrivers = try XCTUnwrap(era.genres)
        XCTAssertEqual(genreDrivers.rising.count + genreDrivers.falling.count, 2)
        XCTAssertEqual(genreDrivers.candidatesTested, 8)
        XCTAssertEqual(genreDrivers.significantCount, 2)

        XCTAssertEqual(era.topArtist?.name, "Nia Okafor")
        XCTAssertEqual(era.topArtist?.fraction ?? 0, 0.38, accuracy: 0.001)
        XCTAssertEqual(era.topGenre?.name, "Neo Soul")
        XCTAssertEqual(era.topGenre?.fraction ?? 0, 0.41, accuracy: 0.001)
        XCTAssertEqual(era.unknownArtistShare ?? 0, 0.07, accuracy: 0.001)
        XCTAssertEqual(era.unknownGenreShare ?? 0, 0.04, accuracy: 0.001)
        XCTAssertEqual(ListeningErasReport.orderedIntervals(for: era).count, 4)
        XCTAssertEqual(era.tracks.count, 2)
        XCTAssertEqual(era.tracks[0].linkedArtist, "Nia Okafor")
        XCTAssertGreaterThan(view.detailView.fittingSize.height, 200)
        XCTAssertGreaterThan(view.coverageSection.fittingSize.height, 20)
        XCTAssertGreaterThan(view.mastheadView.fittingSize.height, 40)
    }

    @MainActor
    func testFirstEraCommunicatesCoverageEdgeAndNoDrivers() throws {
        let report = try realisticReport()
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.selectEra(at: 0, animated: false, notify: false)
        view.layoutSubtreeIfNeeded()
        let era = report.eras[0]
        XCTAssertEqual(view.store.selectedIndex, 0)
        XCTAssertEqual(era.title, "Era 1")
        XCTAssertEqual(era.confidenceTitle, "High confidence")
        XCTAssertTrue(era.isFirstInBlock)
        XCTAssertNil(era.artists)
        XCTAssertNil(era.genres)
        XCTAssertNil(era.boundary?.hellingerArtist)
        XCTAssertNil(era.boundary?.hellingerGenre)
        XCTAssertEqual(ListeningErasReport.orderedIntervals(for: era).count, 3)
        XCTAssertGreaterThan(view.detailView.fittingSize.height, 120)
    }

    @MainActor
    func testCompactReportFallsBackHonestly() throws {
        let report = try makeReport(Self.compactReport, expected: 7409000)
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.selectedIndex, 1)
        let era = report.eras[1]
        XCTAssertEqual(view.store.selectedIndex, 1)
        XCTAssertEqual(era.title, "Era 2")
        XCTAssertEqual(era.confidenceTitle, "Medium confidence")
        XCTAssertEqual(era.supportedWeeks, 7)
        XCTAssertEqual(era.plays, 30)
        XCTAssertNil(era.artists)
        XCTAssertNil(era.genres)
        XCTAssertNil(era.boundary?.hellingerArtist)
        XCTAssertNil(era.boundary?.hellingerGenre)
        XCTAssertTrue(ListeningErasReport.orderedIntervals(for: era).isEmpty)
        XCTAssertTrue(era.tracks.isEmpty)
        XCTAssertEqual(view.timeline.gapRects(in: view.timeline.bounds).count, 0)
        XCTAssertGreaterThan(view.detailView.fittingSize.height, 100)
    }

    // MARK: - Empty & malformed state

    @MainActor
    func testEmptyAndMissingReportStatesAreHonest() throws {
        let empty = try makeReport(Self.emptyReport, expected: 0)
        let view = ListeningErasView(report: empty)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.selectedIndex)
        XCTAssertNil(view.timeline.superview)
        XCTAssertNotNil(view.emptyStateCard.superview)
        XCTAssertGreaterThan(view.emptyStateCard.fittingSize.height, 40)
        XCTAssertFalse(view.stepSelection(by: 1))
        XCTAssertNil(view.timeline.eraIndex(at: .zero))
        XCTAssertEqual(view.timeline.accessibilityValue() as? String, "No modeled eras")
        XCTAssertEqual(view.timeline.accessibilityChildren()?.count, 0)

        // Missing report (no observed weeks) gets a distinct, non-alarming state.
        let missing = ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [], observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil)
        let missingView = ListeningErasView(report: missing)
        let missingWindow = host(missingView, size: NSSize(width: 708, height: 660))
        defer { missingWindow.close() }
        missingView.layoutSubtreeIfNeeded()
        XCTAssertNotNil(missingView.emptyStateCard.superview)
        XCTAssertGreaterThan(missingView.emptyStateCard.fittingSize.height, 40)
        XCTAssertNil(missingView.timeline.superview)

        // Malformed JSON never decodes into a report.
        XCTAssertNil(ListeningErasReport.decode(Data("{not valid".utf8)))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("eras-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(Self.fullReport.utf8).write(to: file)
        XCTAssertNotNil(ListeningErasReport.load(from: file, expectedRecordedMilliseconds: 1234567))
        XCTAssertNil(ListeningErasReport.load(from: file, expectedRecordedMilliseconds: 42))
        XCTAssertNil(ListeningErasReport.load(from: file.deletingLastPathComponent().appendingPathComponent("missing-eras.json")))
    }

    // MARK: - Motion

    @MainActor
    func testReduceMotionSnapsSelectionTransition() throws {
        XCTAssertEqual(ListeningErasView.transitionDuration(reduceMotion: true), 0)
        XCTAssertGreaterThan(ListeningErasView.transitionDuration(reduceMotion: false), 0)

        let report = try makeReport()
        let view = ListeningErasView(report: report)
        let window = host(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        view.setReduceMotionOverride(true)
        view.selectEra(at: 0, animated: true)
        XCTAssertFalse(view.lastTransitionAnimated)
        XCTAssertEqual(view.detailView.alphaValue, 1)
        XCTAssertNil(view.detailView.layer?.animation(forKey: "eraSelectionFade"))

        view.setReduceMotionOverride(false)
        view.selectEra(at: 1, animated: true)
        XCTAssertTrue(view.lastTransitionAnimated)
        view.selectEra(at: 1, animated: true)
        XCTAssertFalse(view.lastTransitionAnimated)
        view.selectEra(at: 2, animated: false)
        XCTAssertFalse(view.lastTransitionAnimated)
        view.refreshAppearance()
        XCTAssertEqual(view.store.selectedIndex, 2)
    }

    // MARK: - Layout resilience

    @MainActor
    func testLayoutAtAllWidthsWithoutOverflowOrClipping() throws {
        let report = try realisticReport()
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.selectEra(at: 4, animated: false, notify: false)
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ]
        for size in sizes {
            resize(view, in: window, to: size)
            let document = try XCTUnwrap(view.scrollView.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1, "\(size)")
            XCTAssertLessThanOrEqual(view.mastheadView.frame.maxX, document.bounds.width + 1, "\(size)")
            XCTAssertLessThanOrEqual(view.timeline.frame.maxX, document.bounds.width + 1, "\(size)")
            XCTAssertLessThanOrEqual(view.detailView.frame.maxX, document.bounds.width + 1, "\(size)")
            XCTAssertLessThanOrEqual(view.coverageSection.frame.maxX, document.bounds.width + 1, "\(size)")
            XCTAssertGreaterThanOrEqual(document.frame.height, view.scrollView.contentView.bounds.height, "\(size)")
            XCTAssertEqual(view.scrollView.documentView?.frame.width ?? 0, view.scrollView.contentView.bounds.width, accuracy: 1)

            // Hosted SwiftUI detail stays within document width and has non-zero height.
            XCTAssertGreaterThan(view.detailView.frame.width, 120, "\(size)")
            XCTAssertGreaterThan(view.detailView.frame.height, 100, "\(size)")
            XCTAssertLessThanOrEqual(view.detailView.frame.maxX, document.bounds.width + 1, "detail overflows at \(size)")
        }
    }

    @MainActor
    func testLongNamesTruncateWithTooltipsAndNeverOverflow() throws {
        let longArtist = "The Extraordinarily Long Synthetic Orchestral Collective Featuring Very Many Guest Soloists & Ensemble"
        let longGenre = "Contemporary Post-Minimalist Ambient Chamber Electronica & Experimental Soundscapes"
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.realisticJSON().utf8)) as? [String: Any])
        var primary = try XCTUnwrap(payload["primary"] as? [String: Any])
        var blocks = try XCTUnwrap(primary["blocks"] as? [[String: Any]])
        var eras = try XCTUnwrap(blocks[0]["eras"] as? [[String: Any]])
        var era = eras[4]
        var drivers = try XCTUnwrap(era["drivers_vs_prior"] as? [String: Any])
        var artistDrivers = try XCTUnwrap(drivers["artist_drivers"] as? [String: Any])
        var rising = try XCTUnwrap(artistDrivers["rising"] as? [[String: Any]])
        rising[0]["name"] = longArtist
        artistDrivers["rising"] = rising
        drivers["artist_drivers"] = artistDrivers
        era["drivers_vs_prior"] = drivers
        var artistConc = try XCTUnwrap(era["artist_concentration"] as? [String: Any])
        artistConc["top_known_artist"] = longArtist
        era["artist_concentration"] = artistConc
        var genreConc = try XCTUnwrap(era["genre_concentration"] as? [String: Any])
        genreConc["top_known_genre"] = longGenre
        era["genre_concentration"] = genreConc
        eras[4] = era
        blocks[0]["eras"] = eras
        primary["blocks"] = blocks
        payload["primary"] = primary
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let report = try makeReport(String(decoding: data, as: UTF8.self), expected: 999_999)
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.selectEra(at: 4, animated: false, notify: false)
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(report.eras[4].topArtist?.name, longArtist)
        XCTAssertEqual(report.eras[4].topGenre?.name, longGenre)
        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854), NSSize(width: 708, height: 660)] {
            resize(view, in: window, to: size)
            view.detailView.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(view.detailView.frame.maxX, view.document.bounds.width + 1, "\(size)")
            XCTAssertLessThanOrEqual(view.detailView.fittingSize.width, size.width + 1, "\(size)")
        }
    }

    // MARK: - Dashboard integration

    @MainActor
    func testErasSidebarHighlightFocusAndCachedRevisit() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboardURL = dir.appendingPathComponent("dashboard.json")
        let store = DashboardStore.load(path: dashboardURL.path)
        XCTAssertNil(store.loadError)
        let total = store.computeTotalMilliseconds(for: .allTime)
        let reportJSON = """
        {"validation":{"actual_recorded_ms":\(total)},"primary":{"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7}]}}
        """
        try reportJSON.write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)

        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 900, height: 680))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        nav.select(.eras)
        content.layoutSubtreeIfNeeded()
        let erasReady = await InsightTestSupport.waitUntil { controller.erasView != nil }
        XCTAssertTrue(erasReady, "Eras did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let eras = try XCTUnwrap(controller.erasView)
        XCTAssertEqual(eras.report.eras.count, 2)
        XCTAssertEqual(eras.selectedIndex, 1)
        XCTAssertEqual(store.period?.title, "Era 2")
        XCTAssertEqual(controller.currentSection, .eras)
        XCTAssertTrue(window.firstResponder === eras.timeline)

        let left = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123
        )!
        eras.timeline.keyDown(with: left)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(eras.selectedIndex, 0)
        XCTAssertEqual(store.period?.title, "Era 1")
        XCTAssertTrue(nav.button(for: .eras)?.isSelectedItem ?? false)

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        nav.select(.eras)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.erasView === eras)
        XCTAssertEqual(eras.selectedIndex, 0)
        XCTAssertEqual(store.period?.title, "Era 1")
        XCTAssertTrue(window.firstResponder === eras.timeline)
    }

    @MainActor
    func testErasSelectionAndSidebarTogglePreserveWindowFrameAndFitOfferedWidth() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let store = DashboardStore.load(path: dashboard)
        let total = store.computeTotalMilliseconds(for: .allTime)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.realisticJSON().utf8)) as? [String: Any])
        payload["validation"] = ["actual_recorded_ms": total]
        try JSONSerialization.data(withJSONObject: payload).write(to: dir.appendingPathComponent("eras.json"))

        let controller = DashboardWindowController(store: DashboardStore.load(path: dashboard))
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let nav = controller.navigation

        // Verify at the tight 900pt minimum width (most likely to overflow or drift).
        for width in [CGFloat(900)] {
            nav.select(.overview)
            window.setContentSize(NSSize(width: width, height: 700))
            content.layoutSubtreeIfNeeded()
            let baseline = window.frame
            XCTAssertEqual(baseline.width, width, accuracy: 0.5)

            nav.select(.eras)
            content.layoutSubtreeIfNeeded()
            let erasReady = await InsightTestSupport.waitUntil { controller.erasView != nil }
            XCTAssertTrue(erasReady, "Eras did not become ready before timeout")
            content.layoutSubtreeIfNeeded()
            let eras = try XCTUnwrap(controller.erasView)
            XCTAssertEqual(controller.currentSection, .eras)
            XCTAssertGreaterThanOrEqual(eras.report.eras.count, 2)

            // Selecting Eras must adopt the existing window width, never shrink or grow it.
            XCTAssertEqual(window.frame.width, baseline.width, accuracy: 0.5, "Eras changed window width at \(width)")
            XCTAssertEqual(window.frame.origin.x, baseline.origin.x, accuracy: 0.5)
            XCTAssertEqual(window.frame.origin.y, baseline.origin.y, accuracy: 0.5)
            XCTAssertLessThanOrEqual(content.fittingSize.width, width + 0.5, "Content minimum width grew at \(width)")
            XCTAssertLessThanOrEqual(eras.fittingSize.width, width + 0.5, "Eras minimum width grew at \(width)")

            let clipWidth = eras.scrollView.contentView.bounds.width
            XCTAssertEqual(eras.document.frame.width, clipWidth, accuracy: 1, "Document width must match offered clip width at \(width)")
            XCTAssertLessThanOrEqual(eras.document.frame.width, width + 0.5)
            if let stack = eras.document.subviews.compactMap({ $0 as? NSStackView }).first {
                XCTAssertLessThanOrEqual(stack.frame.maxX, eras.document.bounds.width + 0.5, "Eras stack overflowed horizontally at \(width)")
            }
            XCTAssertLessThanOrEqual(eras.detailView.frame.maxX, eras.document.bounds.width + 0.5, "Detail content overflowed horizontally at \(width)")

            // Moving between eras (including the detailed middle eras) keeps the frame and fit.
            let selections = [0, min(2, eras.report.eras.count - 1), eras.report.eras.count - 1]
            for index in selections {
                eras.selectEra(at: index, animated: false, notify: true)
                content.layoutSubtreeIfNeeded()
                XCTAssertEqual(window.frame.width, baseline.width, accuracy: 0.5, "Era \(index) changed window width at \(width)")
                XCTAssertEqual(window.frame.origin.x, baseline.origin.x, accuracy: 0.5)
                XCTAssertEqual(window.frame.origin.y, baseline.origin.y, accuracy: 0.5)
                XCTAssertLessThanOrEqual(content.fittingSize.width, width + 0.5)
                XCTAssertLessThanOrEqual(eras.fittingSize.width, width + 0.5)
                XCTAssertEqual(eras.document.frame.width, eras.scrollView.contentView.bounds.width, accuracy: 1)
                XCTAssertLessThanOrEqual(eras.detailView.frame.maxX, eras.document.bounds.width + 0.5)
            }

            // Visiting other sections and returning must leave the frame untouched.
            for section in [HistorySection.overview, .years, .insights, .replay, .statistics, .discovery, .eras] {
                nav.select(section)
                content.layoutSubtreeIfNeeded()
                if [.eras, .insights, .replay].contains(section) {
                    let ready: Bool
                    switch section {
                    case .eras: ready = await InsightTestSupport.waitUntil { controller.erasView != nil }
                    case .insights: ready = await InsightTestSupport.waitUntil { controller.insightsView != nil }
                    default: ready = await InsightTestSupport.waitUntil { controller.replayView != nil }
                    }
                    XCTAssertTrue(ready, "\(section) did not become ready before timeout")
                    content.layoutSubtreeIfNeeded()
                }
                XCTAssertEqual(window.frame.width, baseline.width, accuracy: 0.5, "Section \(section) changed window width at \(width)")
                XCTAssertEqual(window.frame.origin.x, baseline.origin.x, accuracy: 0.5)
                XCTAssertEqual(window.frame.origin.y, baseline.origin.y, accuracy: 0.5)
                XCTAssertLessThanOrEqual(content.fittingSize.width, width + 0.5, "Content minimum width grew on \(section) at \(width)")
            }

            // Collapsing and restoring the sidebar also preserves the window frame.
            nav.setSidebarCollapsed(true, animated: false)
            nav.select(.eras)
            content.layoutSubtreeIfNeeded()
            let collapsedEras = try XCTUnwrap(controller.erasView)
            XCTAssertEqual(window.frame.width, baseline.width, accuracy: 0.5, "Collapsed sidebar changed window width at \(width)")
            XCTAssertEqual(window.frame.origin.x, baseline.origin.x, accuracy: 0.5)
            XCTAssertEqual(window.frame.origin.y, baseline.origin.y, accuracy: 0.5)
            XCTAssertLessThanOrEqual(content.fittingSize.width, width + 0.5)
            XCTAssertLessThanOrEqual(collapsedEras.fittingSize.width, width + 0.5)
            XCTAssertEqual(collapsedEras.document.frame.width, collapsedEras.scrollView.contentView.bounds.width, accuracy: 1)
            XCTAssertLessThanOrEqual(collapsedEras.detailView.frame.maxX, collapsedEras.document.bounds.width + 0.5)

            nav.setSidebarCollapsed(false, animated: false)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.frame.width, baseline.width, accuracy: 0.5, "Restoring sidebar changed window width at \(width)")
            XCTAssertEqual(window.frame.origin.x, baseline.origin.x, accuracy: 0.5)
            XCTAssertEqual(window.frame.origin.y, baseline.origin.y, accuracy: 0.5)
        }
    }

    // MARK: - Preview rendering (ignored output directory)

    #if AM_STATS_PREVIEWS
    @MainActor
    func testRenderSyntheticErasPreviewsWhenRequested() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["VISUAL_PREVIEW_DIR"], !outputPath.isEmpty else {
            throw XCTSkip("Set VISUAL_PREVIEW_DIR to render synthetic eras previews.")
        }
        let outputDir = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        func writePNG(_ rep: NSBitmapImageRep, to name: String) throws {
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: outputDir.appendingPathComponent(name))
        }

        func renderViewport(_ report: ListeningErasReport, selected: Int?, width: CGFloat, height: CGFloat, name: String) throws {
            let view = ListeningErasView(report: report)
            let window = host(view, size: NSSize(width: width, height: height))
            defer { window.close() }
            if let selected { view.selectEra(at: selected, animated: false, notify: false) }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let scale: CGFloat = 2.0
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return }
            rep.size = NSSize(width: width, height: height)
            view.cacheDisplay(in: view.bounds, to: rep)
            try writePNG(rep, to: name)
        }

        func renderFull(_ report: ListeningErasReport, selected: Int?, width: CGFloat, name: String) throws {
            let view = ListeningErasView(report: report)
            let window = host(view, size: NSSize(width: width, height: 900))
            defer { window.close() }
            if let selected { view.selectEra(at: selected, animated: false, notify: false) }
            view.layoutSubtreeIfNeeded()
            let doc = try XCTUnwrap(view.scrollView.documentView)
            doc.layoutSubtreeIfNeeded()
            let fullHeight = max(900, ceil(doc.fittingSize.height))
            resize(view, in: window, to: NSSize(width: width, height: fullHeight))
            doc.layoutSubtreeIfNeeded()
            let scale: CGFloat = 2.0
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(fullHeight * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return }
            rep.size = NSSize(width: width, height: fullHeight)
            view.cacheDisplay(in: view.bounds, to: rep)
            try writePNG(rep, to: name)
        }

        let report = try realisticReport()
        let shortReport = try makeReport(Self.shortErasJSON(), expected: 1000)
        let singleReport = try makeReport(Self.singleEraJSON(), expected: 5000)
        let emptyReport = try makeReport(Self.emptyReport, expected: 0)
        let compactReport = try makeReport(Self.compactReport, expected: 7409000)

        // Normal, selected middle era.
        try renderViewport(report, selected: 4, width: 1140, height: 854, name: "eras-normal-middle-1140x854.png")
        try renderViewport(report, selected: 4, width: 900, height: 660, name: "eras-normal-middle-900x660.png")
        try renderViewport(report, selected: 4, width: 708, height: 660, name: "eras-normal-middle-708x660.png")
        try renderFull(report, selected: 4, width: 1140, name: "eras-normal-middle-full-1140.png")
        try renderFull(report, selected: 4, width: 708, name: "eras-normal-middle-full-708.png")

        // First and last selections.
        try renderViewport(report, selected: 0, width: 1140, height: 854, name: "eras-first-1140x854.png")
        try renderFull(report, selected: 0, width: 900, name: "eras-first-full-900.png")
        try renderViewport(report, selected: report.eras.count - 1, width: 900, height: 660, name: "eras-last-900x660.png")

        // Very short eras.
        try renderViewport(shortReport, selected: 5, width: 900, height: 660, name: "eras-short-900x660.png")
        try renderViewport(shortReport, selected: 5, width: 708, height: 660, name: "eras-short-708x660.png")

        // Single era.
        try renderViewport(singleReport, selected: 0, width: 900, height: 660, name: "eras-single-900x660.png")

        // Empty report.
        try renderViewport(emptyReport, selected: nil, width: 900, height: 660, name: "eras-empty-900x660.png")

        // Compact report.
        try renderViewport(compactReport, selected: 1, width: 900, height: 660, name: "eras-compact-900x660.png")
    }
    #endif
}
