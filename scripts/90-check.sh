#!/usr/bin/env bash
# Statusübersicht für die regelmäßige Kontrolle. Ändert nichts.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

section() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

section "System"
echo "SELinux:        $(getenforce)"
echo "Krypto-Policy:  $(update-crypto-policies --show 2>/dev/null || echo unbekannt)"
if dnf needs-restarting -r &>/dev/null; then echo "Neustart:       nicht nötig"; else echo "Neustart:       NÖTIG"; fi
echo "Sicherheitsupdates offen: $(dnf -q updateinfo list --security 2>/dev/null | wc -l)"

section "Timer"
systemctl list-timers --no-pager dnf-automatic.timer aide-check.timer heimserver-backup.timer 2>/dev/null || true

section "Letztes Backup"
systemctl --no-pager --lines=3 status heimserver-backup.service 2>/dev/null || echo "nicht eingerichtet"

section "Container"
for u in proxy jellyfin navidrome dash immich hass hui jstat; do
  id "$u" &>/dev/null || continue
  [[ -S "/run/user/$(id -u "$u")/bus" ]] || { echo "$u: Benutzerinstanz läuft nicht"; continue; }
  echo "--- $u"
  as_user "$u" podman ps --format '{{.Names}}\t{{.Status}}\t{{.Image}}' || true
  as_user "$u" systemctl --user --failed --no-legend --no-pager || true
done

section "Lauschende Ports (nach außen sollten nur 22, 8080, 8443 sichtbar sein, mit Cockpit auch 9090)"
ss -tlnp | awk 'NR==1 || !/127\.0\.0\.1|\[::1\]/'

section "Firewall"
firewall-cmd --list-all

section "SELinux-Verweigerungen (heute)"
ausearch -m avc -ts today 2>/dev/null | tail -n 20 || echo "keine"

section "Fehlgeschlagene Anmeldungen (heute)"
aureport -au --failed -ts today 2>/dev/null | tail -n 15 || true

section "Verfügbare Image-Updates"
for u in proxy jellyfin navidrome dash hass hui jstat; do
  id "$u" &>/dev/null || continue
  [[ -S "/run/user/$(id -u "$u")/bus" ]] || continue
  as_user "$u" podman auto-update --dry-run 2>/dev/null || true
done
