# Heimserver mit AlmaLinux 10, gehärtet nach BSI IT-Grundschutz

Skripte zur Einrichtung eines Heimservers mit rootless Podman (Quadlets) für
Jellyfin, Navidrome, Homarr, Immich und Home Assistant. Die Härtung orientiert sich an den
Bausteinen SYS.1.1, SYS.1.3 und SYS.1.6.

> **Stand:** Die Skripte sind auf Syntax geprüft (bash -n, shellcheck), aber
> **nicht auf einem echten System getestet**. Zuerst in einer virtuellen
> Maschine durchspielen.

## Voraussetzungen

- AlmaLinux 10, Minimal-Installation, UEFI mit Secure Boot
- LUKS-Verschlüsselung und getrennte Dateisysteme (`/home`, `/tmp`, `/var`,
  `/var/tmp`, `/var/log`, `/var/log/audit`, `/srv`); `/srv` ohne `noexec`
- Root-Konto gesperrt, ein Admin-Benutzer in der Gruppe `wheel`
- Ein SSH-Schlüssel des Admins ist hinterlegt (`ssh-copy-id`)

Eine Vorlage für die automatische Installation liegt unter
`kickstart/almalinux10.ks.example` (ungetestet, löscht die Zielplatte).

## Ablauf

```bash
sudo dnf install -y git
git clone https://github.com/rainysanityy/homeserver.git && cd homeserver
cp config.env.example config.env
nano config.env                      # IP, Netz, Admin-Name, Namen der Dienste
```

| Schritt | Befehl | Danach von Hand |
| --- | --- | --- |
| 1 | `sudo ./install.sh check` | offene Punkte beheben |
| 2 | `sudo ./install.sh base` | SSH in zweitem Terminal testen, ggf. `sudo reboot` |
| 3 | `sudo ./install.sh scan` | Bericht `/root/oscap/vorher.html` und Korrekturskript lesen |
| 4 | `sudo ./install.sh harden` | `sudo reboot`, dann `sudo scripts/30-openscap.sh scan nachher` |
| 5 | `sudo ./install.sh extra` | Firewall-Ausgabe prüfen |
| 6 | `sudo ./install.sh tpm` | LUKS-Passphrase eingeben; Neustart testen |
| 7 | `sudo ./install.sh media /dev/sdX` | externe SSD: Notfall-Passphrase vergeben, Neustart testen |
| 8 | `sudo ./install.sh services` | Admin-Konten in Jellyfin und Navidrome anlegen |
| 9 | `sudo ./install.sh immich` | Admin-Konto in Immich anlegen |
| 10 | `sudo ./install.sh homeassistant` | Besitzer-Konto anlegen, 2FA einschalten |
| 11 | `sudo ./install.sh backup` | restic-Passwort extern sichern, Restore üben |
| 12 | `sudo ./install.sh status` | regelmäßig wiederholen |

Optional: `sudo ./install.sh tailscale` für den Zugriff von unterwegs und
`sudo ./install.sh cockpit` für die Web-Verwaltung (Port 9090, nur Heimnetz;
frühestens nach Schritt 5).

## Was die Skripte tun

| Skript | Inhalt |
| --- | --- |
| `00-preflight.sh` | prüft OS, SELinux, Verschlüsselung, Secure Boot, Partitionen |
| `10-base.sh` | Updates, EPEL, Grundpakete, Krypto-Richtlinie |
| `20-ssh-hardening.sh` | SSH nur mit Schlüssel; bricht ohne hinterlegten Schlüssel ab |
| `30-openscap.sh` | `info`, `scan`, `fix`, `apply` für das Profil aus `config.env` |
| `40-hardening-extra.sh` | firewalld, dnf-automatic, journald, sysctl, AIDE |
| `45-luks-tpm.sh` | bindet die Systemplatte per Clevis an das TPM (PCR 7); Passphrase bleibt gültig |
| `55-media-ssd.sh` | externe SSD: LUKS2, XFS, automatisches Entsperren per Schlüsseldatei, Einhängen unter `/srv/media` |
| `47-cockpit.sh` | optional: Cockpit, per Firewall auf das Heimnetz beschränkt, Root-Anmeldung gesperrt, 15 Minuten Leerlauf-Abmeldung |
| `50-podman-users.sh` | Dienst-Benutzer, Verzeichnisse, SELinux-Kontexte, Linger |
| `60-caddy.sh` | Reverse Proxy mit eigener Zertifizierungsstelle |
| `61-jellyfin.sh`, `62-navidrome.sh` | je ein Quadlet |
| `63-homarr.sh` | Dashboard Homarr; Schlüssel als Secret, ohne Container-Socket; entfernt das frühere Homepage |
| `64-immich.sh` | Pod mit Server, ML, Valkey, PostgreSQL; Passwort als Secret |
| `65-homeassistant.sh` | Home Assistant (Container-Variante), Weboberfläche nur auf 127.0.0.1, optional USB-Stick und Geräteerkennung |
| `66-jellystat.sh` | Jellystat mit eigener PostgreSQL im Pod; Kennwort und JWT-Schlüssel als Secrets |
| `67-hardening-ui.sh` | Härtungsübersicht: Weboberfläche im Stil der Admin-Werkbank, Status-Sammler und Aktions-Dienst auf dem Host |
| `56-media-perms.sh` | Rechte der Medienordner reparieren und per Standard-ACL für neue Dateien festlegen |
| `68-samba.sh` | optional: Medienordner als SMB-Freigabe; nur SMB3 verschlüsselt, ein Benutzer, nur Heimnetz |
| `70-backup.sh` | restic, täglicher Timer, Datenbank-Dump |
| `80-tailscale.sh` | optional, eigene Firewall-Zone nur für HTTPS |
| `90-check.sh` | Statusübersicht |

Alle Skripte lassen sich mehrfach ausführen. Nach einer Änderung in
`config.env` das betreffende Skript erneut starten.

## Verschlüsselung und automatisches Entsperren

| Datenträger | Entsperrt durch | Schützt gegen |
| --- | --- | --- |
| Systemplatte | TPM 2.0, gebunden an Secure Boot (PCR 7); Passphrase als Zweitschlüssel | Ausbau der Platte |
| Externe Medien-SSD | Schlüsseldatei `/etc/cryptsetup-keys.d/media.key` auf der Systemplatte; Notfall-Passphrase als Zweitschlüssel | Diebstahl oder Verlust der SSD allein |

Wird der ganze Server samt SSD gestohlen, entsperrt er sich weiterhin selbst;
dann schützen nur noch die Anmeldung und die Härtung. Wer das ausschließen
will, verzichtet auf `install.sh tpm` und gibt die Passphrase bei jedem Start
von Hand ein.

Die SSD ist mit `nofail` eingetragen: Der Server startet auch ohne sie.
Jellyfin und Navidrome warten beim Start, bis sie eingehängt ist. Einzelne
Platten mit `sudo ./install.sh media` (ohne Gerät) auflisten.

Hat das BSI-Profil das Kernel-Modul `usb-storage` gesperrt, bricht
`55-media-ssd.sh` mit einem Hinweis ab; die Regel muss dann entfernt und als
Abweichung dokumentiert werden.

## Home Assistant

- Es läuft die Container-Variante: ohne Supervisor und ohne Add-on-Store.
  Zusatzdienste (Mosquitto, Zigbee2MQTT) wären eigene Container.
- Der Container nutzt das Host-Netz, damit er Geräte im Heimnetz erreicht.
  Home Assistant lauscht dabei auf allen Adressen (die frühere Einstellung
  `server_host` wirkt nicht mehr), intern auf Port 8124. Die Firewall lässt
  diesen Port nicht durch; nach außen reicht Caddy Port 8123 und den Namen weiter.
- `HA_DISCOVERY="yes"` erlaubt mDNS und SSDP aus dem Heimnetz in der Firewall,
  damit Geräte automatisch gefunden werden.
- `HA_USB_DEVICE` reicht einen Zigbee- oder Z-Wave-Stick durch. Dafür wird der
  SELinux-Schalter `container_use_devices` eingeschaltet; das ist eine
  Abweichung von der Härtung und gehört dokumentiert.
- Der Name (Standard `haus.home.arpa`) muss wie die anderen auf die Server-IP
  zeigen. Die Kachel im Dashboard legst du in Homarr selbst an.

## Zugriff über IP und Port

Mit `DIRECT_PORTS="http"` (oder `https`) in `config.env` lauscht Caddy
zusätzlich auf der Server-IP und reicht an die Dienste weiter; die Firewall
öffnet die Ports nur für das Heimnetz. Danach `sudo scripts/60-caddy.sh`
ausführen.

| Dienst | Adresse |
| --- | --- |
| Jellyfin | `http://SERVER_IP:8096` |
| Navidrome | `http://SERVER_IP:4533` |
| Dashboard (Homarr) | `http://SERVER_IP:7575` |
| Immich | `http://SERVER_IP:2283` |
| Home Assistant | `http://SERVER_IP:8123` |
| Härtungsübersicht | `http://SERVER_IP:8850` |
| Jellystat | `http://SERVER_IP:3010` |

Ist Tailscale eingerichtet und verbunden, gelten dieselben Ports auch über
die Tailscale-IP des Servers (`tailscale ip -4`); die Firewall-Zone `tailnet`
wird dafür geöffnet. Reihenfolge: `sudo ./install.sh tailscale`,
`sudo tailscale up`, dann `sudo scripts/60-caddy.sh` erneut.

`http` funktioniert mit allen Apps, überträgt Passwörter aber unverschlüsselt
im Heimnetz. `https` nutzt Caddys eigenes Zertifikat; Apps müssen ihm
vertrauen oder selbst signierte Zertifikate zulassen.

## Härtungsübersicht (Weboberfläche)

`sudo ./install.sh gui` richtet eine Oberfläche im Stil der Admin-Werkbank
ein (Name `haertung.home.arpa`, Port 8850): Prüfungen nach BSI mit Bezug,
Begründung und Behebung, das OpenSCAP-Ergebnis, die Dienste und das Backup.

- **Trennung der Rechte:** Ein root-Dienst sammelt alle 10 Minuten den Status
  (nur lesend) in ein root-eigenes Verzeichnis. Der Container läuft rootless,
  mit schreibgeschütztem Dateisystem und ohne Capabilities, liest nur diese
  Datei und führt selbst keine Befehle aus.
- **Aktionen:** Vier fest vorgegebene Aufgaben (Status neu einlesen,
  OpenSCAP-Messung, AIDE-Prüfung, Backup). Die Oberfläche legt dafür eine
  leere Datei ab; ein root-Dienst wertet nur den Dateinamen gegen eine feste
  Liste aus. Änderungen an der Härtung lassen sich dort nicht auslösen.
- **Anmeldung:** ein Kennwort (PBKDF2-Hash), Sperre nach 5 Fehlversuchen,
  Abmeldung nach 30 Minuten Leerlauf. Kennwort ändern:
  `sudo scripts/67-hardening-ui.sh --password`.
- **Akzeptierte Abweichungen:** Kennungen in `/etc/heimserver-hui.conf` bei
  `ACCEPTED` eintragen, z. B. `ACCEPTED="luks cockpit direct-http"`.
- Nach einem `git pull` übernimmt `sudo scripts/67-hardening-ui.sh` die neue
  Version der Oberfläche.

## Homarr: Dienste einbinden

Homarr läuft in einem eigenen Netz-Namensraum. Dort zeigt die Server-IP auf
den Container selbst, deshalb erreicht Homarr die Dienste nicht über
`http://SERVER_IP:PORT`. Für Integrationen und Erreichbarkeitsprüfungen gilt
die interne Adresse `http://host.containers.internal:PORT` (Voraussetzung:
`DIRECT_PORTS` ist gesetzt). Als Adresse, die beim Klick im Browser geöffnet
wird, bleibt `http://SERVER_IP:PORT`.

## Immich auf der verschlüsselten SSD

Mit `IMMICH_DIR="/srv/media/immich"` in `config.env` liegen Fotos,
Vorschaubilder und die Datenbank von Immich auf der Medien-SSD.
`sudo ./install.sh immich` zieht vorhandene Daten um, lässt die alten als
`immich.alt-<datum>` liegen (nach der Kontrolle von Hand löschen) und lässt
den Pod beim Start warten, bis die SSD eingehängt ist. Danach
`sudo ./install.sh backup` erneut ausführen, damit das Backup den neuen Ort
kennt.

## Medienordner im Netzwerk

Zwei Wege, Dateien nach `/srv/media/{filme,serien,musik}` zu legen:

- **SFTP, ohne zusätzlichen Dienst:** im Dateimanager
  `sftp://<admin>@SERVER_IP/srv/media` öffnen. Läuft über den vorhandenen
  SSH-Zugang mit Schlüssel.
- **SMB-Freigabe:** `sudo ./install.sh share` richtet Samba ein
  (`smb://SERVER_IP/medien`). Nur SMB3 mit Verschlüsselung und Signatur, kein
  Gastzugang, ein Benutzer mit eigenem Kennwort, Port 445 nur aus dem
  Heimnetz. Dafür wird der SELinux-Schalter `samba_export_all_rw` gesetzt;
  das ist eine Abweichung. Abschalten: `sudo scripts/68-samba.sh --remove`.

## Jellystat

`sudo ./install.sh jellystat` richtet Jellystat mit eigener Datenbank ein
(Name `statistik.home.arpa`, Port 3010). In der Einrichtung wird Jellyfin
über `http://host.containers.internal:8096` angebunden (nicht über die
Server-IP) und braucht einen API-Schlüssel aus der Jellyfin-Verwaltung.
Die PostgreSQL-Hauptversion ist festgehalten; ein Sprung braucht eine
Migration. Das Backup sichert einen Dump der Datenbank.

## Sicherheitsnetze

- `20-ssh-hardening.sh` nimmt die Änderung zurück, wenn `sshd -t` fehlschlägt.
- `30-openscap.sh apply` läuft nur nach Eingabe von `ja` und nur mit
  hinterlegtem SSH-Schlüssel. Es bricht ab, wenn das Korrekturskript USB
  abschalten würde.
- Regeln aus `SCAP_SKIP_RULES` werden abgewählt. Standard: die USB-Sperren
  (`nousb`, `usb-storage`) und `fapolicyd`. Hängt der Server am WLAN, die
  WLAN-Module ergänzen (siehe `config.env.example`).
- `40-hardening-extra.sh` bricht ab, wenn die eigene SSH-Verbindung nicht aus
  `LAN_CIDR` kommt.
- `55-media-ssd.sh` verweigert Platten mit eingehängten Dateisystemen oder
  geöffneten LUKS/LVM-Geräten und verlangt den Gerätenamen als Bestätigung.
- `config.env` und eigene Kickstart-Dateien stehen in `.gitignore`.

## Nach der Einrichtung

- Namen der Dienste (z. B. `jellyfin.home.arpa`) im Heimnetz auf die Server-IP
  zeigen lassen.
- Wurzelzertifikat von Caddy auf den eigenen Geräten importieren:
  `/srv/data/caddy/data/caddy/pki/authorities/local/root.crt`
- Medien nach `/srv/media/{filme,serien,musik}` kopieren.
- Immich wird nicht automatisch aktualisiert: Release-Notes lesen,
  `IMMICH_VERSION` ändern, `sudo ./install.sh immich`.

## Befehle im Betrieb

```bash
svc jellyfin podman ps                          # nach neuer Anmeldung verfügbar
svc jellyfin journalctl --user -u jellyfin -n 50
svc immich systemctl --user restart immich-pod.service
sudo ./install.sh status
```
