#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/capture_overview_screenshot.sh [options]

Generates a deterministic synthetic demo dataset in a temporary directory,
builds the debug ListeningHistory binary, captures the Overview window at 2x
Retina scale (1140x854 logical) to docs/assets/overview.png, and renders a
transparent import shader animation GIF to docs/assets/import-animation.gif.
Requires ffmpeg or ImageMagick (`magick`) for GIF encoding.

Never reads or modifies temp/ or analysis/local/.

Options:
  -h, --help    Show this help message and exit.
EOF
}

if [[ $# -gt 0 ]]; then
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
OUTPUT_DIR="$REPO_ROOT/docs/assets"
OUTPUT_FILE="$OUTPUT_DIR/overview.png"
OUTPUT_GIF="$OUTPUT_DIR/import-animation.gif"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/am-stats-screenshot.XXXXXX")"
chmod 700 "$TMP_DIR"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "Generating synthetic demo export in temporary directory..."
env PYTHONPATH="$REPO_ROOT/analysis" UV_OFFLINE=1 \
  uv run --project "$REPO_ROOT/analysis" --frozen \
  python -m amstats.storage.demo \
  --output-dir "$TMP_DIR/export" \
  --data-dir "$TMP_DIR/data" \
  --no-pipeline \
  --clean

echo "Running unified core import pipeline into temporary data directory..."
mkdir -p "$TMP_DIR/data"
chmod 700 "$TMP_DIR/data"
env PYTHONPATH="$REPO_ROOT/analysis" UV_OFFLINE=1 \
  AM_STATS_EXPORT_CACHE="$TMP_DIR/export-cache" \
  AM_STATS_EVENT_CACHE="$TMP_DIR/event-cache.json.gz" \
  uv run --project "$REPO_ROOT/analysis" --frozen \
  python -m amstats.import_pipeline \
  --input "$TMP_DIR/export" \
  --output-dir "$TMP_DIR/data" \
  --profile core

SWIFT_ENV=()
if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  SWIFT_ENV=(env "DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer")
fi

echo "Building debug ListeningHistory binary..."
${SWIFT_ENV[@]+"${SWIFT_ENV[@]}"} swift build --package-path "$REPO_ROOT/macos" --disable-index-store
BIN_DIR="$REPO_ROOT/macos/.build/debug"
BIN_PATH="$BIN_DIR/ListeningHistory"

if [[ ! -x "$BIN_PATH" ]]; then
  echo "Expected debug binary not found at: $BIN_PATH" >&2
  exit 1
fi

echo "Capturing headless 2x screenshots from synthetic demo database..."
"${BIN_PATH}" --capture-dir "$TMP_DIR/captures" "$TMP_DIR/data/listening.duckdb"

CAPTURED_PNG="$TMP_DIR/captures/overview-1140x854.png"
if [[ ! -f "$CAPTURED_PNG" ]]; then
  echo "Expected capture not found at: $CAPTURED_PNG" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
cp "$CAPTURED_PNG" "$OUTPUT_FILE"
chmod 644 "$OUTPUT_FILE"

PIXEL_W="$(sips -g pixelWidth "$OUTPUT_FILE" | awk '/pixelWidth/ {print $2}')"
PIXEL_H="$(sips -g pixelHeight "$OUTPUT_FILE" | awk '/pixelHeight/ {print $2}')"
FILE_SIZE="$(ls -lh "$OUTPUT_FILE" | awk '{print $5}')"

echo "Saved $OUTPUT_FILE (${PIXEL_W}x${PIXEL_H} px, ${FILE_SIZE})"

FRAMES_DIR="$TMP_DIR/captures/import-animation"
if [[ ! -f "$FRAMES_DIR/frame-000.png" ]]; then
  echo "Expected import shader frames not found at: $FRAMES_DIR" >&2
  exit 1
fi

if command -v magick >/dev/null 2>&1; then
  magick -delay 7 -dispose Background -loop 0 "$FRAMES_DIR"/frame-*.png \
    -channel A -threshold 35% +channel -colors 256 "$OUTPUT_GIF"
elif command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -framerate 15 \
    -i "$FRAMES_DIR/frame-%03d.png" \
    -filter_complex "[0:v]split[a][b];[a]palettegen=reserve_transparent=1:stats_mode=full[p];[b][p]paletteuse=alpha_threshold=128:diff_mode=rectangle" \
    -loop 0 "$OUTPUT_GIF"
else
  echo "ImageMagick (magick) or ffmpeg is required to encode $OUTPUT_GIF" >&2
  exit 1
fi
chmod 644 "$OUTPUT_GIF"
GIF_SIZE="$(ls -lh "$OUTPUT_GIF" | awk '{print $5}')"
echo "Saved $OUTPUT_GIF (${GIF_SIZE})"
