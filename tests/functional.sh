#!/bin/sh
# Funktionstest der Host-Firewall mit rootless Podman: Server-Container mit
# Regelsatz und Listenern, ein externer und ein interner Client.
set -eu
cd "$(dirname "$0")/.."
IMAGE=${IMAGE:-docker.io/library/debian:${SUITE:-trixie}}
NET=hv-fwtest
SUBNET=10.89.77
SUT=$SUBNET.10
EXT=$SUBNET.20
INT=$SUBNET.30
fail=0

cleanup() {
	podman rm -f -t 0 hv-fw-sut hv-fw-ext hv-fw-int >/dev/null 2>&1 || true
	podman network rm -f $NET >/dev/null 2>&1 || true
}
# KEEP=1: Container zur Fehlersuche stehen lassen
trap '[ -n "${KEEP:-}" ] || cleanup' EXIT
cleanup
podman network create --subnet $SUBNET.0/24 $NET >/dev/null

# SYS_ADMIN: Netz-Namensraum "ctr" im SUT stellt einen rootful Container
# (nsenter statt "ip netns exec", das /sys neu einhängen will)
# hinter der Brücke podman9 nach (Netavark: DNAT, forward, Masquerade)
podman run -d --name hv-fw-sut --network $NET --ip $SUT --cap-add NET_ADMIN --cap-add SYS_ADMIN \
	--sysctl net.ipv4.ip_forward=1 \
	-v "$PWD:/src:ro,z" "$IMAGE" sh -c '
	apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends nftables python3 iproute2 >/dev/null
	mkdir -p /etc/havora/firewall.d
	cat > /etc/havora/firewall.d/50-test.nft <<EOS
add element inet host public_tcp { 25 }
add element inet host redirect_tcp { 25 : 2525 }
add element inet host internal_v4 { '"$INT"' }
add element inet host internal_tcp { 445 }
add rule inet host nat_prerouting ip daddr '"$SUT"' tcp dport 445 dnat ip to '"$SUT"':10445
add rule inet host nat_output ip daddr '"$SUT"' tcp dport 445 dnat ip to '"$SUT"':10445
EOS
	# Nachbildung eines rootful Containers: Namensraum ctr an podman9,
	# Tabelle wie die von Netavark (DNAT der veröffentlichten Ports,
	# Masquerade nach außen)
	ip netns add ctr
	ip link add podman9 type veth peer name eth0 netns ctr
	ip addr add 10.89.99.1/24 dev podman9 && ip link set podman9 up
	nsenter --net=/run/netns/ctr ip addr add 10.89.99.2/24 dev eth0 && nsenter --net=/run/netns/ctr ip link set eth0 up && nsenter --net=/run/netns/ctr ip link set lo up
	nsenter --net=/run/netns/ctr ip route add default via 10.89.99.1
	nft -f - <<EOS
table inet netavark-sim {
	chain prerouting {
		type nat hook prerouting priority dstnat; policy accept;
		fib daddr type local tcp dport { 8180, 8181, 8182, 8183 } dnat ip to 10.89.99.2:80
	}
	chain postrouting {
		type nat hook postrouting priority srcnat; policy accept;
		ip saddr 10.89.99.0/24 oifname != "podman9" masquerade
	}
}
EOS
	nsenter --net=/run/netns/ctr python3 /src/tests/listen.py 80 >/dev/null 2>&1 &
	python3 /src/tests/listen.py 10.89.99.1:53 >/dev/null 2>&1 &
	nft -f /src/share/host.nft
	touch /ready
	exec python3 /src/tests/listen.py 2525 8080 22 9000 '"$SUT"':10445' >/dev/null
for c in ext int; do
	ip=$EXT; [ $c = int ] && ip=$INT
	podman run -d --name hv-fw-$c --network $NET --ip $ip -v "$PWD:/src:ro,z" "$IMAGE" sh -c '
		apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends python3 >/dev/null
		python3 /src/tests/listen.py 7000 >/dev/null 2>&1 &
		touch /ready; exec sleep infinity' >/dev/null
done
for c in sut ext int; do
	i=0
	until podman exec hv-fw-$c test -f /ready 2>/dev/null; do
		i=$((i + 1)); [ $i -lt 120 ] || { echo "hv-fw-$c startet nicht" >&2; podman logs hv-fw-$c >&2; exit 1; }
		sleep 1
	done
done

check() { # check <beschreibung> <container> <ziel> <port> <erwartet: offen|zu>
	if podman exec "hv-fw-$2" python3 /src/tests/probe.py "$3" "$4" >/dev/null 2>&1; then got=offen; else got=zu; fi
	if [ $got = "$5" ]; then echo "OK    $1"; else echo "FEHLER $1 (erwartet $5, ist $got)"; fail=1; fi
}

check "extern → 25 wird auf 2525 umgeleitet"        ext $SUT 25 offen
check "extern → 2525 direkt gesperrt"               ext $SUT 2525 zu
check "extern → 8080 (nicht freigegeben) gesperrt"  ext $SUT 8080 zu
check "extern → 22 gesperrt"                        ext $SUT 22 zu
check "intern → 22 erlaubt"                         int $SUT 22 offen
check "intern → 8080 gesperrt"                      int $SUT 8080 zu
check "lokal → 127.0.0.1:25 umgeleitet"             sut 127.0.0.1 25 offen
check "lokal → eigene Adresse:25 umgeleitet"        sut $SUT 25 offen
check "lokal → ::1:25 umgeleitet"                   sut ::1 25 offen
check "intern → 445 per dnat auf Adress-Bindung"    int $SUT 445 offen
check "extern → 445 gesperrt"                       ext $SUT 445 zu
check "extern → 10445 direkt gesperrt"              ext $SUT 10445 zu
check "lokal → eigene Adresse:445 per dnat"         sut $SUT 445 offen

# Container-Ports (rootful, forward) und Freigaben je Quellnetz (allow)
ctr() { # ctr <beschreibung> <ziel> <port> <erwartet>: aus dem Namensraum ctr
	if podman exec hv-fw-sut nsenter --net=/run/netns/ctr python3 /src/tests/probe.py "$2" "$3" >/dev/null 2>&1; then got=offen; else got=zu; fi
	if [ $got = "$4" ]; then echo "OK    $1"; else echo "FEHLER $1 (erwartet $4, ist $got)"; fail=1; fi
}
check "Container: extern → 8180 (DNAT) ohne Freigabe zu" ext $SUT 8180 zu
ctr   "Container: ausgehend ohne egress zu"             $EXT 7000 zu
ctr   "Container: DNS an aardvark (Brücke:53) offen"    10.89.99.1 53 offen
podman exec hv-fw-sut sh -c 'cat > /etc/havora/firewall.d/90-rules.nft <<EOS
add element inet host public_tcp { 8180 }
add element inet host internal_tcp { 8181 }
add rule inet host allow ip saddr { '"$EXT"' } meta l4proto tcp ct original proto-dst { 8182, 9000 } accept
add rule inet host egress iifname "podman*" oifname != "podman*" accept
EOS
nft -f /src/share/host.nft'
check "Container: extern → 8180 öffentlich freigegeben" ext $SUT 8180 offen
check "Container: intern → 8181 intern freigegeben"     int $SUT 8181 offen
check "Container: extern → 8181 nur intern, zu"         ext $SUT 8181 zu
check "Container: extern → 8182 aus Quellnetz offen"    ext $SUT 8182 offen
check "Container: intern → 8182 anderes Netz, zu"       int $SUT 8182 zu
check "Container: extern → 8183 nicht freigegeben, zu"  ext $SUT 8183 zu
check "Host: extern → 9000 aus Quellnetz offen"         ext $SUT 9000 offen
check "Host: intern → 9000 anderes Netz, zu"            int $SUT 9000 zu
ctr   "Container: ausgehend mit egress offen"           $EXT 7000 offen
podman exec hv-fw-sut sh -c 'rm /etc/havora/firewall.d/90-rules.nft && nft -f /src/share/host.nft'
check "Container: Freigabe entfernt, extern → 8180 zu"  ext $SUT 8180 zu
ctr   "Container: egress entfernt, ausgehend zu"        $EXT 7000 zu

# Regression (Testserver 2026-11-10): benachbarte Ports derselben Menge aus
# verschiedenen Snippets, dazwischen Elemente einer anderen Menge. Mit
# auto-merge scheiterte nft hier ("File exists"). Dazu doppelte Einträge
podman exec hv-fw-sut sh -c 'cat > /etc/havora/firewall.d/30-exposure.nft <<EOS
add element inet host internal_tcp { 465 } # mail.clients
add element inet host internal_tcp { 8081 }
add element inet host internal_udp { 7882 } # chat.clients
add element inet host public_udp { 20000-21999 }
EOS
cat > /etc/havora/firewall.d/31-nachbarn.nft <<EOS
add element inet host internal_udp { 53, 464 }
add element inet host internal_tcp { 53, 445, 464, 8079-8080, 50000-50100 }
add element inet host public_udp { 3478, 20000-21999 }
EOS'
if podman exec hv-fw-sut nft -f /src/share/host.nft; then
	echo "OK    benachbarte und doppelte Ports aus mehreren Snippets"
else
	echo "FEHLER benachbarte bzw. doppelte Ports abgewiesen"; fail=1
fi
check "Nachbarn: intern → 8080 offen"  int $SUT 8080 offen
check "Nachbarn: extern → 8080 zu"     ext $SUT 8080 zu

# Sich teilweise überlappende Bereiche: nft weist ab, alter Stand bleibt
podman exec hv-fw-sut sh -c 'printf "add element inet host internal_tcp { 50050-50200 }\n" > /etc/havora/firewall.d/91-overlap.nft'
if podman exec hv-fw-sut nft -f /src/share/host.nft 2>/dev/null; then
	echo "FEHLER überlappender Bereich wurde geladen"; fail=1
else
	echo "OK    überlappender Bereich abgewiesen"
fi
check "nach Überlappung: intern → 8080 weiter offen" int $SUT 8080 offen
podman exec hv-fw-sut sh -c 'rm /etc/havora/firewall.d/91-overlap.nft /etc/havora/firewall.d/30-exposure.nft /etc/havora/firewall.d/31-nachbarn.nft && nft -f /src/share/host.nft'

# WireGuard je Rolle (ADR 0056): eth0 des Prüflings steht hier für wg0.
# int ist Admin-Bereich (und zugleich internal_v4), ext Nutzer-Bereich.
# Über wg_ifaces gilt internal_v4 nicht: ext bekommt keine internen Ports,
# auch wenn internal_v4 sein Netz umfasst
podman exec hv-fw-sut sh -c 'cat > /etc/havora/firewall.d/10-access.nft <<EOS
add element inet host wg_ifaces { "eth0" }
add element inet host wg_admin_v4 { '"$INT"' }
add element inet host wg_user_v4 { '"$EXT"' }
add element inet host internal_v4 { '"$EXT"' }
add element inet host user_tcp { 8081 }
add element inet host device_tcp { 8082 }
add element inet host internal_tcp { 8080 }
EOS
nft -f /src/share/host.nft'
podman exec -d hv-fw-sut python3 /src/tests/listen.py 8081 8082 >/dev/null
sleep 1
check "WireGuard: Admin → 22 offen"                       int $SUT 22 offen
check "WireGuard: Admin → 8080 (intern) offen"            int $SUT 8080 offen
check "WireGuard: Admin → 8081 (user_tcp) offen"          int $SUT 8081 offen
check "WireGuard: Admin → 8082 (device_tcp) offen"        int $SUT 8082 offen
check "WireGuard: Nutzer → 22 zu"                         ext $SUT 22 zu
check "WireGuard: Nutzer → 8080 (intern) zu"              ext $SUT 8080 zu
check "WireGuard: Nutzer → 8082 (Gerätetunnel) zu"        ext $SUT 8082 zu
check "WireGuard: Nutzer → 8081 (user_tcp) offen"         ext $SUT 8081 offen
check "WireGuard: Nutzer → 25 (öffentlich) offen"         ext $SUT 25 offen
podman exec hv-fw-sut sh -c 'sed -i "s/wg_user_v4/wg_device_v4/" /etc/havora/firewall.d/10-access.nft && nft -f /src/share/host.nft'
check "WireGuard: Gerätetunnel → 8081 (user_tcp) offen"   ext $SUT 8081 offen
check "WireGuard: Gerätetunnel → 8082 (device_tcp) offen" ext $SUT 8082 offen
check "WireGuard: Gerätetunnel → 22 zu"                   ext $SUT 22 zu
check "WireGuard: Gerätetunnel → 8080 (intern) zu"        ext $SUT 8080 zu
podman exec hv-fw-sut sh -c 'sed -i "/wg_device_v4/d" /etc/havora/firewall.d/10-access.nft && nft -f /src/share/host.nft'
check "WireGuard: Absender ohne Bereich → 8081 zu"        ext $SUT 8081 zu
check "WireGuard: Absender ohne Bereich → 22 zu"          ext $SUT 22 zu
podman exec hv-fw-sut sh -c 'rm /etc/havora/firewall.d/10-access.nft && nft -f /src/share/host.nft'
check "ohne WireGuard-Snippet: intern → 22 wieder offen"  int $SUT 22 offen

# Fehlerhaftes Snippet: Laden schlägt fehl, alter Stand bleibt aktiv
podman exec hv-fw-sut sh -c 'echo "add rule inet host input kaputt" > /etc/havora/firewall.d/90-kaputt.nft'
if podman exec hv-fw-sut nft -f /src/share/host.nft 2>/dev/null; then
	echo "FEHLER kaputtes Snippet wurde geladen"; fail=1
else
	echo "OK    kaputtes Snippet abgewiesen"
fi
check "nach Fehlschlag: extern → 25 weiter offen"   ext $SUT 25 offen
check "nach Fehlschlag: extern → 8080 weiter zu"    ext $SUT 8080 zu

# Neuladen ohne Fehler ersetzt die Tabelle (keine doppelten Regeln)
podman exec hv-fw-sut rm /etc/havora/firewall.d/90-kaputt.nft
podman exec hv-fw-sut nft -f /src/share/host.nft
podman exec hv-fw-sut nft -f /src/share/host.nft
n=$(podman exec hv-fw-sut sh -c 'nft list chain inet host input | grep -c "ct state invalid drop"')
if [ "$n" = 1 ]; then echo "OK    Neuladen ersetzt die Tabelle"; else echo "FEHLER Regeln doppelt ($n)"; fail=1; fi

[ $fail = 0 ] && echo "Alle Tests bestanden" || echo "Tests fehlgeschlagen"
exit $fail
