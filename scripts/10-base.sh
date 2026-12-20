#!/usr/bin/env bash
# System aktualisieren und Grundpakete installieren.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

log "System aktualisieren ..."
dnf -y upgrade --refresh

log "EPEL und Grundpakete installieren ..."
dnf -y install epel-release
dnf -y install \
  podman policycoreutils-python-utils setools-console \
  openscap-scanner scap-security-guide \
  aide audit chrony firewalld dnf-automatic \
  curl tar python3 dnf-plugins-core

timedatectl set-timezone "$TIMEZONE"
systemctl enable --now chronyd firewalld auditd

log "Krypto-Richtlinie prüfen ..."
if [[ -f /usr/share/crypto-policies/policies/BSI.pol ]]; then
  current="$(update-crypto-policies --show)"
  if [[ "$current" != "BSI" ]]; then
    update-crypto-policies --set BSI
    log "Krypto-Richtlinie auf BSI gesetzt (vorher: $current)."
  else
    log "Krypto-Richtlinie ist bereits BSI."
  fi
else
  warn "Keine BSI-Krypto-Richtlinie vorhanden; es bleibt bei $(update-crypto-policies --show)."
fi

if [[ "${COCKPIT_ENABLE:-no}" != "yes" ]] && systemctl list-unit-files cockpit.socket &>/dev/null && systemctl is-enabled -q cockpit.socket 2>/dev/null; then
  systemctl disable --now cockpit.socket
  log "Cockpit abgeschaltet."
fi

if dnf needs-restarting -r &>/dev/null; then
  log "Kein Neustart nötig."
else
  warn "Neustart nötig: sudo reboot"
fi
