#!/usr/bin/env bash
# Immich als Pod (Server, Machine Learning, Valkey, PostgreSQL), rootless.
# Hinweis: Das Immich-Projekt unterstützt offiziell nur Docker Compose.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user immich

Q="$(quadlet_dir immich)"
VERSION="${IMMICH_VERSION:-release}"
PG_IMAGE="${IMMICH_POSTGRES_IMAGE:-}"
VK_IMAGE="${IMMICH_VALKEY_IMAGE:-}"
DATA_TARGET="/data"

# Fehlende Image-Angaben aus der Compose-Datei des aktuellen Releases lesen
if [[ -z "$PG_IMAGE" || -z "$VK_IMAGE" ]]; then
  log "Lese Image-Angaben aus der docker-compose.yml des Immich-Releases ..."
  compose="$(mktemp)"
  if [[ "$VERSION" == "release" ]]; then
    url="https://github.com/immich-app/immich/releases/latest/download/docker-compose.yml"
  else
    url="https://github.com/immich-app/immich/releases/download/$VERSION/docker-compose.yml"
  fi
  curl -fsSL "$url" -o "$compose" || die "Download fehlgeschlagen: $url. Images in config.env eintragen."
  img() { grep -E "^\s*image:\s*\S*$1" "$compose" | head -n1 | sed -E 's/^\s*image:\s*//; s/\s+$//'; }
  [[ -n "$PG_IMAGE" ]] || PG_IMAGE="$(img 'immich-app/postgres')"
  [[ -n "$VK_IMAGE" ]] || VK_IMAGE="$(img 'valkey')"
  if ! grep -qE ':/data(\s|$)' "$compose"; then
    warn "Die Compose-Datei bindet die Bibliothek nicht nach /data ein."
    warn "Mount-Ziel in $Q/immich-server.container mit der Compose-Datei abgleichen."
  fi
  rm -f "$compose"
fi
[[ -n "$PG_IMAGE" ]] || die "Postgres-Image nicht ermittelbar. IMMICH_POSTGRES_IMAGE in config.env setzen."
[[ -n "$VK_IMAGE" ]] || die "Valkey-Image nicht ermittelbar. IMMICH_VALKEY_IMAGE in config.env setzen."
log "Postgres: $PG_IMAGE"
log "Valkey:   $VK_IMAGE"
log "Immich:   $VERSION"

# --- Speicherort ------------------------------------------------------------
# IMMICH_DIR (config.env) bestimmt, wo Fotos UND Datenbank liegen. Liegt der Ort
# auf der Medien-SSD, muss sie eingehängt sein; sonst würde auf die interne
# Platte unter dem Einhängepunkt geschrieben.
ON_MEDIA=no
case "$IMMICH_DIR/" in "$MEDIA_DIR"/*) ON_MEDIA=yes ;; esac
if [[ "$ON_MEDIA" == "yes" ]]; then
  mountpoint -q "$MEDIA_DIR" || die "$MEDIA_DIR ist nicht eingehängt. SSD anschließen (sudo ./install.sh media)."
  # Der Benutzer immich muss den Einhängepunkt betreten dürfen (ohne ihn auflisten zu können)
  chmod 2771 "$MEDIA_DIR"
fi

# Umzug vorhandener Daten vom alten Ort
OLD_DIR="$DATA_DIR/immich"
if [[ "$IMMICH_DIR" != "$OLD_DIR" && -d "$OLD_DIR" && ! -e "$IMMICH_DIR/postgres" && ! -e "$IMMICH_DIR/library" ]]; then
  if [[ -n "$(ls -A "$OLD_DIR/library" 2>/dev/null)" || -n "$(ls -A "$OLD_DIR/postgres" 2>/dev/null)" ]]; then
    log "Vorhandene Immich-Daten ziehen um: $OLD_DIR -> $IMMICH_DIR"
    need="$(du -sk "$OLD_DIR" | cut -f1)"
    free="$(df -Pk "$(dirname "$IMMICH_DIR")" | awk 'NR==2{print $4}')"
    [[ "$free" -gt $((need + 1048576)) ]] || die "Zu wenig Platz am Ziel für den Umzug."
    if id immich &>/dev/null && [[ -S "/run/user/$(id -u immich)/bus" ]]; then
      as_user immich systemctl --user stop immich-pod.service 2>/dev/null || true
      sleep 3
    fi
    install -d -o immich -g immich -m 750 "$IMMICH_DIR"
    for sub in library postgres; do
      [[ -d "$OLD_DIR/$sub" ]] && cp -a "$OLD_DIR/$sub" "$IMMICH_DIR/"
    done
    [[ -f "$OLD_DIR/db-dump.sql.gz" ]] && cp -a "$OLD_DIR/db-dump.sql.gz" "$IMMICH_DIR/"
    bak="$OLD_DIR.alt-$(date +%Y%m%d-%H%M%S)"
    mv "$OLD_DIR" "$bak"
    warn "Die alten Daten liegen noch unverschlüsselt unter $bak."
    warn "Erst prüfen, ob Immich mit allen Fotos läuft, dann löschen: sudo rm -rf $bak"
  fi
fi

# Verzeichnisse: PostgreSQL (ab Version 18) legt die Daten in einem Unterordner
# des Einhängepunkts an und läuft als eigener Benutzer; der muss den
# Einhängepunkt betreten dürfen. Mit 750 scheitert der Start ohne Meldung.
install -d -o immich -g immich -m 750 "$IMMICH_DIR" "$IMMICH_DIR/library" \
  "$IMMICH_DIR/model-cache" "$IMMICH_DIR/cache"
install -d -o immich -g immich -m 755 "$IMMICH_DIR/postgres"

wait_user_bus immich
if ! as_user immich podman secret exists immich-db-pw; then
  log "Datenbank-Passwort als Secret erzeugen ..."
  head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40 \
    | as_user immich podman secret create immich-db-pw - >/dev/null
fi

# Liegen die Daten auf der Medien-SSD, wartet der Pod beim Start, bis sie eingehängt ist.
wait_mount=""
if [[ "$ON_MEDIA" == "yes" ]]; then
  wait_mount="ExecStartPre=/usr/bin/bash -c 'until mountpoint -q $MEDIA_DIR; do sleep 2; done'"
fi

write_as immich "$Q/immich.pod" <<EOF
[Unit]
Description=Immich Pod

[Pod]
PodName=immich
PublishPort=127.0.0.1:2283:2283
PodmanArgs=--add-host=immich-machine-learning:127.0.0.1 --shm-size=128m

[Service]
$wait_mount
TimeoutStartSec=900

[Install]
WantedBy=default.target
EOF

write_as immich "$Q/immich-db.container" <<EOF
[Unit]
Description=Immich PostgreSQL

[Container]
Pod=immich.pod
Image=$PG_IMAGE
Volume=$IMMICH_DIR/postgres:/var/lib/postgresql/data:Z
Environment=POSTGRES_USER=postgres
Environment=POSTGRES_DB=immich
Environment=POSTGRES_INITDB_ARGS=--data-checksums
Secret=immich-db-pw,type=env,target=POSTGRES_PASSWORD
NoNewPrivileges=true

[Service]
Restart=always
TimeoutStartSec=900
EOF

write_as immich "$Q/immich-redis.container" <<EOF
[Unit]
Description=Immich Valkey

[Container]
Pod=immich.pod
Image=$VK_IMAGE
NoNewPrivileges=true

[Service]
Restart=always
TimeoutStartSec=300
EOF

if [[ "${IMMICH_ML:-yes}" == "yes" ]]; then
  write_as immich "$Q/immich-ml.container" <<EOF
[Unit]
Description=Immich Machine Learning

[Container]
Pod=immich.pod
Image=ghcr.io/immich-app/immich-machine-learning:$VERSION
Volume=$IMMICH_DIR/model-cache:/cache:Z
NoNewPrivileges=true

[Service]
Restart=always
MemoryMax=${MEM_IMMICH_ML:-6G}
TimeoutStartSec=900
EOF
else
  rm -f "$Q/immich-ml.container"
fi

write_as immich "$Q/immich-server.container" <<EOF
[Unit]
Description=Immich Server
Requires=immich-db.service immich-redis.service
After=immich-db.service immich-redis.service

[Container]
Pod=immich.pod
Image=ghcr.io/immich-app/immich-server:$VERSION
Volume=$IMMICH_DIR/library:$DATA_TARGET:Z
Volume=$IMMICH_DIR/cache:/cache:Z
Volume=/etc/localtime:/etc/localtime:ro
Environment=TZ=$TIMEZONE
Environment=DB_HOSTNAME=127.0.0.1
Environment=DB_USERNAME=postgres
Environment=DB_DATABASE_NAME=immich
Environment=REDIS_HOSTNAME=127.0.0.1
Secret=immich-db-pw,type=env,target=DB_PASSWORD
NoNewPrivileges=true

[Service]
Restart=always
MemoryMax=${MEM_IMMICH_SERVER:-4G}
TimeoutStartSec=900
EOF

start_unit immich immich-pod.service

log "Warte auf Datenbank und Server (bis zu 3 Minuten) ..."
ok=no
for _ in $(seq 1 36); do
  if curl -fsS -o /dev/null --max-time 3 http://127.0.0.1:2283/api/server/ping 2>/dev/null; then ok=yes; break; fi
  sleep 5
done
as_user immich podman ps --pod --format '{{.Names}}\t{{.Status}}' || true
if [[ "$ok" != "yes" ]]; then
  warn "Immich antwortet noch nicht auf Port 2283. Meldungen der Container:"
  journalctl --since "-4 min" --no-pager 2>/dev/null | grep -v 'Copying blob' \
    | grep -i -E 'systemd-immich|immich-(db|server)|postgres|FATAL|denied' | tail -n 25 || true
  die "Start nicht bestätigt. Die Meldungen oben zeigen meist die Ursache."
fi
log "Immich antwortet."
log "Speicherort (Fotos und Datenbank): $IMMICH_DIR"
[[ "$ON_MEDIA" == "yes" ]] && log "Das ist die verschlüsselte Medien-SSD." || warn "Das ist NICHT die Medien-SSD. Für die SSD: IMMICH_DIR=\"$MEDIA_DIR/immich\" in config.env."

warn "Sofort das Admin-Konto anlegen: https://${HOST_IMMICH:-fotos}.$DOMAIN"
log "Findet die Bilderkennung keine Verbindung: in den Einstellungen http://127.0.0.1:3003 eintragen."
log "Updates: Release-Notes lesen, IMMICH_VERSION in config.env ändern, Skript erneut ausführen."
