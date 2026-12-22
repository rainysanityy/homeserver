#!/usr/bin/env bash
# Jellystat: Statistiken zu Jellyfin (Pod mit Jellystat und PostgreSQL, rootless, Benutzer "jstat").
# Nach außen nur 127.0.0.1:3010; Zugriff über Caddy (Name oder IP:3010).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user jstat

Q="$(quadlet_dir jstat)"
DIR="$DATA_DIR/jellystat"
fqdn="${HOST_JELLYSTAT:-statistik}.$DOMAIN"
APP_IMAGE="${JELLYSTAT_IMAGE:-docker.io/cyfershepard/jellystat:latest}"
# Hauptversion von PostgreSQL festhalten: Ein Sprung (18 -> 19) braucht eine Datenmigration.
PG_IMAGE="${JELLYSTAT_POSTGRES_IMAGE:-docker.io/library/postgres:18}"

# PostgreSQL (ab 18) legt die Daten in einem Unterordner des Einhängepunkts an und läuft als
# eigener Benutzer; der muss den Einhängepunkt betreten dürfen (755). Von außen schützt $DIR (750).
install -d -o jstat -g jstat -m 750 "$DIR" "$DIR/backup"
install -d -o jstat -g jstat -m 755 "$DIR/postgres"

wait_user_bus jstat
rand() { head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "$1"; }
if ! as_user jstat podman secret exists jellystat-db-pw; then
  log "Datenbank-Kennwort als Secret erzeugen ..."
  rand 40 | as_user jstat podman secret create jellystat-db-pw - >/dev/null
fi
if ! as_user jstat podman secret exists jellystat-jwt; then
  log "Schlüssel für die Anmeldung (JWT) als Secret erzeugen ..."
  rand 64 | as_user jstat podman secret create jellystat-jwt - >/dev/null
fi

write_as jstat "$Q/jellystat.pod" <<EOF
[Unit]
Description=Jellystat Pod

[Pod]
PodName=jellystat
PublishPort=127.0.0.1:3010:3000
PodmanArgs=--shm-size=1g

[Service]
TimeoutStartSec=900

[Install]
WantedBy=default.target
EOF

write_as jstat "$Q/jellystat-db.container" <<EOF
[Unit]
Description=Jellystat PostgreSQL

[Container]
Pod=jellystat.pod
Image=$PG_IMAGE
Volume=$DIR/postgres:/var/lib/postgresql:Z
Environment=POSTGRES_USER=postgres
Secret=jellystat-db-pw,type=env,target=POSTGRES_PASSWORD
NoNewPrivileges=true

[Service]
Restart=always
RestartSec=5
TimeoutStartSec=900
EOF

write_as jstat "$Q/jellystat.container" <<EOF
[Unit]
Description=Jellystat
Requires=jellystat-db.service
After=jellystat-db.service

[Container]
Pod=jellystat.pod
Image=$APP_IMAGE
AutoUpdate=registry
Volume=$DIR/backup:/app/backend/backup-data:Z
Environment=POSTGRES_USER=postgres
Environment=POSTGRES_IP=127.0.0.1
Environment=POSTGRES_PORT=5432
Environment=TZ=$TIMEZONE
Secret=jellystat-db-pw,type=env,target=POSTGRES_PASSWORD
Secret=jellystat-jwt,type=env,target=JWT_SECRET
NoNewPrivileges=true

[Service]
Restart=always
RestartSec=5
MemoryMax=${MEM_JELLYSTAT:-1G}
TimeoutStartSec=900
EOF

start_unit jstat jellystat-pod.service

log "Warte auf Datenbank und Jellystat (bis zu 4 Minuten, der erste Start lädt die Images) ..."
ok=no
for _ in $(seq 1 48); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:3010/auth/isConfigured 2>/dev/null || true)"
  if [[ "$code" =~ ^(200|204|302)$ ]]; then ok=yes; break; fi
  sleep 5
done
as_user jstat podman ps --pod --format '{{.Names}}\t{{.Status}}' || true
if [[ "$ok" != "yes" ]]; then
  warn "Jellystat antwortet noch nicht auf Port 3010. Meldungen der Container:"
  journalctl --since "-5 min" --no-pager 2>/dev/null | grep -v 'Copying blob' \
    | grep -i -E 'jellystat|postgres|FATAL|denied' | tail -n 25 || true
  die "Start nicht bestätigt. Mehr: sudo ./install.sh diagnose jellystat"
fi
log "Jellystat antwortet."

warn "Sofort das Konto anlegen (der erste Aufruf startet die Einrichtung): https://$fqdn"
if [[ "${DIRECT_PORTS:-no}" != "no" ]]; then
  log "Direkt: ${DIRECT_PORTS}://${SERVER_IP:-<server-ip>}:3010"
  cat <<EOF

Verbindung zu Jellyfin in der Einrichtung von Jellystat:
  Adresse:      ${DIRECT_PORTS}://host.containers.internal:8096
  API-Schlüssel: in Jellyfin unter Verwaltung > API-Schlüssel anlegen
Die Server-IP funktioniert an dieser Stelle nicht: Im Container zeigt sie auf den Container selbst.
EOF
else
  warn "Jellystat erreicht Jellyfin nur über den direkten Zugriff: DIRECT_PORTS in config.env setzen,"
  warn "dann sudo scripts/60-caddy.sh. Adresse danach: http://host.containers.internal:8096"
fi
