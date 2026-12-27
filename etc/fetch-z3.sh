#!/usr/bin/env bash
# fetch-z3.sh TARGET DIR — put the pinned z3 (etc/z3.pin) for one target into
# a directory: the z3 executable, the files the pin names for it (the Visual
# C++ runtime's DLLs on Windows), the z3 library beside it only if the
# executable needs it to start, and z3's licence as z3-LICENSE.txt.
#
# Each download is checked against its pinned SHA-256 before it is used, and
# the z3 it leaves, stripped on macOS, must say the pinned version. Run it on
# the target itself, so that the check can run z3.
#
# Usage: etc/fetch-z3.sh darwin-arm64|win32-x64|linux-x64|linux-arm64 DIR
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
target=${1:?usage: fetch-z3.sh TARGET DIR}
dest=${2:?usage: fetch-z3.sh TARGET DIR}

pinned() { awk -v k="$1" -v f="$2" '$1 == k { print $f }' "$here/z3.pin"; }
version=$(pinned version 2)
url=$(pinned "$target" 2)
sha=$(pinned "$target" 3)
path=$(pinned "$target" 4)
[ -n "$url" ] && [ -n "$sha" ] && [ -n "$path" ] || { echo "fetch-z3: no z3 is pinned for $target" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# fetch URL SHA FILE: download URL to FILE, and fail unless it has SHA-256 SHA.
# A download is tried for about five minutes: the hosts (PyPI, GitHub) now and
# then answer 503 for a minute, and three quick retries gave up after about
# eight seconds. Where this curl has --retry-all-errors (7.71 and later), a
# dropped connection is retried too; a connection that does not open in 30
# seconds counts as failed. Where this curl has --no-progress-meter, its
# "Will retry" warnings are kept in the log. If it still fails, the address
# is named.
retry=(--retry 8 --retry-max-time 300 --connect-timeout 30)
quiet=(-s)
curlhelp=$(curl --help all 2>/dev/null || true)
case "$curlhelp" in *--retry-all-errors*) retry+=(--retry-all-errors) ;; esac
case "$curlhelp" in *--no-progress-meter*) quiet=(--no-progress-meter) ;; esac

fetch() {
  curl -fSL "${quiet[@]}" "${retry[@]}" -o "$3" "$1" ||
    { echo "fetch-z3: could not download $1 (curl exit $?), after retrying for about five minutes" >&2; exit 1; }
  local got
  if command -v sha256sum >/dev/null; then
    got=$(sha256sum "$3" | awk '{ print $1 }')
  else
    got=$(shasum -a 256 "$3" | awk '{ print $1 }')
  fi
  [ "$got" = "$2" ] || { echo "fetch-z3: $1 has SHA-256 $got, not the pinned $2" >&2; exit 1; }
}

# A release zip or a Python wheel: both are zip archives.
fetch "$url" "$sha" "$work/archive.zip"
if command -v unzip >/dev/null; then
  unzip -q "$work/archive.zip" -d "$work/unpacked"
else
  7z x -y -o"$work/unpacked" "$work/archive.zip" >/dev/null
fi

case "$target" in
  win32-*) lib=libz3.dll ;;
  darwin-*) lib=libz3.dylib ;;
  *) lib=libz3.so ;;
esac
exe=$(basename "$path")
mkdir -p "$dest"
cp "$work/unpacked/$path" "$dest/$exe"
chmod +x "$dest/$exe"
# the files the pin names after the path, which z3 needs beside it
for f in $(awk -v t="$target" '$1 == t { for (i = 5; i <= NF; i++) print $i }' "$here/z3.pin"); do
  cp "$work/unpacked/$(dirname "$path")/$f" "$dest/$f"
done
fetch "$(pinned licence 2)" "$(pinned licence 3)" "$dest/z3-LICENSE.txt"

says_pinned() { "$dest/$exe" --version 2>/dev/null | grep -qF "Z3 version $version"; }
if ! says_pinned; then
  # an executable linked against the library: ship the two together
  beside="$work/unpacked/$(dirname "$path")/$lib"
  [ -e "$beside" ] && cp "$beside" "$dest/$lib" && says_pinned ||
    { echo "fetch-z3: $dest/$exe does not start as z3 $version" >&2; exit 1; }
fi

# z3's macOS release comes with its symbol table, a fifth of the file.
case "$target" in
  darwin-*)
    strip "$dest/$exe"
    codesign -f -s - "$dest/$exe"
    says_pinned || { echo "fetch-z3: $dest/$exe does not start once stripped" >&2; exit 1; }
    ;;
esac
echo "fetch-z3: z3 $version for $target in $dest:"
ls -l "$dest"
