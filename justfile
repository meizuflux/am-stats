# Analysis stays offline except for the explicit artwork-fetch and itunes-fetch recipes.

set shell := ["fish", "-c"]

py := "env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen python"
py_ml := "env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen --extra ml python"

xcode_dir := if env("DEVELOPER_DIR", "") != "" {
    env("DEVELOPER_DIR")
} else if path_exists("/Applications/Xcode.app/Contents/Developer") == "true" {
    "/Applications/Xcode.app/Contents/Developer"
} else {
    ""
}
swift := if xcode_dir != "" { "env DEVELOPER_DIR=" + quote(xcode_dir) + " swift" } else { "swift" }

# List available recipes.
[default]
default:
    @just --list

# Bare dev resolves current.json (or a flat listening.duckdb); an explicit path is literal.
# Watch Swift and Metal sources and restart the debug app on successful builds.
[group('app')]
[positional-arguments]
dev snapshot="":
    # fish includes the recipe name in $argv[1].
    env UV_OFFLINE=1 uv run --project analysis --frozen python macos/dev.py "$argv[2]"

# Launch the macOS app (bare launch resolves current.json generation or flat listening.duckdb).
[group('app')]
[positional-arguments]
run *args:
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; and test -d temp; {{py}} -m amstats.import_pipeline --input temp --output-dir analysis/local --profile core; end
    macos/run.command $argv[2..]

# Launch the macOS app with an incremental per-file optimized release build.
[group('app')]
[positional-arguments]
run-fast *args:
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; and test -d temp; {{py}} -m amstats.import_pipeline --input temp --output-dir analysis/local --profile core; end
    env AMSTATS_BUILD_CONFIG=release-fast macos/run.command $argv[2..]

# Resolves analysis/local/current.json to its generation, or flat listening.duckdb.
# Verify the real app against the shared private snapshot (aggregate output only).
[group('app')]
verify:
    @if not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; echo "Missing analysis/local/current.json or analysis/local/listening.duckdb; import an export first." >&2; exit 1; end
    macos/run.command --verify

# Never reads or overwrites temp/ or real outputs.
# Generate a synthetic demo export and run the offline pipeline into analysis/local/demo/.
[group('app')]
demo *args:
    {{py_ml}} -m amstats.storage.demo {{args}}

# Capture docs/assets/overview.png from synthetic demo data only (never reads temp/).
[group('app')]
screenshot:
    bash scripts/capture_overview_screenshot.sh

# Build an ad-hoc signed ListeningHistory.app and ListeningHistory.dmg with bundled Python.
[group('app')]
dmg *args:
    bash scripts/build_dmg.sh {{args}}

# Build and pin the local Cduckdb xcframework (bypass source build with AMSTATS_DUCKDB_FROM_SOURCE=1).
[group('app')]
duckdb-build:
    bash scripts/build_local_duckdb.sh

# Writes under analysis/local/artwork/ (ignored, private), merging into any existing manifest.
# Extract local album artwork thumbnails and a private hashed manifest (offline only).
[group('metadata')]
artwork:
    {{swift}} build -c release --package-path macos/MusicLibraryBridge
    macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork

# Opt-in network fallback for missing artwork (numeric catalog IDs only).
[group('metadata')]
artwork-fetch:
    {{py}} -m amstats.discovery.artwork_fallback --enable-network

# Send eligible numeric song IDs to the US iTunes Lookup service (opt-in network).
[group('metadata')]
itunes-fetch:
    {{py}} -m amstats.identity.itunes_lookup --enable-network

# Run all offline checks: Python tests, Swift tests, bridge tests, and privacy check.
[group('tests')]
check: test test-bridge privacy

# Run all Python and Swift tests.
[group('tests')]
test: test-python test-swift

# Run all Python tests (synthetic fixtures only).
[group('tests')]
test-python:
    {{py_ml}} -m unittest discover -s analysis/tests

# Run the Swift package tests in parallel (uses SwiftPM's CPU-count default; set SWIFT_TEST_WORKERS to cap).
[group('tests')]
test-swift:
    {{swift}} test --package-path macos --disable-index-store --parallel {{ if env("SWIFT_TEST_WORKERS", "") != "" { "--num-workers " + env("SWIFT_TEST_WORKERS", "") } else { "" } }}

# Fast core Swift tests for tight iteration: parallel, skipping UI-heavy classes and slow async cache/cancellation tests (full gate: `just test-swift`; set SWIFT_TEST_WORKERS to cap).
[group('tests')]
test-swift-core:
    {{swift}} test --package-path macos --disable-index-store --parallel {{ if env("SWIFT_TEST_WORKERS", "") != "" { "--num-workers " + env("SWIFT_TEST_WORKERS", "") } else { "" } }} --skip '(YearPeriodNavigationTests|MusicDetailNavigationTests|WelcomeImportViewTests|SongExplorerViewTests|HomeInteractionTests|HomeRankingTests|DayDetailTests|ImportRevealTests|MusicDetailIndexTests/testLoaderCoalescesConcurrentLoadsAndHonorsCancellation|MusicDetailIndexTests/testCancellingOneSharedLoadWaiterDoesNotAbortOtherWaiters|MusicDetailIndexTests/testCacheClearPreventsInFlightBuildFromRepopulatingCache|StatisticsSongCacheTests/testSongCancellationDoesNotPoisonCacheAndStaleEntryIsReplaced|StatisticsSongCacheTests/testStatisticsCancellationAndStaleCacheInvalidation)'

# Run the MusicLibraryBridge Swift package tests.
[group('tests')]
test-bridge:
    {{swift}} test --package-path macos/MusicLibraryBridge --disable-index-store

# Verify tracked files and private output destinations contain no leaks.
[group('tests')]
privacy:
    {{py}} -m amstats.validation.privacy_check
