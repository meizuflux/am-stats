import Foundation
import Testing
@testable import MusicLibraryBridgeCore

// All test data is synthetic. Tests never load the real Music library or iTunesLibrary.

private func jsonObject(_ snapshot: MusicLibrarySnapshot) throws -> [String: Any] {
    let data = try JSONEncoder().encode(snapshot)
    let object = try JSONSerialization.jsonObject(with: data)
    return try #require(object as? [String: Any])
}

@Test func encodesAllFieldsIncludingExplicitNulls() throws {
    let snapshot = MusicLibrarySnapshot(tracks: [
        MusicTrack(title: "Synthetic Song"),
        MusicTrack(
            title: "Complete",
            album: "Album",
            artist: "Artist",
            genre: "Genre",
            durationMs: 123456,
            isCloud: true,
            hasLocalFile: false
        )
    ])
    let object = try jsonObject(snapshot)
    #expect(object["schemaVersion"] as? Int == 1)
    let tracks = try #require(object["tracks"] as? [[String: Any]])
    #expect(tracks.count == 2)

    let first = tracks[0]
    #expect(Set(first.keys) == ["title", "album", "artist", "genre", "durationMs", "isCloud", "hasLocalFile"])
    #expect(first["title"] as? String == "Synthetic Song")
    #expect(first["album"] is NSNull)
    #expect(first["artist"] is NSNull)
    #expect(first["genre"] is NSNull)
    #expect(first["durationMs"] is NSNull)
    #expect(first["isCloud"] is NSNull)
    #expect(first["hasLocalFile"] is NSNull)

    let second = tracks[1]
    #expect(second["title"] as? String == "Complete")
    #expect(second["album"] as? String == "Album")
    #expect(second["artist"] as? String == "Artist")
    #expect(second["genre"] as? String == "Genre")
    #expect(second["durationMs"] as? Int == 123456)
    #expect(second["isCloud"] as? Bool == true)
    #expect(second["hasLocalFile"] as? Bool == false)
}

@Test func roundTripDecodesAndEmptySnapshotHasEmptyArray() throws {
    let snapshot = MusicLibrarySnapshot(tracks: [
        MusicTrack(title: "A", album: "B", artist: "C", genre: "D", durationMs: 42, isCloud: true, hasLocalFile: true),
        MusicTrack(title: "Only Title")
    ])
    let data = try JSONEncoder().encode(snapshot)
    let decoded = try JSONDecoder().decode(MusicLibrarySnapshot.self, from: data)
    #expect(decoded == snapshot)

    let emptyData = try JSONEncoder().encode(MusicLibrarySnapshot(tracks: []))
    let emptyDecoded = try JSONDecoder().decode(MusicLibrarySnapshot.self, from: emptyData)
    #expect(emptyDecoded.schemaVersion == 1)
    #expect(emptyDecoded.tracks.isEmpty)
    let object = try #require(try JSONSerialization.jsonObject(with: emptyData) as? [String: Any])
    #expect((object["tracks"] as? [Any])?.isEmpty == true)
}

@Test func rejectsUnsupportedSchemaVersionOnDecode() {
    let data = Data(#"{"schemaVersion":2,"tracks":[]}"#.utf8)
    #expect(throws: DecodingError.self) {
        _ = try JSONDecoder().decode(MusicLibrarySnapshot.self, from: data)
    }
}

@Test func fileAvailabilityMappingIsConservative() {
    let local = URL(fileURLWithPath: "/synthetic/existing.m4a")
    let missing = URL(fileURLWithPath: "/synthetic/missing.m4a")
    let remoteURL = URL(string: "https://example.invalid/stream")!

    #expect(classifyFileAvailability(kind: .file, location: local, fileExists: { _ in true }) == .local)
    #expect(classifyFileAvailability(kind: .file, location: missing, fileExists: { _ in false }) == .notLocal)
    #expect(classifyFileAvailability(kind: .file, location: remoteURL, fileExists: { _ in true }) == .unknown)
    #expect(classifyFileAvailability(kind: .file, location: nil, fileExists: { _ in true }) == .unknown)
    #expect(classifyFileAvailability(kind: .remote, location: nil, fileExists: { _ in false }) == .notLocal)
    #expect(classifyFileAvailability(kind: .url, location: remoteURL, fileExists: { _ in true }) == .unknown)
    #expect(classifyFileAvailability(kind: .unknown, location: local, fileExists: { _ in true }) == .unknown)
}

@Test func builderKeepsCloudIndependentOfLocalFileAndNormalizesUnknowns() {
    let tracks = [
        LibraryTrack(
            title: "Cloud Downloaded",
            album: "  ",
            artist: "Artist",
            genre: "",
            durationMs: 1000,
            isCloud: true,
            fileAvailability: .local
        ),
        LibraryTrack(
            title: "Cloud Only",
            durationMs: 0,
            isCloud: true,
            fileAvailability: .notLocal
        ),
        LibraryTrack(
            title: "Local Unknown Cloud",
            isCloud: nil,
            fileAvailability: .unknown
        )
    ]
    let snapshot = SnapshotBuilder.build(from: tracks)
    #expect(snapshot.schemaVersion == 1)
    #expect(snapshot.tracks[0].isCloud == true)
    #expect(snapshot.tracks[0].hasLocalFile == true)
    #expect(snapshot.tracks[0].album == nil)
    #expect(snapshot.tracks[0].genre == nil)
    #expect(snapshot.tracks[0].artist == "Artist")

    #expect(snapshot.tracks[1].isCloud == true)
    #expect(snapshot.tracks[1].hasLocalFile == false)
    #expect(snapshot.tracks[1].durationMs == nil)

    #expect(snapshot.tracks[2].isCloud == nil)
    #expect(snapshot.tracks[2].hasLocalFile == nil)
}

@Test func argumentsRequireExplicitExport() {
    #expect(ExportArguments.parse(["--export"]) == .export)
    #expect(ExportArguments.parse(["--help"]) == .help)
    #expect(ExportArguments.parse(["-h"]) == .help)

    for invalid in [[], ["--export", "--force"], ["--export", "extra"], ["export"], ["--output", "x"]] {
        guard case .usageError = ExportArguments.parse(invalid) else {
            Issue.record("Expected usage error for \(invalid)")
            continue
        }
    }
}

@Test func writerCreatesPrivateFileAtomicallyAndOverwrites() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("music-library-bridge-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("nested/local/music-library.json")

    let first = MusicLibrarySnapshot(tracks: [MusicTrack(title: "First")])
    try SnapshotWriter.write(first, to: destination)

    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory))
    #expect(!isDirectory.boolValue)
    let firstMode = try #require(FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)
    #expect(firstMode.intValue & 0o777 == 0o600)

    let contents = try Data(contentsOf: destination)
    let decoded = try JSONDecoder().decode(MusicLibrarySnapshot.self, from: contents)
    #expect(decoded == first)
    #expect(String(decoding: contents, as: UTF8.self).contains("\"album\":null"))

    let second = MusicLibrarySnapshot(tracks: [MusicTrack(title: "Second"), MusicTrack(title: "Third")])
    try SnapshotWriter.write(second, to: destination)
    let secondMode = try #require(FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)
    #expect(secondMode.intValue & 0o777 == 0o600)
    let reloaded = try JSONDecoder().decode(MusicLibrarySnapshot.self, from: Data(contentsOf: destination))
    #expect(reloaded == second)

    let siblings = try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
    #expect(siblings == ["music-library.json"])
}

@Test func writerReportsFailureForDirectoryDestinationWithoutLeftovers() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("music-library-bridge-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let destination = root.appendingPathComponent("music-library.json")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

    #expect(throws: SnapshotWriteError.self) {
        try SnapshotWriter.write(MusicLibrarySnapshot(tracks: []), to: destination)
    }
    let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(entries == ["music-library.json"])
}
