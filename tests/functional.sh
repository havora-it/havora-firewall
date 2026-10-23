#!/bin/sh
# Funktionstest der Host-Firewall mit rootless Podman: Server-Container mit
# Regelsatz und Listenern, ein externer und ein interner Client.
set -eu
cd "$(dirname "$0")/.."
IMAGE=${IMAGE:-docker.io/library/debian:${SUITE:-trixie}}
NET=fo-fwtest
SUBNET=10.89.77
SUT=$SUBNET.10
EXT=$SUBNET.20
INT=$SUBNET.30
fail=0

cleanup() {
	podman rm -f -t 0 fo-fw-sut fo-fw-ext fo-fw-int >/dev/null 2>&1 || true
	podman network rm -f $NET >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
podman network create --subnet $SUBNET.0/24 $NET >/dev/null

podman run -d --name fo-fw-sut --network $NET --ip $SUT --cap-add NET_ADMIN \
	-v "$PWD:/src:ro,z" "$IMAGE" sh -c '
	apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends nftables python3 >/dev/null
	mkdir -p /etc/freehold/firewall.d
	cat > /etc/freehold/firewall.d/50-test.nft <<EOS
add element inet host public_tcp { 25 }
add element inet host redirect_tcp { 25 : 2525 }
add element inet host internal_v4 { '"$INT"' }
add element inet host internal_tcp { 445 }
add rule inet host nat_prerouting ip daddr '"$SUT"' tcp dport 445 dnat ip to '"$SUT"':10445
add rule inet host nat_output ip daddr '"$SUT"' tcp dport 445 dnat ip to '"$SUT"':10445
EOS
	nft -f /src/share/host.nft
	touch /ready
	exec python3 /src/tests/listen.py 2525 8080 22 '"$SUT"':10445' >/dev/null
for c in ext int; do
	ip=$EXT; [ $c = int ] && ip=$INT
	podman run -d --name fo-fw-$c --network $NET --ip $ip -v "$PWD:/src:ro,z" "$IMAGE" sh -c '
		apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends python3 >/dev/null
		touch /ready; exec sleep infinity' >/dev/null
done
for c in sut ext int; do
	i=0
	until podman exec fo-fw-$c test -f /ready 2>/dev/null; do
		i=$((i + 1)); [ $i -lt 120 ] || { echo "fo-fw-$c startet nicht" >&2; podman logs fo-fw-$c >&2; exit 1; }
		sleep 1
	done
done

check() { # check <beschreibung> <container> <ziel> <port> <erwartet: offen|zu>
	if podman exec "fo-fw-$2" python3 /src/tests/probe.py "$3" "$4" >/dev/null 2>&1; then got=offen; else got=zu; fi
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

# Fehlerhaftes Snippet: Laden schlägt fehl, alter Stand bleibt aktiv
podman exec fo-fw-sut sh -c 'echo "add rule inet host input kaputt" > /etc/freehold/firewall.d/90-kaputt.nft'
if podman exec fo-fw-sut nft -f /src/share/host.nft 2>/dev/null; then
	echo "FEHLER kaputtes Snippet wurde geladen"; fail=1
else
	echo "OK    kaputtes Snippet abgewiesen"
fi
check "nach Fehlschlag: extern → 25 weiter offen"   ext $SUT 25 offen
check "nach Fehlschlag: extern → 8080 weiter zu"    ext $SUT 8080 zu

# Neuladen ohne Fehler ersetzt die Tabelle (keine doppelten Regeln)
podman exec fo-fw-sut rm /etc/freehold/firewall.d/90-kaputt.nft
podman exec fo-fw-sut nft -f /src/share/host.nft
podman exec fo-fw-sut nft -f /src/share/host.nft
n=$(podman exec fo-fw-sut sh -c 'nft list chain inet host input | grep -c "ct state invalid drop"')
if [ "$n" = 1 ]; then echo "OK    Neuladen ersetzt die Tabelle"; else echo "FEHLER Regeln doppelt ($n)"; fail=1; fi

[ $fail = 0 ] && echo "Alle Tests bestanden" || echo "Tests fehlgeschlagen"
exit $fail
