import DuckDB
import Foundation

/// Typed projection for period selection. Other era evidence stays in its own tables.
enum EraPeriodReader {
    typealias Report = ListeningPeriod.EraReport

    static func load(beside dashboard: URL) throws -> Report {
        if let database = ListeningDatabaseLocation.url(beside: dashboard.path),
           let report = try read(database) {
            return report
        }
        // Older exports may have activity tables but no era capability.
        let legacy = dashboard.deletingLastPathComponent().appendingPathComponent("eras.json")
        return try JSONDecoder().decode(Report.self, from: Data(contentsOf: legacy))
    }

    static func read(_ url: URL) throws -> Report? {
        let config = Database.Configuration()
        try config.setValue("READ_ONLY", forKey: "access_mode")
        let database = try Database(store: .file(at: url), configuration: config)
        let connection = try database.connect()
        let tables = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main' AND table_name = 'eras_report'
            """)
        guard tables.rowCount != 0 else { return nil }

        let header = try connection.query("""
            SELECT r.schema_version, v.actual_recorded_ms, p.era_count
            FROM eras_report r CROSS JOIN eras_validation v CROSS JOIN eras_primary p
            WHERE r.report_id = 1 AND v.validation_id = 1 AND p.primary_id = 1
            """)
        guard header.rowCount == 1, header[0].cast(to: Int64.self)[0] == 1,
              let recorded = header[1].cast(to: Int64.self)[0], recorded >= 0,
              let count = header[2].cast(to: Int64.self)[0], count >= 0 else {
            throw ListeningDatabaseError.invalidDatabase
        }
        let rows = try connection.query("""
            SELECT compact_index, block_start_monday::VARCHAR, start_monday::VARCHAR,
                   end_sunday::VARCHAR, supported_weeks, confidence
            FROM eras_primary_compact ORDER BY compact_index
            """)
        guard rows.rowCount == DBInt(count) else { throw ListeningDatabaseError.invalidDatabase }
        var eras: [Report.Era] = []
        for i in 0..<rows.rowCount {
            guard let index = rows[0].cast(to: Int32.self)[i], Int(index) == eras.count,
                  let block = rows[1].cast(to: String.self)[i],
                  let start = rows[2].cast(to: String.self)[i],
                  let end = rows[3].cast(to: String.self)[i],
                  let weeks = rows[4].cast(to: Int64.self)[i], weeks >= 0 else {
                throw ListeningDatabaseError.invalidDatabase
            }
            eras.append(Report.Era(block_start_monday: block, start_monday: start, end_sunday: end,
                                   confidence: rows[5].cast(to: String.self)[i], supported_weeks: Int(weeks)))
        }
        return Report(validation: .init(actual_recorded_ms: recorded), primary: .init(eras_compact: eras))
    }
}
