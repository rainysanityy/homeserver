#!/usr/bin/env bash
# Reverse Proxy Caddy (rootless, Host-Netz, Ports 8080/8443).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user proxy

site() {
  # site <hostname> <port>
  cat <<EOF
$1.$DOMAIN {
	import sicher
	reverse_proxy 127.0.0.1:$2
}
EOF
}

log "Caddyfile schreiben ..."
{
  cat <<'EOF'
{
	http_port 8080
	https_port 8443
}
(sicher) {
	tls internal
	header Strict-Transport-Security "max-age=31536000"
	header X-Content-Type-Options nosniff
}
EOF
  site "${HOST_JELLYFIN:-jellyfin}" 8096
  site "${HOST_NAVIDROME:-musik}" 4533
  site "${HOST_HOMEPAGE:-start}" 3000
  site "${HOST_IMMICH:-fotos}" 2283
  site "${HOST_HOMEASSISTANT:-haus}" 8123
} | write_as proxy "$DATA_DIR/caddy/Caddyfile" 640

write_as proxy "$(quadlet_dir proxy)/caddy.container" <<EOF
[Unit]
Description=Caddy Reverse Proxy

[Container]
Image=${CADDY_IMAGE:-docker.io/library/caddy:2}
AutoUpdate=registry
Network=host
Volume=$DATA_DIR/caddy/Caddyfile:/etc/caddy/Caddyfile:ro,Z
Volume=$DATA_DIR/caddy/data:/data:Z
Volume=$DATA_DIR/caddy/config:/config:Z
DropCapability=ALL
AddCapability=NET_BIND_SERVICE

[Service]
Restart=always
MemoryMax=${MEM_CADDY:-512M}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

start_unit proxy caddy.service

ca="$DATA_DIR/caddy/data/caddy/pki/authorities/local/root.crt"
log "Wurzelzertifikat (nach dem ersten HTTPS-Aufruf vorhanden): $ca"
log "Auf den eigenen Geräten als vertrauenswürdig importieren."
log "Test: curl -kI https://${HOST_HOMEPAGE:-start}.$DOMAIN"
