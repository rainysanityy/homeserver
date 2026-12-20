#!/usr/bin/env bash
# Dashboard "Homepage" (rootless, nur 127.0.0.1:3000, ohne Container-Socket).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user dash

fqdn="${HOST_HOMEPAGE:-start}.$DOMAIN"

if [[ ! -f "$DATA_DIR/homepage/services.yaml" ]]; then
  write_as dash "$DATA_DIR/homepage/services.yaml" 640 <<EOF
---
- Medien:
    - Jellyfin:
        href: https://${HOST_JELLYFIN:-jellyfin}.$DOMAIN
        description: Filme und Serien
    - Navidrome:
        href: https://${HOST_NAVIDROME:-musik}.$DOMAIN
        description: Musik
    - Immich:
        href: https://${HOST_IMMICH:-fotos}.$DOMAIN
        description: Fotos und Videos
- Zuhause:
    - Home Assistant:
        href: https://${HOST_HOMEASSISTANT:-haus}.$DOMAIN
        description: Smart Home
- Verwaltung:
    - Härtung:
        href: https://${HOST_HARDENING:-haertung}.$DOMAIN
        description: Härtungsübersicht und Wartung
EOF
  log "Start-Konfiguration $DATA_DIR/homepage/services.yaml angelegt."
fi

# Erlaubte Host-Namen: Name, Server-IP und (falls vorhanden) Tailscale-IP
allowed="$fqdn,${SERVER_IP:-127.0.0.1}:3000"
if command -v tailscale &>/dev/null; then
  ts_ip="$(tailscale ip -4 2>/dev/null | head -n1 || true)"
  [[ -n "$ts_ip" ]] && allowed+=",$ts_ip:3000"
fi

write_as dash "$(quadlet_dir dash)/homepage.container" <<EOF
[Unit]
Description=Homepage Dashboard

[Container]
Image=${HOMEPAGE_IMAGE:-ghcr.io/gethomepage/homepage:latest}
AutoUpdate=registry
PublishPort=127.0.0.1:3000:3000
Volume=$DATA_DIR/homepage:/app/config:Z
Environment=HOMEPAGE_ALLOWED_HOSTS=$allowed
NoNewPrivileges=true

[Service]
Restart=always
MemoryMax=${MEM_HOMEPAGE:-512M}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

start_unit dash homepage.service
log "Dashboard: https://$fqdn"
