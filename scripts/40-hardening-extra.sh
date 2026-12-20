#!/usr/bin/env bash
# Firewall, automatische Updates, AIDE, Protokollierung, Kernel-Parameter.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

# --- Firewall (SYS.1.1.A19) ------------------------------------------------
log "Firewall einrichten ..."

# Schutz vor dem Aussperren: Liegt die aktuelle SSH-Gegenstelle im LAN_CIDR?
client_ip="$(who -m 2>/dev/null | sed -n 's/.*(\(.*\)).*/\1/p' | head -n1)"
if [[ -n "$client_ip" && "$client_ip" =~ ^[0-9.]+$ ]]; then
  if ! python3 - "$client_ip" "$LAN_CIDR" <<'PY'
import ipaddress, sys
sys.exit(0 if ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network(sys.argv[2], strict=False) else 1)
PY
  then
    die "Deine SSH-Verbindung kommt von $client_ip, das liegt nicht in LAN_CIDR=$LAN_CIDR. config.env prüfen."
  fi
  log "SSH-Gegenstelle $client_ip liegt im Heimnetz."
else
  warn "SSH-Gegenstelle nicht ermittelbar; LAN_CIDR=$LAN_CIDR bitte selbst prüfen."
  confirm "SSH wird auf $LAN_CIDR beschränkt. Fortfahren?" || die "Abgebrochen."
fi

zone=public
fw() { firewall-cmd --permanent --zone="$zone" "$@" >/dev/null; }
fw --add-rich-rule="rule family=ipv4 source address=$LAN_CIDR service name=ssh accept"
fw --remove-service=ssh
fw --remove-service=cockpit
fw --remove-service=dhcpv6-client
fw --add-service=http
fw --add-service=https
fw --add-forward-port=port=80:proto=tcp:toport=8080
fw --add-forward-port=port=443:proto=tcp:toport=8443
firewall-cmd --reload >/dev/null
firewall-cmd --zone="$zone" --list-all

# --- Automatische Sicherheitsupdates (OPS.1.1.3) ---------------------------
log "Automatische Sicherheitsupdates einschalten ..."
dnf -y install dnf-automatic >/dev/null
sed -i 's/^upgrade_type.*/upgrade_type = security/; s/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf
systemctl enable --now dnf-automatic.timer

# --- Protokollierung (SYS.1.1.A10) -----------------------------------------
log "Protokollierung ..."
mkdir -p /var/log/journal
systemd-tmpfiles --create --prefix /var/log/journal
systemctl restart systemd-journald
systemctl enable --now auditd chronyd

# --- Angriffsfläche --------------------------------------------------------
systemctl mask ctrl-alt-del.target >/dev/null 2>&1 || true

# --- Kernel-Parameter ------------------------------------------------------
log "Kernel-Parameter setzen ..."
cat > /etc/sysctl.d/90-heimserver-hardening.conf <<'EOF'
# Erzeugt von heimserver-almalinux/scripts/40-hardening-extra.sh
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv4.tcp_syncookies = 1
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
fs.suid_dumpable = 0
EOF
sysctl --system >/dev/null

userns="$(sysctl -n user.max_user_namespaces 2>/dev/null || echo 1)"
if [[ "$userns" == "0" ]]; then
  warn "user.max_user_namespaces ist 0. Rootless Podman braucht User-Namespaces!"
  warn "Die verantwortliche Datei unter /etc/sysctl.d/ suchen und den Wert entfernen."
fi

# --- AIDE ------------------------------------------------------------------
if [[ ! -f /var/lib/aide/aide.db.gz ]]; then
  log "AIDE-Datenbank anlegen (dauert einige Minuten) ..."
  aide --init >/dev/null
  mv /var/lib/aide/aide.db.new.gz /var/lib/aide/aide.db.gz
else
  log "AIDE-Datenbank vorhanden. Nach geplanten Änderungen: sudo aide --update"
fi

cat > /etc/systemd/system/aide-check.service <<'EOF'
[Unit]
Description=AIDE Integritaetspruefung

[Service]
Type=oneshot
ExecStart=/usr/sbin/aide --check
EOF
cat > /etc/systemd/system/aide-check.timer <<'EOF'
[Unit]
Description=AIDE woechentlich

[Timer]
OnCalendar=Sun 04:30
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now aide-check.timer

log "Lauschende Dienste:"
ss -tulpn | awk 'NR==1 || /LISTEN|UNCONN/'
log "Zusätzliche Härtung abgeschlossen."
