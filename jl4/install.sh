#!/bin/sh
# Install the l4 command line and the jl4-lsp language server:
#
#   curl -fsSL https://legalese.com/l4/install.sh | sh
#
# Takes the l4, jl4-lsp and z3 that ship inside an l4-ide release's VS Code
# extension, for macOS on Apple silicon and Linux on x64 and arm64. Checks the
# download against the sha256 GitHub publishes for it, installs to
# ~/.local/lib/<release>/ and links ~/.local/bin/l4 and ~/.local/bin/jl4-lsp
# to it. l4 finds the z3 beside it through the link. In a release without a
# jl4-lsp file, l4 is the language server too, and jl4-lsp is a link to it.
#
#   L4_RELEASE  the release to install, e.g. l4-ide-build-117 (default: the latest)
#   L4_PREFIX   where to install (default: ~/.local)
#
# This is jl4/install.sh in https://github.com/legalese/l4-ide, beside the
# l4 command line's code; legalese.com copies it from there and serves it.
set -eu

REPO="legalese/l4-ide"

die() {
  echo "l4: $*" >&2
  exit 1
}

# fetch URL [FILE]: to FILE, or to stdout without one.
fetch() {
  if command -v curl >/dev/null 2>&1; then
    if [ $# -gt 1 ]; then curl -fsSL --proto '=https' --retry 3 -o "$2" "$1"; else curl -fsSL --proto '=https' "$1"; fi
  elif command -v wget >/dev/null 2>&1; then
    if [ $# -gt 1 ]; then wget -q -O "$2" "$1"; else wget -q -O - "$1"; fi
  else
    die "need curl or wget"
  fi
}

main() {
  os="$(uname -s)"; arch="$(uname -m)"
  # A shell under Rosetta reports x86_64 on an Apple silicon Mac.
  if [ "$os/$arch" = "Darwin/x86_64" ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = "1" ]; then
    arch="arm64"
  fi
  case "$os/$arch" in
    Darwin/arm64)              plat="darwin-arm64" ;;
    Linux/x86_64|Linux/amd64)  plat="linux-x64" ;;
    Linux/aarch64|Linux/arm64) plat="linux-arm64" ;;
    *)
      echo "l4: there is no l4 build for $os/$arch." >&2
      echo "On Windows, install the L4 VS Code extension and run L4: Install L4 CLI." >&2
      echo "Otherwise build it from source: https://github.com/$REPO" >&2
      exit 1 ;;
  esac

  # Which release, and its extension for this platform with GitHub's digest.
  if [ -n "${L4_RELEASE:-}" ]; then
    api="https://api.github.com/repos/$REPO/releases/tags/$L4_RELEASE"
    why="is $L4_RELEASE a release of $REPO?"
  else
    api="https://api.github.com/repos/$REPO/releases/latest"
    why="GitHub answers 60 requests an hour from one address"
  fi
  json="$(fetch "$api")" || die "could not read $api ($why)"
  flat="$(printf '%s' "$json" | tr -d ' \t\r\n')"
  tag="$(printf '%s' "$flat" | sed -n 's/.*"tag_name":"\([^"]*\)".*/\1/p')"
  [ -n "$tag" ] || die "no release found at $api"

  # One asset per line: each asset object starts with its own API url.
  sep="$(printf '\001')"
  entry="$(printf '%s' "$flat" \
    | sed "s#\"url\":\"https://api.github.com/repos/$REPO/releases/assets/#$sep#g" \
    | tr "$sep" '\n' \
    | grep "\"name\":\"l4-vscode-$plat-[0-9.]*\\.vsix\"" | head -n 1 || true)"
  [ -n "$entry" ] || die "$tag has no VS Code extension for $plat"
  url="$(printf '%s' "$entry" | sed -n 's/.*"browser_download_url":"\([^"]*\)".*/\1/p')"
  sha="$(printf '%s' "$entry" | sed -n 's/.*"digest":"sha256:\([0-9a-f]\{64\}\)".*/\1/p')"
  case "$url" in
    "https://github.com/$REPO/releases/download/"*) ;;
    *) die "unexpected download address for $tag: $url" ;;
  esac
  [ -n "$sha" ] || die "GitHub publishes no sha256 for $url, so it is not installed"
  asset="${url##*/}"

  prefix="${L4_PREFIX:-$HOME/.local}"
  libdir="$prefix/lib/$tag"
  bindir="$prefix/bin"

  if [ -x "$libdir/l4" ] && [ -x "$libdir/jl4-lsp" ]; then
    echo "l4: $tag is already installed in $libdir"
  else
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    echo "l4: downloading $asset from $tag ..."
    fetch "$url" "$tmp/$asset"

    # Check the digest before unpacking anything.
    if command -v sha256sum >/dev/null 2>&1; then
      got="$(sha256sum "$tmp/$asset" | cut -d' ' -f1)"
    elif command -v shasum >/dev/null 2>&1; then
      got="$(shasum -a 256 "$tmp/$asset" | cut -d' ' -f1)"
    else
      die "need sha256sum or shasum to check the download"
    fi
    if [ "$got" != "$sha" ]; then
      echo "l4: the download's sha256 is not the one GitHub publishes, so it was not installed." >&2
      echo "  expected $sha" >&2
      echo "  got      $got" >&2
      exit 1
    fi

    # A .vsix is a zip; the binaries are in extension/bin/<platform>/.
    inside="extension/bin/$plat"
    if command -v unzip >/dev/null 2>&1; then
      unzip -q "$tmp/$asset" "$inside/*" -d "$tmp/x"
    elif command -v python3 >/dev/null 2>&1; then
      python3 - "$tmp/$asset" "$inside" "$tmp/x" <<'PY'
import sys, zipfile
archive, inside, dest = sys.argv[1:]
with zipfile.ZipFile(archive) as z:
    for name in z.namelist():
        if name.startswith(inside + "/"):
            z.extract(name, dest)
PY
    else
      die "need unzip or python3 to unpack $asset"
    fi

    src="$tmp/x/$inside"
    for f in l4 z3; do
      [ -f "$src/$f" ] || die "$asset has no $inside/$f"
    done

    # Fill a folder beside the final one and rename it into place, so a run
    # that stops halfway does not leave something that looks installed.
    mkdir -p "$prefix/lib"
    stage="$(mktemp -d "$prefix/lib/.$tag.XXXXXX")"
    cp "$src/l4" "$src/z3" "$stage/"
    if [ -f "$src/z3-LICENSE.txt" ]; then cp "$src/z3-LICENSE.txt" "$stage/"; fi
    chmod 755 "$stage" "$stage/l4" "$stage/z3"
    if [ -f "$src/jl4-lsp" ]; then
      cp "$src/jl4-lsp" "$stage/"
      chmod 755 "$stage/jl4-lsp"
    elif "$stage/l4" --help 2>/dev/null | grep -q '^  lsp '; then
      # l4 runs the language server when it is started under this name.
      ln -s l4 "$stage/jl4-lsp"
    else
      rm -rf "$stage"
      die "$asset has no $inside/jl4-lsp"
    fi
    rm -rf "$libdir"
    mv "$stage" "$libdir"
  fi

  mkdir -p "$bindir"
  for f in l4 jl4-lsp; do
    if [ -L "$bindir/$f" ] || [ -e "$bindir/$f" ]; then
      was="$(readlink "$bindir/$f" 2>/dev/null || echo "a file")"
      [ "$was" = "$libdir/$f" ] || echo "l4: replacing $bindir/$f (was $was)"
    fi
    ln -sfn "$libdir/$f" "$bindir/$f"
  done

  echo
  echo "Installed from $tag:"
  echo "  $bindir/l4       $("$bindir/l4" --version 2>/dev/null | head -n 1 || true)"
  echo "  $bindir/jl4-lsp  (the language server)"
  case ":$PATH:" in
    *":$bindir:"*) ;;
    *)
      echo
      echo "$bindir is not on your PATH: run $bindir/l4, or add $bindir to PATH." ;;
  esac
}

# Last, so that a download cut short runs nothing.
main "$@"
