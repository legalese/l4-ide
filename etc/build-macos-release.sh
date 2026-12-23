#!/usr/bin/env bash
# Build the macOS (arm64) jl4-lsp, l4 and z3 of the next release on this Mac,
# and upload them for the "Main Branch Tag" workflow (main-tag.yml), which then
# does not wait for a Mac runner. Run this, then start the workflow on main:
#
#   etc/build-macos-release.sh
#
# It builds main as it is on GitHub, whatever is checked out here. The commit
# and the build number are compiled into the binaries, so they fit the next run
# of the workflow only, and only while main stays where it is. Any other run
# builds its own on a Mac runner.
#
# Any Mac with Apple silicon gives the same result: GHC, cabal and every
# dependency are installed into ~/.cache/l4-ide-macos-release, which can be
# deleted at any time, and nothing else installed or set up on the Mac takes
# part in the build. All it needs is the Command Line Tools and a GitHub login
# with push access: $GITHUB_TOKEN, `gh auth login`, or what git uses. The build
# and its tests are those of the workflow's build-lsp-macos-arm64 job.
set -euo pipefail

repo=legalese/l4-ide
work=$HOME/.cache/l4-ide-macos-release
ghcup_url=https://downloads.haskell.org/~ghcup/0.2.7.1/aarch64-apple-darwin-ghcup-0.2.7.1
ghcup_sha=da6d0c9aa71ddb99eacd0c6a0465dae8a68c6641c5a9361eb591ceb61331e1ac

die() { echo "build-macos-release: $*" >&2; exit 1; }

# api URL [CURL OPTION...]: call the GitHub API, the token kept out of `ps`.
api() {
  curl -fsS -H @<(printf 'Authorization: Bearer %s\n' "$token") "$@"
}

[ "$(uname -sm)" = "Darwin arm64" ] || die "this needs a Mac with Apple silicon"
[ -x /usr/bin/jq ] || die "this needs macOS 15 or newer"
clt=/Library/Developer/CommandLineTools
if [ ! -e $clt/SDKs/MacOSX.sdk ]; then
  xcode-select --install || true
  die "install the Command Line Tools (see the window that opened), then run this again"
fi

token=${GITHUB_TOKEN:-$(gh auth token 2>/dev/null || true)}
[ -n "$token" ] || token=$(printf 'protocol=https\nhost=github.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | sed -n 's/^password=//p') || true
[ -n "$token" ] || die "no GitHub login found: set GITHUB_TOKEN, or run gh auth login"
[ "$(api "https://api.github.com/repos/$repo" | jq .permissions.push)" = true ] || die "this GitHub login cannot push to $repo"

# ---- A clean environment ----

# Nothing from this Mac's own setup from here on: no Homebrew, no compiler
# flags, no other GHC, no L4 libraries in the home directory.
cd "$(dirname "$0")/.."
root=$PWD
for name in $(compgen -e); do
  case $name in TERM | TMPDIR) ;; *) export -n "${name?}" ;; esac
done
export HOME=$work PATH=$work/.ghcup/bin:/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=en_US.UTF-8
# GHC links against the Command Line Tools' SDK, so use their linker as well,
# also where Xcode is the one selected.
export DEVELOPER_DIR=$clt
# The oldest macOS the binaries run on, as for the z3 beside them (etc/z3.pin).
# Without it, that would be the macOS of this Mac.
export MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p "$work"
caffeinate -i -w $$ &

# ---- What to build ----

git fetch -q "https://github.com/$repo.git" main
sha=$(git rev-parse FETCH_HEAD)
workflow=$(git show "$sha:.github/workflows/main-tag.yml")
grep -q macos-prebuilt <<<"$workflow" || die "the workflow on main does not look for prebuilt binaries"
number=$(api "https://api.github.com/repos/$repo/actions/workflows/main-tag.yml/runs?per_page=1" | jq '.workflow_runs[0].run_number + 1')
archive=darwin-arm64-build-$number-$sha.tar.gz
echo "Building the macOS binaries of build $number, at $sha"

src=$(mktemp -d)/l4-ide
trap 'git -C "$root" worktree remove --force "$src"; rmdir "$(dirname "$src")"' EXIT
git worktree add -q --detach "$src" "$sha"
cd "$src"

# ---- Build and test, as build-lsp-macos-arm64 does ----

if ! shasum -a 256 -c <<<"$ghcup_sha  $work/ghcup" >/dev/null 2>&1; then
  curl -fsSL -o "$work/ghcup" "$ghcup_url"
  shasum -a 256 -c <<<"$ghcup_sha  $work/ghcup"
  chmod +x "$work/ghcup"
fi
"$work/ghcup" install ghc --set "$(sed -n 's/^ *GHC_VERSION: "\(.*\)"/\1/p' <<<"$workflow")"
"$work/ghcup" install cabal --set latest

identity=$(GITHUB_RUN_NUMBER=$number GITHUB_SHA=$sha GITHUB_REF_NAME=main bash etc/build-identity.sh)
# shellcheck disable=SC2086,SC2163 # one VAR=value per word
export $identity

cabal update
cabal configure --enable-tests --disable-documentation
cabal build exe:jl4-lsp exe:l4 test:l4-cli-test

bin=$src/bin/darwin-arm64
bash etc/fetch-z3.sh darwin-arm64 "$bin"
Z3_EXE=$bin/z3 Z3_CHECK_REQUIRED=1 cabal test l4-cli-test --test-show-details=streaming

for exe in jl4-lsp l4; do
  cp "$(cabal list-bin "exe:$exe")" "$bin/$exe"
  strip "$bin/$exe"
  codesign -f -s - "$bin/$exe"
  says=$("$bin/$exe" --version)
  [ "$says" = "$L4_BUILD_RELEASE (main, ${sha:0:7}, $L4_BUILD_DATE)" ] || die "$exe says it is $says"
  vtool -show-build "$bin/$exe" | grep -q "minos $MACOSX_DEPLOYMENT_TARGET\$" || die "$exe is not built for macOS $MACOSX_DEPLOYMENT_TARGET"
  if otool -L "$bin/$exe" | tail -n +2 | grep -vE '^\s(/usr/lib|/System)/'; then
    die "$exe needs the libraries above, which other Macs do not have"
  fi
done
tar -czf "$work/$archive" --no-xattrs --no-mac-metadata -C "$bin" .

# ---- Upload, in place of the builds before ----

# They are kept in a draft release: it has no Git tag, and only people and
# workflows with push access see it.
query='{ repository(owner: "'${repo%/*}'", name: "'${repo#*/}'") { release(tagName: "macos-prebuilt") { databaseId } } }'
release=$(api https://api.github.com/graphql -d "$(jq -n --arg q "$query" '{ query: $q }')" | jq '.data.repository.release.databaseId // empty')
if [ -z "$release" ]; then
  # shellcheck disable=SC2016 # the backquotes are Markdown
  release=$(api "https://api.github.com/repos/$repo/releases" -d '{
    "tag_name": "macos-prebuilt", "draft": true, "name": "Prebuilt macOS binaries (keep as a draft)",
    "body": "Uploaded by `etc/build-macos-release.sh` for the Main Branch Tag workflow. Not a release."
  }' | jq .id)
fi
assets="https://api.github.com/repos/$repo/releases/$release/assets?per_page=100"
for old in $(api "$assets" | jq '.[].id'); do
  api -X DELETE "https://api.github.com/repos/$repo/releases/assets/$old"
done
api "https://uploads.github.com/repos/$repo/releases/$release/assets?name=$archive" \
  -H 'Content-Type: application/gzip' --data-binary "@$work/$archive" | jq -r '"Uploaded \(.name), \(.size) bytes"'
rm "$work/$archive"

git -C "$root" fetch -q "https://github.com/$repo.git" main
[ "$(git -C "$root" rev-parse FETCH_HEAD)" = "$sha" ] || die "main has moved on, so a run started now will not use these binaries: run this again"
echo "Now start build $number on main: https://github.com/$repo/actions/workflows/main-tag.yml"
