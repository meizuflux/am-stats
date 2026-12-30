import Foundation
@testable import ListeningHistory

/// Test fixture document decoded from synthetic snapshot JSON.
struct DashboardDocument: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let endDate: String
    let rows: [DashboardRow]
}
