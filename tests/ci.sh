#!/bin/sh
# Lint, Paketbau und Installationstest in Debian (als root, verändert das
# System: nur in einem Wegwerf-Container). Aufruf aus
# tests/run-in-container.sh (podman) oder direkt im CI-Container.
# $1: Quellverzeichnis (Standard: dieses Repo)
set -eu
src=$(cd "${1:-$(dirname "$0")/..}" && pwd)
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --no-install-recommends \
	build-essential shellcheck debhelper devscripts lintian fakeroot systemd >/dev/null
cp -a "$src" /build && cd /build
shellcheck tests/*.sh
dpkg-buildpackage -us -uc -b >/dev/null
sh tests/rules-lint.sh ../havora-firewall_*.deb
lintian --fail-on error,warning ../havora-firewall_*.deb
DEBIAN_FRONTEND=noninteractive apt-get install -qq -y ../havora-firewall_*.deb >/dev/null
test -d /etc/havora/firewall.d
test "$(systemctl is-enabled havora-firewall.service 2>&1 || true)" = disabled
systemd-analyze verify /usr/lib/systemd/system/havora-firewall.service
# Regelsatz mit allen Beispiel-Snippets laden (braucht CAP_NET_ADMIN, das
# der CI-Container nicht hat: dort nur die Syntax prüfen)
cp /usr/share/doc/havora-firewall/examples/*.nft /etc/havora/firewall.d/
if nft list tables >/dev/null 2>&1; then
	nft -f /usr/share/havora-firewall/host.nft
	nft list table inet host >/dev/null
else
	echo "kein CAP_NET_ADMIN: Regelsatz nicht geladen"
fi
echo "Installationstest OK"
