#!/usr/bin/env bash
# Navidrome (rootless, nur 127.0.0.1:4533, Musik nur lesend).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user navidrome

write_as navidrome "$(quadlet_dir navidrome)/navidrome.container" <<EOF
[Unit]
Description=Navidrome

[Container]
Image=${NAVIDROME_IMAGE:-docker.io/deluan/navidrome:latest}
AutoUpdate=registry
PublishPort=127.0.0.1:4533:4533
UserNS=keep-id
GroupAdd=keep-groups
Volume=$DATA_DIR/navidrome:/data:Z
Volume=$MEDIA_DIR/musik:/music:ro
Environment=ND_LOGLEVEL=info
Environment=TZ=$TIMEZONE
NoNewPrivileges=true
DropCapability=ALL

[Service]
Restart=always
MemoryMax=${MEM_NAVIDROME:-1G}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

start_unit navidrome navidrome.service
warn "Das erste angelegte Konto ist der Administrator. Sofort einrichten:"
log "https://${HOST_NAVIDROME:-musik}.$DOMAIN"
