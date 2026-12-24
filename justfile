# Analysis stays offline except for the explicit itunes-fetch recipe.

set shell := ["fish", "-c"]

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
    @if not set -q argv[2]; and not test -e analysis/local/current.json; and not test -e analysis/local/dashboard.json; and test -d temp; uv run --project analysis python analysis/dashboard.py --input temp --output analysis/local/dashboard.json --days-output analysis/local/days.json; end
    macos/run.command $argv[2..]

# Regenerate the private grouped dashboard handoff and per-day detail sibling.
dashboard:
    uv run --project analysis python analysis/dashboard.py --input temp --output analysis/local/dashboard.json --days-output analysis/local/days.json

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
    uv run --project analysis python analysis/reconcile.py \
        --input temp \
        --output analysis/local/reconciliation.json \
        --auto-supplements \
        $extra \
        --dashboard-output analysis/local/reconciliation/dashboard.json \
        --dashboard-report analysis/local/reconciliation/dashboard-report.json

# Build historical Replay and rank insights from the private export.
replay:
    uv run --project analysis python analysis/replay.py
    uv run --project analysis python analysis/insights.py

# Refresh insights using the existing Replay archive.
insights:
    uv run --project analysis python analysis/insights.py

# Refresh historical play and skip rankings for the Statistics tab.
statistics:
    uv run --project analysis python analysis/statistics_export.py --weekdays

# Generate the private searchable song explorer archive (analysis/local/songs.json)
# and its playback behavior sibling (analysis/local/song_behavior.json).
songs:
    uv run --project analysis python analysis/song_explorer.py
    uv run --project analysis python analysis/song_behavior.py

# Generate only the private per-song behavior sibling (analysis/local/song_behavior.json).
song-behavior:
    uv run --project analysis python analysis/song_behavior.py

# Generate the private similar-song discovery snapshot (analysis/local/discovery.json).
discovery:
    uv run --project analysis --extra ml python analysis/discovery.py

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
    uv run --project analysis python analysis/artwork_fallback.py --enable-network

# Run synthetic mock-HTTP tests for the opt-in artwork fallback.
test-artwork-fallback:
    uv run --project analysis python analysis/test_artwork_fallback.py

# Send eligible numeric song IDs to the US iTunes Lookup service.
itunes-fetch:
    uv run --project analysis python analysis/itunes_lookup.py --enable-network

# Preview cached US genre and artist matches without replacing the main dashboard.
[positional-arguments]
itunes-preview library="":
    #!/usr/bin/env fish
    set -l extra
    if test -n "$argv[1]"
        set extra --music-library "$argv[1]" --music-duration-tolerance-ms 1000
    end
    uv run --project analysis python analysis/dashboard.py $extra --itunes-cache analysis/local/itunes-lookup/cache.json --output analysis/local/itunes-lookup/dashboard.json

# Generate the optional Listening eras timeline from the export.
eras:
    uv run --project analysis python analysis/eras.py

# Verify tracked files and private output destinations contain no leaks.
privacy:
    uv run --project analysis python analysis/privacy_check.py

# Run all Python and Swift tests.
test: test-python test-swift

# Run all Python tests (synthetic fixtures only).
test-python:
    uv run --project analysis --extra ml python -m unittest discover -s analysis

# Run the synthetic song behavior unit tests.
test-song-behavior:
    uv run --project analysis python analysis/test_song_behavior.py

# Run the dashboard handoff unit tests.
test-dashboard:
    uv run --project analysis python analysis/test_dashboard.py

# Run the history analysis unit tests.
test-history:
    uv run --project analysis python analysis/test_history.py

# Run the library analysis unit tests.
test-library:
    uv run --project analysis python analysis/test_library.py

# Run the library insights unit tests (synthetic fixtures only).
test-library-insights:
    uv run --project analysis python analysis/test_library_insights.py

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
    uv run --project analysis python analysis/history.py --input temp --output-prefix analysis/local/history

# Regenerate the private library report (analysis/local/library.{json,md}).
library:
    uv run --project analysis python analysis/library.py --input temp --output-dir analysis/local

# Generate private aggregate library insights (analysis/local/library_insights.json).
library-insights:
    uv run --project analysis python analysis/library_insights.py --input temp --output analysis/local/library_insights.json

# Generate private aggregate listening topography & rhythm data (analysis/local/topography.json).
topography:
    uv run --project analysis python analysis/topography.py --input temp --output analysis/local/topography.json

# Regenerate all Python reports: history, library, dashboard handoff, and topography.
analyze: history library dashboard topography

# Generate a deterministic synthetic demo export and run the offline pipeline
# into git-ignored analysis/local/demo/ (never reads or overwrites temp/ or real outputs).
demo *args:
    uv run --project analysis --extra ml python analysis/demo.py {{args}}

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
