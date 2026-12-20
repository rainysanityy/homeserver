#!/usr/bin/env bash
# Home Assistant (Container-Variante, rootless, eigener Benutzer "hass").
# Läuft im Host-Netz, damit Geräte im Heimnetz erreichbar sind, bindet die
# Weboberfläche aber nur an 127.0.0.1:8123; nach außen geht alles über Caddy.
# Hinweis: Die Container-Variante hat keinen Add-on-Store (kein Supervisor).
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user hass

CONF="$DATA_DIR/homeassistant"
fqdn="${HOST_HOMEASSISTANT:-haus}.$DOMAIN"
install -d -o hass -g hass -m 750 "$CONF"

# --- Grundkonfiguration (nur beim ersten Mal) ------------------------------
if [[ ! -f "$CONF/configuration.yaml" ]]; then
  write_as hass "$CONF/configuration.yaml" 640 <<'EOF'
# Loads default set of integrations. Do not remove.
default_config:

# Interner Port; nach außen reicht Caddy Port 8123 und den Namen weiter.
# Die Firewall lässt den internen Port nicht durch.
http:
  server_port: 8124
  use_x_forwarded_for: true
  trusted_proxies:
    - 127.0.0.1
    - ::1

frontend:
  themes: !include_dir_merge_named themes

automation: !include automations.yaml
script: !include scripts.yaml
scene: !include scenes.yaml
EOF
  echo "[]" | write_as hass "$CONF/automations.yaml" 640
  : | write_as hass "$CONF/scripts.yaml" 640
  : | write_as hass "$CONF/scenes.yaml" 640
  install -d -o hass -g hass -m 750 "$CONF/themes"
  log "Grundkonfiguration angelegt: $CONF/configuration.yaml"
elif grep -q '^  server_host: 127.0.0.1$' "$CONF/configuration.yaml"; then
  # Frühere Fassung dieses Skripts: Home Assistant beachtet server_host nicht mehr und lauscht
  # auf allen Adressen. Das kollidiert auf Port 8123 mit Caddy, deshalb ein eigener interner Port.
  sed -i 's/^  server_host: 127.0.0.1$/  server_port: 8124/' "$CONF/configuration.yaml"
  log "Konfiguration angepasst: Home Assistant lauscht intern auf Port 8124."
elif ! grep -q 'trusted_proxies' "$CONF/configuration.yaml"; then
  warn "In $CONF/configuration.yaml fehlt der http-Abschnitt für den Proxy."
  warn "Ohne ihn antwortet Home Assistant mit '400 Bad Request'. Ergänzen:"
  cat >&2 <<'EOF'
http:
  server_port: 8124
  use_x_forwarded_for: true
  trusted_proxies:
    - 127.0.0.1
    - ::1
EOF
fi

# --- Optional: USB-Gerät (Zigbee-/Z-Wave-Stick) ----------------------------
dev_line=""; grp_line=""
if [[ -n "${HA_USB_DEVICE:-}" ]]; then
  [[ -e "$HA_USB_DEVICE" ]] || die "HA_USB_DEVICE=$HA_USB_DEVICE existiert nicht (ls -l /dev/serial/by-id/)."
  usermod -aG dialout hass
  # SELinux: Container dürfen Geräte nur mit diesem Schalter benutzen
  setsebool -P container_use_devices on
  dev_line="AddDevice=$HA_USB_DEVICE"
  grp_line="GroupAdd=keep-groups"
  warn "USB-Gerät durchgereicht; SELinux-Schalter container_use_devices ist jetzt an (Abweichung dokumentieren)."
  warn "Gruppenänderung greift erst nach: sudo loginctl terminate-user hass  (danach Skript erneut starten)"
fi

# --- Optional: Geräteerkennung im Heimnetz (mDNS, SSDP) --------------------
if [[ "${HA_DISCOVERY:-no}" == "yes" ]]; then
  for s in mdns ssdp; do
    firewall-cmd --permanent --zone=public \
      --add-rich-rule="rule family=ipv4 source address=$LAN_CIDR service name=$s accept" >/dev/null
  done
  firewall-cmd --reload >/dev/null
  log "Firewall: mDNS und SSDP aus $LAN_CIDR erlaubt."
fi

write_as hass "$(quadlet_dir hass)/homeassistant.container" <<EOF
[Unit]
Description=Home Assistant

[Container]
Image=${HOMEASSISTANT_IMAGE:-ghcr.io/home-assistant/home-assistant:stable}
AutoUpdate=registry
Network=host
Volume=$CONF:/config:Z
Volume=/etc/localtime:/etc/localtime:ro
Environment=TZ=$TIMEZONE
NoNewPrivileges=true
$dev_line
$grp_line

[Service]
Restart=always
MemoryMax=${MEM_HOMEASSISTANT:-2G}
TimeoutStartSec=900

[Install]
WantedBy=default.target
EOF

# Home Assistant speichert die Netzeinstellungen zusätzlich in .storage/http, sobald es einmal
# erfolgreich gestartet ist. Diese Kopie hat Vorrang vor configuration.yaml. Steht dort noch
# Port 8123, kollidiert der Start weiter mit Caddy. Deshalb wird sie hier angepasst.
store="$CONF/.storage/http"
if [[ -f "$store" ]]; then
  wait_user_bus hass
  as_user hass systemctl --user stop homeassistant.service 2>/dev/null || true
  cp -a "$store" "$store.bak-$(date +%Y%m%d-%H%M%S)"
  python3 - "$store" <<'PY'
import json, sys
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    doc = json.load(fh)
changed = []

def walk(obj):
    if isinstance(obj, dict):
        if "server_port" in obj:
            if obj.get("server_port") != 8124:
                obj["server_port"] = 8124
                changed.append("server_port")
            if obj.get("use_x_forwarded_for") is not True:
                obj["use_x_forwarded_for"] = True
                changed.append("use_x_forwarded_for")
            want = ["127.0.0.1", "::1"]
            if obj.get("trusted_proxies") != want:
                obj["trusted_proxies"] = want
                changed.append("trusted_proxies")
        for value in obj.values():
            walk(value)
    elif isinstance(obj, list):
        for value in obj:
            walk(value)

walk(doc)
if changed:
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2)
    print("[+] Gespeicherte Netzeinstellungen angepasst:", ", ".join(sorted(set(changed))))
elif '"server_port"' not in json.dumps(doc):
    print("[!] In .storage/http steht kein server_port. Inhalt zur Fehlersuche:")
    print(json.dumps(doc, indent=2)[:1500])
else:
    print("[+] Gespeicherte Netzeinstellungen stimmen bereits (Port 8124).")
PY
fi

if ! grep -q '^  server_port: 8124$' "$CONF/configuration.yaml"; then
  warn "In $CONF/configuration.yaml fehlt unter http: die Zeile 'server_port: 8124'."
  warn "Ohne sie kollidiert Home Assistant auf Port 8123 mit Caddy und die Oberfläche startet nicht."
fi

start_unit hass homeassistant.service

log "Warte auf Home Assistant (bis zu 4 Minuten, der erste Start dauert) ..."
ok=no
for _ in $(seq 1 48); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8124/ 2>/dev/null || true)"
  if [[ "$code" =~ ^(200|302|401)$ ]]; then ok=yes; break; fi
  sleep 5
done
if [[ "$ok" != "yes" ]]; then
  warn "Home Assistant antwortet noch nicht. Erste Fehler aus seinem Protokoll:"
  grep -E 'ERROR|CRITICAL' "$CONF/home-assistant.log" 2>/dev/null | head -n 4 || true
  die "Start nicht bestätigt. Mehr: sudo ./install.sh diagnose homeassistant"
fi
log "Home Assistant antwortet."
warn "Sofort das Besitzer-Konto anlegen: https://$fqdn"
log "In den Benutzereinstellungen die Zwei-Faktor-Anmeldung (TOTP) einschalten."
log "Updates: Home Assistant hat monatlich Änderungen; für kontrollierte Sprünge HOMEASSISTANT_IMAGE auf eine feste Version setzen."
