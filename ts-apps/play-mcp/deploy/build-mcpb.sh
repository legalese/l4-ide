#!/bin/bash
# Build the L4 Notebook desktop extension (.mcpb): the local bridge (bin/stdio.mjs) unchanged, started by mcpb/launch.mjs,
# with one engine build and the page that carries it. The ladder renderer is left out: the page draws the maps itself.
#   usage: build-mcpb.sh <engine dir> <built notebook-standalone.html> <mcpb CLI binary> <out.mcpb>
#     engine dir: holds jl4-core.mjs, jl4-core.wasm (and optionally wasm-version.txt) of ONE build
#     mcpb CLI:   node_modules/.bin/mcpb of @anthropic-ai/mcpb (built and tested with 2.1.2)
# Then check it: test/mcpb-selftest.mjs on the unpacked file (see the README).
set -euo pipefail
ENGINE="$1"; PAGE="$2"; MCPB="$3"; OUT="$4"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/l4-notebook-mcpb.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
B="$STAGE/l4-notebook"
mkdir -p "$B/app" "$B/engine"
cp -R "$HERE/bin" "$HERE/src" "$HERE/skill" "$HERE/page" "$B/app/"
cp "$ENGINE/jl4-core.mjs" "$ENGINE/jl4-core.wasm" "$B/engine/"; [ -f "$ENGINE/wasm-version.txt" ] && cp "$ENGINE/wasm-version.txt" "$B/engine/"
cp "$PAGE" "$B/notebook-standalone.html"
cp "$HERE/mcpb/manifest.json" "$HERE/mcpb/launch.mjs" "$B/"
"$MCPB" validate "$B/manifest.json"
"$MCPB" pack "$B" "$OUT"
