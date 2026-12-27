import Foundation

/// Optional additive `extended` section emitted by `amstats.reports.library_extended`
/// inside `library_insights.json` (schemaVersion 1).
struct LibraryExtendedInsights: Codable, Equatable, Sendable {
    let growth: Growth
    let composition: Composition
    let playlistEcosystem: PlaylistEcosystem
    let health: Health
    let devices: Devices

    // MARK: - Growth

    struct Growth: Codable, Equatable, Sendable {
        struct MonthPoint: Codable, Equatable, Sendable {
            let month: String
            let added: Int
            let txAdded: Int
            let purged: Int
            let net: Int
            let cumulativeTracks: Int
            let cumulativeDurationMs: Int
        }
        struct PeakDay: Codable, Equatable, Sendable {
            let date: String
            let count: Int
        }
        struct PeakPurgeMonth: Codable, Equatable, Sendable {
            let month: String
            let purged: Int
            let added: Int
            let net: Int
        }
        struct Streamgraph: Codable, Equatable, Sendable {
            struct Point: Codable, Equatable, Sendable {
                let month: String
                let counts: [String: Int]
            }
            let series: [String]
            let months: [Point]
        }

        let totalDurationMs: Int
        let totalHours: Double
        let cumulativeByMonth: [MonthPoint]
        let peakAddDays: [PeakDay]
        let peakPurgeMonths: [PeakPurgeMonth]
        let genreStreamgraph: Streamgraph
    }

    // MARK: - Composition

    struct Composition: Codable, Equatable, Sendable {
        struct GenreItem: Codable, Equatable, Sendable {
            let genre: String
            let count: Int
            let share: Double
            let durationMs: Int
        }
        struct DecadeItem: Codable, Equatable, Sendable {
            let decade: String
            let count: Int
            let share: Double
        }
        struct YearItem: Codable, Equatable, Sendable {
            let year: String
            let count: Int
        }
        struct MusicAge: Codable, Equatable, Sendable {
            let datedTracks: Int
            let medianAgeYears: Int?
            let averageAgeYears: Double?
            let sameYear: Int
            let sameYearShare: Double
            let withinOneYear: Int
            let withinOneYearShare: Double
            let twoToFourYears: Int
            let fiveToNineYears: Int
            let tenPlusYears: Int
            let tenPlusYearsShare: Double
            let unknown: Int
        }
        struct FormatItem: Codable, Equatable, Sendable {
            let extensionName: String
            let count: Int
            let share: Double
            let durationMs: Int
            enum CodingKeys: String, CodingKey {
                case extensionName = "extension"
                case count, share, durationMs
            }
        }
        struct SavedArtist: Codable, Equatable, Sendable {
            let artist: String
            let trackCount: Int
            let share: Double
            let durationMs: Int
            let albumCount: Int
        }
        struct ArtistBreadth: Codable, Equatable, Sendable {
            let totalArtists: Int
            let oneTrackArtists: Int
            let oneTrackShare: Double
            let twoToFourTrackArtists: Int
            let fiveToNineTrackArtists: Int
            let tenPlusTrackArtists: Int
        }
        struct SavedAlbum: Codable, Equatable, Sendable {
            let album: String
            let artist: String
            let trackCount: Int
            let durationMs: Int
            let year: Int?
        }
        struct Flags: Codable, Equatable, Sendable {
            let purchasedCount: Int
            let playlistOnlyCount: Int
            let compilationCount: Int
            let checkedCount: Int
            let uncheckedCount: Int
        }

        let genres: [GenreItem]
        let releaseDecades: [DecadeItem]
        let releaseYears: [YearItem]
        let musicAge: MusicAge
        let formats: [FormatItem]
        let topSavedArtists: [SavedArtist]
        let artistBreadth: ArtistBreadth
        let topSavedAlbums: [SavedAlbum]
        let flags: Flags
    }

    // MARK: - Playlist ecosystem

    struct PlaylistEcosystem: Codable, Equatable, Sendable {
        struct OverlapBucket: Codable, Equatable, Sendable {
            let playlists: String
            let count: Int
        }
        struct Overlap: Codable, Equatable, Sendable {
            let uniqueTracksInPlaylists: Int
            let inTwoPlusPlaylists: Int
            let inTwoPlusShare: Double
            let inThreePlusPlaylists: Int
            let maxPlaylistsPerTrack: Int
            let distribution: [OverlapBucket]
        }
        struct Freshness: Codable, Equatable, Sendable {
            let totalNonFolder: Int
            let modifiedIn2026: Int
            let modifiedLast90Days: Int
            let modifiedLast365Days: Int
            let dormantOverYear: Int
            let dormantBefore2025: Int
            let byLastModifiedYear: [LibraryCountByYear]
        }
        struct GlobalMonth: Codable, Equatable, Sendable {
            let month: String
            let appendEvents: Int
            let itemsAppended: Int
            let containersUpdated: Int
            let containersCreated: Int
            let containersDeleted: Int
        }
        struct PlaylistCurve: Codable, Equatable, Sendable {
            struct Point: Codable, Equatable, Sendable {
                let month: String
                let count: Int
                let delta: Int
                let edits: Int
                /// Absent in legacy exports. False counts additions from an unknown base.
                var hasSnapshot: Bool? = nil
            }
            let id: String
            let title: String
            let type: String
            let currentCount: Int
            let addedDate: String?
            let lastModifiedDate: String?
            let isFavorite: Bool
            let isShared: Bool
            let editCount: Int
            let appendEvents: Int
            let appendedItems: Int
            let firstActivityDate: String?
            let lastActivityDate: String?
            let isActive2026: Bool
            let monthlyPoints: [Point]
        }
        struct Growth: Codable, Equatable, Sendable {
            let totalTrackedPlaylists: Int
            let totalAppendEvents: Int
            let totalAppendedItems: Int
            let globalByMonth: [GlobalMonth]
            let playlists: [PlaylistCurve]
        }
        struct ChordPlaylist: Codable, Equatable, Sendable {
            let id: String
            let title: String
            let count: Int
        }
        struct ChordMatrix: Codable, Equatable, Sendable {
            let playlists: [ChordPlaylist]
            let matrix: [[Int]]
        }
        struct Collaborations: Codable, Equatable, Sendable {
            let total: Int
            let byType: [LibraryTypeCount]
        }

        let overlap: Overlap
        let freshness: Freshness
        let growth: Growth
        let chordMatrix: ChordMatrix
        let collaborations: Collaborations
    }

    // MARK: - Health

    struct Health: Codable, Equatable, Sendable {
        struct PlayBucket: Codable, Equatable, Sendable {
            let label: String
            let count: Int
            let share: Double
            let durationMs: Int
        }
        struct Engagement: Codable, Equatable, Sendable {
            let source: String
            let totalTracks: Int
            let playedTracks: Int
            let playedShare: Double
            let unplayedTracks: Int
            let unplayedShare: Double
            let playedDurationMs: Int
            let unplayedDurationMs: Int
            let totalMatchedListenMs: Int
            let playBuckets: [PlayBucket]
            let playedNotTouched180Days: Int
            let playedNotTouched365Days: Int
        }
        struct MetadataBucket: Codable, Equatable, Sendable {
            let label: String
            let count: Int
            let share: Double
        }
        struct MetadataPlayCounts: Codable, Equatable, Sendable {
            let buckets: [MetadataBucket]
            let totalRecordedSkips: Int
            let tracksWithSkips: Int
            let skippedWithZeroPlays: Int
        }
        struct GenreComparison: Codable, Equatable, Sendable {
            let genre: String
            let savedTracks: Int
            let libraryShare: Double
            let listenMs: Int
            let listeningShare: Double
            let listenToSaveRatio: Double?
        }
        struct FavoriteMonth: Codable, Equatable, Sendable {
            let month: String
            let added: Int
            let cumulative: Int
        }

        let playActivityEngagement: Engagement
        let libraryMetadataPlayCounts: MetadataPlayCounts
        let genreListeningVsLibrary: [GenreComparison]
        let favoritesCumulativeByMonth: [FavoriteMonth]
    }

    // MARK: - Devices

    struct Devices: Codable, Equatable, Sendable {
        struct ModelItem: Codable, Equatable, Sendable {
            let model: String
            let count: Int
            let share: Double
        }
        struct OSItem: Codable, Equatable, Sendable {
            let os: String
            let count: Int
            let share: Double
        }
        struct MonthItem: Codable, Equatable, Sendable {
            let month: String
            let counts: [String: Int]
        }

        let totalTransactions: Int
        let byModel: [ModelItem]
        let byOSVersion: [OSItem]
        let byMonth: [MonthItem]
    }
}
