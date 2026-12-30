#!/bin/bash
# Build the L4 WebAssembly module with `l4_prove`, and put it and its glue under out/l4.
# Needs the GHC WebAssembly tools (jl4-wasm/README.md says how to get them).
#   GHC_WASM_ENV  the file that puts them on the PATH (default: ~/.ghc-wasm/env)
#   L4_WASM_DIST  where to build (default: dist-newstyle at the top of the repository)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); cd "$here/../.."
source "${GHC_WASM_ENV:-$HOME/.ghc-wasm/env}"
dist=${L4_WASM_DIST:-$PWD/dist-newstyle}; out=$here/out/l4; mkdir -p "$out"
nice wasm32-wasi-cabal build -j"${JOBS:-2}" jl4-wasm --project-file=cabal-wasm.project --builddir="$dist"
# where cabal says it built, and not what a search finds: an older build with other options can lie beside it
wasm=$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1]))["install-plan"].find((p) => p["pkg-name"] === "jl4-wasm")["dist-dir"]' "$dist/cache/plan.json")/build/jl4-wasm/jl4-wasm.wasm
[ -f "$wasm" ] || { echo "no $wasm" >&2; exit 1; }
# written beside the old files and moved, so that a page being loaded never sees half of one
"$(wasm32-wasi-ghc --print-libdir)/post-link.mjs" -i "$wasm" -o "$out/new.mjs"
cp "$wasm" "$out/new.wasm"
mv "$out/new.mjs" "$out/jl4-core.mjs"; mv "$out/new.wasm" "$out/jl4-core.wasm"
ls -la "$out"
