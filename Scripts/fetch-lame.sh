#!/bin/bash
# Downloads the LAME 4.0 source tarball, verifies its SHA-256 and copies the
# library sources into Sources/CLame. Run once when bumping the LAME version;
# the vendored result is committed. config.h is hand-maintained and is never
# touched by this script.
#
# Usage: Scripts/fetch-lame.sh [path/to/lame-4.0.tar.gz]
#        (a local tarball skips the download but is still verified)

set -euo pipefail

VERSION=4.0
# Cross-checked against the MacPorts port file for lame 4.0.
SHA256=3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb
URL="https://downloads.sourceforge.net/project/lame/lame/${VERSION}/lame-${VERSION}.tar.gz"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DST="$ROOT/Sources/CLame"
LIC="$ROOT/Licenses/LAME"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

TARBALL="${1:-}"
if [ -z "$TARBALL" ]; then
    echo "Downloading LAME $VERSION..."
    curl -L --fail --silent --show-error -o "$WORK/lame.tar.gz" "$URL"
    TARBALL="$WORK/lame.tar.gz"
fi

echo "$SHA256  $TARBALL" | shasum -a 256 -c -

tar -xzf "$TARBALL" -C "$WORK"
SRC="$WORK/lame-$VERSION"

rm -rf "$DST/libmp3lame" "$DST/include" "$LIC"
mkdir -p "$DST/libmp3lame/vector" "$DST/include" "$LIC"

cp "$SRC/include/lame.h" "$DST/include/"

# The bundled mpglib decoder is not needed and would pull in mpg123.
for f in "$SRC"/libmp3lame/*.c; do
    name="$(basename "$f")"
    [ "$name" = "mpglib_interface.c" ] && continue
    cp "$f" "$DST/libmp3lame/"
done
cp "$SRC"/libmp3lame/*.h "$DST/libmp3lame/"
cp "$SRC/libmp3lame/vector/lame_intrin.h" "$DST/libmp3lame/vector/"

cp "$SRC/COPYING" "$LIC/COPYING"
cp "$SRC/LICENSE" "$LIC/LICENSE"

echo "LAME $VERSION vendored into Sources/CLame"
