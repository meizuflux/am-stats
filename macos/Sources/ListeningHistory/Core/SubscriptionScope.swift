import DuckDB
import Foundation

/// Where "all time" starts when the user opts to scope displays to their
/// Apple Music subscription era. Derived read-only from the optional
/// `export_subscription_states` table; nothing is deleted or mutated.
struct SubscriptionScopeInfo: Equatable, Sendable {
    /// Earliest non-expired Apple Music subscription state start, UTC text.
    let subscriptionStartUTC: String
    /// First local day (`yyyy-MM-dd`) with listening at or after the subscription start.
    let firstDay: String
    /// Earliest local listening day in the snapshot before scoping.
    let unscopedStartDay: String?
    /// Listening that falls before `firstDay` and is hidden when scoped.
    let hiddenMilliseconds: Int64
    let hiddenEventCount: Int
    let hiddenDayCount: Int

    /// Scoping only changes anything when earlier listening exists.
    var hidesListening: Bool { hiddenMilliseconds > 0 || hiddenEventCount > 0 }
}

enum SubscriptionScope {
    static let settingKey = "amstats.settings.startAtSubscription"
    static let fallbackEnabled = true

    /// Thread-safe read of the persisted preference for non-main-actor readers.
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard let stored = defaults.object(forKey: settingKey) as? NSNumber,
              CFGetTypeID(stored) == CFBooleanGetTypeID() else { return fallbackEnabled }
        return stored.boolValue
    }

    /// First shown day for a database when scoping is on and meaningful.
    static func activeFirstDay(_ coverage: ListeningDatabaseCoverage) -> String? {
        guard isEnabled(), let info = coverage.subscription, info.hidesListening else { return nil }
        return info.firstDay
    }

    /// Reads the scope from an open connection. Returns nil when the optional
    /// table is absent, empty, or no listening follows the subscription start.
    static func load(connection: Connection) -> SubscriptionScopeInfo? {
        do {
            let tables = try connection.query("""
                SELECT table_name FROM information_schema.tables
                WHERE table_schema = 'main'
                  AND table_name IN ('export_subscription_states', 'activity_events')
                """)
            guard tables.rowCount == 2 else { return nil }
            let result = try connection.query("""
                WITH s AS (
                    SELECT min(subscription_state_start_time) AS t
                    FROM export_subscription_states
                    WHERE product_type = 'AppleMusic'
                      AND subscription_state <> 'EXPIRED'
                      AND subscription_state IS NOT NULL
                ), f AS (
                    SELECT min(CAST(e.local_start AS DATE)) AS d
                    FROM activity_events e, s
                    WHERE s.t IS NOT NULL AND coalesce(e.end_utc, e.start_utc) >= s.t AND e.duration_ms > 0
                ), h AS (
                    SELECT CAST(COALESCE(SUM(e.duration_ms), 0) AS BIGINT) AS ms,
                           CAST(count(*) AS BIGINT) AS n,
                           CAST(count(DISTINCT CAST(e.local_start AS DATE)) AS BIGINT) AS days
                    FROM activity_events e, f
                    WHERE f.d IS NOT NULL AND e.duration_ms > 0 AND CAST(e.local_start AS DATE) < f.d
                ), u AS (
                    SELECT min(CAST(local_start AS DATE)) AS d FROM activity_events WHERE duration_ms > 0
                )
                SELECT CAST(s.t AS VARCHAR), CAST(f.d AS VARCHAR), CAST(u.d AS VARCHAR), h.ms, h.n, h.days
                FROM s, f, h, u
                """)
            guard result.rowCount == 1,
                  let start = result[0].cast(to: String.self)[0],
                  let first = result[1].cast(to: String.self)[0],
                  let parsed = CivilDate.parseISO(first), CivilDate.isSupported(parsed) else { return nil }
            return SubscriptionScopeInfo(
                subscriptionStartUTC: start,
                firstDay: first,
                unscopedStartDay: result[2].cast(to: String.self)[0],
                hiddenMilliseconds: result[3].cast(to: Int64.self)[0] ?? 0,
                hiddenEventCount: Int(result[4].cast(to: Int64.self)[0] ?? 0),
                hiddenDayCount: Int(result[5].cast(to: Int64.self)[0] ?? 0)
            )
        } catch {
            return nil
        }
    }
}

extension ListeningDatabaseCoverage {
    /// Coverage with the activity start moved to the first subscription-era day.
    /// Diagnostics read `subscription?.unscopedStartDay` for the underlying data.
    func applyingSubscriptionScope() -> ListeningDatabaseCoverage {
        guard let first = SubscriptionScope.activeFirstDay(self) else { return self }
        if let start = activityStartDate, start >= first { return self }
        return ListeningDatabaseCoverage(
            activityStartDate: first,
            activityEndDate: activityEndDate,
            dailyTracksAvailable: dailyTracksAvailable,
            dailyTracksStartDate: dailyTracksStartDate,
            dailyTracksThroughDate: dailyTracksThroughDate,
            subscription: subscription
        )
    }
}
