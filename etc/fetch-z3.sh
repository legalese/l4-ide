#!/usr/bin/env bash
# fetch-z3.sh TARGET DIR — put the pinned z3 (etc/z3.pin) for one target into
# a directory: the z3 executable, the z3 library beside it only if the
# executable needs it to start, and z3's licence as z3-LICENSE.txt.
#
# The download is checked against the pinned SHA-256 before it is unpacked,
# and the z3 it leaves must say the pinned version. Run it on the target
# itself, so that the check can run z3.
#
# Usage: etc/fetch-z3.sh darwin-arm64|win32-x64|linux-x64|linux-arm64 DIR
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
target=${1:?usage: fetch-z3.sh TARGET DIR}
dest=${2:?usage: fetch-z3.sh TARGET DIR}

version=$(awk '$1 == "version" { print $2 }' "$here/z3.pin")
zip=$(awk -v t="$target" '$1 == t { print $2 }' "$here/z3.pin")
sha=$(awk -v t="$target" '$1 == t { print $3 }' "$here/z3.pin")
[ -n "$zip" ] || { echo "fetch-z3: no z3 is pinned for $target" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/$zip" "https://github.com/Z3Prover/z3/releases/download/z3-$version/$zip"
if command -v sha256sum >/dev/null; then
  got=$(sha256sum "$work/$zip" | awk '{ print $1 }')
else
  got=$(shasum -a 256 "$work/$zip" | awk '{ print $1 }')
fi
[ "$got" = "$sha" ] || { echo "fetch-z3: $zip has SHA-256 $got, not the pinned $sha" >&2; exit 1; }
if command -v unzip >/dev/null; then
  unzip -q "$work/$zip" -d "$work/unpacked"
else
  7z x -y -o"$work/unpacked" "$work/$zip" >/dev/null
fi
root="$work/unpacked/${zip%.zip}"

case "$target" in
  win32-*) exe=z3.exe; lib=libz3.dll ;;
  darwin-*) exe=z3; lib=libz3.dylib ;;
  *) exe=z3; lib=libz3.so ;;
esac
mkdir -p "$dest"
cp "$root/bin/$exe" "$dest/$exe"
chmod +x "$dest/$exe"
cp "$root/LICENSE.txt" "$dest/z3-LICENSE.txt"

says_pinned() { "$dest/$exe" --version 2>/dev/null | grep -qF "Z3 version $version"; }
if ! says_pinned; then
  # an executable linked against the library: ship the two together
  cp "$root/bin/$lib" "$dest/$lib"
  says_pinned || { echo "fetch-z3: $dest/$exe does not start as z3 $version" >&2; exit 1; }
fi
echo "fetch-z3: z3 $version for $target in $dest:"
ls -l "$dest"
