#!/usr/bin/env bash
# Dashboard "Homarr" (rootless, nur 127.0.0.1:7575, ohne Container-Socket).
# Ersetzt das frühere Dashboard "Homepage"; dessen Container wird entfernt.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user dash

fqdn="${HOST_HOMEPAGE:-start}.$DOMAIN"
CONF="$DATA_DIR/homarr"
install -d -o dash -g dash -m 750 "$CONF"
wait_user_bus dash

# --- Altes Dashboard (Homepage) entfernen -----------------------------------
old="$(quadlet_dir dash)/homepage.container"
if [[ -f "$old" ]]; then
  log "Altes Dashboard (Homepage) entfernen ..."
  as_user dash systemctl --user stop homepage.service 2>/dev/null || true
  rm -f "$old"
  as_user dash systemctl --user daemon-reload
  [[ -d "$DATA_DIR/homepage" ]] && warn "Alte Konfiguration bleibt liegen: $DATA_DIR/homepage (bei Bedarf löschen)."
fi

# --- Schlüssel für gespeicherte Zugangsdaten --------------------------------
# Homarr verschlüsselt damit die Zugangsdaten seiner Integrationen. Der
# Schlüssel darf sich nie ändern, sonst sind diese Daten verloren.
if ! as_user dash podman secret exists homarr-key; then
  log "Verschlüsselungsschlüssel erzeugen ..."
  head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' \
    | as_user dash podman secret create homarr-key - >/dev/null
fi

write_as dash "$(quadlet_dir dash)/homarr.container" <<EOF
[Unit]
Description=Homarr Dashboard

[Container]
Image=${HOMARR_IMAGE:-ghcr.io/homarr-labs/homarr:latest}
AutoUpdate=registry
PublishPort=127.0.0.1:7575:7575
Volume=$CONF:/appdata:Z
Secret=homarr-key,type=env,target=SECRET_ENCRYPTION_KEY
Environment=TZ=$TIMEZONE
NoNewPrivileges=true

[Service]
Restart=always
RestartSec=5
MemoryMax=${MEM_HOMARR:-1G}
TimeoutStartSec=900

[Install]
WantedBy=default.target
EOF

start_unit dash homarr.service

warn "Sofort das Admin-Konto anlegen (der erste Aufruf startet die Einrichtung): https://$fqdn"
if [[ "${DIRECT_PORTS:-no}" != "no" ]]; then
  log "Direkt: ${DIRECT_PORTS}://${SERVER_IP:-<server-ip>}:7575"
fi
log "Die Kacheln legst du in Homarr selbst an. Adressen der Dienste:"
for pair in "Jellyfin:${HOST_JELLYFIN:-jellyfin}:8096" "Navidrome:${HOST_NAVIDROME:-musik}:4533" \
            "Immich:${HOST_IMMICH:-fotos}:2283" "Home Assistant:${HOST_HOMEASSISTANT:-haus}:8123" \
            "Härtung:${HOST_HARDENING:-haertung}:8850" "Jellystat:${HOST_JELLYSTAT:-statistik}:3010"; do
  IFS=: read -r name host port <<<"$pair"
  if [[ "${DIRECT_PORTS:-no}" != "no" ]]; then
    printf '    %-15s %s://%s:%s\n' "$name" "$DIRECT_PORTS" "${SERVER_IP:-<server-ip>}" "$port"
  else
    printf '    %-15s https://%s.%s\n' "$name" "$host" "$DOMAIN"
  fi
done
if [[ "${DIRECT_PORTS:-no}" != "no" ]]; then
  log "Für Integrationen (Homarr fragt die Dienste selbst ab) diese internen Adressen verwenden:"
  printf '    %-15s %s://host.containers.internal:%s\n' \
    Jellyfin "$DIRECT_PORTS" 8096 Navidrome "$DIRECT_PORTS" 4533 Immich "$DIRECT_PORTS" 2283 \
    "Home Assistant" "$DIRECT_PORTS" 8123
  log "Grund: Im Container zeigt die Server-IP auf den Container selbst, nicht auf den Server."
else
  warn "Integrationen brauchen den direkten Zugriff: DIRECT_PORTS in config.env setzen, dann scripts/60-caddy.sh."
fi
log "Der Container-Socket ist bewusst nicht eingebunden; die Docker-Integration von Homarr bleibt aus."
