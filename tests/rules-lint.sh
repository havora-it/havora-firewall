#!/bin/sh
# #11: dh_installsystemd mit --no-start ohne --no-stop-on-upgrade stoppt die
# Unit beim Update (preinst), startet sie aber nicht wieder. Verbietet diese
# Kombination in debian/rules. freehold-core#231: Ein Update startet nichts
# neu, also --no-stop-on-upgrade überall. Optional $1: gebautes .deb, dann
# prüft der Test zusätzlich die Maintainer-Skripte: kein Stop im preinst und
# prerm beim Update, kein Neustart, reload im postinst.
set -eu
cd "$(dirname "$0")/.."
fail=0
grep -nE '^[[:space:]]+dh_installsystemd' debian/rules | while IFS= read -r l; do
	case $l in *--no-stop-on-upgrade*) ;; *)
		echo "FEHLER debian/rules: ohne --no-stop-on-upgrade (Update startet neu bzw. stoppt): $l"; exit 1 ;; esac
done || fail=1
if [ $# -gt 0 ]; then
	d=$(mktemp -d)
	dpkg-deb -e "$1" "$d"
	if [ -f "$d/preinst" ] && grep -q 'deb-systemd-invoke stop' "$d/preinst"; then
		echo "FEHLER preinst stoppt eine Unit beim Update"; fail=1
	fi
	if grep -Eq 'restart|_dh_action' "$d/postinst"; then
		echo "FEHLER postinst startet havora-firewall.service beim Update neu"; fail=1
	fi
	grep -q 'deb-systemd-invoke reload havora-firewall.service' "$d/postinst" ||
		{ echo "FEHLER postinst lädt den Regelsatz beim Update nicht neu (reload)"; fail=1; }
	grep -q "deb-systemd-invoke start 'havora-firewall.service'" "$d/postinst" ||
		{ echo "FEHLER postinst startet eine eingeschaltete, nicht laufende Unit nicht"; fail=1; }
	if grep -q 'deb-systemd-invoke stop' "$d/prerm" 2>/dev/null &&
		! grep -B2 'deb-systemd-invoke stop' "$d/prerm" | grep -q '= remove'; then
		echo "FEHLER prerm stoppt die Unit auch beim Update"; fail=1
	fi
	rm -rf "${d:?}"
fi
[ $fail = 0 ] && echo "rules-lint OK"
exit $fail
