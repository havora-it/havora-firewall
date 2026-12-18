#!/bin/sh
# #11: dh_installsystemd mit --no-start ohne --no-stop-on-upgrade stoppt die
# Unit beim Update (preinst), startet sie aber nicht wieder. Verbietet diese
# Kombination in debian/rules. Optional $1: gebautes .deb, dann prüft der
# Test zusätzlich die Maintainer-Skripte: kein Stop im preinst, Neustart
# im postinst.
set -eu
cd "$(dirname "$0")/.."
fail=0
grep -n 'dh_installsystemd' debian/rules | while IFS= read -r l; do
	case $l in *--no-start*) case $l in *--no-stop-on-upgrade*) ;; *)
		echo "FEHLER debian/rules: --no-start ohne --no-stop-on-upgrade: $l"; exit 1 ;; esac ;; esac
done || fail=1
if [ $# -gt 0 ]; then
	d=$(mktemp -d)
	dpkg-deb -e "$1" "$d"
	if [ -f "$d/preinst" ] && grep -q 'deb-systemd-invoke stop' "$d/preinst"; then
		echo "FEHLER preinst stoppt eine Unit beim Update"; fail=1
	fi
	grep -q "deb-systemd-invoke \$_dh_action 'havora-firewall.service'" "$d/postinst" ||
		{ echo "FEHLER postinst startet havora-firewall.service nach dem Update nicht neu"; fail=1; }
	rm -rf "${d:?}"
fi
[ $fail = 0 ] && echo "rules-lint OK"
exit $fail
