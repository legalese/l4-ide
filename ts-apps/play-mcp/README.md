# L4 Notebook: a notebook of L4 that Claude and a person edit together (SPIKE)

Also called Play-MCP or MCP-Play; the code lives in `ts-apps/play-mcp/` and the MCP server and skill are named `l4-notebook`.

Status, 2026-12-14: a spike, not landed and not wired into `jl4-web`.
`deploy/deploy.sh` copies it to a host prepared by `deploy/setup-host.sh`; without its fifth argument the host serves the thin page.

## What it is

One small server, three ways in, notebooks of L4 cells.

- **The notebook** (`src/notebook.mjs`) is an ordered list of cells of L4, stitched into one file for checking.
  It has one version number; every accepted batch of edits raises it by one.
- **The version pin**: an edit names the version it was based on.
  If a cell it touches changed since then, nothing is applied and the reply carries the current notebook; edits to different cells merge.
- **The store** (`src/store.mjs`) keeps a notebook in a directory (`notebook.json`, and `notebook.l4` as a plain file) behind a lock, so several server processes may share it.
  `src/rooms.mjs` keeps many notebooks, each under a random 12-character code.
- **The tools** (`src/tools.mjs`): `get_guide`, `new_notebook` (many-notebook mode only), `read`, `edit`, `check`, `run`, `draw`, `set_selection`, `open_from_commons`, `read_commons`, and the spike-only `probe_limits`, offered only with `PLAY_MCP_PROBE_LIMITS=1` (ruled 2026-12-04).
  `check`, `run` and `draw` use the real L4 engine (`jl4-core.wasm`) in a Node worker thread that is stopped after 20 s.
- **Commons** (`src/commons.mjs`): `open_from_commons` fetches one `.l4` file of `legalese/commons` and every sibling it imports, at one commit, from `raw.githubusercontent.com` (a branch name is resolved through git's own ref list, `info/refs`, which needs no API key), and adds them to a notebook one cell per file after a first cell naming the subject, encoding, commit, status and the licence of the quoted text.
  `read_commons` reads one small file. Only that one repository is reachable; `PLAY_MCP_COMMONS=off` removes both tools.
- **The skill** (`skill/l4-notebook/`) is served over MCP (`skills/list`, `skills/get`) and by `get_guide`.
- **The doors**: `bin/stdio.mjs` for Claude's desktop app as a local MCP server (with `PLAY_MCP_LOCAL_PORT` it also serves the page on 127.0.0.1: the local bridge); `bin/http.mjs`, stateless Streamable HTTP at `/mcp` plus the page at `/n/<code>`, bound to 127.0.0.1 behind a TLS proxy.
- **The ladder renderer**: a copy of five files of `ts-shared/ladder-core` and `ts-shared/ladder-svg`, each with a `PINNED.json` naming the l4-ide commit it came from; the build and the host take its directory (`--renderer`, `PLAY_MCP_RENDERER_DIR`). The page of 2026-12-04 uses the copy from unstable b5227f3e0, which includes #908.
- **The page**: `page/notebook.html` + `notebook.js` (the thin page: the server checks and draws), or `deploy/build-standalone.mjs`, which builds ONE html file carrying the engine and the ladder renderer.
  In the page that carries them, each logic map is drawn at its own size with the current on, and clicking a box tries it unknown, true, false (a what-if in the page only: not saved, not sent to Claude; Reset clears it).
  A long box label breaks onto at most 3 lines no wider than 280 px, as the Commons pages are drawn (their `ladder/recipe.pinned.json` sets `leaf_wrap` 280 and 3; ruled 2026-12-05); the `draw` tool's SVG, drawn on the server, does not wrap.
  Clicking elsewhere on the map, or Enlarge, shows it full-window, fitted at first; the wheel, a trackpad's two-finger scroll and a pinch zoom about the pointer (10% or the fit, up to 400%), dragging moves it, and Escape, Close or a click on the backdrop closes it.
  The thin page draws static maps with no what-if, and by its code has the same full-window view (untested: the tests run the page that carries the engine).
  Tested in headless Chrome only (`test/page.e2e.mjs` steps 8 and 9); not tried in Safari or on a phone.
  That file works served from a room, behind the local bridge, or opened from disk with no network ("Copy for Claude" and "Paste from Claude", cells marked `-- %% cell <id>`).

There is no `package.json` on purpose: nothing to install, and the repo's lockfile is untouched.
It was run on Node 26.4.0 (macOS) and Node 24.23.0 (Linux); `src/render.mjs` imports TypeScript directly, which needs Node's type stripping (Node 22.6 or later with a flag, on by default in later versions).

## Running it

```
PLAY_MCP_DIR=<dir> PLAY_MCP_ENGINE_DIR=<dir with jl4-core.mjs, jl4-core.wasm> PLAY_MCP_RENDERER_DIR=<renderer copy> [PLAY_MCP_LOCAL_PORT=18790 PLAY_MCP_STANDALONE=<built html>] node bin/stdio.mjs
PLAY_MCP_ROOMS_DIR=<dir> PLAY_MCP_PUBLIC_URL=https://<host> PLAY_MCP_ENGINE_DIR=... PLAY_MCP_RENDERER_DIR=... [PLAY_MCP_STANDALONE=<built html>] node bin/http.mjs
node deploy/build-standalone.mjs --engine <dir> --renderer <renderer copy> --esbuild <esbuild binary> --out <file.html>
deploy/build-mcpb.sh <engine dir> <built notebook-standalone.html> <mcpb CLI> <out.mcpb>
```

Tests:

```
PLAY_MCP_TEST_TMP=<scratch dir> PLAY_MCP_ENGINE_DIR=<engine dir> node --test test/notebook.test.mjs test/two-doors.test.mjs test/commons.test.mjs
PLAY_MCP_TEST_TMP=<scratch dir> PLAY_MCP_ENGINE_DIR=<engine dir> node test/commons-net.e2e.mjs      # the real commons, over the network
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> BASE=<server URL> node test/commons-page.e2e.mjs   # an opened encoding, as the page shows it
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> BASE=<server URL> node test/page.e2e.mjs          # or BRIDGE=1 ... (see the file)
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> PAGE=<built html> node test/standalone.e2e.mjs     # offline, from disk
```

## Desktop extension (.mcpb)

`deploy/build-mcpb.sh` packs the local bridge, unchanged, as an MCP Bundle the Claude desktop app installs from a file: `bin/stdio.mjs` with the page on 127.0.0.1:18790, the engine, and the page that carries the engine (about 9 MB packed, 20 MB unpacked); the ladder renderer is left out, because the page draws the maps itself.
`mcpb/manifest.json` (manifest version 0.3, validated by `@anthropic-ai/mcpb` 2.1.2) asks for one setting, the notebook folder, default `${DOCUMENTS}/L4 Notebook`.
`mcpb/launch.mjs` starts the bridge: the MCPB reference code passes a folder setting's default without substituting `${DOCUMENTS}` in it (measured with its `getMcpConfigForManifest`), so the launcher expands it, and falls back to `~/Documents/L4 Notebook` for anything that is not an absolute path.
`test/mcpb-selftest.mjs` runs an unpacked bundle the way the app's code would launch it, on a chosen Node, optionally with outbound network denied by a macOS sandbox profile.
Measured 2026-12-03 on a Mac, outside the app: every tool works on Node 18.18.0, 20.19.6, 22.16.0, 24.11.1 and 26.4.0 (hence `node >=18.18.0`); with the network off only `open_from_commons` and `read_commons` fail, each with "could not reach GitHub"; the page passes the page test against the unpacked bridge.
Installed in the desktop app on 2026-12-04, on a second Mac: the unsigned file installed; the app ran it with its own Node (the process listening on 127.0.0.1:18790 was the app's "Claude Helper (Plugin)" Node service); `GET /n` gave 200; and Chat called its tools (get_guide, read, open_from_commons from GitHub, check, run), none with an error, writing `notebook.l4` to `~/Documents/L4 Notebook`.
That build was `l4-notebook-0.1.0-maps.mcpb`, from the commit "play-mcp page: logic maps are drawn at a readable size, scroll sideways, and enlarge to the window with zoom" (before the full-window view and the what-if clicks).
Not yet tried: Windows (the manifest says `darwin` only), and installing a newer file of the same version over an installed one.
On a machine that also has the `l4-notebook` entry in `claude_desktop_config.json`, both want port 18790: whichever starts second serves no page, and its `read` gives no link.

## Limits, said plainly

- The public HTTP door has no sign-in: a notebook's code is its only guard. It has per-address rate limits and size caps, it deletes a notebook 30 days after its last change, and `probe_limits` is capped there, but it is a spike, not a service.
- The page's highlighter is a regular expression; there is no hover or completion. Joining `jl4-web` (Monaco and its WASM language server) to a notebook room is the step that would bring those.
- "Keep mine" in a collision keeps the person's whole cell, so a change Claude made elsewhere in that same cell is dropped; a line-level merge would do better.
- The engine-carrying page is 5.6 MB and goes over the wire nearly uncompressed (5.76 MB with Caddy's zstd: base64 of gzip does not shrink); serving the wasm as its own binary file, as play.legalese.com does, would roughly halve it.
- The engine-carrying page was measured in headless Chrome only. Safari and Firefox, and a downloaded file opened from disk on the person's own laptop, are untested.
- Loud failures: a refused edit (`isError`, with the reason and the current notebook), a lock not taken within 5 s, an unreadable `notebook.json` (never overwritten), an engine call stopped after its time limit, a port already in use (logged; the page still works through the other process).
  Silent ones: a lock left by a crashed process is broken after 10 s, so a process that held it longer could lose an edit; the stdio door answers requests in arrival order, so a slow `check` delays a `read` behind it.
- Commons: a notebook on the public host holds whatever it opened, including statute text quoted under each subject's `SOURCE-LICENSE.md` (Singapore's is a revocable permission with conditions, not an open licence); the first cell carries the licence line and any required attribution, and the notebook is deleted like any other, 30 days after its last change.
  Loud: a missing file or sibling, a file over 256 KB or an encoding over 512 KB or 40 files, an unknown branch, GitHub unreachable; nothing is added.
  On a small test machine (2026-12-03) the largest sampled encoding (10 files, 278 KB) opened in 10 s and its `check` took 6 to 9 s, against the 20 s engine limit, so an encoding near the 512 KB cap may not finish its check: the cells are still added, the result says the check did not finish, and every later `check` of that notebook would stop the same way.
  Silent: an IMPORT named like one of the engine's libraries is taken as the library, never fetched; a file counts as already in the notebook by the `-- from commons:` line at the end of its cell, so deleting that line makes the next open add the file again (and `check` then reports the duplicates).
- Tests: the cross-process "none lost" test fails without the lock (3 of 3 runs, 2026-12-02); the "exactly one winner" test did not, so it is weaker evidence for the lock than it looks.

## Rulings

- **2026-12-04**: add the 30-day notice to the reply that opens a notebook from Commons, stop offering the connection-test tool (`probe_limits`), and add a "download .l4" button.

## Later (directions, not built)

- "Download .l4" is a first step. Later, taking work away could become a negotiation with the person's Claude Chat and Claude Code: the sandboxed Linux environment Chat runs in may be the place to clone, fork or merge a notebook (for example into a git repository), rather than a file the person saves by hand. Nothing of this is designed or built.
