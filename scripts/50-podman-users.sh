#!/usr/bin/env bash
# Dienst-Benutzer, Verzeichnisse und SELinux-Kontexte für rootless Podman.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

USERS=(proxy jellyfin navidrome dash immich hass hui)

if findmnt -n -o OPTIONS --target "$SVC_HOME_BASE" 2>/dev/null | grep -qw noexec; then
  die "$SVC_HOME_BASE liegt auf einem noexec-Dateisystem; Podman kann dort keine Container starten."
fi

log "Verzeichnisse und SELinux-Kontexte ..."
mkdir -p "$SVC_HOME_BASE" "$DATA_DIR" "$MEDIA_DIR"
semanage fcontext -a -e /home "$SVC_HOME_BASE" 2>/dev/null || true
semanage fcontext -a -t container_file_t "${MEDIA_DIR}(/.*)?" 2>/dev/null \
  || semanage fcontext -m -t container_file_t "${MEDIA_DIR}(/.*)?"
restorecon -R "$SVC_HOME_BASE" "$MEDIA_DIR"

getent group media >/dev/null || groupadd media

for u in "${USERS[@]}"; do
  if ! id "$u" &>/dev/null; then
    useradd -m -b "$SVC_HOME_BASE" -s /sbin/nologin "$u"
    log "Benutzer $u angelegt."
  fi
  grep -q "^$u:" /etc/subuid || die "Für $u fehlen subuid-Einträge in /etc/subuid."
  chmod 700 "$SVC_HOME_BASE/$u"
  install -d -o "$u" -g "$u" -m 700 "$SVC_HOME_BASE/$u/.config" \
    "$SVC_HOME_BASE/$u/.config/containers" "$(quadlet_dir "$u")"
  loginctl enable-linger "$u"
done
restorecon -R "$SVC_HOME_BASE"

usermod -aG media jellyfin
usermod -aG media navidrome
usermod -aG media "$ADMIN_USER"

log "Datenverzeichnisse ..."
mk() { install -d -o "$1" -g "$1" -m 750 "${@:2}"; }
mk proxy     "$DATA_DIR/caddy" "$DATA_DIR/caddy/data" "$DATA_DIR/caddy/config"
mk jellyfin  "$DATA_DIR/jellyfin" "$DATA_DIR/jellyfin/config" "$DATA_DIR/jellyfin/cache"
mk navidrome "$DATA_DIR/navidrome"
mk dash      "$DATA_DIR/homarr"
mk hass      "$DATA_DIR/homeassistant"
mk immich    "$DATA_DIR/immich" "$DATA_DIR/immich/library" "$DATA_DIR/immich/model-cache" "$DATA_DIR/immich/cache"
# PostgreSQL legt seine Daten in einem Unterordner an und muss den Einhängepunkt betreten dürfen.
# Von außen bleibt er durch $DATA_DIR/immich (750) geschützt.
install -d -o immich -g immich -m 755 "$DATA_DIR/immich/postgres"
install -d -o root -g media -m 2770 "$MEDIA_DIR" "$MEDIA_DIR/filme" "$MEDIA_DIR/serien" "$MEDIA_DIR/musik"

log "Auto-Update-Timer je Benutzer ..."
for u in "${USERS[@]}"; do
  wait_user_bus "$u"
  # Immich wird bewusst von Hand aktualisiert
  [[ "$u" == "immich" ]] && continue
  as_user "$u" systemctl --user enable --now podman-auto-update.timer
done

# Hilfsfunktion für den Admin
admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
if ! grep -q '^svc()' "$admin_home/.bashrc" 2>/dev/null; then
  cat >> "$admin_home/.bashrc" <<'EOF'

# Befehl als Dienst-Benutzer ausführen, z. B.: svc jellyfin podman ps
svc() { local u=$1; shift; ( cd / && sudo -u "$u" XDG_RUNTIME_DIR=/run/user/$(id -u "$u") "$@" ); }
EOF
  log "Hilfsfunktion svc in $admin_home/.bashrc eingetragen (neu anmelden)."
fi

log "Grundgerüst steht. Medien nach $MEDIA_DIR kopieren (Gruppe media, neu anmelden)."
