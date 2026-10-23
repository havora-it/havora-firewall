#!/bin/sh
# Lint, Paketbau und Installationstest in einem frischen Container debian:$SUITE
# (Standard trixie; die CI setzt SUITE je unterstützter Debian-Version).
# Funktionstest mit mehreren Containern: tests/functional.sh
set -eu
SUITE=${SUITE:-trixie}
cd "$(dirname "$0")/.."
exec podman run --rm --cap-add NET_ADMIN -v "$PWD:/src:ro,z" "docker.io/library/debian:$SUITE" sh -euc '
	apt-get update -qq
	DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends \
		build-essential shellcheck debhelper devscripts lintian fakeroot systemd >/dev/null
	cp -a /src /build && cd /build
	shellcheck tests/*.sh
	dpkg-buildpackage -us -uc -b >/dev/null
	lintian --fail-on error,warning ../freehold-firewall_*.deb
	DEBIAN_FRONTEND=noninteractive apt-get install -qq -y ../freehold-firewall_*.deb >/dev/null
	test -d /etc/freehold/firewall.d
	test "$(systemctl is-enabled freehold-firewall.service 2>&1 || true)" = disabled
	systemd-analyze verify /usr/lib/systemd/system/freehold-firewall.service
	# Regelsatz mit allen Beispiel-Snippets laden
	cp /usr/share/doc/freehold-firewall/examples/*.nft /etc/freehold/firewall.d/
	nft -f /usr/share/freehold-firewall/host.nft
	nft list table inet host >/dev/null
	echo "Installationstest OK"
'
