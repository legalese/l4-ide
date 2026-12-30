#!/bin/bash
# Build the driver natively and as WebAssembly, and put both under out/axeyum.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); cd "$here/driver"
target=${CARGO_TARGET_DIR:-$here/driver/target}
# the commit the version line names, with a mark if the checkout has been changed
AXEYUM_REV=$(git -C ../vendor/axeyum rev-parse --short=10 HEAD)
git -C ../vendor/axeyum diff --quiet HEAD || AXEYUM_REV="$AXEYUM_REV, changed"
export AXEYUM_REV
nice cargo build --release --locked -j"${JOBS:-4}" --bin l4-axeyum
nice cargo build --release --locked -j"${JOBS:-4}" --lib --target wasm32-unknown-unknown
wasm-bindgen --target web --no-typescript --out-dir "$here/out/axeyum" "$target/wasm32-unknown-unknown/release/l4_axeyum.wasm"
cp "$target/release/l4-axeyum" "$here/out/axeyum/"
ls -la "$here/out/axeyum"
