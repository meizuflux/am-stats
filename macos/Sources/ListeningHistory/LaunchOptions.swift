import Foundation

/// Parsed command-line options for the macOS app.
///
/// Kept in its own file so `main.swift` stays focused on the AppKit entry point
/// and so parsing can be unit-tested without launching the UI.
struct LaunchOptions: Equatable, Sendable {
    let snapshotPath: String?
    let verify: Bool
    let captureDir: String?
    let inputPath: String?
    let dataDir: String?
    let generate: Bool
    let noGenerate: Bool
    let skipDiscovery: Bool
    let importOnly: Bool
    let showSettings: Bool
    let parseError: String?

    init(args: [String]) {
        self = LaunchOptions.parse(args)
    }

    static let usage = """
    Usage: ListeningHistory [SNAPSHOT.json | --snapshot PATH]
                            [--input EXPORT_FOLDER] [--data-dir DIR]
                            [--generate | --no-generate] [--skip-discovery]
                            [--import-only] [--show-settings] [--verify] [--capture-dir DIR]

      --snapshot PATH      Open a specific dashboard JSON snapshot.
      --input PATH         Apple Music export folder to build a dashboard from.
      --data-dir DIR       Output directory for generated files (default: analysis/local).
      --generate           Force rebuilding the pipeline even if dashboard.json exists.
      --no-generate        Never run the pipeline; use an existing snapshot only.
      --skip-discovery     Skip the optional ML discovery step when importing.
      --import-only        Run the import pipeline headlessly and exit.
      --show-settings      Open the Settings window on launch.
      --verify             Print an aggregate-only verification JSON report and exit.
      --capture-dir DIR    Render headless verification screenshots into DIR and exit.
    """

    private static func parse(_ args: [String]) -> LaunchOptions {
        var snapshotPath: String?
        var verify = false
        var captureDir: String?
        var inputPath: String?
        var dataDir: String?
        var generate = false
        var noGenerate = false
        var skipDiscovery = false
        var importOnly = false
        var showSettings = false
        var parseError: String?
        var hadPositional = false

        func fail(_ message: String) {
            if parseError == nil { parseError = message }
        }

        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--verify":
                verify = true
            case "--generate":
                generate = true
            case "--no-generate":
                noGenerate = true
            case "--skip-discovery":
                skipDiscovery = true
            case "--import-only":
                importOnly = true
            case "--show-settings":
                showSettings = true
            case "--help", "-h":
                fail("Help requested.")
            case "--snapshot":
                if i + 1 < args.count {
                    snapshotPath = args[i + 1]
                    i += 1
                } else {
                    fail("--snapshot requires a path.")
                }
            case "--input":
                if i + 1 < args.count {
                    inputPath = args[i + 1]
                    i += 1
                } else {
                    fail("--input requires a folder path.")
                }
            case "--data-dir":
                if i + 1 < args.count {
                    dataDir = args[i + 1]
                    i += 1
                } else {
                    fail("--data-dir requires a directory path.")
                }
            case "--capture-dir":
                if i + 1 < args.count {
                    captureDir = args[i + 1]
                    i += 1
                } else {
                    fail("--capture-dir requires a directory path.")
                }
            default:
                if arg.hasPrefix("--snapshot=") {
                    let value = String(arg.dropFirst("--snapshot=".count))
                    if value.isEmpty { fail("--snapshot requires a path.") } else { snapshotPath = value }
                } else if arg.hasPrefix("--input=") {
                    let value = String(arg.dropFirst("--input=".count))
                    if value.isEmpty { fail("--input requires a folder path.") } else { inputPath = value }
                } else if arg.hasPrefix("--data-dir=") {
                    let value = String(arg.dropFirst("--data-dir=".count))
                    if value.isEmpty { fail("--data-dir requires a directory path.") } else { dataDir = value }
                } else if arg.hasPrefix("--capture-dir=") {
                    let value = String(arg.dropFirst("--capture-dir=".count))
                    if value.isEmpty { fail("--capture-dir requires a directory path.") } else { captureDir = value }
                } else if arg.hasPrefix("--") {
                    fail("Unknown option: \(arg)")
                } else if arg.hasPrefix("-") {
                    // Ignore system-injected single-dash arguments (for example -psn_*).
                    break
                } else if snapshotPath == nil && !hadPositional {
                    snapshotPath = arg
                    hadPositional = true
                } else {
                    fail("Unexpected extra argument: \(arg)")
                }
            }
            i += 1
        }

        if generate && noGenerate {
            fail("--generate and --no-generate cannot be combined.")
        }
        if importOnly && noGenerate {
            fail("--import-only cannot be combined with --no-generate.")
        }

        return LaunchOptions(
            snapshotPath: snapshotPath,
            verify: verify,
            captureDir: captureDir,
            inputPath: inputPath,
            dataDir: dataDir,
            generate: generate,
            noGenerate: noGenerate,
            skipDiscovery: skipDiscovery,
            importOnly: importOnly,
            showSettings: showSettings,
            parseError: parseError
        )
    }

    private init(
        snapshotPath: String?,
        verify: Bool,
        captureDir: String?,
        inputPath: String?,
        dataDir: String?,
        generate: Bool,
        noGenerate: Bool,
        skipDiscovery: Bool,
        importOnly: Bool,
        showSettings: Bool,
        parseError: String?
    ) {
        self.snapshotPath = snapshotPath
        self.verify = verify
        self.captureDir = captureDir
        self.inputPath = inputPath
        self.dataDir = dataDir
        self.generate = generate
        self.noGenerate = noGenerate
        self.skipDiscovery = skipDiscovery
        self.importOnly = importOnly
        self.showSettings = showSettings
        self.parseError = parseError
    }
}
