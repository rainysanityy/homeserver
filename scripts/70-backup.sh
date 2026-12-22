#!/usr/bin/env bash
# Tägliches, verschlüsseltes Backup mit restic (CON.3).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

REPO="${BACKUP_REPO:?BACKUP_REPO fehlt in config.env}"
PWFILE=/root/.restic-pw

dnf -y install restic >/dev/null

if [[ "$REPO" == /* ]]; then
  parent="$(dirname "$REPO")"
  [[ -d "$parent" ]] || die "$parent existiert nicht. Backup-Platte einhängen oder BACKUP_REPO anpassen."
  if [[ "$(findmnt -n -o TARGET --target "$parent")" == "$(findmnt -n -o TARGET --target "$DATA_DIR")" ]]; then
    warn "Das Backup-Ziel liegt auf demselben Dateisystem wie die Daten. Das schützt nicht vor Plattenausfall."
    confirm "Trotzdem fortfahren?" || die "Abgebrochen."
  fi
fi

if [[ ! -s "$PWFILE" ]]; then
  ( umask 077; head -c 32 /dev/urandom | base64 > "$PWFILE" )
  warn "restic-Passwort erzeugt: $PWFILE"
  warn "Dieses Passwort zusätzlich AUSSERHALB des Servers aufbewahren (Passwortmanager)!"
fi

if ! restic -r "$REPO" --password-file "$PWFILE" cat config &>/dev/null; then
  log "Repository anlegen: $REPO"
  restic -r "$REPO" --password-file "$PWFILE" init
fi

cat > /usr/local/sbin/heimserver-backup.sh <<EOF
#!/bin/bash
# Erzeugt von heimserver-almalinux/scripts/70-backup.sh
set -euo pipefail
export RESTIC_REPOSITORY="$REPO"
export RESTIC_PASSWORD_FILE="$PWFILE"
cd /
shopt -s nullglob   # Muster ohne Treffer entfallen, statt restic scheitern zu lassen

# Immich-Datenbank sichern, falls der Container läuft
if id immich &>/dev/null; then
  uid="\$(id -u immich)"
  if runuser -u immich -- env XDG_RUNTIME_DIR=/run/user/\$uid podman container exists systemd-immich-db 2>/dev/null; then
    runuser -u immich -- env XDG_RUNTIME_DIR=/run/user/\$uid \\
      podman exec systemd-immich-db pg_dumpall --clean --if-exists -U postgres \\
      | gzip > "$IMMICH_DIR/db-dump.sql.gz.tmp"
    mv "$IMMICH_DIR/db-dump.sql.gz.tmp" "$IMMICH_DIR/db-dump.sql.gz"
  fi
fi

# Jellystat-Datenbank sichern, falls der Container läuft
if id jstat &>/dev/null; then
  uid="\$(id -u jstat)"
  if runuser -u jstat -- env XDG_RUNTIME_DIR=/run/user/\$uid podman container exists systemd-jellystat-db 2>/dev/null; then
    runuser -u jstat -- env XDG_RUNTIME_DIR=/run/user/\$uid \\
      podman exec systemd-jellystat-db pg_dumpall --clean --if-exists -U postgres \\
      | gzip > "$DATA_DIR/jellystat/db-dump.sql.gz.tmp"
    mv "$DATA_DIR/jellystat/db-dump.sql.gz.tmp" "$DATA_DIR/jellystat/db-dump.sql.gz"
  fi
fi

# Immich kann außerhalb von $DATA_DIR liegen (z. B. auf der Medien-SSD)
extra=()
[[ -d "$IMMICH_DIR/library" ]] && extra+=("$IMMICH_DIR/library")
[[ -f "$IMMICH_DIR/db-dump.sql.gz" ]] && extra+=("$IMMICH_DIR/db-dump.sql.gz")

restic backup /etc /root/oscap /root/luks-header "$SVC_HOME_BASE"/*/.config \\
  "$SVC_HOME_BASE"/*/.local/share/containers/storage/secrets "$DATA_DIR" "\${extra[@]}" \\
  --exclude "$IMMICH_DIR/postgres" \\
  --exclude "$IMMICH_DIR/model-cache" \\
  --exclude "$IMMICH_DIR/cache" \\
  --exclude "$DATA_DIR/jellystat/postgres" \\
  --exclude "$DATA_DIR/jellyfin/cache"
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
restic check
EOF
chmod 700 /usr/local/sbin/heimserver-backup.sh
mkdir -p /root/oscap /root/luks-header

cat > /etc/systemd/system/heimserver-backup.service <<'EOF'
[Unit]
Description=Heimserver-Backup mit restic

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/heimserver-backup.sh
EOF
cat > /etc/systemd/system/heimserver-backup.timer <<EOF
[Unit]
Description=Heimserver-Backup taeglich

[Timer]
OnCalendar=*-*-* ${BACKUP_TIME:-03:30}
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now heimserver-backup.timer

log "Backup eingerichtet, täglich um ${BACKUP_TIME:-03:30} Uhr."
log "Erster Lauf von Hand: sudo systemctl start heimserver-backup.service"
log "Restore üben:        sudo restic -r $REPO --password-file $PWFILE restore latest --target /tmp/restore-test --include $DATA_DIR/navidrome"
warn "Filme, Serien und Musik unter $MEDIA_DIR sind NICHT im Backup. Bei Bedarf getrennt sichern (rsync)."
log "Immich (Fotos und Datenbank-Dump aus $IMMICH_DIR) ist im Backup enthalten."
