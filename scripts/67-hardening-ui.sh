#!/usr/bin/env bash
# Härtungsübersicht: Weboberfläche im Stil der Admin-Werkbank (rootless Container, Benutzer "hui").
#
# Aufbau:
#   - Ein root-Dienst auf dem Host sammelt alle 10 Minuten den Status (nur lesend)
#     und schreibt ihn in ein root-eigenes Verzeichnis.
#   - Der Container liest diese Datei und zeigt sie an. Er führt keine Befehle aus.
#   - Für vier fest vorgegebene Aktionen legt er eine leere Anforderungsdatei ab;
#     ein root-Dienst führt nur diese bekannten Aktionen aus, ohne Parameter.
#
#   sudo scripts/67-hardening-ui.sh              einrichten oder aktualisieren
#   sudo scripts/67-hardening-ui.sh --password   Kennwort neu setzen
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user hui

SRC="$REPO_DIR/hardening-ui"
BASE="$DATA_DIR/hardening-ui"
CONF=/etc/heimserver-hui.conf
fqdn="${HOST_HARDENING:-haertung}.$DOMAIN"

command -v python3 >/dev/null || dnf -y install python3 >/dev/null
[[ -f "$SRC/app/server.py" ]] || die "$SRC fehlt. Repo aktualisieren: git pull"

# --- Verzeichnisse: root schreibt, die Oberfläche liest ---------------------
log "Verzeichnisse anlegen ..."
install -d -o root -g hui  -m 750 "$BASE" "$BASE/results"
install -d -o root -g root -m 755 "$BASE/app" "$BASE/app/static"
install -d -o hui  -g hui  -m 700 "$BASE/requests"
install -o root -g root -m 644 "$SRC/app/server.py" "$BASE/app/server.py"
install -o root -g root -m 644 "$SRC"/app/static/* "$BASE/app/static/"

semanage fcontext -a -t container_file_t "${BASE}(/.*)?" 2>/dev/null \
  || semanage fcontext -m -t container_file_t "${BASE}(/.*)?"
restorecon -R "$BASE"

# --- Programme auf dem Host -------------------------------------------------
install -o root -g root -m 755 "$SRC/host/heimserver-status" /usr/local/sbin/heimserver-status
install -o root -g root -m 755 "$SRC/host/heimserver-hui-runner" /usr/local/sbin/heimserver-hui-runner

accepted=""
[[ -f "$CONF" ]] && accepted="$(sed -n 's/^ACCEPTED="\(.*\)"$/\1/p' "$CONF" | head -n1)"
cat > "$CONF" <<EOF
# Erzeugt von scripts/67-hardening-ui.sh. Nur ACCEPTED von Hand pflegen.
BASE="$BASE"
REPO_DIR="$REPO_DIR"
DATA_DIR="$DATA_DIR"
MEDIA_DIR="$MEDIA_DIR"
SVC_HOME_BASE="$SVC_HOME_BASE"
# Bewusst akzeptierte Abweichungen: Kennungen aus der Oberfläche, durch Leerzeichen getrennt.
# Beispiel: ACCEPTED="luks cockpit direct-http oscap:partition_for_usr"
ACCEPTED="$accepted"
EOF
chmod 644 "$CONF"

# --- Kennwort ---------------------------------------------------------------
if [[ ! -s "$BASE/auth.json" || "${1:-}" == "--password" ]]; then
  log "Kennwort für die Oberfläche festlegen (mindestens 12 Zeichen):"
  while true; do
    read -r -s -p "Kennwort: " pw1; echo
    read -r -s -p "Wiederholen: " pw2; echo
    [[ "$pw1" == "$pw2" ]] || { warn "Die Eingaben stimmen nicht überein."; continue; }
    [[ ${#pw1} -ge 12 ]] || { warn "Zu kurz."; continue; }
    break
  done
  tmp="$BASE/.auth.json.tmp"
  ( umask 077
    printf '%s' "$pw1" | python3 -c '
import hashlib, json, os, sys
pw = sys.stdin.buffer.read()
salt = os.urandom(16)
n = 600000
print(json.dumps({"algo": "pbkdf2_sha256", "iterations": n, "salt": salt.hex(),
                  "hash": hashlib.pbkdf2_hmac("sha256", pw, salt, n).hex()}))' > "$tmp" )
  unset pw1 pw2
  chown root:hui "$tmp"; chmod 640 "$tmp"
  mv "$tmp" "$BASE/auth.json"
  restorecon "$BASE/auth.json"
  log "Kennwort gespeichert (nur als Hash)."
fi

# --- systemd auf dem Host ---------------------------------------------------
cat > /etc/systemd/system/heimserver-status.service <<'EOF'
[Unit]
Description=Heimserver: Haertungsstatus sammeln

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/heimserver-status
Nice=10
EOF
cat > /etc/systemd/system/heimserver-status.timer <<'EOF'
[Unit]
Description=Heimserver: Haertungsstatus alle 10 Minuten

[Timer]
OnBootSec=2min
OnUnitActiveSec=10min

[Install]
WantedBy=timers.target
EOF
cat > /etc/systemd/system/heimserver-hui-actions.service <<'EOF'
[Unit]
Description=Heimserver: angeforderte Wartungsaktion ausfuehren

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/heimserver-hui-runner
EOF
cat > /etc/systemd/system/heimserver-hui-actions.path <<EOF
[Unit]
Description=Heimserver: auf Anforderungen der Haertungsuebersicht warten

[Path]
PathExistsGlob=$BASE/requests/*.req

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now heimserver-status.timer heimserver-hui-actions.path >/dev/null

log "Status zum ersten Mal sammeln (kann eine Minute dauern) ..."
/usr/local/sbin/heimserver-status || warn "Sammeln fehlgeschlagen; siehe: sudo /usr/local/sbin/heimserver-status --stdout"

# --- Container --------------------------------------------------------------
write_as hui "$(quadlet_dir hui)/hardening-ui.container" <<EOF
[Unit]
Description=Haertungsuebersicht

[Container]
Image=${HUI_IMAGE:-docker.io/library/python:3-alpine}
AutoUpdate=registry
PublishPort=127.0.0.1:8850:8850
UserNS=keep-id
Volume=$BASE:/data:ro
Volume=$BASE/requests:/data/requests
Environment=HUI_BASE=/data
Exec=python3 -u /data/app/server.py
NoNewPrivileges=true
DropCapability=ALL
ReadOnly=true

[Service]
Restart=always
RestartSec=5
MemoryMax=${MEM_HUI:-256M}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

start_unit hui hardening-ui.service

log "Härtungsübersicht: https://$fqdn"
if [[ "${DIRECT_PORTS:-no}" != "no" ]]; then
  log "Direkt: ${DIRECT_PORTS}://${SERVER_IP:-<server-ip>}:8850"
fi
log "Bewusst akzeptierte Abweichungen in $CONF bei ACCEPTED eintragen."
log "Kennwort ändern: sudo $0 --password"
