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
DIRECT_LIST=(8096 4533 7575 2283 8123 8850 3010)
OLD_PORTS=(3000)   # früheres Dashboard; Freigabe wird entfernt
case "$DIRECT" in
  no|http|https) ;;
  *) die "DIRECT_PORTS muss no, http oder https sein." ;;
esac
if [[ "$DIRECT" != "no" ]]; then
  : "${SERVER_IP:?SERVER_IP fehlt in config.env}"
  ip -4 -o addr show | grep -qw "$SERVER_IP" || die "SERVER_IP=$SERVER_IP ist auf diesem Server nicht konfiguriert (ip -4 addr)."
fi

# Ist Tailscale eingerichtet, lauscht Caddy zusätzlich auf dessen Adresse
TS_IP=""
if [[ "$DIRECT" != "no" ]] && command -v tailscale &>/dev/null; then
  TS_IP="$(tailscale ip -4 2>/dev/null | head -n1 || true)"
fi
BIND_IPS="${SERVER_IP:-}${TS_IP:+ $TS_IP}"

HA_INTERNAL_PORT=8124

direct_site() {
  # direct_site <port> [ziel]: Caddy lauscht auf SERVER_IP (und Tailscale-IP) und reicht an 127.0.0.1:ziel weiter
  local addr tls=""
  if [[ "$DIRECT" == "https" ]]; then
    addr="https://$SERVER_IP:$1${TS_IP:+, https://$TS_IP:$1}"
    tls=$'\ttls internal\n'
  else
    addr="http://:$1"
  fi
  printf '%s {\n\tbind %s\n%s\treverse_proxy 127.0.0.1:%s\n}\n' "$addr" "$BIND_IPS" "$tls" "${2:-$1}"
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
  site "${HOST_HOMEPAGE:-start}" 7575
  site "${HOST_IMMICH:-fotos}" 2283
  site "${HOST_HOMEASSISTANT:-haus}" "$HA_INTERNAL_PORT"
  site "${HOST_HARDENING:-haertung}" 8850
  site "${HOST_JELLYSTAT:-statistik}" 3010
  if [[ "$DIRECT" != "no" ]]; then
    for p in "${DIRECT_LIST[@]}"; do
      # Home Assistant lauscht intern auf einem eigenen Port; nach außen bleibt es 8123
      if [[ "$p" == 8123 ]]; then direct_site "$p" "$HA_INTERNAL_PORT"; else direct_site "$p"; fi
    done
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
RestartSec=5
MemoryMax=${MEM_CADDY:-512M}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

# Firewall: direkte Ports nur aus dem Heimnetz und, falls eingerichtet, aus dem Tailnet
has_tailnet=no
firewall-cmd --permanent --get-zones | tr ' ' '\n' | grep -qx tailnet && has_tailnet=yes
for p in "${DIRECT_LIST[@]}"; do
  rule="rule family=ipv4 source address=$LAN_CIDR port port=$p protocol=tcp accept"
  if [[ "$DIRECT" != "no" ]]; then
    firewall-cmd --permanent --zone=public --add-rich-rule="$rule" >/dev/null 2>&1
    if [[ "$has_tailnet" == "yes" && -n "$TS_IP" ]]; then
      firewall-cmd --permanent --zone=tailnet --add-port="$p/tcp" >/dev/null 2>&1
    fi
  else
    firewall-cmd --permanent --zone=public --remove-rich-rule="$rule" >/dev/null 2>&1 || true
    if [[ "$has_tailnet" == "yes" ]]; then
      firewall-cmd --permanent --zone=tailnet --remove-port="$p/tcp" >/dev/null 2>&1 || true
    fi
  fi
done
for p in "${OLD_PORTS[@]}"; do
  firewall-cmd --permanent --zone=public --remove-rich-rule="rule family=ipv4 source address=$LAN_CIDR port port=$p protocol=tcp accept" >/dev/null 2>&1 || true
  [[ "$has_tailnet" == "yes" ]] && { firewall-cmd --permanent --zone=tailnet --remove-port="$p/tcp" >/dev/null 2>&1 || true; }
done
firewall-cmd --reload >/dev/null

start_unit proxy caddy.service

if [[ "$DIRECT" != "no" ]]; then
  show_urls() {
    printf '    %-15s %s://%s:%s\n' \
      Jellyfin "$DIRECT" "$1" 8096 Navidrome "$DIRECT" "$1" 4533 \
      Dashboard "$DIRECT" "$1" 7575 Immich "$DIRECT" "$1" 2283 \
      "Home Assistant" "$DIRECT" "$1" 8123 Härtung "$DIRECT" "$1" 8850 Jellystat "$DIRECT" "$1" 3010
  }
  log "Direkter Zugriff aus $LAN_CIDR ($DIRECT):"
  show_urls "$SERVER_IP"
  if [[ -n "$TS_IP" && "$has_tailnet" == "yes" ]]; then
    log "Direkter Zugriff aus dem Tailnet:"
    show_urls "$TS_IP"
  elif [[ -n "$TS_IP" ]]; then
    warn "Tailscale läuft, aber die Firewall-Zone tailnet fehlt: sudo ./install.sh tailscale"
  else
    log "Tailscale ist nicht verbunden; für Zugriff von dort: sudo ./install.sh tailscale, sudo tailscale up, dann dieses Skript erneut."
  fi
  [[ "$DIRECT" == "http" ]] && warn "http: im Heimnetz unverschlüsselt (Abweichung dokumentieren). Im Tailnet verschlüsselt Tailscale selbst."
fi

ca="$DATA_DIR/caddy/data/caddy/pki/authorities/local/root.crt"
log "Wurzelzertifikat (nach dem ersten HTTPS-Aufruf vorhanden): $ca"
log "Auf den eigenen Geräten als vertrauenswürdig importieren."
log "Test: curl -kI https://${HOST_HOMEPAGE:-start}.$DOMAIN"
