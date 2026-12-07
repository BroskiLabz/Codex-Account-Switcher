#!/bin/zsh

set -euo pipefail

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h}
DMG_NAME="Codex-Automatic-Account-Switcher-macos-arm64.dmg"

if (( $# != 0 )); then
    echo "Usage: $0" >&2
    exit 1
fi
if [[ -n "${SWIFT_BUILD_ARCH:-}" && "$SWIFT_BUILD_ARCH" != arm64 ]]; then
    echo "The DMG supports Apple Silicon only; SWIFT_BUILD_ARCH must be arm64." >&2
    exit 1
fi
export SWIFT_BUILD_ARCH=arm64
APP_DIR=$("$SCRIPT_DIR/package-local-app.sh")
if [[ "$(lipo -archs "$APP_DIR/Contents/MacOS/CodexAccountSwitcher")" != arm64 ]]; then
    echo "Expected an arm64 app executable." >&2
    exit 1
fi
APP_VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$APP_DIR/Contents/Info.plist")
if [[ ! "$APP_VERSION" =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]]; then
    echo "The app bundle has an invalid release version." >&2
    exit 1
fi
OUTPUT_DIR="$PROJECT_DIR/dist/$APP_VERSION"
if [[ -e "$OUTPUT_DIR" || -L "$OUTPUT_DIR" ]]; then
    echo "Output already exists: $OUTPUT_DIR. Move it aside before packaging again." >&2
    exit 1
fi

mkdir -p "$PROJECT_DIR/dist"
TMP_DIR=$(mktemp -d "$PROJECT_DIR/dist/.package-dmg.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT
STAGE_DIR="$TMP_DIR/stage"
ARTIFACT_DIR="$TMP_DIR/artifacts"
mkdir "$STAGE_DIR" "$ARTIFACT_DIR"
ditto "$APP_DIR" "$STAGE_DIR/${APP_DIR:t}"
ln -s /Applications "$STAGE_DIR/Applications"
codesign --verify --deep --strict "$STAGE_DIR/${APP_DIR:t}" >&2
hdiutil create -volname "Codex Automatic Account Switcher" -srcfolder "$STAGE_DIR" \
    -format UDZO "$ARTIFACT_DIR/$DMG_NAME" >&2
(cd "$ARTIFACT_DIR" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
mv "$ARTIFACT_DIR" "$OUTPUT_DIR"

echo "$OUTPUT_DIR/$DMG_NAME"
echo "$OUTPUT_DIR/$DMG_NAME.sha256"
