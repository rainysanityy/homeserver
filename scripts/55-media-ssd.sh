#!/usr/bin/env bash
# Externe SSD als verschlüsselte Medienablage einrichten (LUKS2, XFS).
# Entsperrt sich beim Booten automatisch über eine Schlüsseldatei, die auf der
# verschlüsselten Systemplatte liegt. Zusätzlich wird eine Passphrase für den
# Notfall hinterlegt (SSD an einem anderen Rechner öffnen).
#
#   sudo scripts/55-media-ssd.sh /dev/sdX        SSD einrichten (LÖSCHT ALLE DATEN darauf)
#   sudo scripts/55-media-ssd.sh --list          Datenträger anzeigen
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

NAME=media
KEYDIR=/etc/cryptsetup-keys.d
KEYFILE="$KEYDIR/$NAME.key"

list_disks() { lsblk -dpo NAME,SIZE,MODEL,TRAN,SERIAL | grep -v '^/dev/loop' || true; }

dev="${1:-}"
if [[ -z "$dev" || "$dev" == "--list" ]]; then
  list_disks
  echo; echo "Aufruf: sudo $0 /dev/sdX"
  exit 0
fi

[[ -b "$dev" ]] || die "$dev ist kein Blockgerät."
[[ "$(lsblk -dno TYPE "$dev")" == "disk" ]] || die "$dev ist keine ganze Platte (bitte /dev/sdX, nicht /dev/sdX1)."

# --- Schutz vor dem Löschen der falschen Platte ----------------------------
if lsblk -rno MOUNTPOINTS "$dev" | grep -q .; then
  die "Auf $dev sind Dateisysteme eingehängt. Das ist vermutlich die falsche Platte."
fi
if lsblk -rno TYPE "$dev" | grep -Eqx 'crypt|lvm'; then
  die "$dev enthält geöffnete LUKS- oder LVM-Geräte (Systemplatte?). Abbruch."
fi
if [[ -e "/dev/mapper/$NAME" ]]; then
  die "/dev/mapper/$NAME existiert bereits. Ist die Medien-SSD schon eingerichtet?"
fi
if findmnt -n "$MEDIA_DIR" &>/dev/null; then
  die "$MEDIA_DIR ist bereits ein eigenes Dateisystem."
fi
if [[ -d "$MEDIA_DIR" ]] && find "$MEDIA_DIR" -type f -print -quit | grep -q .; then
  die "Unter $MEDIA_DIR liegen schon Dateien. Erst wegbewegen (z. B. nach /srv/media.alt), nach der Einrichtung zurückkopieren."
fi

# --- USB-Speicher erlaubt? (das BSI-Profil kann ihn sperren) ---------------
if [[ "$(lsblk -dno TRAN "$dev")" == "usb" ]]; then
  if modprobe -n -v usb-storage 2>/dev/null | grep -Eq 'install /bin/(true|false)'; then
    warn "Das Kernel-Modul usb-storage ist per modprobe-Regel gesperrt:"
    grep -rl 'usb-storage' /etc/modprobe.d/ 2>/dev/null || true
    die "Regel entfernen, sonst ist die SSD nach dem nächsten Neustart weg. Abweichung in der Anleitung dokumentieren."
  fi
  if systemctl is-active -q usbguard 2>/dev/null; then
    warn "USBGuard ist aktiv. Die SSD dauerhaft erlauben:"
    warn "  sudo usbguard list-devices   und   sudo usbguard allow-device -p <nr>"
  fi
fi

echo
lsblk -po NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN,SERIAL "$dev"
echo
warn "ALLE DATEN auf $dev werden unwiderruflich gelöscht."
read -r -p "Zur Bestätigung den Gerätenamen eintippen ($dev): " answer
[[ "$answer" == "$dev" ]] || die "Abgebrochen."

dnf -y install cryptsetup parted xfsprogs >/dev/null

# --- Partition anlegen -----------------------------------------------------
log "Partitionstabelle schreiben ..."
wipefs -a "$dev" >/dev/null
parted -s "$dev" mklabel gpt mkpart "$NAME" 1MiB 100%
partprobe "$dev"; udevadm settle
part="$(lsblk -rpno NAME,TYPE "$dev" | awk '$2=="part"{print $1; exit}')"
[[ -b "$part" ]] || die "Partition auf $dev nicht gefunden."

# --- Schlüsseldatei auf der (verschlüsselten) Systemplatte -----------------
install -d -m 700 "$KEYDIR"
if [[ ! -s "$KEYFILE" ]]; then
  ( umask 077; dd if=/dev/urandom of="$KEYFILE" bs=64 count=1 status=none )
fi
chmod 400 "$KEYFILE"
restorecon -R "$KEYDIR" 2>/dev/null || true

# --- LUKS2 -----------------------------------------------------------------
log "Verschlüsseln (LUKS2) ..."
cryptsetup luksFormat --type luks2 --batch-mode --label "$NAME-luks" --key-file "$KEYFILE" "$part"
log "Jetzt eine Notfall-Passphrase vergeben (zum Öffnen an einem anderen Rechner):"
cryptsetup luksAddKey --key-file "$KEYFILE" "$part"
cryptsetup open --key-file "$KEYFILE" "$part" "$NAME"

log "Dateisystem anlegen ..."
mkfs.xfs -q -L "$NAME" "/dev/mapper/$NAME"

# --- Dauerhaft eintragen ---------------------------------------------------
uuid="$(cryptsetup luksUUID "$part")"
sed -i "/^${NAME}[[:space:]]/d" /etc/crypttab 2>/dev/null || true
# nofail: Der Server startet auch, wenn die SSD nicht angeschlossen ist.
echo "$NAME UUID=$uuid $KEYFILE luks,nofail" >> /etc/crypttab
chmod 600 /etc/crypttab

sed -i "\|^/dev/mapper/${NAME}[[:space:]]|d" /etc/fstab
echo "/dev/mapper/$NAME $MEDIA_DIR xfs nodev,nosuid,noexec,nofail,x-systemd.device-timeout=30s 0 0" >> /etc/fstab
systemctl daemon-reload

mkdir -p "$MEDIA_DIR"
mount "$MEDIA_DIR"

# --- Rechte und SELinux ----------------------------------------------------
getent group media >/dev/null || groupadd media
semanage fcontext -a -t container_file_t "${MEDIA_DIR}(/.*)?" 2>/dev/null \
  || semanage fcontext -m -t container_file_t "${MEDIA_DIR}(/.*)?"
install -d -o root -g media -m 2771 "$MEDIA_DIR"
install -d -o root -g media -m 2770 "$MEDIA_DIR/filme" "$MEDIA_DIR/serien" "$MEDIA_DIR/musik"
restorecon -R "$MEDIA_DIR"

# LUKS-Header sichern (landet mit /etc/cryptsetup-keys.d im restic-Backup)
mkdir -p /root/luks-header && chmod 700 /root/luks-header
rm -f "/root/luks-header/$NAME-header.img"
cryptsetup luksHeaderBackup "$part" --header-backup-file "/root/luks-header/$NAME-header.img"

# Jellyfin und Navidrome an das eingehängte Laufwerk koppeln
for pair in "jellyfin:61-jellyfin.sh" "navidrome:62-navidrome.sh"; do
  u="${pair%%:*}"; s="${pair##*:}"
  if id "$u" &>/dev/null && [[ -f "$(quadlet_dir "$u")/$u.container" ]]; then
    log "Aktualisiere $u ..."
    bash "$REPO_DIR/scripts/$s"
  fi
done

echo
findmnt "$MEDIA_DIR"
log "Fertig. Die SSD wird beim Booten automatisch entsperrt und unter $MEDIA_DIR eingehängt."
warn "Schlüsseldatei $KEYFILE und Header-Sicherung /root/luks-header/ zusätzlich extern aufbewahren."
warn "Die SSD ist NICHT im restic-Backup enthalten. Medien bei Bedarf getrennt sichern."
log "Test: sudo reboot, danach: findmnt $MEDIA_DIR"
