import Foundation

extension ReplayArchive {
    static func validateStaged(database: URL) throws {
        let invalid = ImportFailure.validationFailed("Invalid Replay snapshot.")
        do {
            let report = database.deletingLastPathComponent().appendingPathComponent("replay.json")
            let expected = try JSONDecoder().decode(Self.self, from: Data(contentsOf: report))
            guard try read(database: database) == expected else { throw invalid }
        } catch {
            throw invalid
        }
    }
}
