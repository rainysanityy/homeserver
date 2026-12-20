#!/usr/bin/env bash
# OPTIONAL: Zugriff von unterwegs über Tailscale. Eigene Firewall-Zone, nur HTTPS.
# Abweichung von der BSI-Linie: externer Koordinationsdienst im Zugriffspfad.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

if ! rpm -q tailscale &>/dev/null; then
  log "Tailscale-Repository hinzufügen und installieren ..."
  dnf -y install dnf-plugins-core >/dev/null
  dnf config-manager --add-repo https://pkgs.tailscale.com/stable/rhel/10/tailscale.repo
  dnf -y install tailscale
fi
systemctl enable --now tailscaled

log "Firewall-Zone tailnet (nur HTTPS) ..."
firewall-cmd --permanent --get-zones | tr ' ' '\n' | grep -qx tailnet \
  || firewall-cmd --permanent --new-zone=tailnet >/dev/null
fw() { firewall-cmd --permanent --zone=tailnet "$@" >/dev/null; }
fw --add-interface=tailscale0
fw --add-service=https
fw --add-forward-port=port=443:proto=tcp:toport=8443
firewall-cmd --reload >/dev/null
firewall-cmd --zone=tailnet --list-all

cat <<EOF

Nächste Schritte von Hand:
  1. sudo tailscale up          (Anmeldung im Browser; Tailscale SSH NICHT aktivieren)
  2. Im Tailscale-Konto: 2FA einschalten, Tailnet Lock aktivieren,
     ACLs auf die eigenen Geräte und Port 443 begrenzen, Funnel aus lassen.
  3. Namen auflösen: DNS-Einträge der Dienste auf die Tailscale-IP zeigen lassen
     (tailscale ip -4) oder Split-DNS für $DOMAIN einrichten.
  4. Für Zugriff über IP und Port (DIRECT_PORTS in config.env) nach "tailscale up":
     sudo scripts/60-caddy.sh && sudo scripts/63-homepage.sh
  5. Die Abweichung in der Anleitung (Abschnitt 13) dokumentieren.
EOF
