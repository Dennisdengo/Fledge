#!/bin/bash
# Re-applies the Fledge brand icon to a packaged .dmg's Finder entry.
#
# macOS stores a file's custom Finder icon in extended attributes
# (com.apple.FinderInfo + com.apple.ResourceFork). Git checkouts, GitHub
# uploads/downloads and most HTTP transfers do not carry extended
# attributes, so a .dmg can lose its custom icon after being cloned or
# re-downloaded even though its bytes are unchanged. Running this script
# restores the icon without modifying the file's data fork or SHA-256.
#
# Usage: bash scripts/set_dmg_icon.sh [path/to/Fledge-<version>.dmg]
#        (defaults to the latest tracked installer under dist/)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICON="$ROOT/Resources/Fledge.icns"
TARGET="${1:-}"

if [ -z "$TARGET" ]; then
    # shellcheck source=scripts/version.sh
    . "$ROOT/scripts/version.sh"
    TARGET="$ROOT/dist/Fledge-${FLEDGE_VERSION}.dmg"
fi
if [ ! -f "$TARGET" ]; then
    echo "dmg not found: $TARGET" >&2
    exit 1
fi
if [ ! -f "$ICON" ]; then
    echo "brand icon missing: $ICON" >&2
    exit 1
fi

TOOL="$ROOT/.build/set_file_icon"
if [ ! -x "$TOOL" ] || [ "$ROOT/scripts/set_file_icon.swift" -nt "$TOOL" ]; then
    mkdir -p "$ROOT/.build"
    swiftc "$ROOT/scripts/set_file_icon.swift" -framework AppKit -o "$TOOL" >/dev/null
fi

BEFORE="$(shasum -a 256 "$TARGET" | awk '{print $1}')"
"$TOOL" "$ICON" "$TARGET"

# Verify the custom-icon attributes were actually written: FinderInfo must
# exist and the ResourceFork must hold the icns payload (not an empty stub).
ATTRS="$(xattr "$TARGET" 2>/dev/null || true)"
case "$ATTRS" in
    *com.apple.FinderInfo*) ;;
    *) echo "failed: com.apple.FinderInfo not set on $TARGET" >&2; exit 1 ;;
esac
RES_BYTES="$(xattr -px com.apple.ResourceFork "$TARGET" 2>/dev/null | tr -d ' \n' | wc -c | tr -d ' ')"
if [ "${RES_BYTES:-0}" -lt 1000 ]; then
    echo "failed: com.apple.ResourceFork missing or empty on $TARGET" >&2
    exit 1
fi
AFTER="$(shasum -a 256 "$TARGET" | awk '{print $1}')"
if [ "$BEFORE" != "$AFTER" ]; then
    echo "failed: file contents changed while applying icon ($BEFORE -> $AFTER)" >&2
    exit 1
fi
echo "==> icon applied: $(basename "$TARGET") (Finder icon = Fledge brand logo, SHA-256 unchanged)"
