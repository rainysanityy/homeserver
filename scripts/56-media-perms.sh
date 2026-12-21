#!/usr/bin/env bash
# Rechte der Medienordner vereinheitlichen: Alles unter filme, serien und musik gehört
# der Gruppe media und ist für sie les-, schreib- und löschbar. Eine Standard-ACL sorgt
# dafür, dass das auch für neue Dateien gilt, egal auf welchem Weg sie kommen
# (Netzlaufwerk, SFTP, sudo cp) und welche umask dort gilt.
# Der Immich-Ordner auf derselben Platte bleibt unberührt.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config

getent group media >/dev/null || die "Gruppe media fehlt. Zuerst: sudo scripts/50-podman-users.sh"
command -v setfacl >/dev/null || dnf -y install acl >/dev/null

for sub in filme serien musik; do
  d="$MEDIA_DIR/$sub"
  [[ -d "$d" ]] || continue
  log "Rechte setzen: $d"
  chgrp -R media "$d"
  chmod -R g+rwX "$d"
  find "$d" -type d -exec chmod g+s {} +
  # bestehende Einträge und Vorgabe für alles, was künftig angelegt wird
  setfacl -R -m g:media:rwX "$d"
  find "$d" -type d -exec setfacl -d -m g:media:rwX -m m::rwX {} +
done

log "Fertig. Mitglieder der Gruppe media:"
getent group media | cut -d: -f4
warn "Wer eben erst in die Gruppe aufgenommen wurde, muss sich neu anmelden bzw. das Netzlaufwerk neu verbinden."
