#!/usr/bin/env bash
# Kleiner DNS-Server (CoreDNS, rootless, eigener Benutzer "dns").
# Beantwortet die Namen der Dienste (z. B. jellyfin.home.arpa) mit der Server-IP
# und leitet alles andere verschlüsselt (DNS over TLS) an den Upstream weiter.
# Lauscht auf Port 1053; die Firewall leitet Port 53 aus dem Heimnetz dorthin.
source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
require_root "$@"
load_config
require_user dns

: "${SERVER_IP:?SERVER_IP fehlt in config.env}"
CONF="$DATA_DIR/coredns"
UPSTREAM="${DNS_UPSTREAM:-9.9.9.9 149.112.112.112}"
TLS_NAME="${DNS_TLS_NAME-dns.quad9.net}"
install -d -o dns -g dns -m 750 "$CONF"

if ss -H -lun 'sport = :53' | grep -q . ; then
  warn "Auf dem Server lauscht bereits etwas auf Port 53:"
  ss -lunp 'sport = :53' || true
  die "Diesen Dienst zuerst abschalten, sonst greift die Port-Umleitung nicht sauber."
fi

names=()
for h in "${HOST_JELLYFIN:-jellyfin}" "${HOST_NAVIDROME:-musik}" "${HOST_HOMEPAGE:-start}" \
         "${HOST_IMMICH:-fotos}" "${HOST_HOMEASSISTANT:-haus}"; do
  names+=("$h.$DOMAIN")
done
# Der Server selbst unter seinem Hostnamen
names+=("$(hostname -s).$DOMAIN")

# Eigene Zusatzeinträge (Format wie /etc/hosts) bleiben erhalten
[[ -f "$CONF/extra.hosts" ]] || printf '# Eigene Einträge, Format: IP name [name ...]\n' | write_as dns "$CONF/extra.hosts" 640

if [[ -n "$TLS_NAME" ]]; then
  fwd_targets=""
  for ip in $UPSTREAM; do fwd_targets+=" tls://$ip"; done
  forward_block="forward .$fwd_targets {
		tls_servername $TLS_NAME
		health_check 30s
	}"
else
  forward_block="forward . $UPSTREAM"
fi

write_as dns "$CONF/Corefile" 640 <<EOF
# Erzeugt von scripts/66-dns.sh – Änderungen dort oder in extra.hosts vornehmen
.:1053 {
	hosts /etc/coredns/extra.hosts {
		$SERVER_IP ${names[*]}
		reload 30s
		fallthrough
	}
	$forward_block
	cache 300
	errors
}
EOF

write_as dns "$(quadlet_dir dns)/coredns.container" <<EOF
[Unit]
Description=CoreDNS

[Container]
Image=${COREDNS_IMAGE:-docker.io/coredns/coredns:latest}
AutoUpdate=registry
PublishPort=1053:1053/udp
PublishPort=1053:1053/tcp
UserNS=keep-id
Volume=$CONF:/etc/coredns:ro,Z
Exec=-conf /etc/coredns/Corefile
NoNewPrivileges=true
DropCapability=ALL
ReadOnly=true

[Service]
Restart=always
MemoryMax=${MEM_COREDNS:-256M}
TimeoutStartSec=300

[Install]
WantedBy=default.target
EOF

log "Firewall: Port 53 aus $LAN_CIDR auf 1053 umleiten ..."
for proto in udp tcp; do
  firewall-cmd --permanent --zone=public \
    --add-rich-rule="rule family=ipv4 source address=$LAN_CIDR forward-port port=53 protocol=$proto to-port=1053" >/dev/null
done
if firewall-cmd --permanent --get-zones | tr ' ' '\n' | grep -qx tailnet; then
  for proto in udp tcp; do
    firewall-cmd --permanent --zone=tailnet --add-forward-port="port=53:proto=$proto:toport=1053" >/dev/null
  done
  log "Auch aus dem Tailnet erreichbar (für Split-DNS)."
fi
firewall-cmd --reload >/dev/null

start_unit dns coredns.service

log "Namen, die jetzt auf $SERVER_IP zeigen:"
printf '    %s\n' "${names[@]}"
cat <<EOF

Nächste Schritte von Hand:
  1. Test von einem ANDEREN Rechner:  dig @$SERVER_IP ${names[0]} +short
     (vom Server selbst greift die Umleitung nicht; dort: dig @127.0.0.1 -p 1053 ...)
  2. Im Router (DHCP-Einstellungen) $SERVER_IP als lokalen DNS-Server eintragen,
     dann die Geräte neu verbinden.
  3. Verteilt der Router zusätzlich einen DNS-Server per IPv6, nutzen manche
     Geräte weiter diesen; dort ebenfalls umstellen oder abschalten.
Achtung: Ist der Server aus, haben alle Geräte keine Namensauflösung mehr.
Weitere Namen: $CONF/extra.hosts bearbeiten (wird nach 30 s übernommen).
EOF
