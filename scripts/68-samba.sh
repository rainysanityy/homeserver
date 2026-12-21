#!/usr/bin/env bash
# OPTIONAL: Medienordner (filme, serien, musik) als Netzlaufwerk im Heimnetz freigeben (SMB).
# Gehärtet: nur SMB3 mit Verschlüsselung und Signatur, kein Gastzugang, kein NetBIOS,
# nur ein Benutzer, nur aus dem Heimnetz. Abweichung von der BSI-Linie (zusätzlicher Dienst).
#
#   sudo scripts/68-samba.sh              einrichten oder aktualisieren
#   sudo scripts/68-samba.sh --password   Freigabe-Kennwort neu setzen
#   sudo scripts/68-samba.sh --remove     Freigabe wieder abschalten
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

SHARE="${SMB_SHARE_NAME:-medien}"
RULE="rule family=ipv4 source address=$LAN_CIDR port port=445 protocol=tcp accept"

if [[ "${1:-}" == "--remove" ]]; then
  systemctl disable --now smb 2>/dev/null || true
  firewall-cmd --permanent --zone=public --remove-rich-rule="$RULE" >/dev/null 2>&1 || true
  firewall-cmd --reload >/dev/null
  setsebool -P samba_export_all_rw off 2>/dev/null || true
  log "Freigabe abgeschaltet. Die Dateien unter $MEDIA_DIR bleiben unverändert."
  exit 0
fi

id "$ADMIN_USER" &>/dev/null || die "Benutzer $ADMIN_USER fehlt (ADMIN_USER in config.env)."
getent group media >/dev/null || die "Gruppe media fehlt. Zuerst: sudo scripts/50-podman-users.sh"
[[ -d "$MEDIA_DIR" ]] || die "$MEDIA_DIR fehlt."
if grep -qE "^media[[:space:]]" /etc/crypttab 2>/dev/null && ! mountpoint -q "$MEDIA_DIR"; then
  die "$MEDIA_DIR ist nicht eingehängt. SSD anschließen, sonst landen Dateien auf der internen Platte."
fi
usermod -aG media "$ADMIN_USER"

# Rechte vereinheitlichen, damit über die Freigabe auch gelöscht werden kann
bash "$REPO_DIR/scripts/56-media-perms.sh"

log "Samba installieren ..."
dnf -y install samba >/dev/null

conf=/etc/samba/smb.conf
[[ -f "$conf" && ! -f "$conf.orig" ]] && cp -a "$conf" "$conf.orig"

cat > "$conf" <<EOF
# Erzeugt von heimserver-almalinux/scripts/68-samba.sh
[global]
	workgroup = WORKGROUP
	server string = Heimserver
	server role = standalone server
	security = user
	passdb backend = tdbsam

	# Nur moderne, verschlüsselte und signierte Verbindungen
	server min protocol = SMB3
	server smb encrypt = required
	server signing = mandatory

	# Kein Gastzugang, keine anonymen Abfragen, kein NetBIOS
	map to guest = Never
	restrict anonymous = 2
	disable netbios = yes
	smb ports = 445
	hosts allow = 127.0.0.1 $LAN_CIDR
	hosts deny = 0.0.0.0/0

	# Keine Drucker, keine Benutzerfreigaben
	load printers = no
	printing = bsd
	printcap name = /dev/null
	disable spoolss = yes
	usershare max shares = 0

	access based share enum = yes
	log file = /var/log/samba/%m.log
	max log size = 1000

[$SHARE]
	comment = Filme, Serien und Musik
	path = $MEDIA_DIR
	valid users = $ADMIN_USER
	read only = no
	guest ok = no
	browseable = yes
	force group = media
	create mask = 0660
	force create mode = 0660
	directory mask = 2770
	force directory mode = 2770
	# Nicht zur Medienablage gehörende Ordner ausblenden und sperren
	veto files = /immich/lost+found/
	delete veto files = no
EOF

testparm -s "$conf" >/dev/null 2>/tmp/testparm.err || { cat /tmp/testparm.err >&2; die "smb.conf fehlerhaft."; }
grep -i -E 'unknown parameter|ignoring' /tmp/testparm.err >&2 || true
rm -f /tmp/testparm.err

# SELinux: Die Medien tragen das Container-Label, damit Jellyfin und Navidrome sie lesen.
# Samba darf solche Dateien nur mit diesem Schalter anfassen; die Dateirechte gelten weiter.
log "SELinux-Schalter samba_export_all_rw einschalten ..."
setsebool -P samba_export_all_rw on

if ! pdbedit -L 2>/dev/null | grep -q "^$ADMIN_USER:" || [[ "${1:-}" == "--password" ]]; then
  log "Kennwort für die Freigabe festlegen (eigenes Kennwort, unabhängig von der Anmeldung am Server):"
  smbpasswd -a "$ADMIN_USER"
fi
smbpasswd -e "$ADMIN_USER" >/dev/null

log "Firewall: Port 445 nur aus $LAN_CIDR ..."
firewall-cmd --permanent --zone=public --remove-service=samba >/dev/null 2>&1 || true
firewall-cmd --permanent --zone=public --add-rich-rule="$RULE" >/dev/null 2>&1
firewall-cmd --reload >/dev/null

systemctl disable --now nmb 2>/dev/null || true
systemctl enable smb >/dev/null 2>&1
systemctl restart smb
systemctl --no-pager --lines=0 status smb || true

ip="${SERVER_IP:-<server-ip>}"
cat <<EOF

Freigabe eingerichtet. Anmeldung: Benutzer $ADMIN_USER mit dem eben gesetzten Kennwort.
  Linux (Dateimanager):  smb://$ip/$SHARE
  Windows (Explorer):    \\\\$ip\\$SHARE
  macOS (Finder, Cmd+K): smb://$ip/$SHARE
Ordner darin: filme, serien, musik. Neue Dateien erscheinen in Jellyfin und Navidrome
nach dem nächsten Bibliotheks-Scan.
EOF
warn "Abweichung dokumentieren: zusätzlicher Dienst (SMB) und SELinux-Schalter samba_export_all_rw."
log "Wieder abschalten: sudo $0 --remove"
