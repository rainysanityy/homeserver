#!/usr/bin/env bash
# OpenSCAP: messen, Korrekturskript erzeugen, anwenden.
#   sudo scripts/30-openscap.sh info          Profile anzeigen
#   sudo scripts/30-openscap.sh scan vorher   Messen, Bericht nach /root/oscap/vorher.html
#   sudo scripts/30-openscap.sh fix           Korrekturskript erzeugen (nicht ausführen)
#   sudo scripts/30-openscap.sh apply         Korrekturskript nach Rückfrage ausführen
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

OUT=/root/oscap
PROFILE="${SCAP_PROFILE:-bsi}"
mkdir -p "$OUT"; chmod 700 "$OUT"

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

cmd="${1:-}"
case "$cmd" in
  info)
    log "Datenstrom: $DS"
    oscap info "$DS" 2>/dev/null | grep -E 'Title:|Id: xccdf'
    ;;
  scan)
    label="${2:-$(date +%F)}"
    check_profile
    log "Messe gegen Profil '$PROFILE' ..."
    rc=0
    oscap xccdf eval --profile "$PROFILE" \
      --results "$OUT/$label.xml" --report "$OUT/$label.html" "$DS" > "$OUT/$label.log" 2>&1 || rc=$?
    # rc 0 = alles erfüllt, 2 = Regeln nicht erfüllt, 1 = Fehler
    [[ $rc -eq 1 ]] && die "oscap-Fehler, siehe $OUT/$label.log"
    pass_n="$(grep -c '^Result.*pass$' "$OUT/$label.log" || true)"
    fail_n="$(grep -c '^Result.*fail$' "$OUT/$label.log" || true)"
    log "Ergebnis: $pass_n erfüllt, $fail_n nicht erfüllt."
    log "Bericht: $OUT/$label.html (per scp auf den eigenen Rechner holen)"
    ;;
  fix)
    check_profile
    oscap xccdf generate fix --profile "$PROFILE" --fix-type bash \
      --output "$OUT/fix-$PROFILE.sh" "$DS"
    chmod 700 "$OUT/fix-$PROFILE.sh"
    log "Korrekturskript: $OUT/fix-$PROFILE.sh"
    warn "Vor dem Anwenden lesen: sudo less $OUT/fix-$PROFILE.sh"
    warn "Achten auf: SSH-Zugang, usb-storage (USB-Backup-Platten), Passwortregeln."
    ;;
  apply)
    fixfile="$OUT/fix-$PROFILE.sh"
    [[ -f "$fixfile" ]] || die "$fixfile fehlt. Zuerst: $0 fix"
    admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
    [[ -s "$admin_home/.ssh/authorized_keys" ]] || die "Kein SSH-Schlüssel für $ADMIN_USER hinterlegt; Aussperren droht."
    warn "Das Skript ändert die Systemkonfiguration tiefgreifend."
    warn "Zweite SSH-Sitzung offen? Backup oder Snapshot vorhanden? Skript gelesen?"
    confirm "Härtung nach Profil '$PROFILE' jetzt anwenden?" || die "Abgebrochen."
    rc=0
    bash "$fixfile" 2>&1 | tee "$OUT/fix-$(date +%F-%H%M).log" || rc=$?
    log "Fertig (Rückgabewert $rc). Jetzt neu starten und erneut messen:"
    log "  sudo reboot"
    log "  sudo $0 scan nachher"
    ;;
  *)
    sed -n '2,7p' "$0"
    exit 1
    ;;
esac
