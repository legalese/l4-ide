# jl4-wasm

WASM module for running L4 language features in the browser.

This package produces a standalone WebAssembly binary that can be loaded in any
browser or Node.js environment, enabling L4 language features without a server.

## Prerequisites

Install the GHC WASM toolchain (takes ~30 minutes):

```bash
# Note: Use -L to follow redirects
curl -L https://gitlab.haskell.org/haskell-wasm/ghc-wasm-meta/-/raw/master/bootstrap.sh | FLAVOUR=9.10 bash
```

Then source the environment before any WASM commands:

```bash
source ~/.ghc-wasm/env
```

## Building

### Using the Build Script (Recommended)

```bash
# From jl4-wasm directory
cd jl4-wasm

# Build only
./scripts/build-wasm.sh

# Build and optimize (see "Optimizing the Binary" for the sizes)
./scripts/build-wasm.sh --optimize

# Build, optimize, and run tests
./scripts/build-wasm.sh --all
```

The script handles:

1. Sourcing the GHC WASM environment
2. Building with `wasm32-wasi-cabal`
3. Generating JS FFI glue code
4. Deploying to `ts-apps/jl4-web/static/wasm/`
5. Optionally optimizing with `wasm-opt`
6. Optionally running integration tests

### Manual Build

If you prefer to run the commands manually:

```bash
# From project root
source ~/.ghc-wasm/env

# Build jl4-wasm (this also builds jl4-core as a dependency)
wasm32-wasi-cabal build jl4-wasm --project-file=cabal-wasm.project

# Generate JS FFI glue code
WASM=$(wasm32-wasi-cabal list-bin exe:jl4-wasm --project-file=cabal-wasm.project)
$(wasm32-wasi-ghc --print-libdir)/post-link.mjs -i "$WASM" -o dist-newstyle/jl4-wasm.mjs

# Copy to web app static assets
mkdir -p ts-apps/jl4-web/static/wasm
cp "$WASM" ts-apps/jl4-web/static/wasm/jl4-core.wasm
cp dist-newstyle/jl4-wasm.mjs ts-apps/jl4-web/static/wasm/jl4-core.mjs
```

The build produces:

- `jl4-wasm.wasm` (about 42 MB unoptimized, on an early build; see the table below) - The WebAssembly binary
- `jl4-wasm.mjs` (~5 KB) - JavaScript FFI glue code

### Optimizing the Binary

The raw WASM binary is large (about 42 MB on an early build) but can be significantly reduced using `wasm-opt`:

```bash
# Install binaryen (provides wasm-opt)
# macOS: brew install binaryen
# Ubuntu: sudo apt install binaryen

# Option 1: Use the build script with --optimize
./scripts/build-wasm.sh --optimize

# Option 2: Run optimization separately (after building)
./scripts/optimize-wasm.sh -Oz --test
```

| Build                                         | Level       | Size                     | Reduction | Notes                                                    |
| --------------------------------------------- | ----------- | ------------------------ | --------- | -------------------------------------------------------- |
| early build (date not recorded)               | Unoptimized | 42 MB                    | -         | Raw GHC output                                           |
| early build                                   | `-Os`       | 22 MB                    | 47%       | Size-optimized                                           |
| early build                                   | `-Oz`       | 10 MB                    | 76%       | Aggressive size optimization (recommended)               |
| `main` release `l4-ide-build-112`, 2026-11-18 | `-Oz`       | 15 MB (15,213,956 bytes) | -         | `jl4-core.wasm` asset of that release                    |
| `unstable`, CI push run of 2026-12-01         | `-Oz`       | 24 MB                    | -         | `ls -lh` in the `WASM Build & Test` log                  |
| `main`, built at `-O1` (#1189), 2026-12-22    | `-Oz`       | about 12 MB              | -         | about 2.4 MB as the brotli copy the web editor downloads |

The first three rows are the figures this page already carried (from an early build) and have not been measured again; the next two were measured on 2026-12-01, at `-O2`, which `cabal-wasm.project` then asked for.
The last row was measured on `main` after #1189 moved the build to `-O1`, and has not been measured on `unstable`.
On `main`, `-Os`, `-O2` and `-O3` of `wasm-opt` gave a file 1.7 times that size or more, that runs no faster.
`-Oz` took the early build from 42 MB to about 10 MB; the module has grown since.
With HTTP compression the release module of the 15 MB row measures 4.3 MB with `gzip -9` and 3.1 MB with `brotli -q 11`.

GHC's own level matters more. `cabal-wasm.project` builds at `-O1`: at `-O2` the parser combinators are inlined at
every use, which adds 30% to the download. Checking and evaluating take the same time at both levels; only the lexer
is faster at `-O2`, by about a tenth.

## Getting a Build from CI

If you only want to run or test a module, you do not have to install the toolchain and build one.
The `WASM Build & Test` job of the `PR Checks` workflow builds it, optimises it with `wasm-opt -Oz`, checks that it compiles as a WebAssembly module and exports the five functions listed below, and then uploads it as a workflow artifact named `jl4-wasm-<YYYYMMDD>-<sha8>`.

- **What is in it:** `jl4-core.wasm`, `jl4-core.mjs` and `version.txt` (the version string again), the same three files under the same name as the artifact of the manual release workflow `main-tag.yml`.
  That release publishes them as `jl4-core.wasm`, `jl4-core.mjs` and `wasm-version.txt`.
- **Which runs make one:** a pull request into `main` or `unstable` that changes a file the `haskell` filter of `.github/workflows/pr-checks.yml` lists (Haskell and cabal files, the L4 libraries, and that workflow file, among others); a pull request that touches none of those skips the job and makes no artifact.
  A push to `unstable` compares `unstable` with `main`, so in practice every push there builds one: the job ran on 99 of the last 100 push runs (2026-12-01).
  A push to `main` is compared with its previous commit, so a push that touches none of those files makes none.
  The merge queue's own run makes none, because the push that follows it builds the same commit; if that push run is cancelled or fails before the upload, that commit has none.
- **Where to find it:** at the bottom of the run's summary page on GitHub (Actions, then the run, then Artifacts), where the job summary also prints its name.
  From a terminal, `gh run list --repo legalese/l4-ide --workflow pr-checks.yml --branch unstable --event push` finds the latest push runs, and `gh run download <run-id> --repo legalese/l4-ide -p 'jl4-wasm-*'` downloads the artifact of one (or `--name jl4-wasm-<version>` when you know the name).
  Downloading needs a GitHub login with read access to the repository, even though the repository is public.
- **Whose build it is:** a pull request's artifact is built by the workflow file as that pull request has it, so for a pull request from a fork it can contain anything.
  Prefer the artifact of a push run (`--event push` above) to that of a pull request you do not know.
- **How long it lives:** 14 days from the run.
  After that GitHub deletes it.
  A later push builds a later commit, so it does not renew the artifact of an earlier one; the newest push run's artifact is the one to take.
- **How big it is:** about 24 MB after `wasm-opt -Oz` for `unstable` (the CI log of a push run on 2026-12-01 shows 24M); the module on the last `main` release is about 15 MB, but that one is built from `main`, not `unstable`.
- **Which commit it is:** `<sha8>` is the first eight characters of the commit CI built.
  On a pull request that is the merge commit GitHub makes of the branch into its target, not the branch tip, so it will not match `git log` on your branch.
  The date is the day the job ran, not the commit's date.

This is a build for trying a change, not a release.
The releases cut from `main` carry their own copy of the module.

## Exported Functions

The following functions are exported via GHC's JavaScript FFI:

| Function             | Signature                                                        | Description                                    |
| -------------------- | ---------------------------------------------------------------- | ---------------------------------------------- |
| `l4_check`           | `(source: string) => Promise<string>`                            | Parse and type-check, returns JSON diagnostics |
| `l4_hover`           | `(source: string, line: number, col: number) => Promise<string>` | Get hover info at position                     |
| `l4_completions`     | `(source: string, line: number, col: number) => Promise<string>` | Get completion suggestions                     |
| `l4_semantic_tokens` | `(source: string) => Promise<string>`                            | Get semantic tokens for highlighting           |
| `l4_eval`            | `(source: string) => Promise<string>`                            | Evaluate #EVAL directives                      |

All functions return JSON-encoded results as strings.

## Usage from JavaScript

GHC WASM uses a two-phase loading process:

````javascript
// 1. Load the JS FFI glue code
const jsModule = await import("./jl4-core.mjs");
const generateImports = jsModule.default;

// 2. Load and compile the WASM module
const wasmBuffer = await fetch("./jl4-core.wasm").then((r) => r.arrayBuffer());
const wasmModule = await WebAssembly.compile(wasmBuffer);

// 3. Create exports proxy (needed for FFI callbacks)
const exportsProxy = {};
const jsFFIImports = generateImports(exportsProxy);

// 4. WASI imports (minimal stubs for reactor mode)
const wasiImports = {
  clock_time_get: (_clockId, _precision, out) => {
    const view = new DataView(exportsProxy.memory.buffer);
    view.setBigUint64(out, BigInt(Date.now()) * BigInt(1_000_000), true);
    return 0;
  },
  fd_write: () => 0,
  fd_read: () => 0,
  fd_close: () => 0,
  fd_seek: () => 0,
  fd_fdstat_get: () => 0,
  fd_fdstat_set_flags: () => 0,
  fd_filestat_get: () => 0,
  fd_filestat_set_size: () => 0,
  fd_prestat_get: () => 8, // EBADF
  fd_prestat_dir_name: () => 8,
  path_create_directory: () => 63, // ENOSYS
  path_filestat_get: () => 63,
  path_open: () => 63,
  poll_oneoff: () => 0,
  proc_exit: (code) => console.warn("proc_exit:", code),
  args_sizes_get: (argc, argvBufSize) => {
    const view = new DataView(exportsProxy.memory.buffer);
    view.setUint32(argc, 0, true);
    view.setUint32(argvBufSize, 0, true);
    return 0;
  },
  args_get: () => 0,
  environ_sizes_get: (environc, environBufSize) => {
    const view = new DataView(exportsProxy.memory.buffer);
    view.setUint32(environc, 0, true);
    view.setUint32(environBufSize, 0, true);
    return 0;
  },
  environ_get: () => 0,
};

// 5. Instantiate with all imports
const instance = await WebAssembly.instantiate(wasmModule, {
  wasi_snapshot_preview1: wasiImports,
  ghc_wasm_jsffi: jsFFIImports,
});

// 6. Copy exports to proxy (required for FFI callbacks to work)
Object.assign(exportsProxy, instance.exports);

// 7. Initialize the WASI reactor (Haskell RTS)
instance.exports._initialize();

// 8. Now you can call L4 functions!
const diagnostics = await instance.exports.l4_check("DECIDE x IS 1 + 2");
console.log(JSON.parse(diagnostics)); // []

const hover = await instance.exports.l4_hover("DECIDE x IS 42", 0, 7);
console.log(JSON.parse(hover)); // { contents: { kind: "markdown", value: "```\nNUMBER\n```" }, ... }
````

## Testing

### Browser Test Page

A test page is available when running the web app:

```bash
cd ts-apps/jl4-web && npm run dev
# Open http://localhost:5173/wasm-test.html
```

### Node.js Test

```bash
source ~/.ghc-wasm/env
cd ts-apps/jl4-web/static/wasm

# Use the GHC WASM Node.js (has all required features)
~/.ghc-wasm/nodejs/bin/node -e "
const fs = require('fs');

async function main() {
  const jsModule = await import('./jl4-core.mjs');
  const generateImports = jsModule.default;

  const wasmBuffer = fs.readFileSync('./jl4-core.wasm');
  const wasmModule = await WebAssembly.compile(wasmBuffer);

  const exportsProxy = {};
  const jsFFIImports = generateImports(exportsProxy);

  // ... (WASI imports as above) ...

  const instance = await WebAssembly.instantiate(wasmModule, {
    wasi_snapshot_preview1: wasiImports,
    ghc_wasm_jsffi: jsFFIImports,
  });

  Object.assign(exportsProxy, instance.exports);
  instance.exports._initialize();

  const result = await instance.exports.l4_check('DECIDE x IS 42');
  console.log('Diagnostics:', result); // []
}

main();
"
```

## Architecture

This package is a thin wrapper that:

1. Re-exports `L4.API` from `jl4-core`
2. Provides a `Main.hs` that references the API (reactor mode has no main)
3. Configures the build for WASI reactor mode

The actual implementation is in `jl4-core/src/L4/API.hs`, which:

- Provides pure Haskell functions for all L4 features
- Exports JavaScript FFI wrappers when compiled for `wasm32` architecture
- Uses `foreign export javascript` syntax from GHC's JS FFI

## Speed

Every function takes the whole source, and most start by type-checking it with its imports. Two things keep that
cheap:

- An embedded library is parsed and type-checked once, the first time a file imports it (`L4.API.VirtualFS`).
- The exports keep the check of the last source, so asking for the diagnostics, results, lenses and hovers of one text
  checks it once (`L4.API.CheckedSource`). An export that needs the check takes it from `editorSource`.

## File Sizes

| File          | Unoptimized          | Optimized (-Oz)                                | Compressed                                        |
| ------------- | -------------------- | ---------------------------------------------- | ------------------------------------------------- |
| jl4-core.wasm | ~42 MB (early build) | 15 MB (`main` release 112), 24 MB (`unstable`) | 4.3 MB gzip -9, 3.1 MB brotli -q 11 (release 112) |
| jl4-core.mjs  | ~5 KB                | ~5 KB                                          | ~2 KB (gzip)                                      |

The CI pipeline automatically runs `wasm-opt -Oz` on all builds. For local development,
run `./scripts/optimize-wasm.sh -Oz` after building.

## Related Documentation

- [GHC WASM User Guide](https://ghc.gitlab.haskell.org/ghc/doc/users_guide/wasm.html)
- [GHC WASM Meta](https://gitlab.haskell.org/haskell-wasm/ghc-wasm-meta) - Toolchain bootstrap
- [TypeScript Bridge](../ts-apps/jl4-web/src/lib/wasm/README.md) - Browser integration
