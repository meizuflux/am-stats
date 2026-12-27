#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MACOS_DIR="$REPO_ROOT/macos"
VENDOR_DIR="$MACOS_DIR/Vendor/DuckDBLocal"
ARTIFACT="$VENDOR_DIR/Cduckdb.xcframework"
CHECKOUT="${DUCKDB_SWIFT_CHECKOUT:-$MACOS_DIR/.build/checkouts/duckdb-swift}"

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if [[ ! -d "$CHECKOUT/Sources/Cduckdb" ]]; then
    echo "==> Resolving duckdb-swift checkout..."
    env AMSTATS_DUCKDB_FROM_SOURCE=1 swift package --package-path "$MACOS_DIR" resolve
fi

if [[ ! -d "$CHECKOUT/Sources/Cduckdb" ]]; then
    echo "Error: duckdb-swift checkout not found at $CHECKOUT" >&2
    echo "Set DUCKDB_SWIFT_CHECKOUT to a duckdb-swift 1.1.3 checkout." >&2
    exit 1
fi

echo "==> Building Cduckdb (release, from source checkout)..."
env AMSTATS_DUCKDB_FROM_SOURCE=1 swift build \
    -c release \
    --package-path "$MACOS_DIR" \
    --target Cduckdb \
    --disable-index-store

OBJ_DIR="$MACOS_DIR/.build/out/Intermediates.noindex/DuckDB.build/Release/Cduckdb-t.build/Objects-normal/arm64"
if [[ ! -d "$OBJ_DIR" ]]; then
    OBJ_DIR="$(find "$MACOS_DIR/.build/out/Intermediates.noindex/DuckDB.build/Release" \
        -type d -path '*Cduckdb-t.build/Objects-normal/arm64' -print -quit)"
fi
if [[ -z "$OBJ_DIR" || ! -d "$OBJ_DIR" ]]; then
    echo "Error: could not locate compiled Cduckdb objects under macos/.build" >&2
    exit 1
fi

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/amstats-cduckdb.XXXXXX")"
cleanup() {
    rm -rf "$WORK_TMP"
}
trap cleanup EXIT

mkdir -p "$WORK_TMP/objects" "$WORK_TMP/Headers"
cp "$OBJ_DIR"/*.o "$WORK_TMP/objects/"
strip -S "$WORK_TMP/objects"/*.o 2>/dev/null || true

echo "==> Archiving libCduckdb.a..."
libtool -static -o "$WORK_TMP/libCduckdb.a" "$WORK_TMP/objects"/*.o

cp "$CHECKOUT/Sources/Cduckdb/include/duckdb.h" "$WORK_TMP/Headers/duckdb.h"
cat > "$WORK_TMP/Headers/module.modulemap" <<'EOF'
module CduckdbLocal {
    header "duckdb.h"
    export *
}
EOF

echo "==> Creating Cduckdb.xcframework..."
rm -rf "$ARTIFACT"
xcodebuild -create-xcframework \
    -library "$WORK_TMP/libCduckdb.a" \
    -headers "$WORK_TMP/Headers" \
    -output "$ARTIFACT" >/dev/null

echo "Wrote $ARTIFACT"
echo "Bypass to compile from source: AMSTATS_DUCKDB_FROM_SOURCE=1 swift build --package-path macos"
