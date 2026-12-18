#!/bin/bash
# Packages .build/Fledge.app into dist/Fledge-<version>.dmg with an Applications
# drop link and the Fledge brand icon as the volume / installer icon, then
# verifies the image and writes <name>.sha256. The version is read from
# scripts/version.sh (the same single source used by build_app.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/Fledge.app"
DIST="$ROOT/dist"
STAGE="$ROOT/.build/dmg-stage"
RW="$ROOT/.build/Fledge-${FLEDGE_VERSION:-rw}.rw.dmg"
ICON="$ROOT/Resources/Fledge.icns"

# shellcheck source=scripts/version.sh
. "$ROOT/scripts/version.sh"
NAME="Fledge-${FLEDGE_VERSION}.dmg"
RW="$ROOT/.build/Fledge-${FLEDGE_VERSION}.rw.dmg"
VOLNAME="Fledge"
VOL="/Volumes/$VOLNAME"
MOUNTED_DEV=""

if [ ! -d "$APP" ]; then
    echo "app not built yet; run scripts/build_app.sh first" >&2
    exit 1
fi
if [ ! -f "$ICON" ]; then
    echo "brand icon missing: $ICON" >&2
    exit 1
fi

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ "${APP_VERSION}" != "${FLEDGE_VERSION}" ] || [ "${APP_BUILD}" != "${FLEDGE_BUILD}" ]; then
    echo "built app is ${APP_VERSION:-?} (build ${APP_BUILD:-?}), expected ${FLEDGE_VERSION} (build ${FLEDGE_BUILD}) from scripts/version.sh; run scripts/build_app.sh first" >&2
    exit 1
fi

cleanup() {
    if [ -n "${MOUNTED_DEV:-}" ]; then
        hdiutil detach "$MOUNTED_DEV" >/dev/null 2>&1 || hdiutil detach "$MOUNTED_DEV" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$STAGE" "$RW"
}
trap cleanup EXIT

mkdir -p "$DIST"
rm -rf "$STAGE"
mkdir -p "$STAGE"
# Keep Spotlight from indexing staging/build copies of the app.
: > "$ROOT/.build/.metadata_never_index"
cp -R "$APP" "$STAGE/Fledge.app"
ln -s /Applications "$STAGE/Applications"
# Brand logo as the mounted volume's custom icon (also shown for the .dmg).
cp "$ICON" "$STAGE/.VolumeIcon.icns"

rm -f "$DIST/$NAME" "$DIST/$NAME.sha256" "$RW"

# Build a writable image first so the volume's custom-icon flag can be set.
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -ov -format UDRW "$RW" >/dev/null
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW")"
MOUNTED_DEV="$(printf '%s\n' "$ATTACH_OUT" | awk '/\/Volumes\// {print $1; exit}')"
if [ -z "${MOUNTED_DEV}" ] || [ ! -f "$VOL/.VolumeIcon.icns" ]; then
    echo "failed to mount writable staging image at $VOL" >&2
    exit 1
fi
/usr/bin/SetFile -a C "$VOL"
sync
hdiutil detach "$MOUNTED_DEV" >/dev/null
MOUNTED_DEV=""

hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DIST/$NAME" >/dev/null
rm -f "$RW"
hdiutil verify "$DIST/$NAME" >/dev/null && echo "==> dmg verify ok"

# Give the .dmg file itself the Fledge brand logo as its Finder icon too.
ICON_TOOL="$ROOT/.build/set_file_icon"
if [ ! -x "$ICON_TOOL" ] || [ "$ROOT/scripts/set_file_icon.swift" -nt "$ICON_TOOL" ]; then
    swiftc "$ROOT/scripts/set_file_icon.swift" -framework AppKit -o "$ICON_TOOL" >/dev/null
fi
"$ICON_TOOL" "$ICON" "$DIST/$NAME"
echo "==> packaging Fledge ${FLEDGE_VERSION} (build ${FLEDGE_BUILD}) -> dist/${NAME}"
( cd "$DIST" && shasum -a 256 "$NAME" | tee "$NAME.sha256" )
ls -lh "$DIST/$NAME"
