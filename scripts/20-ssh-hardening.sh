#!/usr/bin/env bash
# SSH auf Schlüssel-Anmeldung umstellen und härten (SYS.1.3.A8).
# Bricht ab, wenn für den Admin noch kein Schlüssel hinterlegt ist.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
keys="$admin_home/.ssh/authorized_keys"
if [[ ! -s "$keys" ]]; then
  die "Kein SSH-Schlüssel in $keys. Zuerst vom eigenen Rechner: ssh-copy-id $ADMIN_USER@${SERVER_IP:-<server>}"
fi
log "Schlüssel für $ADMIN_USER gefunden ($(grep -cv '^\s*$' "$keys") Einträge)."

conf=/etc/ssh/sshd_config.d/10-hardening.conf
backup=""
if [[ -f "$conf" ]]; then
  backup="$(mktemp)"
  cp -a "$conf" "$backup"
fi

cat > "$conf" <<EOF
# Erzeugt von heimserver-almalinux/scripts/20-ssh-hardening.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers $ADMIN_USER
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
EOF
chmod 600 "$conf"

if sshd -t; then
  systemctl reload sshd
  log "sshd neu geladen."
  [[ -n "$backup" ]] && rm -f "$backup"
else
  if [[ -n "$backup" ]]; then mv "$backup" "$conf"; else rm -f "$conf"; fi
  die "sshd-Konfiguration fehlerhaft, Änderung zurückgenommen."
fi

warn "Diese Sitzung offen lassen und in einem ZWEITEN Terminal testen: ssh $ADMIN_USER@${SERVER_IP:-<server>}"
