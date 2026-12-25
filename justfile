# Analysis stays offline except for the explicit itunes-fetch recipe.

set shell := ["fish", "-c"]

py := "env PYTHONPATH=analysis uv run --project analysis python"
py_ml := "env PYTHONPATH=analysis uv run --project analysis --extra ml python"

# List available recipes.
[default]
default:
    @just --list

# Watch Swift and Metal sources and restart the debug app on successful builds.
# Bare dev resolves current.json (or legacy flat dashboard.json); an explicit path is literal.
[positional-arguments]
dev snapshot="":
    # fish includes the recipe name in $argv[1].
    uv run --project analysis python macos/dev.py "$argv[2]"

# Launch the macOS app (bare launch resolves current.json generation or legacy flat snapshot).
[positional-arguments]
run *args:
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -e analysis/local/dashboard.json; and test -d temp; {{py}} -m amstats.reports.dashboard --input temp --output analysis/local/dashboard.json --days-output analysis/local/days.json; end
    macos/run.command $argv[2..]

# Regenerate the private grouped dashboard handoff and per-day detail sibling.
dashboard:
    {{py}} -m amstats.reports.dashboard --input temp --output analysis/local/dashboard.json --days-output analysis/local/days.json

# Offline recording reconciliation plus opt-in reconciled dashboard preview
# (private ignored outputs under analysis/local/; never replaces dashboard.json).
# Auto-detects existing local music-probe/library.json and itunes-lookup/cache.json
# supplements when valid; absent or invalid caches are skipped with a fallback.
# Optional positional library path overrides the auto-detected Music snapshot.
[positional-arguments]
reconcile library="":
    #!/usr/bin/env fish
    set -l extra
    if test -n "$argv[1]"
        set extra --music-library "$argv[1]"
    end
    env PYTHONPATH=analysis uv run --project analysis python -m amstats.identity.reconcile \
        --input temp \
        --output analysis/local/reconciliation.json \
        --auto-supplements \
        $extra \
        --dashboard-output analysis/local/reconciliation/dashboard.json \
        --dashboard-report analysis/local/reconciliation/dashboard-report.json

# Build historical Replay and rank insights from the private export.
replay:
    {{py}} -m amstats.reports.replay
    {{py}} -m amstats.reports.insights

# Refresh insights using the existing Replay archive.
insights:
    {{py}} -m amstats.reports.insights

# Refresh historical play and skip rankings for the Statistics tab.
statistics:
    {{py}} -m amstats.metrics.statistics_export --weekdays

# Generate the private searchable song explorer archive (analysis/local/songs.json)
# and its playback behavior sibling (analysis/local/song_behavior.json).
songs:
    {{py}} -m amstats.metrics.song_explorer
    {{py}} -m amstats.metrics.song_behavior

# Generate only the private per-song behavior sibling (analysis/local/song_behavior.json).
song-behavior:
    {{py}} -m amstats.metrics.song_behavior

# Generate the private similar-song discovery snapshot (analysis/local/discovery.json).
discovery:
    {{py_ml}} -m amstats.discovery.discovery

# Extract local album artwork thumbnails and a private hashed manifest.
# Offline only; reads the local Music library via iTunesLibrary and falls back
# to embedded artwork in ~/Music/Music/Media.localized when available (pass an
# explicit --media-dir to the bridge binary to override). Merges into any
# existing manifest. Writes under analysis/local/artwork/ (ignored, private).
artwork:
    #!/usr/bin/env fish
    set -l xcode /Applications/Xcode.app/Contents/Developer
    if test -d $xcode; and not set -q DEVELOPER_DIR
        set -gx DEVELOPER_DIR $xcode
    end
    swift build -c release --package-path macos/MusicLibraryBridge
    macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork

# Opt-in network fallback for missing artwork: sends numeric catalog IDs to
# the US iTunes Lookup service and downloads artwork into a private manifest.
# Offline by default; requires the explicit --enable-network flag below.
artwork-fetch:
    {{py}} -m amstats.discovery.artwork_fallback --enable-network

# Run synthetic mock-HTTP tests for the opt-in artwork fallback.
test-artwork-fallback:
    {{py}} analysis/tests/test_artwork_fallback.py

# Send eligible numeric song IDs to the US iTunes Lookup service.
itunes-fetch:
    {{py}} -m amstats.identity.itunes_lookup --enable-network

# Preview cached US genre and artist matches without replacing the main dashboard.
[positional-arguments]
itunes-preview library="":
    #!/usr/bin/env fish
    set -l extra
    if test -n "$argv[1]"
        set extra --music-library "$argv[1]" --music-duration-tolerance-ms 1000
    end
    env PYTHONPATH=analysis uv run --project analysis python -m amstats.reports.dashboard $extra --itunes-cache analysis/local/itunes-lookup/cache.json --output analysis/local/itunes-lookup/dashboard.json

# Generate the optional Listening eras timeline from the export.
eras:
    {{py}} -m amstats.reports.eras

# Verify tracked files and private output destinations contain no leaks.
privacy:
    {{py}} -m amstats.validation.privacy_check

# Run all Python and Swift tests.
test: test-python test-swift

# Run all Python tests (synthetic fixtures only).
test-python:
    uv run --project analysis --extra ml python -m unittest discover -s analysis/tests

# Run the synthetic song behavior unit tests.
test-song-behavior:
    uv run --project analysis python analysis/tests/test_song_behavior.py

# Run the dashboard handoff unit tests.
test-dashboard:
    uv run --project analysis python analysis/tests/test_dashboard.py

# Run the history analysis unit tests.
test-history:
    uv run --project analysis python analysis/tests/test_history.py

# Run the library analysis unit tests.
test-library:
    uv run --project analysis python analysis/tests/test_library.py

# Run the library insights unit tests (synthetic fixtures only).
test-library-insights:
    uv run --project analysis python analysis/tests/test_library_insights.py

# Run the Swift package tests (uses local full Xcode developer tools if present).
test-swift:
    #!/usr/bin/env fish
    set -l xcode /Applications/Xcode.app/Contents/Developer
    if test -d $xcode; and not set -q DEVELOPER_DIR
        set -gx DEVELOPER_DIR $xcode
    end
    cd macos
    swift test

# Run the MusicLibraryBridge Swift package tests (uses local full Xcode developer tools if present).
test-bridge:
    #!/usr/bin/env fish
    set -l xcode /Applications/Xcode.app/Contents/Developer
    if test -d $xcode; and not set -q DEVELOPER_DIR
        set -gx DEVELOPER_DIR $xcode
    end
    cd macos/MusicLibraryBridge
    swift test

# Run all offline checks: Python tests, Swift tests, bridge tests, and privacy check.
check: test test-bridge privacy

# Regenerate the private history report (analysis/local/history.{json,md}).
history:
    {{py}} -m amstats.metrics.history --input temp --output-prefix analysis/local/history

# Regenerate the private library report (analysis/local/library.{json,md}).
library:
    {{py}} -m amstats.ingestion.library --input temp --output-dir analysis/local

# Generate private aggregate library insights (analysis/local/library_insights.json).
library-insights:
    {{py}} -m amstats.reports.library_insights --input temp --output analysis/local/library_insights.json

# Generate private aggregate listening topography & rhythm data (analysis/local/topography.json).
topography:
    {{py}} -m amstats.metrics.topography --input temp --output analysis/local/topography.json

# Regenerate all Python reports: history, library, dashboard handoff, and topography.
analyze: history library dashboard topography

# Generate a deterministic synthetic demo export and run the offline pipeline
# into git-ignored analysis/local/demo/ (never reads or overwrites temp/ or real outputs).
demo *args:
    {{py_ml}} -m amstats.storage.demo {{args}}

# Verify the real app against the shared private snapshot (aggregate output only).
# Resolves analysis/local/current.json to its generation, or legacy flat dashboard.json.
verify:
    #!/usr/bin/env fish
    set -l xcode /Applications/Xcode.app/Contents/Developer
    if test -d $xcode; and not set -q DEVELOPER_DIR
        set -gx DEVELOPER_DIR $xcode
    end
    if not test -e analysis/local/current.json; and not test -f analysis/local/dashboard.json
        echo "Missing analysis/local/current.json or analysis/local/dashboard.json; import an export or run 'just analyze' first." >&2
        exit 1
    end
    macos/run.command --verify
