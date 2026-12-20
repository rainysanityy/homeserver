#!/usr/bin/env bash
# OPTIONAL: Web-Verwaltung Cockpit, nur aus dem Heimnetz erreichbar (Port 9090).
# Abweichung von der BSI-Linie (zusätzlicher Dienst mit Verwaltungsrechten);
# in der Anleitung, Abschnitt 13, dokumentieren.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

# Schalter in config.env setzen, damit 10-base.sh Cockpit nicht wieder abschaltet
cfg="$REPO_DIR/config.env"
if [[ "${COCKPIT_ENABLE:-no}" != "yes" ]]; then
  if grep -q '^COCKPIT_ENABLE=' "$cfg"; then
    sed -i 's/^COCKPIT_ENABLE=.*/COCKPIT_ENABLE="yes"/' "$cfg"
  else
    printf '\nCOCKPIT_ENABLE="yes"\n' >> "$cfg"
  fi
  log "COCKPIT_ENABLE=\"yes\" in config.env eingetragen."
fi

log "Cockpit installieren ..."
dnf -y install cockpit cockpit-storaged >/dev/null

install -d -m 755 /etc/cockpit
cat > /etc/cockpit/cockpit.conf <<'EOF'
# Erzeugt von heimserver-almalinux/scripts/47-cockpit.sh
[WebService]
AllowUnencrypted = false
LoginTitle = Heimserver

[Session]
IdleTimeout = 15
EOF

# Root darf sich nicht anmelden (Standard, hier sichergestellt)
touch /etc/cockpit/disallowed-users
grep -qx root /etc/cockpit/disallowed-users || echo root >> /etc/cockpit/disallowed-users

log "Firewall: Cockpit nur aus $LAN_CIDR ..."
firewall-cmd --permanent --zone=public --remove-service=cockpit >/dev/null 2>&1 || true
firewall-cmd --permanent --zone=public \
  --add-rich-rule="rule family=ipv4 source address=$LAN_CIDR service name=cockpit accept" >/dev/null
firewall-cmd --reload >/dev/null

systemctl enable --now cockpit.socket

log "Cockpit läuft: https://${SERVER_IP:-<server-ip>}:9090"
log "Anmeldung mit $ADMIN_USER und Passwort; für Verwaltungsaufgaben oben 'Administrativer Zugriff' aktivieren."
warn "Der Browser warnt beim ersten Aufruf vor dem selbst signierten Zertifikat."
warn "Die Container der Dienst-Benutzer erscheinen in Cockpit nicht; dafür: sudo ./install.sh status"
warn "Wieder abschalten: sudo systemctl disable --now cockpit.socket und COCKPIT_ENABLE=\"no\" in config.env"
