import Foundation

/// Explicit command-line parsing. Exporting is opt-in and never the default.
public struct ExportArguments: Equatable, Sendable {
    public enum Parsed: Equatable, Sendable {
        case export
        case help
        case usageError(String)
    }

    public static let defaultOutputRelativePath = "analysis/local/music-library.json"

    public static let usage = """
    Usage: music-library-bridge --export

    Reads metadata from the local macOS Music library using the installed
    iTunesLibrary framework and writes a private read-only snapshot to
    analysis/local/music-library.json (relative to the current directory).
    Run from the repository root. Nothing is read without --export.
    """

    public static func parse(_ arguments: [String]) -> Parsed {
        if arguments == ["--help"] || arguments == ["-h"] {
            return .help
        }
        if arguments == ["--export"] {
            return .export
        }
        if arguments.isEmpty {
            return .usageError("Missing required --export flag.")
        }
        return .usageError("Unsupported arguments. Pass only --export, or --help.")
    }
}
