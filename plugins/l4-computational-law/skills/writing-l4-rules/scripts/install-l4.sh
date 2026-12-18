#!/usr/bin/env bash
# Install the l4 CLI and the jl4-lsp language server for this skill.
#
# Takes the l4, jl4-lsp and z3 that ship inside one l4-ide release's VS Code
# extension, checks the download against the digest written below, installs
# them to ~/.local/lib/<tag>/ and links ~/.local/bin/l4 and
# ~/.local/bin/jl4-lsp to them. Set L4_PREFIX to install somewhere else.
# l4 finds the z3 beside it through the link, for `l4 prove` and friends.
#
# The release and its digests are written here, not looked up, so that the
# download is checked against something that did not come from the same place
# at the same moment. To move to a newer release, change TAG, VERSION and the
# three digests to that release's: its page lists each file's sha256.
set -euo pipefail

TAG="l4-ide-build-117"
VERSION="1.7.117"
REPO="legalese/l4-ide"
SHA_darwin_arm64="96b36fd14c9ef817e39df137f683e7eb86ac406d58124a6a6fc3a727a3896494"
SHA_linux_x64="ba1f5b32073c9ac672e2ad7a1a3e0f1f69ab96bd1f49d0ec19232634844ed609"
SHA_linux_arm64="c0560e42acdcf94b28b7a1033ed78f40811ee249e0fc877fb9575fdd099e8bc9"

os="$(uname -s)"; arch="$(uname -m)"
# A shell under Rosetta reports x86_64 on an Apple silicon Mac.
if [ "$os/$arch" = "Darwin/x86_64" ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then
  arch="arm64"
fi
case "$os/$arch" in
  Darwin/arm64)              plat="darwin-arm64"; sha="$SHA_darwin_arm64" ;;
  Linux/x86_64|Linux/amd64)  plat="linux-x64";    sha="$SHA_linux_x64" ;;
  Linux/aarch64|Linux/arm64) plat="linux-arm64";  sha="$SHA_linux_arm64" ;;
  *)
    echo "There is no l4 build for $os/$arch in $TAG." >&2
    echo "On Windows, install the L4 VS Code extension and run L4: Install L4 CLI." >&2
    echo "Otherwise build it from source: https://github.com/$REPO" >&2
    exit 1 ;;
esac

ASSET="l4-vscode-$plat-$VERSION.vsix"
URL="https://github.com/$REPO/releases/download/$TAG/$ASSET"
PREFIX="${L4_PREFIX:-$HOME/.local}"
LIBDIR="$PREFIX/lib/$TAG"
BINDIR="$PREFIX/bin"

if [ -x "$LIBDIR/l4" ] && [ -x "$LIBDIR/jl4-lsp" ]; then
  echo "Already installed: $LIBDIR"
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT

  echo "Downloading $ASSET from $TAG ..."
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$tmp/$ASSET" "$URL"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$tmp/$ASSET" "$URL"
  else
    echo "Need curl or wget to download $URL" >&2; exit 1
  fi

  # Check the digest before unpacking anything.
  if command -v sha256sum >/dev/null 2>&1; then
    got="$(sha256sum "$tmp/$ASSET" | cut -d' ' -f1)"
  elif command -v shasum >/dev/null 2>&1; then
    got="$(shasum -a 256 "$tmp/$ASSET" | cut -d' ' -f1)"
  else
    echo "Need sha256sum or shasum to check the download; not installing it unchecked." >&2
    exit 1
  fi
  if [ "$got" != "$sha" ]; then
    echo "The download's sha256 is not the one this script expects, so it was not installed." >&2
    echo "  expected $sha" >&2
    echo "  got      $got" >&2
    exit 1
  fi

  # A .vsix is a zip; the binaries are in extension/bin/<platform>/.
  inside="extension/bin/$plat"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q "$tmp/$ASSET" "$inside/*" -d "$tmp/x"
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$tmp/$ASSET" "$inside" "$tmp/x" <<'PY'
import sys, zipfile
archive, inside, dest = sys.argv[1:]
with zipfile.ZipFile(archive) as z:
    for name in z.namelist():
        if name.startswith(inside + "/"):
            z.extract(name, dest)
PY
  else
    echo "Need unzip or python3 to unpack $ASSET." >&2; exit 1
  fi

  src="$tmp/x/$inside"
  for f in l4 jl4-lsp z3; do
    [ -f "$src/$f" ] || { echo "$ASSET has no $inside/$f." >&2; exit 1; }
  done

  # Fill a folder beside the final one and rename it into place, so a run
  # that stops halfway does not leave something that looks installed.
  mkdir -p "$PREFIX/lib"
  stage="$(mktemp -d "$PREFIX/lib/.$TAG.XXXXXX")"
  cp "$src/l4" "$src/jl4-lsp" "$src/z3" "$stage/"
  [ -f "$src/z3-LICENSE.txt" ] && cp "$src/z3-LICENSE.txt" "$stage/"
  chmod 755 "$stage" "$stage/l4" "$stage/jl4-lsp" "$stage/z3"
  rm -rf "$LIBDIR"
  mv "$stage" "$LIBDIR"
fi

mkdir -p "$BINDIR"
for f in l4 jl4-lsp; do
  if [ -L "$BINDIR/$f" ] || [ -e "$BINDIR/$f" ]; then
    was="$(readlink "$BINDIR/$f" 2>/dev/null || echo "a file")"
    [ "$was" = "$LIBDIR/$f" ] || echo "Replacing $BINDIR/$f (was $was)."
  fi
  ln -sfn "$LIBDIR/$f" "$BINDIR/$f"
done

echo
echo "Installed from $TAG:"
echo "  $BINDIR/l4       $("$BINDIR/l4" --version 2>/dev/null | head -n 1)"
echo "  $BINDIR/jl4-lsp  (the language server)"
case ":$PATH:" in
  *":$BINDIR:"*) ;;
  *)
    echo
    echo "$BINDIR is not on your PATH: run $BINDIR/l4, or add $BINDIR to PATH." ;;
esac
