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
    @if not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; echo "Missing analysis/local/current.json or analysis/local/listening.duckdb; import an export or run 'just analyze' first." >&2; exit 1; end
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

# Regenerate all Python reports: history, library, dashboard handoff, and topography.
[group('analysis')]
analyze: history library dashboard topography

# Regenerate the private grouped dashboard handoff and per-day detail sibling.
[group('analysis')]
dashboard:
    {{py}} -m amstats.reports.dashboard --input temp --output analysis/local/dashboard.json --days-output analysis/local/days.json

# Regenerate the private history report (analysis/local/history.{json,md}).
[group('analysis')]
history:
    {{py}} -m amstats.metrics.history --input temp --output-prefix analysis/local/history

# Regenerate the private library report (analysis/local/library.{json,md}).
[group('analysis')]
library:
    {{py}} -m amstats.ingestion.library --input temp --output-dir analysis/local

# Generate private aggregate library insights (analysis/local/library_insights.json).
[group('analysis')]
library-insights:
    {{py}} -m amstats.reports.library_insights --input temp --output analysis/local/library_insights.json

# Generate private aggregate listening topography & rhythm data (analysis/local/topography.json).
[group('analysis')]
topography:
    {{py}} -m amstats.metrics.topography --input temp --output analysis/local/topography.json

# Build historical Replay and rank insights from the private export.
[group('analysis')]
replay:
    {{py}} -m amstats.reports.replay
    {{py}} -m amstats.reports.insights

# Refresh insights using the existing Replay archive.
[group('analysis')]
insights:
    {{py}} -m amstats.reports.insights

# Refresh historical play and skip rankings for the Statistics tab.
[group('analysis')]
statistics:
    {{py}} -m amstats.metrics.statistics_export --weekdays

# Generate the private searchable song explorer archive and playback behavior sibling.
[group('analysis')]
songs:
    {{py}} -m amstats.metrics.song_explorer
    {{py}} -m amstats.metrics.song_behavior

# Generate only the private per-song behavior sibling (analysis/local/song_behavior.json).
[group('analysis')]
song-behavior:
    {{py}} -m amstats.metrics.song_behavior

# Generate the private similar-song discovery snapshot (analysis/local/discovery.json).
[group('analysis')]
discovery:
    {{py_ml}} -m amstats.discovery.discovery

# Generate the optional Listening eras timeline from the export.
[group('analysis')]
eras:
    {{py}} -m amstats.reports.eras

# Auto-detects valid music-probe/library.json and itunes-lookup/cache.json supplements.
# Offline recording reconciliation and preview dashboard (never replaces dashboard.json).
[group('analysis')]
reconcile library="":
    {{py}} -m amstats.identity.reconcile \
        --input temp \
        --output analysis/local/reconciliation.json \
        --auto-supplements \
        {{ if library != "" { "--music-library " + quote(library) } else { "" } }} \
        --dashboard-output analysis/local/reconciliation/dashboard.json \
        --dashboard-report analysis/local/reconciliation/dashboard-report.json

# Writes under analysis/local/artwork/ (ignored, private), merging into any existing manifest.
# Extract local album artwork thumbnails and a private hashed manifest (offline only).
[group('metadata')]
artwork:
    {{swift}} build -c release --package-path macos/MusicLibraryBridge
    macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork

# Extract custom playlist covers from Music.app and AMPArtworkAgent cache (private, hashed).
[group('analysis')]
playlist-artwork *args:
    {{py}} -m amstats.discovery.playlist_artwork {{args}}

# Opt-in network fallback for missing artwork (numeric catalog IDs only).
[group('metadata')]
artwork-fetch:
    {{py}} -m amstats.discovery.artwork_fallback --enable-network

# Send eligible numeric song IDs to the US iTunes Lookup service (opt-in network).
[group('metadata')]
itunes-fetch:
    {{py}} -m amstats.identity.itunes_lookup --enable-network

# Preview cached US genre and artist matches without replacing the main dashboard.
[group('metadata')]
itunes-preview library="":
    {{py}} -m amstats.reports.dashboard \
        {{ if library != "" { "--music-library " + quote(library) + " --music-duration-tolerance-ms 1000" } else { "" } }} \
        --itunes-cache analysis/local/itunes-lookup/cache.json \
        --output analysis/local/itunes-lookup/dashboard.json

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

# Run the Swift package tests.
[group('tests')]
test-swift:
    {{swift}} test --package-path macos --disable-index-store

# Run the MusicLibraryBridge Swift package tests.
[group('tests')]
test-bridge:
    {{swift}} test --package-path macos/MusicLibraryBridge --disable-index-store

# Verify tracked files and private output destinations contain no leaks.
[group('tests')]
privacy:
    {{py}} -m amstats.validation.privacy_check

# Run the synthetic dashboard handoff unit tests.
[group('tests')]
test-dashboard:
    {{py}} analysis/tests/test_dashboard.py

# Run the synthetic history analysis unit tests.
[group('tests')]
test-history:
    {{py}} analysis/tests/test_history.py

# Run the synthetic library analysis unit tests.
[group('tests')]
test-library:
    {{py}} analysis/tests/test_library.py

# Run the synthetic library insights unit tests (synthetic fixtures only).
[group('tests')]
test-library-insights:
    {{py}} analysis/tests/test_library_insights.py

# Run the synthetic song behavior unit tests.
[group('tests')]
test-song-behavior:
    {{py}} analysis/tests/test_song_behavior.py

# Run synthetic mock-HTTP tests for the opt-in artwork fallback.
[group('tests')]
test-artwork-fallback:
    {{py}} analysis/tests/test_artwork_fallback.py
