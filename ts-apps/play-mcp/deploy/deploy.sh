#!/bin/bash
# Copy the app, the engine and the ladder renderer to a host prepared by setup-host.sh, then restart the service.
#   usage: deploy.sh <ssh target> <ssh key> <engine dir> <renderer dir> [<built notebook-standalone.html>]
#     engine dir:   holds jl4-core.mjs, jl4-core.wasm (and optionally wasm-version.txt) of ONE build
#     renderer dir: the ladder kit's vendor/ladder (core/, svg/, LICENSE, PINNED.json)
#     standalone:   optional; the page that carries the engine, served at /n/<code> in place of the thin page.
#                   Without it, any standalone page already on the host is REMOVED, so the host serves the thin page.
# Only these three things go to the host: no notebook data, no credentials, nothing from ~/.claude.
set -euo pipefail
TARGET="$1"; KEY="$2"; ENGINE="$3"; RENDERER="$4"; STANDALONE="${5:-}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
KH="$(dirname "$KEY")/known_hosts"
SSH="ssh -i $KEY -o UserKnownHostsFile=$KH -o BatchMode=yes"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/play-mcp-deploy.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/app" "$STAGE/engine" "$STAGE/renderer"
cp -R "$HERE/bin" "$HERE/src" "$HERE/skill" "$HERE/page" "$STAGE/app/"
cp "$ENGINE/jl4-core.mjs" "$ENGINE/jl4-core.wasm" "$STAGE/engine/"; [ -f "$ENGINE/wasm-version.txt" ] && cp "$ENGINE/wasm-version.txt" "$STAGE/engine/"
cp -R "$RENDERER/core" "$RENDERER/svg" "$RENDERER/LICENSE" "$RENDERER/PINNED.json" "$STAGE/renderer/"
mkdir -p "$STAGE/page"; [ -n "$STANDALONE" ] && cp "$STANDALONE" "$STAGE/page/notebook-standalone.html"
( cd "$STAGE" && find . -type f ! -name MANIFEST.sha256 | sort | xargs shasum -a 256 > MANIFEST.sha256 )
rsync -a --delete -e "$SSH" "$STAGE/" "$TARGET:/tmp/play-mcp-stage/"
$SSH "$TARGET" 'set -e; cd /tmp/play-mcp-stage && sha256sum --quiet -c MANIFEST.sha256 && sudo rsync -a --delete --chown=root:root app/ /opt/play-mcp/app/ && sudo rsync -a --delete --chown=root:root engine/ /opt/play-mcp/engine/ && sudo rsync -a --delete --chown=root:root renderer/ /opt/play-mcp/renderer/ && sudo cp MANIFEST.sha256 /opt/play-mcp/ && if [ -f page/notebook-standalone.html ]; then sudo install -m 644 -o root -g root page/notebook-standalone.html /opt/play-mcp/notebook-standalone.html && sudo mkdir -p /etc/systemd/system/play-mcp.service.d && printf "[Service]\nEnvironment=PLAY_MCP_STANDALONE=/opt/play-mcp/notebook-standalone.html\n" | sudo tee /etc/systemd/system/play-mcp.service.d/standalone.conf >/dev/null; else sudo rm -f /opt/play-mcp/notebook-standalone.html /etc/systemd/system/play-mcp.service.d/standalone.conf; fi && sudo systemctl daemon-reload && sudo systemctl restart play-mcp && sleep 2 && systemctl is-active play-mcp && curl -fsS http://127.0.0.1:8765/healthz && echo && sudo journalctl -u play-mcp -n 4 --no-pager | cut -c1-220'
echo "deployed: $(wc -l < "$STAGE/MANIFEST.sha256") files, manifest checked on the host"
