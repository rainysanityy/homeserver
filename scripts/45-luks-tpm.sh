#!/usr/bin/env bash
# Systemplatte beim Booten automatisch per TPM 2.0 entsperren (Clevis, PCR 7).
# Die Passphrase bleibt als zweiter Schlüssel erhalten.
# Schützt gegen den Ausbau der Platte, nicht gegen Diebstahl des ganzen Geräts.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

[[ -e /sys/class/tpm/tpm0 ]] || die "Kein TPM gefunden. Im UEFI aktivieren (TPM 2.0 / fTPM / PTT)."
if command -v mokutil &>/dev/null && ! mokutil --sb-state 2>/dev/null | grep -qi enabled; then
  warn "Secure Boot ist aus. Die Bindung an PCR 7 ist dann wenig wert."
  confirm "Trotzdem fortfahren?" || die "Abgebrochen."
fi

dnf -y install clevis-luks clevis-dracut >/dev/null

# Alle geöffneten LUKS-Geräte, die zum laufenden System gehören
mapfile -t devs < <(lsblk -rpno NAME,FSTYPE | awk '$2=="crypto_LUKS"{print $1}')
[[ ${#devs[@]} -gt 0 ]] || die "Keine LUKS-Geräte gefunden."

bound=0
for dev in "${devs[@]}"; do
  # nur Geräte, die aktuell geöffnet sind (ein crypt-Kind haben)
  lsblk -rno TYPE "$dev" | grep -qx crypt || continue
  # nur Geräte, die beim Booten per Passphrase geöffnet werden (kein Keyfile in crypttab)
  uuid="$(cryptsetup luksUUID "$dev")"
  if grep -E "UUID=$uuid" /etc/crypttab 2>/dev/null | awk '{print $3}' | grep -q '^/'; then
    log "$dev wird per Schlüsseldatei geöffnet, übersprungen."
    continue
  fi
  if clevis luks list -d "$dev" 2>/dev/null | grep -q tpm2; then
    log "$dev ist bereits an das TPM gebunden."
    bound=$((bound+1))
    continue
  fi
  log "Binde $dev an das TPM. Gleich wird die bestehende LUKS-Passphrase abgefragt."
  clevis luks bind -d "$dev" tpm2 '{"pcr_bank":"sha256","pcr_ids":"7"}'
  bound=$((bound+1))
done

[[ $bound -gt 0 ]] || die "Kein passendes LUKS-Gerät gebunden."

log "initramfs neu erzeugen ..."
dracut -f --regenerate-all

log "Fertig. Beim nächsten Start entsperrt das TPM die Platte ohne Eingabe."
warn "Passphrase weiter sicher aufbewahren: Nach Firmware-Updates oder Änderungen an"
warn "Secure Boot kann das TPM die Freigabe verweigern; dann wird sie wieder abgefragt."
warn "Danach neu binden: sudo clevis luks regen -d <gerät> -s <slot>   (Slot: clevis luks list -d <gerät>)"
