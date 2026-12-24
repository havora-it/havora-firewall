#!/bin/sh
# Update-Pfad von havora-firewall.service (#11, freehold-core#231), als root auf einem System
# mit systemd, auf dem die Unit eingeschaltet und aktiv ist (wie nach
# havora apply): Paket einspielen (Update oder Neuinstallation derselben
# Version, beides läuft über preinst/postinst upgrade). Danach muss die
# Unit aktiv sein, ohne neu gestartet zu sein, die Tabelle inet host mit
# Policy drop stehen und ein reload gelingen. Während des Updates prüft eine Schleife, dass die
# Tabelle nie fehlt und input nie Policy accept hat.
#
# Aufruf: upgrade.sh <deb-Datei|Paketname>...
# Ausgabe: OK-/FEHLER-Zeilen, Exit 1 beim ersten Fehler
set -u
unit=havora-firewall.service
fail() {
	echo "FEHLER $*"
	journalctl -u "$unit" -n 20 --no-pager -o cat 2>/dev/null | sed 's/^/  /'
	exit 1
}
ok() { echo "OK $*"; }
policy_drop() {
	nft list chain inet host input 2>/dev/null | grep -q 'policy drop;'
}
[ $# -gt 0 ] || fail "Aufruf: $0 <deb-Datei|Paketname>..."

# 1. Vorher: eingeschaltet, aktiv, Tabelle mit Policy drop
systemctl is-enabled -q "$unit" || fail "$unit vor dem Update nicht eingeschaltet"
systemctl is-active -q "$unit" || fail "$unit vor dem Update nicht aktiv"
policy_drop || fail "vor dem Update: inet host/input ohne Policy drop"
t1=$(systemctl show -p ActiveEnterTimestampMonotonic --value "$unit")
ok "vorher: $unit aktiv, inet host/input policy drop"

# 2. Update, daneben Wächter: Tabelle und Policy drop zu jeder Zeit
mark=$(mktemp)
watch=$(mktemp)
(
	i=0
	while [ -f "$mark" ] && [ "$i" -lt 6000 ]; do
		policy_drop || echo "Lücke $(date +%T.%N)" >>"$watch"
		i=$((i + 1))
	done
) &
wpid=$!
log=$(mktemp)
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y --reinstall \
	--allow-downgrades -o Dpkg::Options::=--force-confold "$@" >"$log" 2>&1 ||
	{ rm -f "$mark"; tail -n 20 "$log"; fail "apt-get install $*"; }
rm -f "$mark"
wait "$wpid"
ok "Update: $(grep -E '^(Unpacking|Entpacken|Vorbereitung zum Entpacken) ' "$log" | sed 's/ (.*//' | tr '\n' ' ')"
rm -f "$log"
if [ -s "$watch" ]; then
	head -n 5 "$watch"
	rm -f "$watch"
	fail "während des Updates fehlte die Tabelle oder Policy drop"
fi
rm -f "$watch"
ok "während des Updates: inet host/input durchgehend policy drop"

# 3. Nachher: aktiv, Tabelle da, reload gelingt
systemctl is-active -q "$unit" || fail "$unit nach dem Update nicht aktiv ($(systemctl is-active "$unit"))"
t2=$(systemctl show -p ActiveEnterTimestampMonotonic --value "$unit")
[ "$t1" = "$t2" ] || fail "$unit beim Update neu gestartet (freehold-core#231: nur reload)"
ok "nachher: $unit aktiv, nicht neu gestartet"
nft list table inet host >/dev/null 2>&1 || fail "nach dem Update: Tabelle inet host fehlt"
policy_drop || fail "nach dem Update: inet host/input ohne Policy drop"
ok "nachher: nft list table inet host vorhanden, policy drop"
systemctl reload "$unit" || fail "systemctl reload $unit"
systemctl is-active -q "$unit" || fail "$unit nach dem reload nicht aktiv"
ok "nachher: reload ok"
