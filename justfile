# Analysis stays offline.

set shell := ["fish", "-c"]

py := "env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen python"
py_ml := "env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen --extra ml python"
py_test := "env PYTHONPATH=analysis UV_OFFLINE=1 uv run --project analysis --frozen --extra ml python -m pytest"

xcode_dir := if env("DEVELOPER_DIR", "") != "" {
    env("DEVELOPER_DIR")
} else if path_exists("/Applications/Xcode.app/Contents/Developer") == "true" {
    "/Applications/Xcode.app/Contents/Developer"
} else {
    ""
}
swift := if xcode_dir != "" { "env DEVELOPER_DIR=" + quote(xcode_dir) + " swift" } else { "swift" }

# Secondary Swift suites (AppKit UI, navigation, reveal/layout, and slow async/perf tests).
swift_ui_filter := "(YearPeriodNavigationTests|MusicDetailNavigationTests|WelcomeImportViewTests|ImportHeroProgressTests|ImportRevealTests|SongExplorerViewTests|HomeInteractionTests|HomeRankingTests|DayDetailTests|GenreBreakdownViewTests|SettingsTests|LibraryExtendedLayoutTests|HomePlaylistRowsTests|MusicDetailPreloadTests|MusicInspectorLayoutTests|AuditRegressionTests|MusicDetailPerformanceRegressionTests|SongsPerformanceRegressionTests|SnapshotDataControlsTests/testDataActionsChooseFreshImportAndIgnoreCancel|MusicDetailIndexTests/testLoaderCoalescesConcurrentLoadsAndHonorsCancellation|MusicDetailIndexTests/testCancellingOneSharedLoadWaiterDoesNotAbortOtherWaiters|MusicDetailIndexTests/testCacheClearPreventsInFlightBuildFromRepopulatingCache)"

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
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; and test -d temp; {{py}} -m amstats.import_pipeline --input temp --output-dir analysis/local; end
    macos/run.command $argv[2..]

# Launch the macOS app with an incremental per-file optimized release build.
[group('app')]
[positional-arguments]
run-fast *args:
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -f analysis/local/listening.duckdb; and test -d temp; {{py}} -m amstats.import_pipeline --input temp --output-dir analysis/local; end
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


# Fast pre-1.0 gate: core Python, core Swift (no AppKit UI/perf), and bridge tests.
[group('tests')]
check-core: test-python test-swift-core test-bridge

# Run all offline checks: core Python tests, full Swift tests, and bridge tests.
[group('tests')]
check: test test-bridge

# Run all core Python and full Swift tests.
[group('tests')]
test: test-python test-swift

# Run core Python tests in parallel (excludes experiments/ caches; set PYTEST_WORKERS to override).
[group('tests')]
test-python:
    {{py_test}} analysis/tests --ignore=analysis/tests/test_export_cache.py --ignore=analysis/tests/test_event_cache.py -n {{ if env("PYTEST_WORKERS", "") != "" { env("PYTEST_WORKERS") } else { "6" } }}

# Run experiments/ cache tests separately from the app's core Python gate.
[group('tests')]
test-python-experiments:
    {{py_test}} analysis/tests/test_export_cache.py analysis/tests/test_event_cache.py

# Run all Swift package tests in parallel (core + UI/perf; set SWIFT_TEST_WORKERS to cap).
[group('tests')]
test-swift:
    {{swift}} test --package-path macos --disable-index-store --parallel {{ if env("SWIFT_TEST_WORKERS", "") != "" { "--num-workers " + env("SWIFT_TEST_WORKERS") } else { "" } }}

# Fast core Swift tests for tight iteration (data, SQL, store, import, artwork; no AppKit UI/perf).
[group('tests')]
test-swift-core:
    {{swift}} test --package-path macos --disable-index-store --parallel {{ if env("SWIFT_TEST_WORKERS", "") != "" { "--num-workers " + env("SWIFT_TEST_WORKERS") } else { "" } }} --skip '{{swift_ui_filter}}'

# Secondary AppKit UI, navigation, layout, and slow async/perf Swift tests.
[group('tests')]
test-swift-ui:
    {{swift}} test --package-path macos --disable-index-store --parallel {{ if env("SWIFT_TEST_WORKERS", "") != "" { "--num-workers " + env("SWIFT_TEST_WORKERS") } else { "" } }} --filter '{{swift_ui_filter}}'

# Run the MusicLibraryBridge Swift package tests.
[group('tests')]
test-bridge:
    {{swift}} test --package-path macos/MusicLibraryBridge --disable-index-store
