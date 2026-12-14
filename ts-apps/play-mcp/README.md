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
  The page's own calls are the same tools plus `view` (diagnostics, results and the logic maps as SVG, for one version) and `processes` (the Processes block, below); neither is offered to Claude.
- **Commons** (`src/commons.mjs`): `open_from_commons` fetches one `.l4` file of `legalese/commons` and every sibling it imports, at one commit, from `raw.githubusercontent.com` (a branch name is resolved through git's own ref list, `info/refs`, which needs no API key), and adds them to a notebook one cell per file after a first cell naming the subject, encoding, commit, status and the licence of the quoted text.
  `read_commons` reads one small file. Only that one repository is reachable; `PLAY_MCP_COMMONS=off` removes both tools.
- **The skill** (`skill/l4-notebook/`) is served over MCP (`skills/list`, `skills/get`) and by `get_guide`.
- **The doors**: `bin/stdio.mjs` for Claude's desktop app as a local MCP server (with `PLAY_MCP_LOCAL_PORT` it also serves the page on 127.0.0.1: the local bridge); `bin/http.mjs`, stateless Streamable HTTP at `/mcp` plus the page at `/n/<code>`, bound to 127.0.0.1 behind a TLS proxy.
- **The ladder renderer**: a copy of five files of `ts-shared/ladder-core` and `ts-shared/ladder-svg`, each with a `PINNED.json` naming the l4-ide commit it came from; the build and the host take its directory (`--renderer`, `PLAY_MCP_RENDERER_DIR`). The page of 2026-12-04 uses the copy from unstable b5227f3e0, which includes #908.
- **Process drawings** (`src/processes.mjs`, `src/stategraph.mjs`; added 2026-12-14): the Processes block in the right-hand pane, after Logic maps, has one figure per regulative rule (`PARTY … MUST/MAY … HENCE/LEST`), the compiler's own state graph as Graphviz draws it.
  - **Two engines** (ruled 2026-12-14): checking and running stay on the main engine (`PLAY_MCP_ENGINE_DIR`, build 20261118-e4f4bf30 when this was written); the graphs come from a SECOND engine, an unstable jl4-core WASM build that exports `l4_state_graph_by_name` (`PLAY_MCP_DRAW_ENGINE_DIR`), so the Notebook still checks what `main` reads.
  - The second build must be from unstable `60f9d011` or later, which includes #1029 (a `CONSIDER` over a rule's input is followed as a choice).
  - The one tried here is the CI artifact `jl4-wasm-20261214-084edcaa` of the push run 49300439128 of `PR Checks` on unstable (`gh run download <run> --repo legalese/l4-ide --name jl4-wasm-20261214-084edcaa`: `jl4-core.wasm`, `jl4-core.mjs`, `version.txt`); the drawing engine reads its version from `version.txt` when there is no `wasm-version.txt` (the main engine reads `wasm-version.txt` alone, as before).
  - Every figure says which build drew it ("engine build 20261214-084edcaa"), because it is not the build that checks.
  - **Without `PLAY_MCP_DRAW_ENGINE_DIR` there is no Processes block, `draw` does not mention `kind`, and nothing else changes.**
  - **Server only.** The server runs the second engine in a worker of its own (`createEngine`, the same 20 s limit per call) and turns the DOT into SVG with `@viz-js/viz` (Graphviz in one JavaScript file), loaded from `PLAY_MCP_STATEGRAPH_DIR`: a copy of that package's `dist/` and `package.json` with a `PINNED.json` naming the version (3.30.0, Graphviz 16.0.0, the pin of `ts-shared/state-graph-render`, whose approach `src/stategraph.mjs` repeats: one instance, engine `dot`, drop the prologue and the white background).
  - **Graphviz has its own thread and limits.** Its layout is synchronous and grows faster than the graph (nested choices, DOT size to layout time, measured 2026-12-15 on a Mac with 10 cores: 129 KB in 0.2 s, 261 KB in 1.1 s, 531 KB in 8.4 s), and one such layout on the server's main thread stood the event loop still for its whole 3.0 s (a 37 KB graph of random edges, run in the version before this one). So it runs in a worker thread with a time limit of 10 s, stopped and restarted like the engine; and a graph whose DOT is over 128 KiB (131,072 bytes of UTF-8: bytes are counted, not characters, so a graph of non-ASCII labels counts for what it weighs) is not drawn, parsed or sent to Claude at all. Either says "too large to draw" in the figure (and in the `draw` result). At most 4 graphs are outstanding at the renderer, one being laid out and three waiting; a fifth is answered "busy" at once and the page waits and asks again (each graph arrives only after a call to the drawing engine, which has six slots, so the queue is short anyway; the limit keeps it so). The limit is 6 times the largest graph of the Part VII encodings (20,370 bytes on the unstable file, 11,737 on the main slice). Decided by Claude 2026-12-15, pending Meng's review.
  - The page that carries the engine carries neither a second engine nor Graphviz: its size went from 5,890,469 to 5,900,272 bytes (the page's own script, measured 2026-12-14), and a copy of it served in a room asks the server (`processes`). Opened from a file there is no server to ask, so there is no block: the page cannot know whether a server it is not connected to has a drawing engine.
  - **Which rules get a graph**: the ones the drawing engine offers a state-graph code lens for (command id `l4.stateGraph`, `jl4-core/src/L4/API.hs` `l4CodeLenses`), and only when the main engine's check has no errors, as the logic maps.
  - Where the unstable build offers no such lens there is nothing to list; a fallback that takes every regulative rule the check knows of was not built, because the check returns diagnostics, not rules.
  - **Cost.** One engine call per rule, and each call checks the whole notebook again. Measured 2026-12-14 on a Mac with 10 cores, the Part VII main slice (`part7-act.l4`, 56 KB, 30 rules): the list 2.1 and 2.3 s, all 30 drawings 46.6 and 50.0 s the first time (about 1.6 s a rule; SVG 569 KB in all), under 1 ms from the cache.
  - So the page asks for the list, then for each rule in turn, and stops when the notebook has moved on; the server caches per notebook version, for the eight most recently used notebooks. In the thin page in headless Chrome the first figure appeared 17 s after opening and all 30 after 64 and 69 s (two runs); the server's `view` of that notebook took 10 s of the first 17.
  - A figure is drawn from the notebook as the server holds it, so it can lag the person's typing by a second.
  - The `draw` tool takes `kind: "process"` where the server offers it: with no function, the rules that have a graph; with one, its DOT, the same graph as a structure (states and transitions with their labels) and the engine build.
  - **Known limit**: a rule that takes what follows as an input is drawn as a dead end, a state whose label begins "HENCE of", and the drawing stops there although the rule goes on. The block and the tool say so when a graph has one; the Part VII main slice's `a complaint is made` has three (29 states, 49 transitions).
  - Loud failures: a notebook with errors ("Fix the problems below…" in the block; `draw` refuses and says to call `check`), an engine call stopped after its time limit (that figure says so; not cached, the next try runs again), Graphviz refusing a DOT (that figure says so, in Graphviz's words), a renderer that will not start ("the state-graph renderer is not working on this server": the reason, which names the server's files, is in the server's log and not in the figure, and the next call asks again), a graph over the size limit or a layout that runs past its 10 s ("too large to draw"), a drawing engine with six calls outstanding ("busy": the page waits and asks again), a notebook with more rules than are drawn (the page and `draw` say how many), a drawing engine that does not export `l4_state_graph_by_name` ("no engine function").
  - Silent ones: a server without the drawing engine shows no block at all (the person cannot tell it from a notebook with no regulative rule); a build older than #1029 does not follow a `CONSIDER` over a rule's input as a choice (the title of that pull request), and the block shows only the build's version string, not whether it has the change; a build with the export but no state-graph lens would list no rules and the block would read as if there were none (not seen: the build used here has both).
  - **What one notebook and one address can ask of the drawing engine** (it is one thread that every notebook shares; decided by Claude 2026-12-15, pending Meng's review):
    - There is no call that draws every rule at once: `processes` needs `list` or one `function`, so a request costs one engine call, however big the notebook.
    - At most 60 rules of a notebook version are listed and drawn (twice the 30 of the Part VII main slice); the page says "Drawn: 60 of 75 rules" and `draw` says how many were left out.
    - At most 6 calls are outstanding at the engine, one running and five waiting, and at most 2 of them from one address (the page makes one at a time, so a second tab from the same address uses the second slot): an address that asks for a third, or a call that would be the seventh, is answered "busy" at once, and the page waits 5 s and asks again.
    - Each address may make 300 calls to the drawing engine in 10 minutes, a call every 2 s (one drawing of Part VII is 31). The count is made where the engine is called, so every route that reaches it is counted together (the page's `processes`, the page's `draw`, and `draw` over `/mcp`), and an answer from the cache is not a call. Past the limit the page's routes answer 429 with `Retry-After: 60` and the page waits 10 s; `draw` over `/mcp` answers a tool error. (The first version counted `/api/processes` and `/mcp` at the door and missed `/api/draw`: 320 calls from one address got no refusal.) The stdio door has no address and no limit.
    - **Worst case now**: a call that gets a slot waits behind at most five others, each stopped after the engine's own 20 s, so about 100 s, and about 8 s at the 1.6 s a rule costs on Part VII. One address can keep two slots busy for as long as it likes (at the rate the 300 calls in 10 minutes allows: with calls of about 8.5 s, as the review measured on a 2,000-rule notebook, two slots come to about 14 calls a minute, 141 in 10 minutes), and then four slots stay open to everyone else; before the per-address share, one address refilled all six and another notebook was answered "busy" for the three minutes the review watched. Two addresses working together leave two slots open, and three can fill the engine and keep a fourth address "busy" for as long as they go on. Not done: fair queueing between notebooks; counting an IPv6 network as one address (every address counts separately, so a client with a whole /64 can look like many); and a call already running is not stopped when its client goes away. Many people behind one proxy or NAT share one address's two slots and 300 calls. That is a spike's guard, not a service's.
  - Not done: `deploy/deploy.sh`, `deploy/setup-host.sh` and the desktop extension do not carry the second engine or the renderer, so a host they set up has no Processes block until they do.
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
# optional, either door: process drawings (see "Process drawings")
#   PLAY_MCP_DRAW_ENGINE_DIR=<dir with jl4-core.mjs, jl4-core.wasm of an unstable build, and wasm-version.txt or version.txt>   PLAY_MCP_STATEGRAPH_DIR=<copy of @viz-js/viz: dist/, package.json, PINNED.json>
node deploy/build-standalone.mjs --engine <dir> --renderer <renderer copy> --esbuild <esbuild binary> --out <file.html>
deploy/build-mcpb.sh <engine dir> <built notebook-standalone.html> <mcpb CLI> <out.mcpb>
```

Tests:

```
PLAY_MCP_TEST_TMP=<scratch dir> PLAY_MCP_ENGINE_DIR=<engine dir> [PLAY_MCP_DRAW_ENGINE_DIR=<unstable engine dir> PLAY_MCP_STATEGRAPH_DIR=<viz copy>] node --test test/notebook.test.mjs test/two-doors.test.mjs test/commons.test.mjs test/processes.test.mjs
PLAY_MCP_TEST_TMP=<scratch dir> PLAY_MCP_ENGINE_DIR=<engine dir> node test/commons-net.e2e.mjs      # the real commons, over the network
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> BASE=<server URL> node test/commons-page.e2e.mjs   # an opened encoding, as the page shows it
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> BASE=<server URL> node test/page.e2e.mjs          # or BRIDGE=1 ... (see the file)
CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> PAGE=<built html> node test/standalone.e2e.mjs     # offline, from disk
PLAY_MCP_ENGINE_DIR=.. PLAY_MCP_DRAW_ENGINE_DIR=.. PLAY_MCP_STATEGRAPH_DIR=.. [PLAY_MCP_RENDERER_DIR=.. PAGE=<built html>] CHROME=.. PLAYWRIGHT=.. node test/processes.e2e.mjs   # the Processes block, starting its own servers
PLAY_MCP_ENGINE_DIR=.. PLAY_MCP_DRAW_ENGINE_DIR=.. PLAY_MCP_STATEGRAPH_DIR=.. node test/processes-net.e2e.mjs   # Part VII from the real commons: how many rules, and what it costs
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

- **2026-12-14**: the engine policy for process drawings is two engines: checking and running stay on the main engine, and the drawings come from a second, unstable one, on the server only, labelled with its build.

Decided by Claude 2026-12-14, pending Meng's review (design choices inside that ruling):

- The server draws one rule per call (`processes` with `list`, then `function`), and the page asks for them in turn and stops when the notebook has moved on, so a big notebook's figures arrive one by one and no single call comes near the 20 s limit.
- Candidates come from the drawing engine's `l4.stateGraph` code lens; no fallback was built.
- "Clean" for drawing means the main check found no errors (warnings are allowed), for the page and for Claude's `draw`.
- Drawings are cached per notebook version, for the eight most recently used notebooks.
- A process figure is shown fitted to the panel's width, in a window 360 px high that scrolls, with Graphviz's node and edge titles removed so they are not tooltips; Enlarge and a click open it full-window without what-if clicks.
- The structure given to Claude marks a state whose label begins "HENCE of" as `dead_end`, and names a state's `kind` from the shape and fill the compiler draws it with (`L4.StateGraph.Dot`); `kind` is `state` when they say nothing.
- A server without the drawing engine shows no block, and its `draw` schema has no `kind`; a page opened from a file shows no block (corrected 2026-12-15: it first said "process graphs need the server", which sent the person to a server that may have none).
- The drawing engine's version is read from `version.txt` when there is no `wasm-version.txt`, because that is the name in a CI artifact (corrected 2026-12-15: it was first read so for the main engine too, which changed what a main engine directory with only `version.txt` reports).
- `build-standalone.mjs` matches the page's tags as Prettier writes them and stops when one is missing (a separate commit: the build had silently produced a page with no Content-Security-Policy).

## Later (directions, not built)

- "Download .l4" is a first step. Later, taking work away could become a negotiation with the person's Claude Chat and Claude Code: the sandboxed Linux environment Chat runs in may be the place to clone, fork or merge a notebook (for example into a git repository), rather than a file the person saves by hand. Nothing of this is designed or built.
