#!/usr/bin/env bash
# Sammelt alles, was zur Fehlersuche bei einem Dienst nötig ist. Ändert nichts.
#   sudo scripts/91-diagnose.sh homeassistant
#   Dienste: caddy jellyfin navidrome homarr immich homeassistant gui jellystat
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

case "${1:-}" in
  caddy)         user=proxy;     unit=caddy.service;          port=8443; pat='caddy' ;;
  jellyfin)      user=jellyfin;  unit=jellyfin.service;       port=8096; pat='jellyfin' ;;
  navidrome)     user=navidrome; unit=navidrome.service;      port=4533; pat='navidrome' ;;
  homarr)        user=dash;      unit=homarr.service;         port=7575; pat='homarr' ;;
  immich)        user=immich;    unit=immich-pod.service;     port=2283; pat='immich' ;;
  homeassistant) user=hass;      unit=homeassistant.service;  port=8123; lport=8124; pat='homeassistant' ;;
  gui)           user=hui;       unit=hardening-ui.service;   port=8850; pat='hardening-ui' ;;
  jellystat)     user=jstat;     unit=jellystat-pod.service;  port=3010; pat='jellystat' ;;
  *) sed -n '2,4p' "$0"; exit 1 ;;
esac

lport="${lport:-$port}"

section() { printf '\n===== %s =====\n' "$*"; }

section "Benutzer und Quadlet-Dateien"
if ! id "$user" &>/dev/null; then
  echo "Benutzer $user fehlt -> sudo scripts/50-podman-users.sh"
  exit 0
fi
id "$user"
ls -la "$(quadlet_dir "$user")" 2>&1 || true
if [[ ! -S "/run/user/$(id -u "$user")/bus" ]]; then
  echo "Die systemd-Benutzerinstanz von $user läuft nicht (Linger?): loginctl enable-linger $user"
  exit 0
fi

section "Quadlet-Prüfung (Fehler in den .container-Dateien)"
gen=/usr/libexec/podman/quadlet
[[ -x "$gen" ]] || gen=/usr/lib/systemd/user-generators/podman-user-generator
as_user "$user" "$gen" -dryrun -user 2>&1 | grep -i -E 'error|warn|unsupported|converting' | head -n 20 || echo "keine Meldungen"

section "Zustand der Units"
as_user "$user" systemctl --user --no-pager -l status "$unit" 2>&1 | head -n 25 || true
as_user "$user" systemctl --user --no-pager list-units --all "*${pat%%-*}*" 2>&1 | head -n 15 || true

section "Container"
as_user "$user" podman ps -a --format '{{.Names}}\t{{.Status}}\t{{.Image}}' 2>&1 || true

section "Meldungen der letzten 15 Minuten"
journalctl --since "-15 min" --no-pager 2>/dev/null | grep -v 'Copying blob' \
  | grep -i -E "$pat|systemd-$pat" | tail -n 60 || echo "keine Einträge"

section "SELinux-Verweigerungen (letzte 10 Minuten)"
ausearch -m avc -ts recent 2>/dev/null | grep -E 'denied' | tail -n 10 || echo "keine"

section "Erreichbarkeit"
echo "lauscht auf Port $port:"
ss -tlnp 2>/dev/null | grep -E ":($port|$lport)\s" || echo "  nichts"
for url in "http://127.0.0.1:$lport" "http://${SERVER_IP:-127.0.0.1}:$port"; do
  [[ "$port" == "8443" ]] && continue
  printf '%s -> ' "$url"
  curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 "$url" 2>/dev/null || echo "keine Verbindung"
done

if [[ "$user" == "hass" ]]; then
  section "Fehler aus dem Protokoll von Home Assistant"
  grep -E 'ERROR|CRITICAL' "$DATA_DIR/homeassistant/home-assistant.log" 2>/dev/null | tail -n 15 || echo "keine"
fi

section "Datenverzeichnis"
case "$user" in
  hass) d="$DATA_DIR/homeassistant" ;;
  dash) d="$DATA_DIR/homarr" ;;
  proxy) d="$DATA_DIR/caddy" ;;
  hui) d="$DATA_DIR/hardening-ui" ;;
  immich) d="$IMMICH_DIR" ;;
  jstat) d="$DATA_DIR/jellystat" ;;
  *) d="$DATA_DIR/$user" ;;
esac
ls -laZ "$d" 2>&1 | head -n 15 || true
