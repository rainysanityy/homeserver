#!/usr/bin/env bash
# Prüft die Voraussetzungen. Ändert nichts am System.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

ok=0; bad=0
pass() { log "OK:    $*"; ok=$((ok+1)); }
fail() { warn "FEHLT: $*"; bad=$((bad+1)); }

# shellcheck disable=SC1091
source /etc/os-release
if [[ "${ID:-}" == "almalinux" && "${VERSION_ID%%.*}" == "10" ]]; then
  pass "AlmaLinux ${VERSION_ID}"
else
  fail "Erwartet AlmaLinux 10, gefunden: ${PRETTY_NAME:-unbekannt}"
fi

[[ "$(getenforce 2>/dev/null)" == "Enforcing" ]] && pass "SELinux Enforcing" || fail "SELinux ist nicht Enforcing"

id "$ADMIN_USER" &>/dev/null && pass "Admin-Benutzer $ADMIN_USER vorhanden" || fail "Admin-Benutzer $ADMIN_USER fehlt"
id -nG "$ADMIN_USER" 2>/dev/null | grep -qw wheel && pass "$ADMIN_USER ist in wheel" || fail "$ADMIN_USER ist nicht in wheel"

if passwd -S root 2>/dev/null | awk '{print $2}' | grep -q '^L'; then
  pass "Root-Konto gesperrt"
else
  fail "Root-Konto ist nicht gesperrt (sudo passwd -l root)"
fi

lsblk -o TYPE | grep -q crypt && pass "LUKS-Verschlüsselung aktiv" || fail "Keine LUKS-Verschlüsselung gefunden"

if [[ -d /sys/firmware/efi ]]; then
  if command -v mokutil &>/dev/null; then
    mokutil --sb-state 2>/dev/null | grep -qi enabled && pass "Secure Boot aktiv" || fail "Secure Boot ist aus"
  else
    warn "mokutil nicht installiert, Secure Boot nicht geprüft"
  fi
else
  fail "Kein UEFI-Boot"
fi

for mp in /tmp /var /var/tmp /var/log /var/log/audit /home /srv; do
  findmnt -n "$mp" &>/dev/null && pass "$mp ist ein eigenes Dateisystem" || fail "$mp ist kein eigenes Dateisystem"
done

if findmnt -n -o OPTIONS /srv 2>/dev/null | grep -qw noexec; then
  fail "/srv ist mit noexec eingehängt; Podman kann dort keine Container starten"
fi

command -v firewall-cmd &>/dev/null && systemctl is-active -q firewalld && pass "firewalld läuft" || fail "firewalld läuft nicht"

cgv="$(stat -fc %T /sys/fs/cgroup 2>/dev/null || true)"
[[ "$cgv" == "cgroup2fs" ]] && pass "cgroups v2" || fail "cgroups v2 nicht aktiv"

echo
log "$ok Prüfungen bestanden, $bad offen."
[[ $bad -eq 0 ]] || warn "Offene Punkte beheben oder bewusst akzeptieren, bevor es weitergeht."
