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

# Direkter Zugriff über IP und Port (für Handy-Apps ohne DNS):
#   no    = aus (Standard)
#   http  = unverschlüsselt im Heimnetz (funktioniert mit allen Apps)
#   https = verschlüsselt mit Caddys eigenem Zertifikat (Apps müssen ihm vertrauen)
DIRECT="${DIRECT_PORTS:-no}"
DIRECT_LIST=(8096 4533 3000 2283 8123)
case "$DIRECT" in
  no|http|https) ;;
  *) die "DIRECT_PORTS muss no, http oder https sein." ;;
esac
if [[ "$DIRECT" != "no" ]]; then
  : "${SERVER_IP:?SERVER_IP fehlt in config.env}"
  ip -4 -o addr show | grep -qw "$SERVER_IP" || die "SERVER_IP=$SERVER_IP ist auf diesem Server nicht konfiguriert (ip -4 addr)."
fi

direct_site() {
  # direct_site <port>: Caddy lauscht auf SERVER_IP:port und reicht an 127.0.0.1:port weiter
  local tls=""
  [[ "$DIRECT" == "https" ]] && tls=$'\ttls internal\n'
  printf '%s://%s:%s {\n\tbind %s\n%s\treverse_proxy 127.0.0.1:%s\n}\n' \
    "$DIRECT" "$SERVER_IP" "$1" "$SERVER_IP" "$tls" "$1"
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
  if [[ "$DIRECT" != "no" ]]; then
    for p in "${DIRECT_LIST[@]}"; do direct_site "$p"; done
  fi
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

# Firewall: direkte Ports nur aus dem Heimnetz (bzw. wieder schließen)
for p in "${DIRECT_LIST[@]}"; do
  rule="rule family=ipv4 source address=$LAN_CIDR port port=$p protocol=tcp accept"
  if [[ "$DIRECT" != "no" ]]; then
    firewall-cmd --permanent --zone=public --add-rich-rule="$rule" >/dev/null
  else
    firewall-cmd --permanent --zone=public --remove-rich-rule="$rule" >/dev/null 2>&1 || true
  fi
done
firewall-cmd --reload >/dev/null

start_unit proxy caddy.service

if [[ "$DIRECT" != "no" ]]; then
  log "Direkter Zugriff aus $LAN_CIDR ($DIRECT):"
  printf '    %-15s %s://%s:%s\n' \
    Jellyfin "$DIRECT" "$SERVER_IP" 8096 Navidrome "$DIRECT" "$SERVER_IP" 4533 \
    Dashboard "$DIRECT" "$SERVER_IP" 3000 Immich "$DIRECT" "$SERVER_IP" 2283 \
    "Home Assistant" "$DIRECT" "$SERVER_IP" 8123
  [[ "$DIRECT" == "http" ]] && warn "http: Passwörter gehen unverschlüsselt durchs Heimnetz (Abweichung dokumentieren)."
fi

ca="$DATA_DIR/caddy/data/caddy/pki/authorities/local/root.crt"
log "Wurzelzertifikat (nach dem ersten HTTPS-Aufruf vorhanden): $ca"
log "Auf den eigenen Geräten als vertrauenswürdig importieren."
log "Test: curl -kI https://${HOST_HOMEPAGE:-start}.$DOMAIN"
