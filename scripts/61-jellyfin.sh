#!/usr/bin/env bash
# Jellyfin (rootless, nur 127.0.0.1:8096, Medien nur lesend).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user jellyfin

hw=""
if [[ "${JELLYFIN_HWACCEL:-no}" == "yes" ]]; then
  [[ -e /dev/dri/renderD128 ]] || die "/dev/dri/renderD128 fehlt; JELLYFIN_HWACCEL=no setzen."
  usermod -aG render jellyfin
  usermod -aG video jellyfin
  hw="AddDevice=/dev/dri/renderD128"
  warn "Gruppenänderung greift erst nach Neustart der Benutzerinstanz: sudo loginctl terminate-user jellyfin"
fi

write_as jellyfin "$(quadlet_dir jellyfin)/jellyfin.container" <<EOF
[Unit]
Description=Jellyfin

[Container]
Image=${JELLYFIN_IMAGE:-docker.io/jellyfin/jellyfin:latest}
AutoUpdate=registry
PublishPort=127.0.0.1:8096:8096
UserNS=keep-id
GroupAdd=keep-groups
Volume=$DATA_DIR/jellyfin/config:/config:Z
Volume=$DATA_DIR/jellyfin/cache:/cache:Z
Volume=$MEDIA_DIR:/media:ro
NoNewPrivileges=true
DropCapability=ALL
$hw

[Service]
Restart=always
MemoryMax=${MEM_JELLYFIN:-4G}
TimeoutStartSec=900

[Install]
WantedBy=default.target
EOF

start_unit jellyfin jellyfin.service
log "Jetzt https://${HOST_JELLYFIN:-jellyfin}.$DOMAIN öffnen und das Admin-Konto anlegen."
log "Bibliotheken: /media/filme und /media/serien"
