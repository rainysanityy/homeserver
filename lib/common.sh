#!/usr/bin/env bash
# Gemeinsame Funktionen. Wird von allen Skripten per "source" geladen.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_DIR

log()  { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [[ $EUID -eq 0 ]] || die "Bitte mit sudo ausführen: sudo $0 $*"
}

load_config() {
  local cfg="$REPO_DIR/config.env"
  [[ -f "$cfg" ]] || die "config.env fehlt. Zuerst: cp config.env.example config.env und anpassen."
  # shellcheck disable=SC1090
  source "$cfg"
  : "${ADMIN_USER:?ADMIN_USER fehlt in config.env}"
  : "${LAN_CIDR:?LAN_CIDR fehlt in config.env}"
  : "${DOMAIN:?DOMAIN fehlt in config.env}"
  SVC_HOME_BASE="${SVC_HOME_BASE:-/srv/containers}"
  DATA_DIR="${DATA_DIR:-/srv/data}"
  IMMICH_DIR="${IMMICH_DIR:-$DATA_DIR/immich}"
  IMMICH_DIR="${IMMICH_DIR%/}"
  MEDIA_DIR="${MEDIA_DIR:-/srv/media}"
  TIMEZONE="${TIMEZONE:-Europe/Berlin}"
}

confirm() {
  # confirm "Frage" -> Rückgabe 0 nur bei Eingabe "ja"
  local answer
  read -r -p "$1 [ja/NEIN] " answer
  [[ "$answer" == "ja" ]]
}

# Befehl als Dienst-Benutzer mit dessen systemd-Sitzung ausführen
as_user() {
  local user="$1"; shift
  local uid
  uid="$(id -u "$user")"
  ( cd / && runuser -u "$user" -- env "XDG_RUNTIME_DIR=/run/user/$uid" "HOME=$(getent passwd "$user" | cut -d: -f6)" "$@" )
}

# Warten, bis die systemd-Benutzerinstanz (Linger) bereit ist
wait_user_bus() {
  local user="$1" uid _
  uid="$(id -u "$user")"
  for _ in $(seq 1 30); do
    [[ -S "/run/user/$uid/bus" ]] && return 0
    sleep 1
  done
  die "systemd-Benutzerinstanz von $user startet nicht (Linger aktiv?)."
}

quadlet_dir() {
  echo "$SVC_HOME_BASE/$1/.config/containers/systemd"
}

# Datei aus stdin schreiben und dem Benutzer übergeben: write_as user pfad [modus]
write_as() {
  local user="$1" path="$2" mode="${3:-640}"
  install -d -o "$user" -g "$user" "$(dirname "$path")"
  cat > "$path"
  chown "$user:$user" "$path"
  chmod "$mode" "$path"
}

# Quadlets neu einlesen und Dienst (neu) starten: start_unit user unit.service
start_unit() {
  local user="$1" unit="$2"
  wait_user_bus "$user"
  as_user "$user" systemctl --user daemon-reload
  log "Starte $unit als $user (erster Start lädt das Image, das kann dauern) ..."
  as_user "$user" systemctl --user restart "$unit"
  as_user "$user" systemctl --user --no-pager --lines=0 status "$unit" || true
}

require_user() {
  id "$1" &>/dev/null || die "Benutzer $1 fehlt. Zuerst scripts/50-podman-users.sh ausführen."
}
