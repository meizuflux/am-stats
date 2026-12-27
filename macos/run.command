#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"

cd "$SCRIPT_DIR"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

BUILD_CONFIG="${AMSTATS_BUILD_CONFIG:-debug}"
case "$BUILD_CONFIG" in
    debug)
        SWIFT_BUILD_ARGS="-c debug --disable-index-store"
        PRODUCT_CONFIG="debug"
        ;;
    release)
        SWIFT_BUILD_ARGS="-c release"
        PRODUCT_CONFIG="release"
        ;;
    release-fast)
        SWIFT_BUILD_ARGS="-c release -Xswiftc -no-whole-module-optimization -Xswiftc -enable-batch-mode --disable-index-store"
        PRODUCT_CONFIG="release"
        ;;
    *)
        echo "Unknown AMSTATS_BUILD_CONFIG: $BUILD_CONFIG" >&2
        exit 2
        ;;
esac

echo "Building Listening History ($BUILD_CONFIG)..."
# shellcheck disable=SC2086
swift build $SWIFT_BUILD_ARGS

BIN_DIR="$SCRIPT_DIR/.build/$PRODUCT_CONFIG"
if [ ! -d "$BIN_DIR" ]; then
    # shellcheck disable=SC2086
    BIN_DIR="$(swift build $SWIFT_BUILD_ARGS --show-bin-path)"
fi
EXECUTABLE="$BIN_DIR/ListeningHistory"
RESOURCE_BUNDLE="$BIN_DIR/ListeningHistory_ListeningHistory.bundle"
APP_BUNDLE="$SCRIPT_DIR/.build/ListeningHistory.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
SHADER_SRC="$SCRIPT_DIR/Sources/ListeningHistory/Resources/ChartShaders.metal"
AIR_OUT="$SCRIPT_DIR/.build/ChartShaders.air"
METALLIB_OUT="$APP_RESOURCES/default.metallib"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"

cp "$EXECUTABLE" "$APP_MACOS/ListeningHistory"
chmod +x "$APP_MACOS/ListeningHistory"

if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$APP_RESOURCES/"
fi

# Only shaders and the app icon are bundled. No listening snapshot or other private data is copied into the app.
cp "$SHADER_SRC" "$APP_RESOURCES/ChartShaders.metal"
if [ -f "$SCRIPT_DIR/Resources/AppIcon.icns" ]; then
    cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$APP_RESOURCES/AppIcon.icns"
fi

# Precompile Metal shaders to default.metallib when the Metal Toolchain is installed.
# Otherwise keep the bundled ChartShaders.metal for runtime Metal compilation.
if xcrun --find metal >/dev/null 2>&1 && xcrun --find metallib >/dev/null 2>&1; then
    if xcrun metal -c -O2 "$SHADER_SRC" -o "$AIR_OUT" >/dev/null 2>&1 && xcrun metallib "$AIR_OUT" -o "$METALLIB_OUT" >/dev/null 2>&1; then
        echo "Precompiled Metal shaders to default.metallib."
        rm -f "$AIR_OUT"
    else
        rm -f "$AIR_OUT" "$METALLIB_OUT"
        echo "Metal offline toolchain unavailable; using bundled ChartShaders.metal runtime compilation."
    fi
else
    echo "Metal offline compiler unavailable; using bundled ChartShaders.metal runtime compilation."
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
    <string>com.meizuflux.amstats.listeninghistory</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Listening History (Recorded Time)</string>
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
    <string>Read your Music library to identify artists in your listening history.</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

# Let the app resolve repository-relative inputs, data directories, and the
# default snapshot from the repository root even though the build runs in macos/.
export AM_STATS_ROOT="$REPO_ROOT"

# Forward arguments unchanged. A bare launch resolves the data directory's
# current.json generation (or a flat listening.duckdb when current.json is
# absent); explicit snapshot paths are always literal.
echo "Launching $APP_BUNDLE"
case " ${*-} " in
    *" --verify "*|*" --import-only "*|*" --capture-dir "*) exec "$APP_MACOS/ListeningHistory" "$@" ;;
    *) exec /usr/bin/open -n -W "$APP_BUNDLE" --args "$@" ;;
esac
