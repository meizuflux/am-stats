#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

OUTPUT_DIR="$REPO_ROOT/dist"
SKIP_DMG=0
ALLOW_NETWORK=0

usage() {
    cat <<'EOF'
Usage: build_dmg.sh [options]

Build, bundle, ad-hoc sign, and optionally package ListeningHistory.app
into a distributable ListeningHistory.dmg with a relocatable Python 3.13
runtime, duckdb, polars, and amstats.

Options:
  --skip-dmg           Build, assemble, and sign ListeningHistory.app only;
                       skip hdiutil .dmg creation.
  --output-dir <dir>   Output directory for ListeningHistory.app and
                       ListeningHistory.dmg (default: <repo_root>/dist).
                       Also accepts --output-dir=<dir>.
  --allow-network      Allow uv to download wheels (duckdb==1.1.3, polars)
                       from PyPI if they are not already cached. By default
                       the build runs offline using the local uv cache.
  -h, --help           Show this help text and exit.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-dmg)
            SKIP_DMG=1
            shift
            ;;
        --allow-network)
            ALLOW_NETWORK=1
            shift
            ;;
        --output-dir)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "Error: --output-dir requires a directory path." >&2
                exit 2
            fi
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --output-dir=*)
            OUTPUT_DIR="${1#--output-dir=}"
            if [[ -z "$OUTPUT_DIR" ]]; then
                echo "Error: --output-dir= requires a non-empty directory path." >&2
                exit 2
            fi
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown option: $1" >&2
            echo "Run '$0 --help' for usage." >&2
            exit 2
            ;;
    esac
done

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if ! command -v uv >/dev/null 2>&1; then
    echo "Error: 'uv' is required to locate Python 3.13 and install bundled packages." >&2
    exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
    echo "Error: 'swift' toolchain not found." >&2
    exit 1
fi

if ! command -v codesign >/dev/null 2>&1; then
    echo "Error: 'codesign' not found." >&2
    exit 1
fi

if [[ "$SKIP_DMG" -eq 0 ]] && ! command -v hdiutil >/dev/null 2>&1; then
    echo "Error: 'hdiutil' not found (pass --skip-dmg to skip DMG creation)." >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

APP_BUNDLE="$OUTPUT_DIR/ListeningHistory.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
DMG_PATH="$OUTPUT_DIR/ListeningHistory.dmg"

SHADER_SRC="$REPO_ROOT/macos/Sources/ListeningHistory/Resources/ChartShaders.metal"
ICON_SRC="$REPO_ROOT/macos/Resources/AppIcon.icns"
AMSTATS_SRC="$REPO_ROOT/analysis/amstats"

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/listening-history-dmg.XXXXXX")"
cleanup() {
    rm -rf "$WORK_TMP"
}
trap cleanup EXIT

echo "==> Building ListeningHistory (release)..."
swift build -c release --package-path "$REPO_ROOT/macos"
MACOS_BIN_DIR="$(swift build -c release --package-path "$REPO_ROOT/macos" --show-bin-path)"

echo "==> Building music-library-bridge (release)..."
swift build -c release --package-path "$REPO_ROOT/macos/MusicLibraryBridge"
BRIDGE_BIN_DIR="$(swift build -c release --package-path "$REPO_ROOT/macos/MusicLibraryBridge" --show-bin-path)"

MAIN_EXE="$MACOS_BIN_DIR/ListeningHistory"
BRIDGE_EXE="$BRIDGE_BIN_DIR/music-library-bridge"
RESOURCE_BUNDLE="$MACOS_BIN_DIR/ListeningHistory_ListeningHistory.bundle"

if [[ ! -x "$MAIN_EXE" ]]; then
    echo "Error: missing executable at $MAIN_EXE" >&2
    exit 1
fi
if [[ ! -x "$BRIDGE_EXE" ]]; then
    echo "Error: missing executable at $BRIDGE_EXE" >&2
    exit 1
fi
if [[ ! -f "$SHADER_SRC" ]]; then
    echo "Error: missing Metal shader source at $SHADER_SRC" >&2
    exit 1
fi
if [[ ! -f "$AMSTATS_SRC/__init__.py" ]]; then
    echo "Error: missing amstats package at $AMSTATS_SRC" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"

cp "$MAIN_EXE" "$APP_MACOS/ListeningHistory"
chmod +x "$APP_MACOS/ListeningHistory"

cp "$BRIDGE_EXE" "$APP_MACOS/music-library-bridge"
chmod +x "$APP_MACOS/music-library-bridge"

if [[ -d "$RESOURCE_BUNDLE" ]]; then
    cp -R "$RESOURCE_BUNDLE" "$APP_RESOURCES/"
fi

cp "$SHADER_SRC" "$APP_RESOURCES/ChartShaders.metal"

if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$APP_RESOURCES/AppIcon.icns"
fi

# Precompile Metal shaders to default.metallib when the Metal Toolchain is installed.
# Otherwise keep the bundled ChartShaders.metal for runtime Metal compilation.
AIR_OUT="$WORK_TMP/ChartShaders.air"
METALLIB_OUT="$APP_RESOURCES/default.metallib"
if xcrun --find metal >/dev/null 2>&1 && xcrun --find metallib >/dev/null 2>&1; then
    if xcrun metal -c -O2 "$SHADER_SRC" -o "$AIR_OUT" >/dev/null 2>&1 \
        && xcrun metallib "$AIR_OUT" -o "$METALLIB_OUT" >/dev/null 2>&1; then
        echo "    Precompiled Metal shaders to default.metallib."
    else
        rm -f "$METALLIB_OUT"
        echo "    Metal offline toolchain unavailable; keeping ChartShaders.metal for runtime compilation."
    fi
else
    echo "    Metal offline compiler unavailable; keeping ChartShaders.metal for runtime compilation."
fi

cat > "$APP_CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ListeningHistory</string>
    <key>CFBundleIdentifier</key>
    <string>com.meizuflux.am-stats</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Listening History</string>
    <key>CFBundleDisplayName</key>
    <string>Listening History</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>NSHumanReadableCopyright</key>
    <string>© 2026 Listening History. Local-only listening observatory.</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAppleMusicUsageDescription</key>
    <string>Read your Music library to identify artists and artwork in your listening history.</string>
</dict>
</plist>
PLIST

echo "==> Locating uv-managed standalone Python 3.13..."
PYTHON_BIN_SRC=""
if PYTHON_BIN_SRC="$(uv python find 3.13 --managed-python 2>/dev/null)" && [[ -n "$PYTHON_BIN_SRC" ]]; then
    :
else
    for candidate in "$HOME"/.local/share/uv/python/cpython-3.13*/bin/python3.13 "$HOME"/.local/share/uv/python/cpython-3.13*/bin/python3; do
        if [[ -x "$candidate" ]]; then
            PYTHON_BIN_SRC="$candidate"
            break
        fi
    done
fi

if [[ -z "$PYTHON_BIN_SRC" || ! -e "$PYTHON_BIN_SRC" ]]; then
    echo "Error: could not locate a uv-managed standalone Python 3.13 installation." >&2
    echo "Install one with: uv python install 3.13" >&2
    exit 1
fi

PY_COPY_HELPER="$(command -v python3 || true)"
if [[ -z "$PY_COPY_HELPER" ]]; then
    PY_COPY_HELPER="$PYTHON_BIN_SRC"
fi

echo "==> Copying relocatable Python 3.13 runtime into Contents/Resources/python/..."
BUNDLED_PY_ROOT="$APP_RESOURCES/python"
"$PY_COPY_HELPER" - "$PYTHON_BIN_SRC" "$BUNDLED_PY_ROOT" <<'PY'
import os
import shutil
import sys

python_bin = os.path.realpath(sys.argv[1])
src_root = os.path.dirname(os.path.dirname(python_bin))
dst_root = os.path.abspath(sys.argv[2])

if not os.path.isdir(src_root):
    raise SystemExit(f"Python install root not found: {src_root}")

def is_within(base: str, path: str) -> bool:
    try:
        return os.path.commonpath([base, path]) == base
    except ValueError:
        return False

def should_skip_name(name: str) -> bool:
    return name == "__pycache__" or name.endswith((".pyc", ".pyo"))

def copy_entry(src_path: str, dst_path: str) -> None:
    if os.path.islink(src_path):
        raw_target = os.readlink(src_path)
        resolved = os.path.realpath(src_path)
        if not os.path.exists(resolved):
            raise SystemExit(f"Broken symlink in Python runtime: {src_path} -> {raw_target}")
        if is_within(src_root, resolved):
            rel_target = os.path.relpath(resolved, os.path.dirname(src_path))
            os.makedirs(os.path.dirname(dst_path), exist_ok=True)
            os.symlink(rel_target, dst_path)
        else:
            if os.path.isdir(resolved):
                copy_tree(resolved, dst_path)
            else:
                os.makedirs(os.path.dirname(dst_path), exist_ok=True)
                shutil.copy2(resolved, dst_path)
    elif os.path.isdir(src_path):
        copy_tree(src_path, dst_path)
    else:
        os.makedirs(os.path.dirname(dst_path), exist_ok=True)
        shutil.copy2(src_path, dst_path)

def copy_tree(src_dir: str, dst_dir: str) -> None:
    os.makedirs(dst_dir, exist_ok=True)
    for entry in os.scandir(src_dir):
        if should_skip_name(entry.name):
            continue
        copy_entry(entry.path, os.path.join(dst_dir, entry.name))

if os.path.exists(dst_root):
    shutil.rmtree(dst_root)
copy_tree(src_root, dst_root)

dst_real = os.path.realpath(dst_root)
bad_links = []
for current_root, dirs, files in os.walk(dst_root, followlinks=False):
    for name in dirs + files:
        p = os.path.join(current_root, name)
        if os.path.islink(p):
            raw_target = os.readlink(p)
            resolved = os.path.realpath(p)
            if os.path.isabs(raw_target):
                bad_links.append((p, raw_target, "absolute symlink"))
            elif not os.path.exists(resolved):
                bad_links.append((p, raw_target, "broken symlink"))
            elif not is_within(dst_real, resolved):
                bad_links.append((p, raw_target, "escapes python bundle"))

if bad_links:
    details = "\n".join(f"  - {p} -> {t} ({reason})" for p, t, reason in bad_links)
    raise SystemExit(f"Invalid symlinks detected in bundled Python:\n{details}")

print(f"    Bundled Python from {src_root} (symlink check passed).")
PY

chmod -R u+w "$BUNDLED_PY_ROOT"

if [[ -x "$BUNDLED_PY_ROOT/bin/python3" && ! -d "$BUNDLED_PY_ROOT/bin/python3" ]]; then
    BUNDLED_PYTHON="$BUNDLED_PY_ROOT/bin/python3"
elif [[ -x "$BUNDLED_PY_ROOT/bin/python" && ! -d "$BUNDLED_PY_ROOT/bin/python" ]]; then
    BUNDLED_PYTHON="$BUNDLED_PY_ROOT/bin/python"
else
    echo "Error: bundled Python executable not found under $BUNDLED_PY_ROOT/bin/" >&2
    exit 1
fi

SITE_PACKAGES="$BUNDLED_PY_ROOT/lib/python3.13/site-packages"
if [[ ! -d "$SITE_PACKAGES" ]]; then
    matched_sp=""
    for sp in "$BUNDLED_PY_ROOT"/lib/python3.*/site-packages; do
        if [[ -d "$sp" ]]; then
            matched_sp="$sp"
            break
        fi
    done
    if [[ -n "$matched_sp" ]]; then
        SITE_PACKAGES="$matched_sp"
    else
        mkdir -p "$SITE_PACKAGES"
    fi
fi

UV_PIP_ARGS=(pip install --target "$SITE_PACKAGES" --python "$BUNDLED_PYTHON")
if [[ "$ALLOW_NETWORK" -eq 0 ]]; then
    UV_PIP_ARGS+=(--offline)
fi
UV_PIP_ARGS+=("duckdb==1.1.3" "polars")

echo "==> Installing duckdb==1.1.3 and polars into bundled site-packages..."
if ! uv "${UV_PIP_ARGS[@]}"; then
    if [[ "$ALLOW_NETWORK" -eq 0 ]]; then
        echo "" >&2
        echo "Error: offline installation of duckdb==1.1.3 and polars failed." >&2
        echo "The required wheels may not be in the local uv cache." >&2
        echo "Re-run with --allow-network to download them from PyPI." >&2
    fi
    exit 1
fi

# Strip bytecode caches created during install for a smaller, cleaner bundle.
find "$BUNDLED_PY_ROOT" -type d -name '__pycache__' -exec rm -rf {} + 2>/dev/null || true
find "$BUNDLED_PY_ROOT" -type f \( -name '*.pyc' -o -name '*.pyo' \) -delete 2>/dev/null || true

echo "==> Copying analysis/amstats/ into Contents/Resources/analysis/amstats/..."
AMSTATS_DST="$APP_RESOURCES/analysis/amstats"
"$PY_COPY_HELPER" - "$AMSTATS_SRC" "$AMSTATS_DST" <<'PY'
import os
import shutil
import sys

src_dir = os.path.abspath(sys.argv[1])
dst_dir = os.path.abspath(sys.argv[2])

def skip_entry(name: str) -> bool:
    if name.startswith("."):
        return True
    if name in ("__pycache__", "local"):
        return True
    if name.endswith((".pyc", ".pyo")):
        return True
    return False

def copy_clean(src: str, dst: str) -> None:
    os.makedirs(dst, exist_ok=True)
    for entry in os.scandir(src):
        if skip_entry(entry.name):
            continue
        dst_path = os.path.join(dst, entry.name)
        if entry.is_dir(follow_symlinks=False):
            copy_clean(entry.path, dst_path)
        elif entry.is_file(follow_symlinks=False):
            shutil.copy2(entry.path, dst_path)

if os.path.exists(dst_dir):
    shutil.rmtree(dst_dir)
copy_clean(src_dir, dst_dir)

for current_root, dirs, files in os.walk(dst_dir):
    for name in dirs + files:
        if name.startswith(".") or name == "local":
            raise SystemExit(f"Unexpected private/hidden entry copied into bundle: {os.path.join(current_root, name)}")
PY

echo "==> Verifying bundled Python imports (duckdb, polars, amstats)..."
env PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$APP_RESOURCES/analysis" \
    "$BUNDLED_PYTHON" -c "import duckdb, polars, amstats; print(f'    OK: duckdb={duckdb.__version__}, polars={polars.__version__}')"

echo "==> Ad-hoc signing $APP_BUNDLE..."
# Note: ad-hoc deep signing covers nested Mach-O binaries inside Contents/Resources/python/.
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "$SKIP_DMG" -eq 0 ]]; then
    echo "==> Creating $DMG_PATH..."
    STAGING_DIR="$WORK_TMP/dmg-staging"
    mkdir -p "$STAGING_DIR"
    if command -v ditto >/dev/null 2>&1; then
        ditto "$APP_BUNDLE" "$STAGING_DIR/ListeningHistory.app"
    else
        cp -a "$APP_BUNDLE" "$STAGING_DIR/ListeningHistory.app"
    fi
    ln -s /Applications "$STAGING_DIR/Applications"

    rm -f "$DMG_PATH"
    hdiutil create -volname "Listening History" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH"
fi

echo ""
echo "==> Done!"
echo "    App: $APP_BUNDLE ($(du -sh "$APP_BUNDLE" | cut -f1))"
if [[ "$SKIP_DMG" -eq 0 ]]; then
    echo "    DMG: $DMG_PATH ($(du -sh "$DMG_PATH" | cut -f1))"
fi
echo ""
echo "Note: This bundle is ad-hoc signed (not notarized)."
echo "If macOS Gatekeeper blocks launch on another Mac, clear the quarantine attribute with:"
echo "  xattr -cr /Applications/ListeningHistory.app"
