import Foundation

/// Explicit command-line parsing. Exporting is opt-in and never the default.
public struct ExportArguments: Equatable, Sendable {
    public enum Parsed: Equatable, Sendable {
        case export
        case exportArtwork
        case help
        case usageError(String)
    }

    public static let defaultOutputRelativePath = "analysis/local/music-library.json"
    public static let defaultArtworkOutputRelativePath = "analysis/local/artwork"

    public static let usage = """
    Usage: music-library-bridge --export
           music-library-bridge --export-artwork

    Reads metadata from the local macOS Music library using the installed
    iTunesLibrary framework and writes a private read-only snapshot to
    analysis/local/music-library.json (relative to the current directory).
    Run from the repository root. Nothing is read without --export.

    --export-artwork reads album artwork only from the local Music library
    (and embedded artwork in local media files as a fallback), downscales it
    to ~512px JPEG thumbnails with content-hash filenames, and writes a
    private manifest under analysis/local/artwork/. It never uses the network
    and prints aggregate counts only.
    """

    public static func parse(_ arguments: [String]) -> Parsed {
        if arguments == ["--help"] || arguments == ["-h"] {
            return .help
        }
        if arguments == ["--export"] {
            return .export
        }
        if arguments == ["--export-artwork"] {
            return .exportArtwork
        }
        if arguments.isEmpty {
            return .usageError("Missing required --export or --export-artwork flag.")
        }
        return .usageError("Unsupported arguments. Pass only --export, --export-artwork, or --help.")
    }
}
