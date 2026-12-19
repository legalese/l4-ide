#!/bin/bash
# One-time setup of a Play-MCP spike host (a Linux with dnf, arm64 or x86_64). Run as root.
#   usage: sudo bash setup-host.sh <public hostname>      e.g. notebook.example.org
# Installs Node 24 (checksum verified) and Caddy, a service user, and two systemd units.
# The app itself is copied to /opt/play-mcp/app by deploy.sh; until then the app unit restarts every 5 s, harmlessly.
set -euo pipefail
HOST="$1"
ARCH=$(uname -m); case "$ARCH" in aarch64) NA=arm64; CA=arm64;; x86_64) NA=x64; CA=amd64;; *) echo "unknown arch $ARCH"; exit 1;; esac

dnf -y -q install tar xz rsync >/dev/null

# Node 24: the newest 24.x, its tarball checked against the release's SHASUMS256.txt.
if ! /opt/node/bin/node --version 2>/dev/null | grep -q '^v24\.'; then
  cd /tmp
  curl -fsSL https://nodejs.org/dist/latest-v24.x/SHASUMS256.txt -o SHASUMS256.txt
  TB=$(awk -v a="linux-$NA.tar.xz" '$2 ~ a"$" {print $2}' SHASUMS256.txt)
  curl -fsSLO "https://nodejs.org/dist/latest-v24.x/$TB"
  grep " $TB\$" SHASUMS256.txt | sha256sum -c -
  tar -xJf "$TB" -C /opt && ln -sfn "/opt/${TB%.tar.xz}" /opt/node
  rm -f "$TB" SHASUMS256.txt
fi
/opt/node/bin/node --version

# Caddy: automatic HTTPS (Let's Encrypt) for the host name.
if ! command -v caddy >/dev/null; then
  curl -fsSL -o /usr/local/bin/caddy "https://caddyserver.com/api/download?os=linux&arch=$CA"
  chmod 755 /usr/local/bin/caddy
fi
/usr/local/bin/caddy version

id playmcp >/dev/null 2>&1 || useradd --system --home-dir /var/lib/play-mcp --shell /sbin/nologin playmcp
id caddy >/dev/null 2>&1 || useradd --system --home-dir /var/lib/caddy --shell /sbin/nologin caddy
mkdir -p /opt/play-mcp/app /var/lib/play-mcp/rooms /var/lib/caddy /etc/caddy
chown -R playmcp:playmcp /var/lib/play-mcp; chown -R caddy:caddy /var/lib/caddy

cat > /etc/caddy/Caddyfile <<EOF
$HOST {
	encode zstd gzip
	request_body {
		max_size 4MB
	}
	reverse_proxy 127.0.0.1:8765
	log {
		output file /var/lib/caddy/access.log {
			roll_size 10MiB
			roll_keep 3
		}
	}
}
EOF

cat > /etc/systemd/system/caddy.service <<'EOF'
[Unit]
Description=Caddy (TLS front for play-mcp)
After=network-online.target
Wants=network-online.target
[Service]
User=caddy
Group=caddy
Environment=XDG_DATA_HOME=/var/lib/caddy XDG_CONFIG_HOME=/var/lib/caddy
ExecStart=/usr/local/bin/caddy run --config /etc/caddy/Caddyfile --adapter caddyfile
ExecReload=/usr/local/bin/caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
AmbientCapabilities=CAP_NET_BIND_SERVICE
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/play-mcp.service <<EOF
[Unit]
Description=Play-MCP spike: L4 notebook server (MCP at /mcp, page at /n/<code>)
After=network-online.target
[Service]
User=playmcp
Group=playmcp
WorkingDirectory=/opt/play-mcp/app
Environment=PLAY_MCP_ROOMS_DIR=/var/lib/play-mcp/rooms
Environment=PLAY_MCP_ENGINE_DIR=/opt/play-mcp/engine
Environment=PLAY_MCP_RENDERER_DIR=/opt/play-mcp/renderer
Environment=PLAY_MCP_PUBLIC_URL=https://$HOST
Environment=PLAY_MCP_PORT=8765
ExecStart=/opt/node/bin/node /opt/play-mcp/app/bin/http.mjs
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/play-mcp
ProtectHome=true
PrivateTmp=true
MemoryMax=1500M
[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now caddy play-mcp
systemctl --no-pager --lines=3 status caddy | head -5
echo "setup done for $HOST"
