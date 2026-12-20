#!/usr/bin/env bash
# OpenSCAP: messen, Korrekturskript erzeugen, anwenden.
#   sudo scripts/30-openscap.sh info          Profile anzeigen
#   sudo scripts/30-openscap.sh scan vorher   Messen, Bericht nach /root/oscap/vorher.html
#   sudo scripts/30-openscap.sh fix           Korrekturskript erzeugen (nicht ausführen)
#   sudo scripts/30-openscap.sh apply         Korrekturskript nach Rückfrage ausführen
#
# Regeln aus SCAP_SKIP_RULES (config.env) werden abgewählt (Tailoring).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

OUT=/root/oscap
PROFILE="${SCAP_PROFILE:-bsi}"
mkdir -p "$OUT"; chmod 700 "$OUT"

# Standard-Ausnahmen, wenn config.env nichts festlegt:
#  - nousb / usb-storage: würden USB-Tastatur, externe SSD und Zigbee-Stick abschalten
#  - fapolicyd: Anwendungs-Whitelisting, kann rootless Podman blockieren
DEFAULT_SKIP="grub2_nousb_argument kernel_module_usb-storage_disabled package_fapolicyd_installed service_fapolicyd_enabled fapolicy_default_deny"
SKIP="${SCAP_SKIP_RULES-$DEFAULT_SKIP}"

find_ds() {
  if [[ -n "${SCAP_DS:-}" ]]; then echo "$SCAP_DS"; return; fi
  local d=/usr/share/xml/scap/ssg/content f
  for f in "$d/ssg-almalinux10-ds.xml" "$d"/ssg-almalinux*-ds.xml "$d"/ssg-rhel10-ds.xml; do
    [[ -f "$f" ]] && { echo "$f"; return; }
  done
  die "Kein SCAP-Datenstrom gefunden. Ist scap-security-guide installiert?"
}

DS="$(find_ds)"

check_profile() {
  if ! oscap info "$DS" 2>/dev/null | grep -q "content_profile_${PROFILE}\$"; then
    warn "Profil '$PROFILE' ist in $DS nicht enthalten. Vorhandene Profile:"
    oscap info "$DS" 2>/dev/null | grep -E 'Title:|Id: xccdf' || true
    die "SCAP_PROFILE in config.env anpassen (z. B. cis) oder AlmaLinux 9 verwenden."
  fi
}

# Setzt PROFILE_ID und TAILOR_ARGS; erzeugt bei Ausnahmen eine Tailoring-Datei
PROFILE_ID="$PROFILE"
TAILOR_ARGS=()
prepare_tailoring() {
  [[ -n "${SKIP// /}" ]] || return 0
  if ! command -v autotailor &>/dev/null; then
    dnf -y install openscap-utils >/dev/null
  fi
  command -v autotailor &>/dev/null || die "autotailor fehlt (Paket openscap-utils)."
  local args=() r t="$OUT/tailoring.xml"
  for r in $SKIP; do args+=(--unselect "$r"); done
  autotailor "${args[@]}" -p "${PROFILE}_heimserver" -o "$t" "$DS" "$PROFILE" \
    || die "Tailoring fehlgeschlagen. Stimmen die Regelnamen in SCAP_SKIP_RULES?"
  PROFILE_ID="$(grep -o 'Profile id="[^"]*"' "$t" | head -n1 | sed 's/.*id="//; s/"$//')"
  [[ -n "$PROFILE_ID" ]] || die "Profil-ID in $t nicht gefunden."
  TAILOR_ARGS=(--tailoring-file "$t")
  log "Abgewählte Regeln ($(wc -w <<<"$SKIP")):"
  printf '    %s\n' $SKIP
}

cmd="${1:-}"
case "$cmd" in
  info)
    log "Datenstrom: $DS"
    oscap info "$DS" 2>/dev/null | grep -E 'Title:|Id: xccdf'
    ;;
  scan)
    label="${2:-$(date +%F)}"
    check_profile
    prepare_tailoring
    log "Messe gegen Profil '$PROFILE' ..."
    rc=0
    oscap xccdf eval "${TAILOR_ARGS[@]}" --profile "$PROFILE_ID" \
      --results "$OUT/$label.xml" --report "$OUT/$label.html" "$DS" > "$OUT/$label.log" 2>&1 || rc=$?
    # rc 0 = alles erfüllt, 2 = Regeln nicht erfüllt, 1 = Fehler
    [[ $rc -eq 1 ]] && die "oscap-Fehler, siehe $OUT/$label.log"
    pass_n="$(grep -c '^Result.*pass$' "$OUT/$label.log" || true)"
    fail_n="$(grep -c '^Result.*fail$' "$OUT/$label.log" || true)"
    log "Ergebnis: $pass_n erfüllt, $fail_n nicht erfüllt."
    log "Bericht: $OUT/$label.html (per scp auf den eigenen Rechner holen)"
    log "Offene Regeln: sudo awk '/^Rule/{r=\$2} /^Result/&&\$2==\"fail\"{print r}' $OUT/$label.log"
    ;;
  fix)
    check_profile
    prepare_tailoring
    oscap xccdf generate fix "${TAILOR_ARGS[@]}" --profile "$PROFILE_ID" --fix-type bash \
      --output "$OUT/fix-$PROFILE.sh" "$DS"
    chmod 700 "$OUT/fix-$PROFILE.sh"
    log "Korrekturskript: $OUT/fix-$PROFILE.sh"
    warn "Vor dem Anwenden lesen: sudo less $OUT/fix-$PROFILE.sh"
    warn "Achten auf: SSH-Zugang, USB, WLAN/Bluetooth-Module, Passwortregeln."
    ;;
  apply)
    fixfile="$OUT/fix-$PROFILE.sh"
    [[ -f "$fixfile" ]] || die "$fixfile fehlt. Zuerst: $0 fix"
    admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
    [[ -s "$admin_home/.ssh/authorized_keys" ]] || die "Kein SSH-Schlüssel für $ADMIN_USER hinterlegt; Aussperren droht."
    # Notbremse: Diese Regeln schalten USB ab (Tastatur für die LUKS-Passphrase, externe SSD)
    if [[ "${SCAP_ALLOW_USB_LOCKDOWN:-no}" != "yes" ]]; then
      if grep -Eq "grub2_nousb_argument|kernel_module_usb-storage_disabled" "$fixfile" \
         && grep -Eq '(^|[^a-z])nousb([^a-z]|$)|install usb-storage' "$fixfile"; then
        die "Das Korrekturskript würde USB abschalten. Neu erzeugen: sudo $0 fix   (bewusst erlauben: SCAP_ALLOW_USB_LOCKDOWN=yes)"
      fi
    fi
    warn "Das Skript ändert die Systemkonfiguration tiefgreifend."
    warn "Zweite SSH-Sitzung offen? Bildschirm am Server? Skript gelesen?"
    confirm "Härtung nach Profil '$PROFILE' jetzt anwenden?" || die "Abgebrochen."
    rc=0
    bash "$fixfile" 2>&1 | tee "$OUT/fix-$(date +%F-%H%M).log" || rc=$?
    log "Fertig (Rückgabewert $rc). Jetzt neu starten und erneut messen:"
    log "  sudo reboot"
    log "  sudo $0 scan nachher"
    ;;
  *)
    sed -n '2,8p' "$0"
    exit 1
    ;;
esac
