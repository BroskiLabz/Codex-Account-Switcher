#!/bin/zsh

set -euo pipefail

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h}
RESOURCE_BUNDLE="CodexAccountSwitcher_CodexAccountSwitcher.bundle"
APP_ICON="$PROJECT_DIR/assets/AppIcon.icns"
APP_VERSION=${RELEASE_VERSION:-0.3.0}
CODESIGN_IDENTITY=${CODESIGN_IDENTITY:--}

if [[ ! "$APP_VERSION" =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]]; then
    echo "RELEASE_VERSION must be <major>.<minor>.<patch>." >&2
    exit 1
fi

cd "$PROJECT_DIR"
BUILD_ARGUMENTS=(-c release)
if [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
    BUILD_ARGUMENTS+=(--build-system native)
fi
if [[ -n "${SWIFT_BUILD_ARCH:-}" ]]; then
    BUILD_ARGUMENTS+=(--arch "$SWIFT_BUILD_ARCH")
fi

BUILD_DIR=$(swift build "${BUILD_ARGUMENTS[@]}" --show-bin-path)
BUILD_DIR=${BUILD_DIR:A}
if [[ "$BUILD_DIR" != "$PROJECT_DIR/.build/"* ]]; then
    echo "Expected app build outputs under $PROJECT_DIR/.build." >&2
    exit 1
fi
# Recreate the resource bundle so removed resources cannot ship from a cached build.
rm -rf "$BUILD_DIR/$RESOURCE_BUNDLE"
swift build "${BUILD_ARGUMENTS[@]}" >&2
if [[ ! -f "$BUILD_DIR/CodexAccountSwitcher" || ! -d "$BUILD_DIR/$RESOURCE_BUNDLE" ]]; then
    echo "Expected app build outputs under $PROJECT_DIR/.build." >&2
    exit 1
fi
APP_DIR="$BUILD_DIR/Codex Automatic Account Switcher.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BUILD_DIR/CodexAccountSwitcher" "$MACOS_DIR/CodexAccountSwitcher"
chmod 0755 "$MACOS_DIR/CodexAccountSwitcher"
ditto "$BUILD_DIR/$RESOURCE_BUNDLE" "$RESOURCES_DIR/$RESOURCE_BUNDLE"
ditto "$APP_ICON" "$RESOURCES_DIR/AppIcon.icns"
cp "$PROJECT_DIR/LICENSE" "$RESOURCES_DIR/LICENSE.txt"
cp "$PROJECT_DIR/UPSTREAM.md" "$RESOURCES_DIR/UPSTREAM.md"

/usr/bin/plutil -create xml1 "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleDevelopmentRegion -string en "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleDisplayName -string "Codex Automatic Account Switcher" "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleExecutable -string CodexAccountSwitcher "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string com.broskilabz.codex-account-switcher "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleIconFile -string AppIcon "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleInfoDictionaryVersion -string 6.0 "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleName -string "Codex Automatic Account Switcher" "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string "$APP_VERSION" "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert CFBundleVersion -string "$APP_VERSION" "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert LSMinimumSystemVersion -string 14.0 "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert LSUIElement -bool true "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert NSHighResolutionCapable -bool true "$CONTENTS_DIR/Info.plist"
/usr/bin/plutil -insert NSHumanReadableCopyright -string "Copyright © 2026 BroskiLabz. Distributed under the MIT License; see LICENSE.txt for attribution." "$CONTENTS_DIR/Info.plist"
if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    codesign --force --deep --sign - "$APP_DIR" >&2
else
    codesign --force --deep --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$APP_DIR" >&2
fi
codesign --verify --deep --strict "$APP_DIR" >&2

echo "$APP_DIR"
