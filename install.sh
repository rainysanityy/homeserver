#!/usr/bin/env bash
# Führt die Skripte phasenweise aus. Zwischen den Phasen liegen bewusst
# Handgriffe (SSH-Test, Bericht lesen, Neustart).
#
#   sudo ./install.sh check      Voraussetzungen prüfen (ändert nichts)
#   sudo ./install.sh base       Updates, Pakete, SSH-Härtung
#   sudo ./install.sh scan       OpenSCAP messen und Korrekturskript erzeugen
#   sudo ./install.sh harden     Korrekturskript anwenden (mit Rückfrage)
#   sudo ./install.sh extra      Firewall, Auto-Updates, AIDE, Kernel-Parameter
#   sudo ./install.sh cockpit    optional: Web-Verwaltung Cockpit (nur Heimnetz)
#   sudo ./install.sh tpm        Systemplatte automatisch per TPM entsperren
#   sudo ./install.sh media /dev/sdX   externe SSD verschlüsselt als Medienablage (löscht sie!)
#   sudo ./install.sh services   Benutzer, Caddy, Jellyfin, Navidrome, Dashboard
#   sudo ./install.sh immich     Immich
#   sudo ./install.sh homeassistant   Home Assistant (legt Benutzer an, ergänzt den Proxy)
#   sudo ./install.sh jellystat  Jellystat (Statistiken zu Jellyfin)
#   sudo ./install.sh gui        Härtungsübersicht (Weboberfläche)
#   sudo ./install.sh perms      Rechte der Medienordner reparieren (Gruppe media darf schreiben und löschen)
#   sudo ./install.sh share      optional: Medienordner als Netzlaufwerk (SMB, nur Heimnetz)
#   sudo ./install.sh backup     restic-Backup
#   sudo ./install.sh tailscale  optional: Tailscale
#   sudo ./install.sh status     Statusübersicht
#   sudo ./install.sh diagnose <dienst>   Fehlersuche: caddy jellyfin navidrome homarr immich homeassistant gui jellystat
set -euo pipefail
S="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)/scripts"

run() { echo; echo "##### $1 #####"; bash "$S/$1" "${@:2}"; }

case "${1:-}" in
  check)     run 00-preflight.sh ;;
  base)      run 10-base.sh; run 20-ssh-hardening.sh ;;
  scan)      run 30-openscap.sh scan vorher; run 30-openscap.sh fix ;;
  harden)    run 30-openscap.sh apply ;;
  extra)     run 40-hardening-extra.sh ;;
  cockpit)   run 47-cockpit.sh ;;
  tpm)       run 45-luks-tpm.sh ;;
  media)     run 55-media-ssd.sh "${2:---list}" ;;
  services)  run 50-podman-users.sh; run 60-caddy.sh; run 61-jellyfin.sh; run 62-navidrome.sh; run 63-homarr.sh ;;
  immich)    run 64-immich.sh ;;
  homeassistant) run 50-podman-users.sh; run 60-caddy.sh; run 65-homeassistant.sh ;;
  jellystat) run 50-podman-users.sh; run 60-caddy.sh; run 66-jellystat.sh ;;
  gui)       run 50-podman-users.sh; run 60-caddy.sh; run 67-hardening-ui.sh ;;
  perms)     run 56-media-perms.sh ;;
  share)     run 68-samba.sh "${2:-}" ;;
  backup)    run 70-backup.sh ;;
  tailscale) run 80-tailscale.sh ;;
  status)    run 90-check.sh ;;
  diagnose)  run 91-diagnose.sh "${2:-}" ;;
  *)         sed -n '2,25p' "$0"; exit 1 ;;
esac
